// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;
import 'dart:ui';

import '../../../domain/pen.dart';
import '../../../domain/stroke.dart';

/// Width multiplier for a normalized speed [v] (distance per sample, scaled
/// to a 1440-unit reference, see [StrokeGeometry.speedAt]). Slow strokes keep
/// the full width and fast ones thin down to a tenth.
double penSpeedFactor(double v) {
  if (v < 4.2) return 1.0;
  if (v < 9.5) return 1.0 - 0.4 * (v - 4.2) / 5.3;
  if (v < 35) return 0.6 - 0.5 * (v - 9.5) / 25.5;
  return 0.1;
}

/// Next width of a variable pen: move from [previous] toward `size * factor`
/// by at most [maxStep], and never thinner than a third of [size].
double penNextWidth({
  required double size,
  required double previous,
  required double factor,
  required double maxStep,
}) {
  final target = size * factor;
  final delta = (target - previous).clamp(-maxStep, maxStep);
  return math.max(previous + delta, size / 3);
}

/// The drawable shape of one stroke, built once and reused for every paint.
///
/// Variable-width pens become one filled outline; constant pens become one
/// stroked path. Either way a stroke is a single draw call, so translucent
/// pens never darken where the stroke crosses itself.
class StrokeGeometry {
  StrokeGeometry._({
    required this.path,
    required this.paint,
    required this.bounds,
    required this.maxHalfWidth,
    required this._centers,
    this._halfWidths,
    this._squareEnds = false,
  });

  /// Builds the shape of [stroke] on a page [pageWidth] units wide.
  factory StrokeGeometry.of(Stroke stroke, double pageWidth) {
    final kind = PenKind.fromId(stroke.tool);
    final size = kind.widthAt(stroke.sizeLevel, pageWidth);
    final color = Color(kind.applyAlpha(stroke.colorArgb));
    final centers = _dedupe(stroke.points);
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true;

    if (centers.length == 1) {
      final c = centers.first;
      final path = Path();
      if (kind.isHighlighter) {
        path.addRect(Rect.fromCenter(center: c, width: size, height: size));
      } else {
        path.addOval(Rect.fromCircle(center: c, radius: size / 2));
      }
      paint.style = PaintingStyle.fill;
      return StrokeGeometry._(
        path: path,
        paint: paint,
        bounds: path.getBounds(),
        maxHalfWidth: size / 2,
        centers: centers,
        squareEnds: kind.isHighlighter,
      );
    }

    if (kind.widthModel == PenWidthModel.constant) {
      final path = _smoothCenterline(centers);
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = size
        ..strokeCap = kind.isHighlighter ? StrokeCap.square : StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      return StrokeGeometry._(
        path: path,
        paint: paint,
        // A square cap reaches past the end by half the width on both axes,
        // so its corners lie up to half the width times √2 away.
        bounds: _boundsOf(
          centers,
        ).inflate(size / 2 * (kind.isHighlighter ? math.sqrt2 : 1) + 1),
        maxHalfWidth: size / 2,
        // The painted line is the smoothed curve, not the raw samples.
        centers: _sampleCurve(centers, null).points,
        squareEnds: kind.isHighlighter,
      );
    }

    final widths = computeWidths(stroke, kind, size, pageWidth, centers);
    final curve = _sampleCurve(centers, widths);
    final path = _outline(curve.points, curve.widths!);
    paint.style = PaintingStyle.fill;
    final maxWidth = widths.reduce(math.max);
    return StrokeGeometry._(
      path: path,
      paint: paint,
      bounds: _boundsOf(centers).inflate(maxWidth / 2 + 1),
      maxHalfWidth: maxWidth / 2,
      // The eraser follows the outline's own samples and widths, so a thin
      // tail is only hit where its ink actually is.
      centers: curve.points,
      halfWidths: [for (final w in curve.widths!) w / 2],
    );
  }

  final Path path;
  final Paint paint;
  final Rect bounds;
  final double maxHalfWidth;
  /// The centre line the eraser tests against.
  final List<Offset> _centers;

  /// Half width at each of [_centers] for a variable pen; null when the
  /// width is [maxHalfWidth] everywhere.
  final List<double>? _halfWidths;

  /// The highlighter's dots and stroke ends are square, not round.
  final bool _squareEnds;

  void paintOn(Canvas canvas) => canvas.drawPath(path, paint);

  /// Whether a round eraser of [radius] at [center] touches the ink.
  bool hitsCircle(Offset center, double radius) {
    if (!bounds.inflate(radius).contains(center)) return false;
    final c = _centers;
    final half = maxHalfWidth;
    if (c.length == 1) {
      if (_squareEnds) {
        return _squareDistance(center, c.first, const Offset(1, 0), half) <=
            radius;
      }
      final reach = radius + half;
      return (c.first - center).distanceSquared <= reach * reach;
    }
    final widths = _halfWidths;
    if (widths == null) {
      final reach = radius + half;
      final reach2 = reach * reach;
      for (var i = 1; i < c.length; i++) {
        if (_segmentDistanceSquared(center, c[i - 1], c[i]) <= reach2) {
          return true;
        }
      }
      if (_squareEnds) {
        // The square caps: a square of the stroke's width centred on each
        // end and turned along the stroke covers both the cap and the body.
        if (_squareDistance(center, c.first, c.first - c[1], half) <= radius ||
            _squareDistance(center, c.last, c.last - c[c.length - 2], half) <=
                radius) {
          return true;
        }
      }
      return false;
    }
    // Variable width: the reach of each segment grows from one end's half
    // width to the other's. Segments out of even the widest reach are
    // skipped with one comparison.
    final far = radius + half;
    final far2 = far * far;
    for (var i = 1; i < c.length; i++) {
      final a = c[i - 1];
      final b = c[i];
      final ab = b - a;
      final len2 = ab.distanceSquared;
      final t = len2 == 0
          ? 0.0
          : (((center.dx - a.dx) * ab.dx + (center.dy - a.dy) * ab.dy) / len2)
                .clamp(0.0, 1.0);
      final d2 = (center - (a + ab * t)).distanceSquared;
      if (d2 > far2) continue;
      final reach = radius + widths[i - 1] + (widths[i] - widths[i - 1]) * t;
      if (d2 <= reach * reach) return true;
    }
    return false;
  }

  /// Distance from [p] to a square of half side [half] centred on [at] and
  /// turned along [direction]; 0 inside it.
  static double _squareDistance(
    Offset p,
    Offset at,
    Offset direction,
    double half,
  ) {
    final len = direction.distance;
    final u = len > 0 ? direction / len : const Offset(1, 0);
    final d = p - at;
    final along = (d.dx * u.dx + d.dy * u.dy).abs() - half;
    final across = (-d.dx * u.dy + d.dy * u.dx).abs() - half;
    return Offset(math.max(along, 0), math.max(across, 0)).distance;
  }

  /// Speed of the sample at [i], normalized so that one unit is one pixel of
  /// movement per 120 Hz sample on a 1440-pixel-wide page. Using page units
  /// keeps the width identical on every screen the note is opened on.
  static double speedAt(
    List<Offset> centers,
    List<StrokePoint> raw,
    int i,
    double pageWidth,
  ) {
    final d = (centers[i] - centers[i - 1]).distance * 1440 / pageWidth;
    if (raw.length != centers.length) return d;
    final dt = raw[i].timestampMs - raw[i - 1].timestampMs;
    if (dt <= 0) return d;
    return d * (1000 / 120) / dt;
  }

  /// Per-point widths for a variable pen.
  static List<double> computeWidths(
    Stroke stroke,
    PenKind kind,
    double size,
    double pageWidth,
    List<Offset> centers,
  ) {
    final raw = _rawMatching(stroke.points, centers);
    final stylus = stroke.input == StrokeInput.stylus;
    double pressureFactor(int i) {
      if (!stylus || raw.length != centers.length) return 1.0;
      return 0.3 + 0.7 * raw[i].pressure.clamp(0.0, 1.0);
    }

    final n = centers.length;
    final widths = List<double>.filled(n, size);
    final maxStep = size * 0.12;
    widths[0] = size * pressureFactor(0);
    for (var i = 1; i < n; i++) {
      final double factor;
      if (kind.widthModel == PenWidthModel.nib) {
        final d = centers[i] - centers[i - 1];
        // Thinnest along the nib (45° up-right), widest across it.
        final across = math.sin(d.direction + math.pi / 4).abs();
        factor = 0.18 + 0.82 * across;
      } else {
        factor = penSpeedFactor(speedAt(centers, raw, i, pageWidth));
      }
      widths[i] = penNextWidth(
        size: size * pressureFactor(i),
        previous: widths[i - 1],
        factor: factor,
        maxStep: maxStep,
      );
    }
    if (kind.widthModel == PenWidthModel.nib) {
      widths[0] = widths.length > 1 ? widths[1] : widths[0];
    }
    if (kind.tapered && n > 2) {
      const taper = 4;
      for (var i = 0; i < n; i++) {
        final fromStart = (i + 1) / taper;
        final fromEnd = (n - i) / taper;
        final t = math.min(1.0, math.min(fromStart, fromEnd));
        widths[i] *= 0.35 + 0.65 * t;
      }
    }
    return widths;
  }

  static List<StrokePoint> _rawMatching(
    List<StrokePoint> points,
    List<Offset> centers,
  ) {
    if (points.length == centers.length) return points;
    // Duplicates were dropped; keep the timestamps of the kept points.
    final kept = <StrokePoint>[];
    Offset? last;
    for (final p in points) {
      final o = p.offset;
      if (last != null && o == last) continue;
      kept.add(p);
      last = o;
    }
    return kept;
  }

  static List<Offset> _dedupe(List<StrokePoint> points) {
    final out = <Offset>[];
    for (final p in points) {
      final o = p.offset;
      if (out.isNotEmpty && out.last == o) continue;
      out.add(o);
    }
    if (out.isEmpty) out.add(Offset.zero);
    return out;
  }

  static Rect _boundsOf(List<Offset> pts) {
    var minX = pts.first.dx, maxX = minX, minY = pts.first.dy, maxY = minY;
    for (final p in pts) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Quadratic curves through the midpoints of consecutive samples, so a
  /// jagged finger path reads as a smooth line.
  static Path _smoothCenterline(List<Offset> c) {
    final path = Path()..moveTo(c.first.dx, c.first.dy);
    if (c.length == 2) {
      path.lineTo(c[1].dx, c[1].dy);
      return path;
    }
    for (var i = 1; i < c.length - 1; i++) {
      final mid = (c[i] + c[i + 1]) / 2;
      path.quadraticBezierTo(c[i].dx, c[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(c.last.dx, c.last.dy);
    return path;
  }

  /// Points along the same midpoint curves as [_smoothCenterline], with
  /// the widths [w] (when given) carried along.
  static ({List<Offset> points, List<double>? widths}) _sampleCurve(
    List<Offset> c,
    List<double>? w,
  ) {
    final pts = <Offset>[c.first];
    final ws = w == null ? null : <double>[w.first];
    if (c.length == 2) {
      pts.add(c[1]);
      ws?.add(w![1]);
    } else {
      var start = c.first;
      var startW = w?.first ?? 0;
      for (var i = 1; i < c.length - 1; i++) {
        final ctrl = c[i];
        final end = (c[i] + c[i + 1]) / 2;
        final endW = w == null ? 0.0 : (w[i] + w[i + 1]) / 2;
        final len = (ctrl - start).distance + (end - ctrl).distance;
        final steps = (len / 1.5).ceil().clamp(1, 12);
        for (var s = 1; s <= steps; s++) {
          final t = s / steps;
          final u = 1 - t;
          pts.add(start * (u * u) + ctrl * (2 * u * t) + end * (t * t));
          // Width follows the control point, like the curve does.
          ws?.add(startW * (u * u) + w![i] * (2 * u * t) + endW * (t * t));
        }
        start = end;
        startW = endW;
      }
      pts.add(c.last);
      ws?.add(w!.last);
    }
    return (points: pts, widths: ws);
  }

  /// Wraps the sampled centre line [pts] with widths [ws] in a filled
  /// outline with round ends.
  static Path _outline(List<Offset> pts, List<double> ws) {
    final n = pts.length;
    final left = List<Offset>.filled(n, Offset.zero);
    final right = List<Offset>.filled(n, Offset.zero);
    for (var i = 0; i < n; i++) {
      final a = pts[i == 0 ? 0 : i - 1];
      final b = pts[i == n - 1 ? n - 1 : i + 1];
      var t = b - a;
      final len = t.distance;
      t = len > 0 ? t / len : const Offset(1, 0);
      final normal = Offset(-t.dy, t.dx) * (ws[i] / 2);
      left[i] = pts[i] + normal;
      right[i] = pts[i] - normal;
    }

    final path = Path()..moveTo(left.first.dx, left.first.dy);
    for (var i = 1; i < n; i++) {
      path.lineTo(left[i].dx, left[i].dy);
    }
    path.arcToPoint(
      right.last,
      radius: Radius.circular(math.max(ws.last / 2, 0.01)),
      clockwise: false,
    );
    for (var i = n - 2; i >= 0; i--) {
      path.lineTo(right[i].dx, right[i].dy);
    }
    path.arcToPoint(
      left.first,
      radius: Radius.circular(math.max(ws.first / 2, 0.01)),
      clockwise: false,
    );
    path.close();
    return path;
  }

  static double _segmentDistanceSquared(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distanceSquared;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(
      0.0,
      1.0,
    );
    final proj = a + ab * t;
    return (p - proj).distanceSquared;
  }
}
