// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/l10n.dart';
import '../../../domain/pen.dart';
import '../../../domain/stroke.dart';
import '../text/presets.dart';
import 'ink_settings.dart';
import 'stroke_geometry.dart';

IconData penIcon(PenKind kind) => switch (kind) {
  PenKind.fountain => Icons.history_edu_rounded,
  PenKind.calligraphy => Icons.draw_rounded,
  PenKind.pen => Icons.edit_rounded,
  PenKind.pencil => Icons.mode_edit_outline_outlined,
  PenKind.brush => Icons.brush_rounded,
  PenKind.highlighter => Icons.border_color_rounded,
};

String penLabel(AppStrings s, PenKind kind) => switch (kind) {
  PenKind.fountain => s.inkPenFountain,
  PenKind.calligraphy => s.inkPenCalligraphy,
  PenKind.pen => s.inkPenBallpoint,
  PenKind.pencil => s.inkPenPencil,
  PenKind.brush => s.inkPenBrush,
  PenKind.highlighter => s.inkHighlighter,
};

int _parseHex(String hex) =>
    int.parse(hex.replaceFirst('#', ''), radix: 16) | 0xFF000000;

/// Top toolbar: text mode, pen, highlighter, eraser, three quick colors and
/// the stroke size. Tapping the selected pen, highlighter or eraser again
/// opens its settings.
class InkToolbar extends ConsumerWidget {
  const InkToolbar({
    super.key,
    required this.tool,
    required this.onToolChanged,
    required this.onEraseAll,
    required this.hasStrokes,
    required this.pageWidth,
  });

  final InkTool tool;
  final ValueChanged<InkTool> onToolChanged;
  final VoidCallback onEraseAll;
  final bool hasStrokes;

  /// Width of the note page, so the size preview matches the page.
  final double pageWidth;

  PenKind _activeKind(InkSettings s) =>
      tool == InkTool.highlighter ? PenKind.highlighter : s.pen;

  void _openSettings(BuildContext context, InkTool forTool) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => forTool == InkTool.eraser
          ? _EraserSheet(onEraseAll: onEraseAll, hasStrokes: hasStrokes)
          : _PenSheet(
              highlighter: forTool == InkTool.highlighter,
              pageWidth: pageWidth,
            ),
    );
  }

  void _tapTool(BuildContext context, InkTool next) {
    if (next == tool && next != InkTool.text) {
      _openSettings(context, next);
    } else {
      onToolChanged(next);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final settings = ref.watch(inkSettingsProvider);
    final kind = _activeKind(settings);
    final preset = settings.presetFor(kind);
    final notifier = ref.read(inkSettingsProvider.notifier);

    return Material(
      color: theme.colorScheme.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            children: [
                _ToolButton(
                  key: const Key('ink_tool_text'),
                  tooltip: strings.inkTextMode,
                  icon: Icons.keyboard_alt_outlined,
                  selected: tool == InkTool.text,
                  onPressed: () => _tapTool(context, InkTool.text),
                ),
                _ToolButton(
                  key: const Key('ink_tool_pen'),
                  tooltip: penLabel(strings, settings.pen),
                  icon: penIcon(settings.pen),
                  selected: tool == InkTool.pen,
                  indicator: Color(settings.presetFor(settings.pen).color),
                  onPressed: () => _tapTool(context, InkTool.pen),
                ),
                _ToolButton(
                  key: const Key('ink_tool_highlighter'),
                  tooltip: strings.inkHighlighter,
                  icon: penIcon(PenKind.highlighter),
                  selected: tool == InkTool.highlighter,
                  indicator: Color(
                    settings.presetFor(PenKind.highlighter).color,
                  ),
                  onPressed: () => _tapTool(context, InkTool.highlighter),
                ),
                _ToolButton(
                  key: const Key('ink_tool_eraser'),
                  tooltip: strings.inkEraser,
                  icon: Icons.auto_fix_normal_outlined,
                  selected: tool == InkTool.eraser,
                  onPressed: () => _tapTool(context, InkTool.eraser),
                ),
                Container(
                  width: 1,
                  height: 24,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: theme.colorScheme.outlineVariant,
                ),
                for (var i = 0; i < settings.quickColors.length; i++)
                  _ColorDot(
                    key: Key('ink_quick_color_$i'),
                    tooltip: strings.inkQuickColor(i + 1),
                    color: Color(settings.quickColors[i]),
                    selected:
                        (tool == InkTool.pen || tool == InkTool.highlighter) &&
                        (preset.color & 0xFFFFFF) ==
                            (settings.quickColors[i] & 0xFFFFFF),
                    onPressed: () {
                      final target = tool == InkTool.highlighter
                          ? PenKind.highlighter
                          : settings.pen;
                      notifier.setColor(target, settings.quickColors[i]);
                      if (tool != InkTool.highlighter) {
                        onToolChanged(InkTool.pen);
                      }
                    },
                  ),
                _SizeButton(
                  key: const Key('ink_size_button'),
                  tooltip: strings.inkSize,
                  level: preset.level,
                  onPressed: () => _openSettings(
                    context,
                    tool == InkTool.highlighter
                        ? InkTool.highlighter
                        : InkTool.pen,
                  ),
                ),
              ],
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.selected,
    required this.onPressed,
    this.indicator,
  });

  final String tooltip;
  final IconData icon;
  final bool selected;
  final VoidCallback onPressed;
  final Color? indicator;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return Semantics(
      selected: selected,
      button: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: selected
              ? primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onPressed,
            child: SizedBox(
              width: 44,
              height: 40,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: 21,
                    color: selected ? primary : theme.colorScheme.onSurface,
                  ),
                  if (indicator != null) ...[
                    const SizedBox(height: 2),
                    Container(
                      width: 18,
                      height: 3,
                      decoration: BoxDecoration(
                        color: indicator,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    super.key,
    required this.tooltip,
    required this.color,
    required this.selected,
    required this.onPressed,
  });

  final String tooltip;
  final Color color;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Tooltip(
        message: tooltip,
        child: InkResponse(
          onTap: onPressed,
          radius: 20,
          child: SizedBox(
            width: 36,
            height: 40,
            child: Center(
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.outlineVariant,
                    width: selected ? 2.5 : 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SizeButton extends StatelessWidget {
  const _SizeButton({
    super.key,
    required this.tooltip,
    required this.level,
    required this.onPressed,
  });

  final String tooltip;
  final int level;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = 4 + 14 * level / 100;
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 20,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              alignment: Alignment.center,
              child: Container(
                width: d,
                height: d,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings of the writing pens (or of the highlighter): pen type, size,
/// color, and whether a finger draws.
class _PenSheet extends ConsumerWidget {
  const _PenSheet({required this.highlighter, required this.pageWidth});

  final bool highlighter;
  final double pageWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final settings = ref.watch(inkSettingsProvider);
    final notifier = ref.read(inkSettingsProvider.notifier);
    final kind = highlighter ? PenKind.highlighter : settings.pen;
    final preset = settings.presetFor(kind);
    final palette = highlighter
        ? EditorColorPalettes.highlightColors
        : EditorColorPalettes.textColors;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              highlighter ? strings.inkHighlighter : strings.inkPenSettings,
              style: theme.textTheme.titleMedium,
            ),
            if (!highlighter) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final k in PenKind.writingPens)
                    ChoiceChip(
                      key: Key('ink_pen_kind_${k.id}'),
                      avatar: Icon(penIcon(k), size: 18),
                      label: Text(penLabel(strings, k)),
                      selected: k == settings.pen,
                      onSelected: (_) => notifier.selectPen(k),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Container(
              height: 72,
              decoration: BoxDecoration(
                color: theme.brightness == Brightness.dark
                    ? theme.colorScheme.surfaceContainerHighest
                    : Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: CustomPaint(
                painter: _PreviewPainter(kind, preset, pageWidth),
                size: Size.infinite,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(strings.inkSize),
                IconButton(
                  onPressed: preset.level > 0
                      ? () => notifier.setLevel(kind, preset.level - 1)
                      : null,
                  icon: const Icon(Icons.remove_rounded),
                ),
                Expanded(
                  child: Slider(
                    key: const Key('ink_size_slider'),
                    value: preset.level.toDouble(),
                    max: 100,
                    divisions: 100,
                    label: '${preset.level}',
                    onChanged: (v) => notifier.setLevel(kind, v.round()),
                  ),
                ),
                IconButton(
                  onPressed: preset.level < 100
                      ? () => notifier.setLevel(kind, preset.level + 1)
                      : null,
                  icon: const Icon(Icons.add_rounded),
                ),
                SizedBox(
                  width: 28,
                  child: Text('${preset.level}', textAlign: TextAlign.end),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(strings.inkColor, style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, c) {
                final cell = math.min(40.0, c.maxWidth / 8);
                return Wrap(
                  children: [
                    for (final hex in palette)
                      _Swatch(
                        size: cell,
                        color: Color(_parseHex(hex)),
                        selected:
                            (preset.color & 0xFFFFFF) ==
                            (_parseHex(hex) & 0xFFFFFF),
                        onTap: () => notifier.setColor(kind, _parseHex(hex)),
                      ),
                  ],
                );
              },
            ),
            if (!highlighter)
              SwitchListTile(
                key: const Key('ink_stylus_only_switch'),
                contentPadding: EdgeInsets.zero,
                title: Text(strings.inkStylusOnly),
                subtitle: Text(strings.inkStylusOnlyHint),
                value: settings.stylusOnly,
                onChanged: notifier.setStylusOnly,
              ),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.size,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final double size;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: InkResponse(
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(
            child: Container(
              width: size - 10,
              height: size - 10,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outlineVariant,
                  width: selected ? 3 : 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws a sample wave with the chosen pen, speeding up along the way so a
/// variable pen shows how its width changes.
class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.kind, this.preset, this.pageWidth);

  final PenKind kind;
  final PenPreset preset;
  final double pageWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final points = <StrokePoint>[];
    const n = 48;
    var t = 0;
    for (var i = 0; i <= n; i++) {
      final f = i / n;
      final x = 24 + f * (size.width - 48);
      final y = size.height / 2 + math.sin(f * math.pi * 2) * size.height * 0.22;
      points.add(StrokePoint(x: x, y: y, pressure: 0, timestampMs: t));
      t += (24 - (i * 0.4)).round().clamp(6, 24);
    }
    StrokeGeometry.of(
      Stroke(
        id: 'preview',
        tool: kind.id,
        colorArgb: preset.color,
        sizeLevel: preset.level,
        points: points,
      ),
      pageWidth,
    ).paintOn(canvas);
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.kind != kind ||
      old.preset.level != preset.level ||
      old.preset.color != preset.color ||
      old.pageWidth != pageWidth;
}

class _EraserSheet extends ConsumerWidget {
  const _EraserSheet({required this.onEraseAll, required this.hasStrokes});

  final VoidCallback onEraseAll;
  final bool hasStrokes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final settings = ref.watch(inkSettingsProvider);
    final notifier = ref.read(inkSettingsProvider.notifier);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.inkEraser, style: theme.textTheme.titleMedium),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.radio_button_checked_rounded,
                color: theme.colorScheme.primary,
              ),
              title: Text(strings.inkEraseStroke),
            ),
            SwitchListTile(
              key: const Key('ink_erase_highlighter_only_switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.inkEraseHighlighterOnly),
              value: settings.eraseHighlighterOnly,
              onChanged: notifier.setEraseHighlighterOnly,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              key: const Key('ink_erase_all_button'),
              onPressed: hasStrokes
                  ? () {
                      Navigator.of(context).pop();
                      onEraseAll();
                    }
                  : null,
              icon: const Icon(Icons.delete_sweep_outlined),
              label: Text(strings.inkEraseAll),
            ),
          ],
        ),
      ),
    );
  }
}
