// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:uuid/uuid.dart';

import '../../../domain/pen.dart';
import '../../../domain/stroke.dart';
import 'ink_settings.dart';
import 'stroke_geometry.dart';

/// Which finished strokes a layer paints: highlighter strokes sit under the
/// text so it stays readable, every other pen sits on top of it.
enum InkPlane { underText, overText }

/// Caches the shape of every finished stroke and, per plane, bitmap tiles of
/// the finished strokes around the visible part of the page.
///
/// Finished ink is kept as pixels, like a drawing app's canvas: a frame only
/// draws a few textures plus the stroke under the finger, however many
/// strokes the note holds. A new stroke is stamped onto the tiles it crosses
/// instead of redrawing them.
class InkRenderCache {
  static const int tilePixels = 512;

  double _pageWidth = 0;
  Expando<StrokeGeometry> _shapes = Expando<StrokeGeometry>();
  final Map<InkPlane, _PlaneTiles> _planes = <InkPlane, _PlaneTiles>{
    InkPlane.underText: _PlaneTiles(InkPlane.underText),
    InkPlane.overText: _PlaneTiles(InkPlane.overText),
  };
  int _bottomRevision = -1;
  double _bottom = 0;

  void _setPageWidth(double pageWidth) {
    if (pageWidth == _pageWidth) return;
    _pageWidth = pageWidth;
    _shapes = Expando<StrokeGeometry>();
    _bottomRevision = -1;
    for (final p in _planes.values) {
      p.clear();
    }
  }

  StrokeGeometry shapeOf(Stroke stroke, double pageWidth) {
    _setPageWidth(pageWidth);
    return _shapes[stroke] ??= StrokeGeometry.of(stroke, pageWidth);
  }

  /// Lowest point reached by any stroke, in page units.
  double bottomOf(List<Stroke> strokes, int revision, double pageWidth) {
    _setPageWidth(pageWidth);
    if (revision == _bottomRevision) return _bottom;
    var bottom = 0.0;
    for (final s in strokes) {
      bottom = math.max(bottom, shapeOf(s, pageWidth).bounds.bottom);
    }
    _bottom = bottom;
    _bottomRevision = revision;
    return bottom;
  }

  /// Number of tile images currently held (for tests and diagnostics).
  int get tileImageCount =>
      _planes.values.fold(0, (n, p) => n + p.imageCount);

  void dispose() {
    for (final p in _planes.values) {
      p.clear();
    }
  }
}

class _PlaneTiles {
  _PlaneTiles(this.plane);

  final InkPlane plane;

  /// Tile images by (column, row); null marks a tile with no ink.
  final Map<(int, int), ui.Image?> _tiles = <(int, int), ui.Image?>{};
  double _ppu = 0;
  int _revision = -1;
  int _count = 0;
  Stroke? _last;
  Set<String> _hidden = const <String>{};

  int get imageCount => _tiles.values.where((i) => i != null).length;

  bool _inPlane(Stroke s) =>
      PenKind.fromId(s.tool).isHighlighter == (plane == InkPlane.underText);

  void clear() {
    for (final image in _tiles.values) {
      image?.dispose();
    }
    _tiles.clear();
    _revision = -1;
    _count = 0;
    _last = null;
  }

  double tileUnits() => InkRenderCache.tilePixels / _ppu;

  Rect tileRect(int col, int row) {
    final u = tileUnits();
    return Rect.fromLTWH(col * u, row * u, u, u);
  }

  /// Brings the tiles up to date with [strokes].
  void sync(
    InkRenderCache cache,
    List<Stroke> strokes,
    int revision,
    Set<String> hidden,
    double pageWidth,
    double ppu,
  ) {
    if (ppu != _ppu) {
      clear();
      _ppu = ppu;
    }
    if (revision == _revision && identical(hidden, _hidden)) return;
    final appended =
        identical(hidden, _hidden) &&
        _revision >= 0 &&
        strokes.length > _count &&
        (_count == 0 || identical(strokes[_count - 1], _last));
    if (appended) {
      for (var i = _count; i < strokes.length; i++) {
        final s = strokes[i];
        if (!_inPlane(s) || hidden.contains(s.id)) continue;
        _stamp(cache.shapeOf(s, pageWidth));
      }
    } else {
      clear();
      _ppu = ppu;
    }
    _revision = revision;
    _hidden = hidden;
    _count = strokes.length;
    _last = strokes.isEmpty ? null : strokes.last;
  }

  /// Draws one new stroke onto the tiles already built that it crosses.
  void _stamp(StrokeGeometry shape) {
    final u = tileUnits();
    final b = shape.bounds;
    for (var row = (b.top / u).floor(); row <= (b.bottom / u).floor(); row++) {
      for (var col = (b.left / u).floor(); col <= (b.right / u).floor(); col++) {
        final key = (col, row);
        if (!_tiles.containsKey(key)) continue; // built later, with it
        final old = _tiles[key];
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        if (old != null) canvas.drawImage(old, Offset.zero, Paint());
        _transformTo(canvas, col, row);
        shape.paintOn(canvas);
        _tiles[key] = _rasterize(recorder);
        old?.dispose();
      }
    }
  }

  void _transformTo(Canvas canvas, int col, int row) {
    final r = tileRect(col, row);
    canvas
      ..scale(_ppu)
      ..translate(-r.left, -r.top);
  }

  ui.Image _rasterize(ui.PictureRecorder recorder) {
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      InkRenderCache.tilePixels,
      InkRenderCache.tilePixels,
    );
    picture.dispose();
    return image;
  }

  ui.Image? tile(
    InkRenderCache cache,
    int col,
    int row,
    List<Stroke> strokes,
    double pageWidth,
  ) {
    final key = (col, row);
    if (_tiles.containsKey(key)) return _tiles[key];
    final rect = tileRect(col, row);
    ui.PictureRecorder? recorder;
    Canvas? canvas;
    for (final s in strokes) {
      if (!_inPlane(s) || _hidden.contains(s.id)) continue;
      final shape = cache.shapeOf(s, pageWidth);
      if (!shape.bounds.overlaps(rect)) continue;
      if (canvas == null) {
        recorder = ui.PictureRecorder();
        canvas = Canvas(recorder);
        _transformTo(canvas, col, row);
      }
      shape.paintOn(canvas);
    }
    final image = recorder == null ? null : _rasterize(recorder);
    _tiles[key] = image;
    return image;
  }

  /// Frees tiles outside [keepCols] × [keepRows].
  void evictOutside((int, int) keepCols, (int, int) keepRows) {
    _tiles.removeWhere((key, image) {
      final outside =
          key.$1 < keepCols.$1 ||
          key.$1 > keepCols.$2 ||
          key.$2 < keepRows.$1 ||
          key.$2 > keepRows.$2;
      if (outside) image?.dispose();
      return outside;
    });
  }
}

/// Paints the finished strokes of one plane from bitmap tiles, building only
/// the tiles around the visible part of the page.
class InkStrokesLayer extends StatelessWidget {
  const InkStrokesLayer({
    super.key,
    required this.plane,
    required this.cache,
    required this.strokes,
    required this.revision,
    required this.pageWidth,
    required this.hidden,
  });

  final InkPlane plane;
  final InkRenderCache cache;
  final List<Stroke> strokes;
  final int revision;
  final double pageWidth;
  final ValueListenable<Set<String>> hidden;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: _InkTiles(
        plane: plane,
        cache: cache,
        strokes: strokes,
        revision: revision,
        pageWidth: pageWidth,
        hidden: hidden,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        scroll: Scrollable.maybeOf(context)?.position,
      ),
    );
  }
}

class _InkTiles extends LeafRenderObjectWidget {
  const _InkTiles({
    required this.plane,
    required this.cache,
    required this.strokes,
    required this.revision,
    required this.pageWidth,
    required this.hidden,
    required this.devicePixelRatio,
    required this.scroll,
  });

  final InkPlane plane;
  final InkRenderCache cache;
  final List<Stroke> strokes;
  final int revision;
  final double pageWidth;
  final ValueListenable<Set<String>> hidden;
  final double devicePixelRatio;
  final ScrollPosition? scroll;

  @override
  _RenderInkTiles createRenderObject(BuildContext context) => _RenderInkTiles(
    plane: plane,
    cache: cache,
    strokes: strokes,
    revision: revision,
    pageWidth: pageWidth,
    hidden: hidden,
    devicePixelRatio: devicePixelRatio,
    scroll: scroll,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderInkTiles r) {
    r
      ..plane = plane
      ..cache = cache
      ..strokes = strokes
      ..revision = revision
      ..pageWidth = pageWidth
      ..hidden = hidden
      ..devicePixelRatio = devicePixelRatio
      ..scroll = scroll;
  }
}

class _RenderInkTiles extends RenderBox {
  _RenderInkTiles({
    required this._plane,
    required this._cache,
    required this._strokes,
    required this._revision,
    required this._pageWidth,
    required this._hidden,
    required double devicePixelRatio,
    required this._scroll,
  }) : _dpr = devicePixelRatio;

  InkPlane _plane;
  set plane(InkPlane v) {
    if (v == _plane) return;
    _plane = v;
    markNeedsPaint();
  }

  InkRenderCache _cache;
  set cache(InkRenderCache v) {
    if (identical(v, _cache)) return;
    _cache = v;
    markNeedsPaint();
  }

  List<Stroke> _strokes;
  set strokes(List<Stroke> v) => _strokes = v;

  int _revision;
  set revision(int v) {
    if (v == _revision) return;
    _revision = v;
    markNeedsPaint();
  }

  double _pageWidth;
  set pageWidth(double v) {
    if (v == _pageWidth) return;
    _pageWidth = v;
    markNeedsPaint();
  }

  ValueListenable<Set<String>> _hidden;
  set hidden(ValueListenable<Set<String>> v) {
    if (identical(v, _hidden)) return;
    if (attached) {
      _hidden.removeListener(markNeedsPaint);
      v.addListener(markNeedsPaint);
    }
    _hidden = v;
    markNeedsPaint();
  }

  double _dpr;
  set devicePixelRatio(double v) {
    if (v == _dpr) return;
    _dpr = v;
    markNeedsPaint();
  }

  ScrollPosition? _scroll;
  set scroll(ScrollPosition? v) {
    if (identical(v, _scroll)) return;
    if (attached) {
      _scroll?.removeListener(_onScroll);
      v?.addListener(_onScroll);
    }
    _scroll = v;
  }

  _TileRange? _painted;

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _hidden.addListener(markNeedsPaint);
    _scroll?.addListener(_onScroll);
  }

  @override
  void detach() {
    _hidden.removeListener(markNeedsPaint);
    _scroll?.removeListener(_onScroll);
    super.detach();
  }

  _PlaneTiles get _tiles => _cache._planes[_plane]!;

  bool get _hasInk {
    for (final s in _strokes) {
      if (_tiles._inPlane(s)) return true;
    }
    return false;
  }

  /// Device pixels per page unit, from the page scale on screen.
  double _pixelsPerUnit() {
    final scale = getTransformTo(null).getMaxScaleOnAxis();
    final ppu = scale * _dpr;
    // Keep tiles stable across tiny float jitter.
    return ppu > 0 ? (ppu * 1000).roundToDouble() / 1000 : _dpr;
  }

  Rect _visibleRect() {
    final whole = Offset.zero & size;
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (viewport is! RenderBox) return whole;
    final box = viewport as RenderBox;
    if (!box.hasSize) return whole;
    final toViewport = getTransformTo(box);
    final inverse = Matrix4.tryInvert(toViewport);
    if (inverse == null) return whole;
    final visible = MatrixUtils.transformRect(inverse, Offset.zero & box.size);
    return visible.intersect(whole);
  }

  _TileRange? _range(double ppu) {
    final visible = _visibleRect();
    if (visible.isEmpty) return null;
    final u = InkRenderCache.tilePixels / ppu;
    // One tile of margin so a slow scroll finds the next row ready.
    return _TileRange(
      (visible.left / u).floor(),
      (visible.right / u).floor(),
      (visible.top / u).floor() - 1,
      (visible.bottom / u).floor() + 1,
    );
  }

  void _onScroll() {
    if (!hasSize || _painted == null) return;
    final range = _range(_tiles._ppu > 0 ? _tiles._ppu : _pixelsPerUnit());
    if (range != _painted) markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_pageWidth <= 0 || !_hasInk) {
      _painted = null;
      return;
    }
    final ppu = _pixelsPerUnit();
    final tiles = _tiles
      ..sync(_cache, _strokes, _revision, _hidden.value, _pageWidth, ppu);
    final range = _range(ppu);
    _painted = range;
    if (range == null) return;
    final canvas = context.canvas;
    final paint = Paint()..filterQuality = FilterQuality.low;
    const src = Rect.fromLTWH(
      0,
      0,
      InkRenderCache.tilePixels * 1.0,
      InkRenderCache.tilePixels * 1.0,
    );
    final maxRow = (size.height / tiles.tileUnits()).floor();
    final maxCol = (size.width / tiles.tileUnits()).floor();
    for (var row = math.max(0, range.top); row <= math.min(maxRow, range.bottom); row++) {
      for (var col = math.max(0, range.left); col <= math.min(maxCol, range.right); col++) {
        final image = tiles.tile(_cache, col, row, _strokes, _pageWidth);
        if (image == null) continue;
        canvas.drawImageRect(
          image,
          src,
          tiles.tileRect(col, row).shift(offset),
          paint,
        );
      }
    }
    tiles.evictOutside(
      (range.left - 1, range.right + 1),
      (range.top - 2, range.bottom + 2),
    );
  }
}

class _TileRange {
  const _TileRange(this.left, this.right, this.top, this.bottom);

  final int left;
  final int right;
  final int top;
  final int bottom;

  @override
  bool operator ==(Object other) =>
      other is _TileRange &&
      other.left == left &&
      other.right == right &&
      other.top == top &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, right, top, bottom);
}

/// The stroke under the finger, repainted on its own layer for every move.
class _LiveInk extends ChangeNotifier {
  Stroke? stroke;
  Offset? eraser;
  double eraserRadius = 0;

  void changed() => notifyListeners();
}

class _LiveInkPainter extends CustomPainter {
  _LiveInkPainter(this.live, this.pageWidth, this.eraserColor)
    : super(repaint: live);

  final _LiveInk live;
  final double pageWidth;
  final Color eraserColor;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = live.stroke;
    if (stroke != null && stroke.points.isNotEmpty && pageWidth > 0) {
      StrokeGeometry.of(stroke, pageWidth).paintOn(canvas);
    }
    final eraser = live.eraser;
    if (eraser != null) {
      canvas.drawCircle(
        eraser,
        live.eraserRadius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = live.eraserRadius / 8
          ..color = eraserColor,
      );
    }
  }

  @override
  bool shouldRepaint(_LiveInkPainter old) =>
      !identical(old.live, live) ||
      old.pageWidth != pageWidth ||
      old.eraserColor != eraserColor;
}

/// Receives touches on the page while a pen, highlighter or eraser is
/// selected.
///
/// - One finger or a stylus draws; with "stylus only" a finger is ignored
///   here and scrolls or taps the text as usual.
/// - A second finger cancels the stroke in progress and scrolls the page.
/// - The stylus eraser end always erases.
class InkInputLayer extends StatefulWidget {
  const InkInputLayer({
    super.key,
    required this.tool,
    required this.settings,
    required this.pageWidth,
    required this.readStrokes,
    required this.cache,
    required this.hidden,
    required this.scrollController,
    required this.onStrokeFinished,
    required this.onErase,
    this.onInkStart,
    this.onInkEnd,
    this.onStylusSeen,
  });

  final InkTool tool;
  final InkSettings settings;
  final double pageWidth;
  final List<Stroke> Function() readStrokes;
  final InkRenderCache cache;
  final ValueNotifier<Set<String>> hidden;
  final ScrollController scrollController;
  final ValueChanged<Stroke> onStrokeFinished;
  final ValueChanged<Set<String>> onErase;

  /// A finger or stylus went down to draw or erase.
  final VoidCallback? onInkStart;

  /// The last drawing pointer went up.
  final VoidCallback? onInkEnd;
  final VoidCallback? onStylusSeen;

  @override
  State<InkInputLayer> createState() => _InkInputLayerState();
}

class _InkInputLayerState extends State<InkInputLayer> {
  static const double _eraserScreenRadius = 14;
  static const double _minScreenStep = 0.75;

  final _LiveInk _live = _LiveInk();
  final Map<int, Offset> _down = <int, Offset>{};
  int? _inkPointer;
  bool _erasing = false;
  bool _panning = false;
  bool _stylusReported = false;
  PenKind _kind = PenKind.fountain;
  int _color = 0;
  int _level = 0;
  StrokeInput _input = StrokeInput.touch;
  Duration _startTime = Duration.zero;
  final List<StrokePoint> _points = <StrokePoint>[];
  Offset? _lastEraser;

  @override
  void dispose() {
    // The layer can go away while a finger is still down (the tool changed
    // to text). Drop that gesture now: restore strokes the eraser hid and
    // release the draft timer, because its up/cancel will never come here.
    if (_inkPointer != null) {
      _inkPointer = null;
      _points.clear();
      if (_erasing) {
        _erasing = false;
        widget.hidden.value = const <String>{};
      }
      widget.onInkEnd?.call();
    }
    _down.clear();
    _live.dispose();
    super.dispose();
  }

  Set<PointerDeviceKind> get _drawingKinds => widget.settings.stylusOnly
      ? const <PointerDeviceKind>{
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        }
      : const <PointerDeviceKind>{
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
          PointerDeviceKind.mouse,
          PointerDeviceKind.unknown,
        };

  double get _scale {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return 1;
    final global = box.localToGlobal(const Offset(100, 0)) -
        box.localToGlobal(Offset.zero);
    final s = global.distance / 100;
    return s > 0 ? s : 1;
  }

  bool _accepts(PointerEvent e) => _drawingKinds.contains(e.kind);

  void _onDown(PointerDownEvent e) {
    if (!mounted) return;
    if (!_accepts(e)) return;
    if (e.kind == PointerDeviceKind.touch ||
        e.kind == PointerDeviceKind.unknown) {
      _down[e.pointer] = e.position;
      if (_down.length > 1) {
        _cancelInk();
        _panning = true;
        return;
      }
    }
    if (_inkPointer != null || _panning) return;
    if ((e.kind == PointerDeviceKind.stylus ||
            e.kind == PointerDeviceKind.invertedStylus) &&
        !_stylusReported) {
      _stylusReported = true;
      widget.onStylusSeen?.call();
    }
    _inkPointer = e.pointer;
    widget.onInkStart?.call();
    final eraser =
        widget.tool == InkTool.eraser ||
        e.kind == PointerDeviceKind.invertedStylus;
    if (eraser) {
      _erasing = true;
      _lastEraser = null;
      _eraseAt(e.localPosition);
      return;
    }
    _erasing = false;
    _kind = widget.tool == InkTool.highlighter
        ? PenKind.highlighter
        : widget.settings.pen;
    final preset = widget.settings.presetFor(_kind);
    _color = _kind.applyAlpha(preset.color);
    _level = preset.level;
    _input =
        e.kind == PointerDeviceKind.stylus
            ? StrokeInput.stylus
            : StrokeInput.touch;
    _startTime = e.timeStamp;
    _points
      ..clear()
      ..add(_pointOf(e));
    _publishStroke();
  }

  void _onMove(PointerMoveEvent e) {
    // A gesture that began before the layer was removed still reports here.
    if (!mounted) return;
    if (_panning) {
      if (!_down.containsKey(e.pointer)) return;
      // Scroll by the average movement of the fingers on the page.
      _down[e.pointer] = e.position;
      final dy = e.delta.dy / _down.length;
      final sc = widget.scrollController;
      if (sc.hasClients && dy != 0) {
        final pos = sc.position;
        sc.jumpTo(
          (pos.pixels - dy).clamp(pos.minScrollExtent, pos.maxScrollExtent),
        );
      }
      return;
    }
    if (e.pointer != _inkPointer) return;
    if (_erasing) {
      _eraseAt(e.localPosition);
      return;
    }
    final p = _pointOf(e);
    final last = _points.last;
    final step = _minScreenStep / _scale;
    if ((p.offset - last.offset).distanceSquared < step * step) return;
    _points.add(p);
    _publishStroke();
  }

  void _onUp(PointerUpEvent e) {
    if (!mounted) return;
    _down.remove(e.pointer);
    if (e.pointer == _inkPointer) {
      _finishInk();
    }
    if (_down.isEmpty) _panning = false;
  }

  void _onCancel(PointerCancelEvent e) {
    if (!mounted) return;
    _down.remove(e.pointer);
    if (e.pointer == _inkPointer) _cancelInk();
    if (_down.isEmpty) _panning = false;
  }

  StrokePoint _pointOf(PointerEvent e) {
    double pressure = 0;
    if (e.kind == PointerDeviceKind.stylus && e.pressureMax > e.pressureMin) {
      pressure = ((e.pressure - e.pressureMin) /
              (e.pressureMax - e.pressureMin))
          .clamp(0.0, 1.0);
    }
    double r(double v) => (v * 100).roundToDouble() / 100;
    return StrokePoint(
      x: r(e.localPosition.dx),
      y: r(e.localPosition.dy),
      pressure: r(pressure),
      timestampMs: (e.timeStamp - _startTime).inMilliseconds,
    );
  }

  void _publishStroke() {
    _live.stroke = Stroke(
      id: '',
      tool: _kind.id,
      colorArgb: _color,
      sizeLevel: _level,
      points: List<StrokePoint>.of(_points),
      input: _input,
    );
    _live.changed();
  }

  void _eraseAt(Offset position) {
    final radius = _eraserScreenRadius / _scale;
    _live
      ..eraser = position
      ..eraserRadius = radius;
    // Sweep from the previous position so a quick swipe misses nothing.
    final from = _lastEraser ?? position;
    _lastEraser = position;
    final distance = (position - from).distance;
    final steps = math.max(1, (distance / radius).ceil());
    final hidden = widget.hidden.value;
    Set<String>? added;
    final onlyHighlighter = widget.settings.eraseHighlighterOnly;
    for (final stroke in widget.readStrokes()) {
      if (hidden.contains(stroke.id)) continue;
      if (added != null && added.contains(stroke.id)) continue;
      if (onlyHighlighter && !PenKind.fromId(stroke.tool).isHighlighter) {
        continue;
      }
      final shape = widget.cache.shapeOf(stroke, widget.pageWidth);
      for (var i = 1; i <= steps; i++) {
        final c = Offset.lerp(from, position, i / steps)!;
        if (shape.hitsCircle(c, radius)) {
          (added ??= <String>{}).add(stroke.id);
          break;
        }
      }
    }
    if (added != null) {
      widget.hidden.value = <String>{...hidden, ...added};
    }
    _live.changed();
  }

  void _finishInk() {
    _inkPointer = null;
    if (_erasing) {
      _erasing = false;
      final erased = widget.hidden.value;
      _live.eraser = null;
      _live.changed();
      if (erased.isNotEmpty) widget.onErase(erased);
    } else if (_points.isNotEmpty) {
      final stroke = Stroke(
        id: const Uuid().v4(),
        tool: _kind.id,
        colorArgb: _color,
        sizeLevel: _level,
        points: List<StrokePoint>.unmodifiable(_points),
        input: _input,
      );
      _points.clear();
      widget.onStrokeFinished(stroke);
      // The committed layer now shows it; drop the live copy after that
      // frame so the stroke never blinks.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _inkPointer != null) return;
        _live.stroke = null;
        _live.changed();
      });
    }
    widget.onInkEnd?.call();
  }

  void _cancelInk() {
    if (_inkPointer == null) return;
    _inkPointer = null;
    _points.clear();
    _live
      ..stroke = null
      ..eraser = null;
    _live.changed();
    if (_erasing) {
      _erasing = false;
      // Strokes crossed so far come back: the gesture was a scroll.
      widget.hidden.value = const <String>{};
    }
    widget.onInkEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final kinds = _drawingKinds;
    return RawGestureDetector(
      // A new recognizer when the accepted devices change.
      key: ValueKey<bool>(widget.settings.stylusOnly),
      behavior: widget.settings.stylusOnly
          ? HitTestBehavior.translucent
          : HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        // Win the gesture arena at once so the page neither scrolls nor
        // places the caret under the pen.
        EagerGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
              () => EagerGestureRecognizer(supportedDevices: kinds),
              (_) {},
            ),
      },
      child: Listener(
        key: const Key('ink_input_layer'),
        behavior: widget.settings.stylusOnly
            ? HitTestBehavior.translucent
            : HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _onUp,
        onPointerCancel: _onCancel,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _LiveInkPainter(
              _live,
              widget.pageWidth,
              Theme.of(context).colorScheme.outline,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}
