// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../app/l10n.dart';

/// Quill also accepts taps won by descendants, including double taps. Keep
/// inline controls in the hit path but exclude the editor's text recognizers.
/// The enclosing page scroll view still receives normal drag gestures.
class MediaGestureBoundary extends SingleChildRenderObjectWidget {
  const MediaGestureBoundary({super.key, required super.child});
  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _MediaBoundaryBox();
}

/// Marks an inline embed subtree so [MediaGestureBoundary] keeps the embed's
/// own controls and inputs in the hit path while excluding Quill's outer
/// gesture recognizers (preventing focus/tap stealing on the first tap).
class EmbedHitBoundary extends StatelessWidget {
  const EmbedHitBoundary({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MetaData(metaData: MediaActions._marker, child: child);
}

class _MediaBoundaryBox extends RenderProxyBox {
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      super.hitTestChildren(_MediaHitPath.wrap(result), position: position);
}

class _MediaHitPath extends BoxHitTestResult {
  _MediaHitPath.wrap(super.result) : super.wrap();
  bool _insideMedia = false;
  @override
  void add(HitTestEntry entry) {
    if (_insideMedia) return;
    super.add(entry);
    final target = entry.target;
    _insideMedia =
        target is RenderMetaData &&
        identical(target.metaData, MediaActions._marker);
  }
}

/// Keep the menu in the overlay so it doesn't shift document offsets or layout.
class MediaActions extends StatefulWidget {
  const MediaActions({
    super.key,
    required this.child,
    required this.onCopy,
    required this.onDelete,
    this.onCrop,
    this.onResetSize,
    this.onApply,
    this.onCancel,
    this.resizeHandles,
    this.readOnly = false,
  });
  // Quill handles pointer events independently of a child winning the tap.
  // Only intercept the actual inline box, never the rest of its text line.
  static const _marker = Object();
  final Widget child;
  final ValueChanged<bool> onCopy;
  final VoidCallback onDelete;
  final VoidCallback? onResetSize, onCrop, onApply, onCancel;
  final Widget? resizeHandles;
  final bool readOnly;

  @override
  State<MediaActions> createState() => _MediaActionsState();
}

class _MediaActionsState extends State<MediaActions> {
  final _menu = OverlayPortalController();
  final _group = Object();

  void _dismiss() {
    if (!_menu.isShowing) return;
    _menu.hide();
    setState(() {});
    widget.onCancel?.call();
  }

  void _select() {
    if (widget.readOnly || _menu.isShowing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    // Keep the top handles and the photo surface clear of the toolbar when
    // the user selects an inline item at the top of the scrolled page.
    final box = context.findRenderObject() as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    final clearance =
        MediaQuery.viewPaddingOf(context).top + kToolbarHeight + 54;
    if (top < clearance) {
      final position = Scrollable.maybeOf(context)?.position;
      if (position != null && position.hasPixels) {
        final target = (position.pixels - (clearance - top)).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if (target != position.pixels) {
          position.animateTo(
            target,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        }
      }
    }
    _menu.show();
    setState(() {});
  }

  Widget _toolbar(BuildContext context, OverlayChildLayoutInfo layout) {
    final strings = AppStrings.of(context);
    final labels = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = widget.onCrop == null ? 'audio' : 'image';
    Widget action(
      String key,
      String label,
      IconData icon,
      VoidCallback run, {
      bool remove = false,
    }) => IconButton(
      key: Key(key),
      tooltip: label,
      iconSize: 21,
      icon: Icon(icon),
      color: remove ? scheme.error : scheme.onSurface,
      onPressed: run,
    );
    final bounds = MatrixUtils.transformRect(
      layout.childPaintTransform,
      Offset.zero & layout.childSize,
    );
    final top = MediaQuery.viewPaddingOf(context).top + kToolbarHeight;
    if (bounds.bottom < top || bounds.top >= layout.overlaySize.height) {
      return const SizedBox.shrink();
    }
    final count = widget.onApply != null
        ? 2
        : 3 +
              (widget.onCrop == null ? 0 : 1) +
              (widget.onResetSize == null ? 0 : 1);
    final width = (count * 48.0).clamp(0.0, layout.overlaySize.width);
    return Stack(
      children: [
        Positioned(
          left: (bounds.center.dx - width / 2).clamp(
            0.0,
            layout.overlaySize.width - width,
          ),
          width: width,
          top: (bounds.top - 54).clamp(
            MediaQuery.viewPaddingOf(context).top,
            layout.overlaySize.height,
          ),
          child: Center(
            child: TapRegion(
              groupId: _group,
              child: Material(
                elevation: 5,
                shadowColor: Colors.black45,
                borderRadius: BorderRadius.circular(16),
                color: scheme.surfaceContainerHigh,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.onApply != null) ...[
                      action(
                        'cancel_crop',
                        strings.cancelAction,
                        Icons.close,
                        widget.onCancel!,
                      ),
                      action(
                        'apply_crop',
                        strings.mediaApply,
                        Icons.check,
                        widget.onApply!,
                      ),
                    ] else ...[
                      action(
                        'cut_$type',
                        labels.cutButtonLabel,
                        Icons.content_cut,
                        () {
                          _dismiss();
                          widget.onCopy(true);
                        },
                      ),
                      action(
                        'copy_$type',
                        labels.copyButtonLabel,
                        Icons.content_copy,
                        () {
                          _dismiss();
                          widget.onCopy(false);
                        },
                      ),
                      action(
                        'delete_${type}_embed_button',
                        strings.deleteEmbedTooltip,
                        Icons.delete_outline,
                        () {
                          _dismiss();
                          widget.onDelete();
                        },
                        remove: true,
                      ),
                      if (widget.onResetSize != null)
                        action(
                          'reset_image_size',
                          strings.mediaResetSize,
                          Icons.settings_backup_restore,
                          widget.onResetSize!,
                        ),
                      if (widget.onCrop != null)
                        action(
                          'crop_image',
                          strings.mediaCrop,
                          Icons.crop,
                          widget.onCrop!,
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MetaData(
    metaData: MediaActions._marker,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      child: TapRegion(
        groupId: _group,
        onTapOutside: (_) => _dismiss(),
        child: OverlayPortal.overlayChildLayoutBuilder(
          controller: _menu,
          overlayChildBuilder: _toolbar,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _select,
            onLongPress: _select,
            child: Stack(
              children: [
                widget.child,
                if (_menu.isShowing) ...[
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Theme.of(context).colorScheme.primary,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (widget.resizeHandles != null && widget.onApply == null)
                    Positioned.fill(child: widget.resizeHandles!),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
