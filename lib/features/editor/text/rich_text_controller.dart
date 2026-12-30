// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../history/unified_history.dart';
import 'presets.dart';

enum EditorListType { none, checklist, ordered, bullet }

enum EditorAlignOption { left, center, right, justify }

class _ParagraphSpan {
  const _ParagraphSpan({
    required this.line,
    required this.lineStart,
    required this.lineEnd,
    required this.segStart,
    required this.segEnd,
    required this.preset,
    required this.indentLevel,
  });

  final Line? line;
  final int lineStart;
  final int lineEnd;
  final int segStart;
  final int segEnd;
  final ParagraphPreset preset;
  final int indentLevel;
}

/// Immutable snapshot of formatting at the caret or across the selection.
///
/// [fontSize] is `null` when a multi-range selection contains mixed effective
/// font sizes, and non-null when every character in the selection shares the
/// same effective font size (even across different paragraph presets, BUG-13).
@immutable
class RichTextFormatState {
  const RichTextFormatState({
    this.isBold = false,
    this.isItalic = false,
    this.isUnderline = false,
    this.isStrikeThrough = false,
    this.fontSize = EditorFontSizes.defaultSize,
    this.textColorHex,
    this.bgColorHex,
    this.preset = ParagraphPreset.body1,
    this.listType = EditorListType.none,
    this.alignment = EditorAlignOption.left,
    this.indentLevel = 0,
    this.canIndent = true,
    this.canOutdent = false,
  });

  final bool isBold;
  final bool isItalic;
  final bool isUnderline;
  final bool isStrikeThrough;

  /// Effective uniform font size across selection, or `null` if mixed.
  final int? fontSize;
  final String? textColorHex;
  final String? bgColorHex;
  final ParagraphPreset preset;
  final EditorListType listType;
  final EditorAlignOption alignment;
  final int indentLevel;
  final bool canIndent;
  final bool canOutdent;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RichTextFormatState &&
        other.isBold == isBold &&
        other.isItalic == isItalic &&
        other.isUnderline == isUnderline &&
        other.isStrikeThrough == isStrikeThrough &&
        other.fontSize == fontSize &&
        other.textColorHex == textColorHex &&
        other.bgColorHex == bgColorHex &&
        other.preset == preset &&
        other.listType == listType &&
        other.alignment == alignment &&
        other.indentLevel == indentLevel &&
        other.canIndent == canIndent &&
        other.canOutdent == canOutdent;
  }

  @override
  int get hashCode => Object.hash(
    isBold,
    isItalic,
    isUnderline,
    isStrikeThrough,
    fontSize,
    textColorHex,
    bgColorHex,
    preset,
    listType,
    alignment,
    indentLevel,
    canIndent,
    canOutdent,
  );
}

/// Facade over [QuillController] and [UnifiedHistory] isolating all rich-text
/// operations from the underlying editor package (per `KE_HOACH_FLUTTER.md` §2.1).
///
/// Performance & correctness properties:
/// - Multi-paragraph operations (`indent`, `outdent`, `setAlignment`,
///   `toggleList`, `applyPreset`, `setFontSize`) build a **single** ascending
///   [Delta] and call `quillController.compose` once (PERF-3: O(N) instead of
///   O(N²) per-paragraph `formatText` loops).
/// - Effective font size resolves inherited preset sizes and explicit inline
///   sizes uniformly across mixed selections (BUG-13).
/// - Paragraph presets apply bold explicitly so `B` can toggle it off (BUG-6).
class RichTextController extends ChangeNotifier {
  RichTextController({
    required QuillController quillController,
    required this.history,
  }) : _primaryController = quillController {
    _state = _computeState();
    _primaryController.addListener(_onQuillChanged);
  }

  static const int minIndent = 0;
  static const int maxIndent = 16;

  final QuillController _primaryController;
  final UnifiedHistory history;

  QuillController? _overrideController;
  VoidCallback? _overrideOnMutated;

  QuillController get quillController =>
      _overrideController ?? _primaryController;

  /// Temporarily redirects all toolbar formatting and state inspection to an
  /// active nested editor (e.g. a focused table cell). Pass `null` to return
  /// to the primary document controller.
  void setActiveController(
    QuillController? controller, {
    VoidCallback? onMutated,
  }) {
    final target = identical(controller, _primaryController)
        ? null
        : controller;
    if (identical(_overrideController, target) &&
        _overrideOnMutated == onMutated) {
      return;
    }
    quillController.removeListener(_onQuillChanged);
    _overrideController = target;
    _overrideOnMutated = target == null ? null : onMutated;
    quillController.addListener(_onQuillChanged);
    final next = _computeState();
    if (next != _state) {
      _state = next;
      notifyListeners();
    }
  }

  void _runGrouped(VoidCallback action) {
    if (_overrideController != null) {
      action();
      _overrideOnMutated?.call();
    } else {
      history.runTextGroup(action);
    }
  }

  late RichTextFormatState _state;
  RichTextFormatState get formatState => _state;

  bool _disposed = false;

  void _onQuillChanged() {
    final next = _computeState();
    if (next != _state) {
      _state = next;
      final phase = SchedulerBinding.instance.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_disposed) notifyListeners();
        });
      } else {
        notifyListeners();
      }
    }
  }

  RichTextFormatState _computeState() {
    final attrs = quillController.getSelectionStyle().attributes;
    final sel = quillController.selection;
    final paragraphs = _selectedParagraphs();

    final preset = paragraphs.length == 1
        ? paragraphs.first.preset
        : ParagraphPreset.fromHeaderValue(attrs[Attribute.header.key]?.value);

    final effectiveSize = _resolveEffectiveFontSize(
      sel: sel,
      attrs: attrs,
      paragraphs: paragraphs,
      singlePreset: preset,
    );

    final listVal = attrs[Attribute.list.key]?.value;
    final listType = switch (listVal) {
      'checked' || 'unchecked' => EditorListType.checklist,
      'ordered' => EditorListType.ordered,
      'bullet' => EditorListType.bullet,
      _ => EditorListType.none,
    };

    final alignVal = attrs[Attribute.align.key]?.value;
    final alignment = switch (alignVal) {
      'center' => EditorAlignOption.center,
      'right' => EditorAlignOption.right,
      'justify' => EditorAlignOption.justify,
      _ => EditorAlignOption.left,
    };

    final rawIndent = attrs[Attribute.indent.key]?.value;
    final indentLevel = rawIndent is num
        ? rawIndent.toInt().clamp(minIndent, maxIndent)
        : 0;

    final canIndent = paragraphs.any((p) => p.indentLevel < maxIndent);
    final canOutdent = paragraphs.any((p) => p.indentLevel > minIndent);

    final rawColor = attrs[Attribute.color.key]?.value as String?;
    final rawBg = attrs[Attribute.background.key]?.value as String?;

    return RichTextFormatState(
      isBold: attrs.containsKey(Attribute.bold.key),
      isItalic: attrs.containsKey(Attribute.italic.key),
      isUnderline: attrs.containsKey(Attribute.underline.key),
      isStrikeThrough: attrs.containsKey(Attribute.strikeThrough.key),
      fontSize: effectiveSize,
      textColorHex: _normalizeHex(rawColor),
      bgColorHex: _normalizeHex(rawBg),
      preset: preset,
      listType: listType,
      alignment: alignment,
      indentLevel: indentLevel,
      canIndent: canIndent,
      canOutdent: canOutdent,
    );
  }

  /// Resolves the effective displayed font size across [paragraphs].
  /// - Collapsed caret: O(1) lookup (inline size or current preset default).
  /// - Non-collapsed selection: checks every leaf style in each selected
  ///   paragraph segment; returns the common effective size if uniform across
  ///   all segments (including inherited preset sizes vs explicit inline sizes,
  ///   fixing BUG-13), or `null` if mixed.
  int? _resolveEffectiveFontSize({
    required TextSelection sel,
    required Map<String, Attribute<dynamic>> attrs,
    required List<_ParagraphSpan> paragraphs,
    required ParagraphPreset singlePreset,
  }) {
    if (sel.isCollapsed) {
      return _parseFontSize(attrs[Attribute.size.key]?.value) ??
          singlePreset.fontSize;
    }

    int? common;
    for (final para in paragraphs) {
      final segLen = para.segEnd - para.segStart;
      if (segLen <= 0) continue;

      final line = para.line;
      if (line == null || line.isEmpty) {
        final sz = para.preset.fontSize;
        if (common == null) {
          common = sz;
        } else if (common != sz) {
          return null;
        }
        continue;
      }

      final relStart = para.segStart - para.lineStart;
      final relEnd = para.segEnd - para.lineStart;
      var cursor = 0;
      for (final leaf in line.children) {
        final leafEnd = cursor + leaf.length;
        if (leafEnd > relStart && cursor < relEnd) {
          final sz =
              _parseFontSize(leaf.style.attributes[Attribute.size.key]?.value) ??
              para.preset.fontSize;
          if (common == null) {
            common = sz;
          } else if (common != sz) {
            return null;
          }
        }
        cursor = leafEnd;
        if (cursor >= relEnd) break;
      }
    }

    return common ?? singlePreset.fontSize;
  }

  /// Enumerates every paragraph touched by the current selection/caret.
  /// When a non-collapsed selection ends right at column 0 of the next line
  /// (immediately after `\n`), that untouched trailing line is excluded.
  List<_ParagraphSpan> _selectedParagraphs() {
    final plain = quillController.document.toPlainText();
    final docLen = plain.length;
    if (docLen == 0) {
      return const <_ParagraphSpan>[
        _ParagraphSpan(
          line: null,
          lineStart: 0,
          lineEnd: 0,
          segStart: 0,
          segEnd: 0,
          preset: ParagraphPreset.body1,
          indentLevel: 0,
        ),
      ];
    }

    final maxOffset = docLen - 1;
    final sel = quillController.selection;
    final selStart = sel.start.clamp(0, maxOffset);
    final selEnd = sel.end.clamp(0, maxOffset);

    var effectiveEnd = selEnd;
    if (!sel.isCollapsed &&
        effectiveEnd > selStart &&
        plain[effectiveEnd - 1] == '\n') {
      effectiveEnd -= 1;
    }

    var lineStart = selStart;
    while (lineStart > 0 && plain[lineStart - 1] != '\n') {
      lineStart--;
    }

    final result = <_ParagraphSpan>[];
    while (true) {
      var lineEnd = lineStart;
      while (lineEnd < maxOffset && plain[lineEnd] != '\n') {
        lineEnd++;
      }

      final lineNode = _lineAtOffset(lineStart);
      final lineAttrs = lineNode != null
          ? lineNode.style.attributes
          : quillController.document.collectStyle(lineEnd, 0).attributes;
      final preset = ParagraphPreset.fromHeaderValue(
        lineAttrs[Attribute.header.key]?.value,
      );
      final rawIndent = lineAttrs[Attribute.indent.key]?.value;
      final indent = rawIndent is num
          ? rawIndent.toInt().clamp(minIndent, maxIndent)
          : 0;

      final segStart = math.max(lineStart, selStart);
      final segEnd = math.min(lineEnd, selEnd);

      result.add(
        _ParagraphSpan(
          line: lineNode,
          lineStart: lineStart,
          lineEnd: lineEnd,
          segStart: segStart,
          segEnd: segEnd,
          preset: preset,
          indentLevel: indent,
        ),
      );

      if (lineEnd >= effectiveEnd || lineEnd >= maxOffset) {
        break;
      }
      lineStart = lineEnd + 1;
    }

    return result;
  }

  Line? _lineAtOffset(int offset) {
    final res = quillController.document.queryChild(offset);
    final node = res.node;
    if (node is Line) return node;
    if (node is Block) {
      final child = node.queryChild(res.offset, true).node;
      if (child is Line) return child;
    }
    return null;
  }

  // --- Inline styles (B / I / U / S) ---

  void toggleBold() => _toggleInline(Attribute.bold);
  void toggleItalic() => _toggleInline(Attribute.italic);
  void toggleUnderline() => _toggleInline(Attribute.underline);
  void toggleStrikeThrough() => _toggleInline(Attribute.strikeThrough);

  void _toggleInline(Attribute<bool?> attr) {
    _runGrouped(() {
      final isActive = quillController
          .getSelectionStyle()
          .attributes
          .containsKey(attr.key);
      if (isActive && !quillController.selection.isCollapsed) {
        quillController.forceToggledStyle(
          quillController.toggledStyle.removeAll({attr}),
        );
      }
      quillController.formatSelection(
        isActive ? Attribute.clone(attr, null) : attr,
      );
    });
    _syncState();
  }

  // --- Font size (single-Delta batch compose across mixed presets, BUG-10 & PERF-3) ---

  void setFontSize(int size) {
    final clamped = size.clamp(1, 64);
    final sel = quillController.selection;
    _runGrouped(() {
      if (sel.isCollapsed) {
        final presetDefault = _state.preset.fontSize;
        if (clamped == presetDefault) {
          quillController.formatSelection(
            Attribute.clone(Attribute.size, null),
          );
        } else {
          quillController.formatSelection(
            Attribute.fromKeyValue(Attribute.size.key, '$clamped'),
          );
        }
        return;
      }

      final paragraphs = _selectedParagraphs();
      final delta = Delta();
      var cursor = 0;
      for (final para in paragraphs) {
        final segLen = para.segEnd - para.segStart;
        if (segLen <= 0) continue;
        if (para.segStart > cursor) {
          delta.retain(para.segStart - cursor);
        }
        final value = clamped == para.preset.fontSize ? null : '$clamped';
        delta.retain(segLen, <String, dynamic>{Attribute.size.key: value});
        cursor = para.segEnd;
      }
      if (delta.isNotEmpty) {
        quillController.compose(
          delta,
          quillController.selection,
          ChangeSource.local,
        );
      }
    });
    _syncState();
  }

  // --- Text color & background highlight ---

  void setTextColor(String? hexColor) {
    _runGrouped(() {
      if (hexColor == null || hexColor.isEmpty) {
        quillController.formatSelection(Attribute.clone(Attribute.color, null));
      } else {
        quillController.formatSelection(
          Attribute.fromKeyValue(Attribute.color.key, hexColor.toUpperCase()),
        );
      }
    });
    _syncState();
  }

  void setBackgroundColor(String? hexColor) {
    _runGrouped(() {
      if (hexColor == null || hexColor.isEmpty) {
        quillController.formatSelection(
          Attribute.clone(Attribute.background, null),
        );
      } else {
        quillController.formatSelection(
          Attribute.fromKeyValue(
            Attribute.background.key,
            hexColor.toUpperCase(),
          ),
        );
      }
    });
    _syncState();
  }

  // --- Paragraph Presets ("Aa") (BUG-6 + PERF-3 single Delta compose) ---

  void applyPreset(ParagraphPreset preset) {
    final blockAttrs = <String, dynamic>{
      Attribute.header.key: preset.headerLevel,
      if (preset.headerLevel != null) Attribute.list.key: null,
    };
    final inlineAttrs = <String, dynamic>{
      Attribute.size.key: null,
      Attribute.bold.key: preset.isBold ? true : null,
    };

    _runGrouped(() {
      final paragraphs = _selectedParagraphs();
      final delta = Delta();
      var cursor = 0;

      for (final para in paragraphs) {
        final lineLen = para.lineEnd - para.lineStart;
        if (lineLen > 0) {
          if (para.lineStart > cursor) {
            delta.retain(para.lineStart - cursor);
          }
          delta.retain(lineLen, inlineAttrs);
          cursor = para.lineEnd;
        }
        if (para.lineEnd > cursor) {
          delta.retain(para.lineEnd - cursor);
        }
        delta.retain(1, blockAttrs);
        cursor = para.lineEnd + 1;
      }

      if (delta.isNotEmpty) {
        quillController.compose(
          delta,
          quillController.selection,
          ChangeSource.local,
        );
      }

      // Only set pending bold in toggledStyle when the caret is on an empty
      // paragraph (non-empty paragraphs already have inline bold on their text).
      var nextToggled = quillController.toggledStyle.removeAll({
        Attribute.size,
        Attribute.bold,
      });
      final isSingleEmptyLine =
          paragraphs.length == 1 &&
          paragraphs.first.lineEnd == paragraphs.first.lineStart;
      if (preset.isBold && isSingleEmptyLine) {
        nextToggled = nextToggled.put(Attribute.bold);
      }
      quillController.forceToggledStyle(nextToggled);
    });
    _syncState();
  }

  // --- Lists (Checklist / Ordered / Bullet) (PERF-3 single Delta compose) ---

  void toggleList(EditorListType type) {
    final String? listValue =
        (_state.listType == type || type == EditorListType.none)
        ? null
        : switch (type) {
            EditorListType.checklist => Attribute.unchecked.value,
            EditorListType.ordered => Attribute.ol.value,
            EditorListType.bullet => Attribute.ul.value,
            EditorListType.none => null,
          };

    final blockAttrs = <String, dynamic>{
      Attribute.list.key: listValue,
      if (listValue != null) Attribute.header.key: null,
    };

    _runGrouped(() {
      _composeBlockAttributes(_selectedParagraphs(), (_) => blockAttrs);
    });
    _syncState();
  }

  // --- Alignment (PERF-3 single Delta compose) ---

  void setAlignment(EditorAlignOption option) {
    final String? alignValue = switch (option) {
      EditorAlignOption.left => null,
      EditorAlignOption.center => Attribute.centerAlignment.value,
      EditorAlignOption.right => Attribute.rightAlignment.value,
      EditorAlignOption.justify => Attribute.justifyAlignment.value,
    };

    _runGrouped(() {
      _composeBlockAttributes(
        _selectedParagraphs(),
        (_) => <String, dynamic>{Attribute.align.key: alignValue},
      );
    });
    _syncState();
  }

  // --- Indent / Outdent (per-paragraph 0..16, single Delta compose: BUG-7 & PERF-3) ---

  void indent() => _changeIndent(1);
  void outdent() => _changeIndent(-1);

  void _changeIndent(int deltaStep) {
    final paragraphs = _selectedParagraphs();
    final changes = <(_ParagraphSpan, int)>[];
    for (final para in paragraphs) {
      final next = (para.indentLevel + deltaStep).clamp(minIndent, maxIndent);
      if (next != para.indentLevel) {
        changes.add((para, next));
      }
    }
    if (changes.isEmpty) return;

    _runGrouped(() {
      final delta = Delta();
      var cursor = 0;
      for (final (para, next) in changes) {
        if (para.lineEnd > cursor) {
          delta.retain(para.lineEnd - cursor);
        }
        delta.retain(1, <String, dynamic>{
          Attribute.indent.key: next == 0 ? null : next,
        });
        cursor = para.lineEnd + 1;
      }
      if (delta.isNotEmpty) {
        quillController.compose(
          delta,
          quillController.selection,
          ChangeSource.local,
        );
      }
    });
    _syncState();
  }

  void _composeBlockAttributes(
    List<_ParagraphSpan> paragraphs,
    Map<String, dynamic> Function(_ParagraphSpan para) attrsFor,
  ) {
    final delta = Delta();
    var cursor = 0;
    for (final para in paragraphs) {
      if (para.lineEnd > cursor) {
        delta.retain(para.lineEnd - cursor);
      }
      delta.retain(1, attrsFor(para));
      cursor = para.lineEnd + 1;
    }
    if (delta.isNotEmpty) {
      quillController.compose(
        delta,
        quillController.selection,
        ChangeSource.local,
      );
    }
  }

  void _syncState() {
    final next = _computeState();
    if (next != _state) {
      _state = next;
      notifyListeners();
    }
  }

  static int? _parseFontSize(Object? value) {
    if (value is num) return value.round();
    if (value is String) {
      final d = double.tryParse(value);
      if (d != null) return d.round();
    }
    return null;
  }

  static String? _normalizeHex(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return raw.toUpperCase();
  }

  @override
  void dispose() {
    _disposed = true;
    quillController.removeListener(_onQuillChanged);
    super.dispose();
  }
}
