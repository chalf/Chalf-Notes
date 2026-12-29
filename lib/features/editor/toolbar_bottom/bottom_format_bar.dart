// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/l10n.dart';
import '../text/presets.dart';
import '../text/rich_text_controller.dart';

part 'color_popup.dart';

enum _Picker { text, highlight, preset, size, alignment }

/// Bottom rich-text formatting toolbar modeled on Samsung Notes (`rt_toolbar_*`).
///
/// Sits immediately above the software keyboard when visible (via Scaffold's
/// `resizeToAvoidBottomInset`) and at the bottom safe area when hidden.
/// Listens directly to [RichTextController] so cursor/format updates only
/// rebuild this bar, never the whole editor.
class BottomFormatBar extends StatefulWidget {
  const BottomFormatBar({super.key, required this.controller});

  final RichTextController controller;

  @override
  BottomFormatBarState createState() => BottomFormatBarState();
}

class BottomFormatBarState extends State<BottomFormatBar> {
  RichTextController get controller => widget.controller;
  final _anchors = {
    for (final picker in _Picker.values) picker: OverlayPortalController(),
  };
  OverlayPortalController? _open;

  bool closePopup() {
    final open = _open;
    if (open == null) return false;
    _open = null;
    open.hide();
    return true;
  }

  Widget _popup(
    _Picker picker,
    double width,
    Widget Function(VoidCallback toggle) button,
    WidgetBuilder content,
  ) {
    final anchor = _anchors[picker]!;
    void toggle() {
      final wasOpen = anchor.isShowing;
      closePopup();
      if (!wasOpen) {
        _open = anchor;
        anchor.show();
      }
    }

    return TapRegion(
      groupId: anchor,
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: anchor,
        overlayChildBuilder: (context, info) {
          final rect = MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          );
          final safe = MediaQuery.viewPaddingOf(context);
          final minX = safe.left + 8;
          final maxX = info.overlaySize.width - safe.right - 8;
          final available = maxX - minX;
          final height = rect.top - 10 - safe.top - 6;
          if (available <= 0 || height <= 0) return const SizedBox.shrink();
          final w = math.min(width, available);
          final x =
              minX + (rect.center.dx - w / 2 - minX).clamp(0.0, available - w);
          return Stack(
            children: [
              // Barrier covering everything above BottomFormatBar (including
              // AppBar Delete/Back and editor area) so tapping outside closes
              // the popup and consumes the tap without triggering underlying
              // AppBar actions (BUG-14), while keeping 1-tap switching between
              // toolbar buttons below `rect.top`.
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                bottom: info.overlaySize.height - rect.top,
                child: TextFieldTapRegion(
                  child: TapRegion(
                    groupId: anchor,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: closePopup,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: x,
                width: w,
                bottom: info.overlaySize.height - rect.top + 10,
                child: TextFieldTapRegion(
                  child: TapRegion(
                    groupId: anchor,
                    onTapOutside: (_) => closePopup(),
                    child: Material(
                      key: const ValueKey('format-popup'),
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      elevation: 6,
                      shadowColor: Colors.black38,
                      borderRadius: BorderRadius.circular(20),
                      clipBehavior: Clip.antiAlias,
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.35,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: height),
                          child: content(context),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: button(toggle),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: TextFieldTapRegion(
        child: Material(
        color: theme.colorScheme.surface,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          child: SafeArea(
            top: false,
            bottom: !keyboardOpen,
            child: SizedBox(
              height: 52,
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) {
                  final s = controller.formatState;
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        _FormatIconButton(
                          tooltip: strings.fmtChecklist,
                          icon: Icons.check_box_outlined,
                          selected: s.listType == EditorListType.checklist,
                          onPressed: () =>
                              controller.toggleList(EditorListType.checklist),
                        ),
                        const SizedBox(width: 2),
                        _popup(
                          _Picker.text,
                          344,
                          (toggle) => _ColorFormatButton(
                            tooltip: strings.fmtTextColor,
                            icon: Icons.format_color_text_rounded,
                            indicatorColor:
                                _parseHexColor(s.textColorHex) ??
                                theme.colorScheme.onSurface,
                            onPressed: toggle,
                          ),
                          (_) => _ColorPopup(
                            title: strings.fmtTextColor,
                            clearLabel: strings.fmtDefaultColor,
                            colors: EditorColorPalettes.textColors,
                            selected: s.textColorHex,
                            close: closePopup,
                            select: controller.setTextColor,
                          ),
                        ),
                        const SizedBox(width: 2),
                        _popup(
                          _Picker.highlight,
                          344,
                          (toggle) => _ColorFormatButton(
                            tooltip: strings.fmtBgColor,
                            icon: Icons.border_color_rounded,
                            indicatorColor:
                                _parseHexColor(s.bgColorHex) ??
                                Colors.transparent,
                            showEmptyStroke: s.bgColorHex == null,
                            onPressed: toggle,
                          ),
                          (_) => _ColorPopup(
                            title: strings.fmtBgColor,
                            clearLabel: strings.fmtNoHighlight,
                            colors: EditorColorPalettes.highlightColors,
                            selected: s.bgColorHex,
                            close: closePopup,
                            select: controller.setBackgroundColor,
                          ),
                        ),
                        const SizedBox(width: 4),
                        _popup(
                          _Picker.preset,
                          232,
                          (toggle) => _FormatTextButton(
                            tooltip: strings.fmtTextPreset,
                            label: 'Aa',
                            selected: s.preset != ParagraphPreset.body1,
                            onPressed: toggle,
                          ),
                          (_) => _presets(strings, s.preset),
                        ),
                        const SizedBox(width: 4),
                        _popup(
                          _Picker.size,
                          108,
                          (toggle) => _FontSizeButton(
                            tooltip: strings.fmtFontSize,
                            size: s.fontSize,
                            onPressed: toggle,
                          ),
                          (_) => _SizeList(
                            sizes: isTablet
                                ? SamsungFontSizes.tablet
                                : SamsungFontSizes.phone,
                            selected: s.fontSize,
                            select: (size) {
                              closePopup();
                              controller.setFontSize(size);
                            },
                          ),
                        ),
                        _BarDivider(color: theme.colorScheme.outlineVariant),
                        _FormatIconButton(
                          tooltip: strings.fmtBold,
                          icon: Icons.format_bold_rounded,
                          selected: s.isBold,
                          onPressed: controller.toggleBold,
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtItalic,
                          icon: Icons.format_italic_rounded,
                          selected: s.isItalic,
                          onPressed: controller.toggleItalic,
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtUnderline,
                          icon: Icons.format_underlined_rounded,
                          selected: s.isUnderline,
                          onPressed: controller.toggleUnderline,
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtStrike,
                          icon: Icons.format_strikethrough_rounded,
                          selected: s.isStrikeThrough,
                          onPressed: controller.toggleStrikeThrough,
                        ),
                        _BarDivider(color: theme.colorScheme.outlineVariant),
                        _FormatIconButton(
                          tooltip: strings.fmtOrderedList,
                          icon: Icons.format_list_numbered_rounded,
                          selected: s.listType == EditorListType.ordered,
                          onPressed: () =>
                              controller.toggleList(EditorListType.ordered),
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtBulletList,
                          icon: Icons.format_list_bulleted_rounded,
                          selected: s.listType == EditorListType.bullet,
                          onPressed: () =>
                              controller.toggleList(EditorListType.bullet),
                        ),
                        _BarDivider(color: theme.colorScheme.outlineVariant),
                        _popup(
                          _Picker.alignment,
                          224,
                          (toggle) => _FormatIconButton(
                            tooltip: strings.fmtAlign,
                            icon: _alignIcon(s.alignment),
                            selected: s.alignment != EditorAlignOption.left,
                            onPressed: toggle,
                          ),
                          (_) => _alignment(strings, s.alignment),
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtIndent,
                          icon: Icons.format_indent_increase_rounded,
                          selected: false,
                          onPressed: s.canIndent ? controller.indent : null,
                        ),
                        _FormatIconButton(
                          tooltip: strings.fmtOutdent,
                          icon: Icons.format_indent_decrease_rounded,
                          selected: false,
                          onPressed: s.canOutdent ? controller.outdent : null,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }

  IconData _alignIcon(EditorAlignOption option) {
    return switch (option) {
      EditorAlignOption.left => Icons.format_align_left_rounded,
      EditorAlignOption.center => Icons.format_align_center_rounded,
      EditorAlignOption.right => Icons.format_align_right_rounded,
      EditorAlignOption.justify => Icons.format_align_justify_rounded,
    };
  }

  Widget _presets(AppStrings strings, ParagraphPreset current) {
    final labels = {
      ParagraphPreset.h1: strings.presetH1,
      ParagraphPreset.h2: strings.presetH2,
      ParagraphPreset.h3: strings.presetH3,
      ParagraphPreset.body1: strings.presetBody1,
      ParagraphPreset.body2: strings.presetBody2,
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final preset in ParagraphPreset.values)
            ListTile(
              dense: true,
              selected: current == preset,
              title: Text(
                labels[preset]!,
                style: TextStyle(
                  fontSize: preset.fontSize.toDouble(),
                  fontWeight: preset.isBold
                      ? FontWeight.bold
                      : FontWeight.normal,
                ),
              ),
              trailing: current == preset
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () {
                closePopup();
                controller.applyPreset(preset);
              },
            ),
        ],
      ),
    );
  }

  Widget _alignment(AppStrings strings, EditorAlignOption current) {
    final labels = {
      EditorAlignOption.left: strings.fmtAlignLeft,
      EditorAlignOption.center: strings.fmtAlignCenter,
      EditorAlignOption.right: strings.fmtAlignRight,
      EditorAlignOption.justify: strings.fmtAlignJustify,
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.all(6),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        children: [
          for (final option in EditorAlignOption.values)
            IconButton(
              isSelected: current == option,
              tooltip: labels[option],
              icon: Icon(_alignIcon(option)),
              selectedIcon: Icon(
                _alignIcon(option),
                color: Theme.of(context).colorScheme.primary,
              ),
              onPressed: () {
                closePopup();
                controller.setAlignment(option);
              },
            ),
        ],
      ),
    );
  }
}

class _SizeList extends StatefulWidget {
  const _SizeList({
    required this.sizes,
    required this.selected,
    required this.select,
  });
  final List<int> sizes;
  final int? selected;
  final ValueChanged<int> select;

  @override
  State<_SizeList> createState() => _SizeListState();
}

class _SizeListState extends State<_SizeList> {
  static const _extent = 44.0;
  late final _scroll = ScrollController(
    initialScrollOffset:
        math.max(
          0,
          widget.sizes.indexWhere(
                (size) => size >= (widget.selected ?? SamsungFontSizes.defaultSize),
              ) -
              1,
        ) *
        _extent,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 5 * _extent,
      child: ListView.builder(
        controller: _scroll,
        padding: EdgeInsets.zero,
        itemExtent: _extent,
        itemCount: widget.sizes.length,
        itemBuilder: (context, index) {
          final size = widget.sizes[index];
          final selected = size == widget.selected;
          return Semantics(
            selected: selected,
            button: true,
            child: InkWell(
              onTap: () => widget.select(size),
              child: Center(
                child: Text(
                  '$size',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FormatIconButton extends StatelessWidget {
  const _FormatIconButton({
    required this.tooltip,
    required this.icon,
    required this.selected,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final disabled = onPressed == null;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: selected ? primary.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              icon,
              size: 22,
              color: disabled
                  ? theme.colorScheme.outline.withValues(alpha: 0.4)
                  : (selected ? primary : theme.colorScheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

class _FormatTextButton extends StatelessWidget {
  const _FormatTextButton({
    required this.tooltip,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String tooltip;
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: selected ? primary.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            child: Text(
              label,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: selected ? primary : theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FontSizeButton extends StatelessWidget {
  const _FontSizeButton({
    required this.tooltip,
    required this.size,
    required this.onPressed,
  });

  final String tooltip;
  final int? size;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(minWidth: 52, minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  size != null ? '$size' : '—',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.arrow_drop_down_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorFormatButton extends StatelessWidget {
  const _ColorFormatButton({
    required this.tooltip,
    required this.icon,
    required this.indicatorColor,
    required this.onPressed,
    this.showEmptyStroke = false,
  });

  final String tooltip;
  final IconData icon;
  final Color indicatorColor;
  final VoidCallback onPressed;
  final bool showEmptyStroke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.onSurface),
                const SizedBox(height: 2),
                Container(
                  width: 20,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: indicatorColor,
                    borderRadius: BorderRadius.circular(2),
                    border: showEmptyStroke
                        ? Border.all(
                            color: theme.colorScheme.outline,
                            width: 0.8,
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BarDivider extends StatelessWidget {
  const _BarDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: color,
    );
  }
}

Color? _parseHexColor(String? hex) {
  if (hex == null || hex.isEmpty) return null;
  final clean = hex.replaceFirst('#', '');
  if (clean.length == 6) {
    final v = int.tryParse('FF$clean', radix: 16);
    return v == null ? null : Color(v);
  }
  if (clean.length == 8) {
    final v = int.tryParse(clean, radix: 16);
    return v == null ? null : Color(v);
  }
  return null;
}
