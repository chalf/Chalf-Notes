// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../app/l10n.dart';
import '../../../data/attachment_storage.dart';
import '../../../domain/embeds.dart';

import 'media_actions.dart';

class NoteImageEmbedBuilder extends EmbedBuilder {
  NoteImageEmbedBuilder({
    required this.storage,
    required this.onDeleteEmbed,
    required this.onCopy,
    required this.onUpdate,
  });

  final void Function(int, BlockEmbed, bool) onCopy;
  final void Function(int, BlockEmbed) onUpdate;
  final AttachmentStorage storage;
  final void Function(int documentOffset) onDeleteEmbed;

  @override
  String get key => NoteEmbedTypes.image;

  @override
  bool get expanded => false;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = ImageEmbedData.tryFromPayload(embedContext.node.value.data);
    if (data == null) {
      return ListTile(
        leading: const Icon(Icons.broken_image_outlined),
        title: Text(AppStrings.of(context).attachmentMissing),
      );
    }

    return _ImageEmbedView(
      key: ValueKey('image-embed-${data.path}'),
      onCopy: (cut) =>
          onCopy(embedContext.node.documentOffset, data.toBlockEmbed(), cut),
      onUpdate: (next) =>
          onUpdate(embedContext.node.documentOffset, next.toBlockEmbed()),
      data: data,
      storage: storage,
      readOnly: embedContext.readOnly,
      onDelete: () => onDeleteEmbed(embedContext.node.documentOffset),
    );
  }
}

class _ImageEmbedView extends StatefulWidget {
  const _ImageEmbedView({
    super.key,
    required this.data,
    required this.storage,
    required this.readOnly,
    required this.onDelete,
    required this.onCopy,
    required this.onUpdate,
  });

  final ValueChanged<bool> onCopy;
  final ValueChanged<ImageEmbedData> onUpdate;
  final ImageEmbedData data;
  final AttachmentStorage storage;
  final bool readOnly;
  final VoidCallback onDelete;

  @override
  State<_ImageEmbedView> createState() => _ImageEmbedViewState();
}

class _ImageEmbedViewState extends State<_ImageEmbedView> {
  File? _resolvedFile;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final syncFile = widget.storage.resolveFileSync(widget.data.path);
    if (syncFile != null) {
      _resolvedFile = syncFile.existsSync() ? syncFile : null;
      _loading = false;
    } else {
      _resolve();
    }
  }

  @override
  void didUpdateWidget(covariant _ImageEmbedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.path != widget.data.path ||
        oldWidget.storage != widget.storage) {
      final syncFile = widget.storage.resolveFileSync(widget.data.path);
      if (syncFile != null) {
        _resolvedFile = syncFile.existsSync() ? syncFile : null;
        _loading = false;
      } else {
        _resolve();
      }
    }
  }

  Future<void> _resolve() async {
    final file = await widget.storage.resolveFile(widget.data.path);
    final exists = file != null && await file.exists();
    if (!mounted) return;
    setState(() {
      _resolvedFile = exists ? file : null;
      _loading = false;
    });
  }

  // One image stream for both intrinsic dimensions and rendering. Keep its
  // decode target stable throughout resize and crop gestures.
  ImageStream? _stream;
  ImageInfo? _info;
  File? _source;
  int? _target;
  late final _listener = ImageStreamListener(
    (info, _) {
      _info?.dispose();
      _info = info;
      if (!_resolving && mounted) setState(() {});
    },
    onError: (Object error, StackTrace? stack) {
      _failed = true;
      if (!_resolving && mounted) setState(() {});
    },
  );
  bool _resolving = false;
  bool _failed = false;
  void _load(File source, int target) {
    if (_source?.path == source.path && _target == target) return;
    _stream?.removeListener(_listener);
    _source = source;
    _target = target;
    _failed = false;
    _resolving = true;
    _stream = ResizeImage(
      FileImage(source),
      width: target,
      height: 2048,
      policy: ResizeImagePolicy.fit,
    ).resolve(createLocalImageConfiguration(context))..addListener(_listener);
    _resolving = false;
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _info?.dispose();
    super.dispose();
  }

  Rect? _crop;
  double? _preview;
  double _startWidth = 0;
  Offset? _dragStart;
  int? _dragPointer;
  static const _full = Rect.fromLTRB(0, 0, 1, 1);

  void _resize(double width, double page) {
    setState(() => _preview = width.clamp(page.clamp(0, 48), page));
  }

  void _commit(double page) {
    final width = _preview;
    if (width == null) return;
    setState(() => _preview = null);
    if ((width - _startWidth).abs() > 0.5) {
      widget.onUpdate(widget.data.edited(width: width / page));
    }
  }

  Widget _handles(double width, double height, double page) {
    final theme = Theme.of(context);
    final target = (width < height ? width : height).clamp(0.0, 80.0) / 2;
    return Stack(
      children: [
        for (final right in [false, true])
          for (final bottom in [false, true])
            Positioned(
              left: right ? null : 0,
              right: right ? 0 : null,
              top: bottom ? null : 0,
              bottom: bottom ? 0 : null,
              child: RawGestureDetector(
                gestures: {
                  EagerGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        EagerGestureRecognizer
                      >(EagerGestureRecognizer.new, (_) {}),
                },
                child: Listener(
                  key: Key(
                    right && bottom
                        ? 'image_resize_handle'
                        : 'image_resize_${right ? "right" : "left"}_${bottom ? "bottom" : "top"}',
                  ),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) {
                    if (_dragPointer != null) return;
                    _dragPointer = event.pointer;
                    _dragStart = event.position;
                    _startWidth = width;
                  },
                  onPointerMove: (event) {
                    if (_dragPointer != event.pointer) return;
                    final movement = event.position - _dragStart!;
                    // Project motion onto the image diagonal. Dimensions are
                    // measured from the start, so a reflow cannot amplify a drag.
                    final slope = height / width;
                    final dx = right ? movement.dx : -movement.dx;
                    final dy = bottom ? movement.dy : -movement.dy;
                    _resize(
                      _startWidth + (dx + dy * slope) / (1 + slope * slope),
                      page,
                    );
                  },
                  onPointerUp: (event) {
                    if (_dragPointer != event.pointer) return;
                    _dragPointer = null;
                    _commit(page);
                  },
                  onPointerCancel: (event) {
                    if (_dragPointer != event.pointer) return;
                    _dragPointer = null;
                    setState(() => _preview = null);
                  },
                  child: SizedBox.square(
                    dimension: target,
                    child: Align(
                      alignment: Alignment(right ? 1 : -1, bottom ? 1 : -1),
                      child: Semantics(
                        label: AppStrings.of(context).mediaResize,
                        child: Container(
                          width: 13,
                          height: 13,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.colorScheme.surface,
                            border: Border.all(
                              color: theme.colorScheme.primary,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }

  Widget _cropControls(Rect region) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth, h = c.maxHeight;
        final selection = Rect.fromLTRB(
          region.left * w,
          region.top * h,
          region.right * w,
          region.bottom * h,
        );
        return Stack(
          children: [
            Positioned.fill(child: CustomPaint(painter: _CropMask(selection))),
            for (final right in [false, true])
              for (final bottom in [false, true])
                Positioned(
                  left: ((right ? selection.right : selection.left) - 18).clamp(
                    0,
                    w > 36 ? w - 36 : 0,
                  ),
                  top: ((bottom ? selection.bottom : selection.top) - 18).clamp(
                    0,
                    h > 36 ? h - 36 : 0,
                  ),
                  child: RawGestureDetector(
                    gestures: {
                      EagerGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            EagerGestureRecognizer
                          >(EagerGestureRecognizer.new, (_) {}),
                    },
                    key: Key(
                      'crop_${right ? "right" : "left"}_${bottom ? "bottom" : "top"}',
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerMove: (event) {
                        final current = _crop!;
                        final dx = event.delta.dx / w, dy = event.delta.dy / h;
                        setState(
                          () => _crop = Rect.fromLTRB(
                            right
                                ? current.left
                                : (current.left + dx).clamp(
                                    0,
                                    current.right - .08,
                                  ),
                            bottom
                                ? current.top
                                : (current.top + dy).clamp(
                                    0,
                                    current.bottom - .08,
                                  ),
                            right
                                ? (current.right + dx).clamp(
                                    current.left + .08,
                                    1,
                                  )
                                : current.right,
                            bottom
                                ? (current.bottom + dy).clamp(
                                    current.top + .08,
                                    1,
                                  )
                                : current.bottom,
                          ),
                        );
                      },
                      child: const SizedBox.square(
                        dimension: 36,
                        child: Icon(
                          Icons.circle,
                          size: 16,
                          color: Colors.white,
                          shadows: [Shadow(blurRadius: 4)],
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    if (_loading) {
      return const SizedBox(
        height: 96,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final file = _resolvedFile;
    if (file == null) {
      return ListTile(
        title: Text(strings.attachmentMissing),
        trailing: IconButton(
          onPressed: widget.readOnly ? null : widget.onDelete,
          icon: const Icon(Icons.delete_outline),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final page = constraints.maxWidth;
        final data = widget.data;
        final region = _crop == null ? data.crop : _full;
        final scale = MediaQuery.devicePixelRatioOf(context);
        _load(file, (page * scale).ceil().clamp(1, 2048));
        final bitmap = _info?.image;
        final aspect = bitmap == null ? 1.0 : bitmap.width / bitmap.height;
        final ratio = aspect * region.width / region.height;
        final natural = (bitmap?.width ?? 420) / scale;
        final initial = data.widthFraction == null
            ? natural.clamp(0.0, (page * .68).clamp(0.0, 420.0))
            : page * data.widthFraction!;
        final width =
            _preview ??
            (_crop != null
                ? (MediaQuery.sizeOf(context).height * .6 * aspect).clamp(
                    page.clamp(0, 88),
                    page,
                  )
                : initial.clamp(
                    page.clamp(0, data.widthFraction == null ? 88 : 48),
                    page,
                  ));
        final height = width / ratio;
        final picture = _failed
            ? const Icon(Icons.broken_image_outlined)
            : RawImage(
                image: bitmap,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.low,
              );
        return MediaActions(
          readOnly: widget.readOnly,
          onCopy: widget.onCopy,
          onDelete: widget.onDelete,
          onResetSize: data.widthFraction == null
              ? null
              : () => widget.onUpdate(
                  ImageEmbedData(
                    path: data.path,
                    name: data.name,
                    sizeBytes: data.sizeBytes,
                    crop: data.crop,
                  ),
                ),
          onCrop: () => setState(() => _crop = data.crop),
          onCancel: _crop == null ? null : () => setState(() => _crop = null),
          onApply: _crop == null
              ? null
              : () {
                  final rect = _crop!;
                  setState(() => _crop = null);
                  if (rect != data.crop) {
                    widget.onUpdate(data.edited(region: rect));
                  }
                },
          resizeHandles: _handles(width, height, page),
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            key: const Key('image_embed_view'),
            gestures: {
              if (!widget.readOnly && _crop == null)
                _PinchImage: GestureRecognizerFactoryWithHandlers<_PinchImage>(
                  _PinchImage.new,
                  (gesture) {
                    gesture.onStart = () => _startWidth = width;
                    gesture.onScale = (factor) =>
                        _resize(_startWidth * factor, page);
                    gesture.onEnd = () => _commit(page);
                    gesture.onCancel = () => setState(() => _preview = null);
                  },
                ),
            },
            child: SizedBox(
              width: width,
              height: height,
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned(
                    left: -region.left * width / region.width,
                    top: -region.top * height / region.height,
                    width: width / region.width,
                    height: height / region.height,
                    child: picture,
                  ),
                  if (_crop != null) _cropControls(_crop!),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Leave one finger free for normal page scrolling. Claim both pointers
/// when the second finger lands, before vertical movement scrolls the page.
class _PinchImage extends OneSequenceGestureRecognizer {
  late VoidCallback onStart, onEnd, onCancel;
  late ValueChanged<double> onScale;
  final _positions = <int, Offset>{};
  double _distance = 0;
  @override
  String get debugDescription => 'inline image pinch';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_positions.length >= 2) return;
    super.addAllowedPointer(event);
    _positions[event.pointer] = event.position;
    if (_positions.length == 2) {
      _distance = (_positions.values.first - _positions.values.last).distance;
      resolve(GestureDisposition.accepted);
      onStart();
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _positions[event.pointer] = event.position;
      if (_positions.length == 2 && _distance > 0) {
        onScale(
          (_positions.values.first - _positions.values.last).distance /
              _distance,
        );
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_positions.length == 2) {
        if (event is PointerUpEvent) {
          onEnd();
        } else {
          onCancel();
        }
      }
      _positions.remove(event.pointer);
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (_positions.remove(pointer) != null) stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    resolve(GestureDisposition.rejected);
  }
}

class _CropMask extends CustomPainter {
  const _CropMask(this.selection);
  final Rect selection;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(selection),
      Paint()..color = Colors.black54,
    );
    canvas.drawRect(
      selection,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_CropMask oldDelegate) =>
      selection != oldDelegate.selection;
}
