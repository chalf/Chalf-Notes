// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show BoxParentData;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../history/unified_history.dart';
import 'presets.dart';

@immutable
class TapToTypeResult {
  const TapToTypeResult({
    required this.insertedLines,
    required this.tapY,
    required this.lastBottom,
    required this.lineHeight,
    required this.reason,
  });

  final int insertedLines;
  final double tapY;
  final double lastBottom;
  final double lineHeight;
  final String reason;
}

/// Implements Samsung Notes' tap-to-type behavior (see `KE_HOACH_FLUTTER.md` §P3
/// and `BAO_CAO_GIAI_QUYET_DIEM_CHUA_RO.md` §1):
/// - Reads the bottom of the last line from `RenderEditor.getLocalRectForCaret`.
/// - If `tapY <= lastBottom`, does nothing (normal editor tap handling).
/// - Otherwise inserts `n = floor((tapY - lastBottom) / lineHeight) + 1` real
///   `\n` characters at the end of the document in a **single atomic Delta**
///   (exact 1 undo step).
/// - Preserves block attributes (e.g. bullet/checklist/indent/align) on the
///   previous last line while stripping list, indent, and alignment from the
///   newly inserted blank lines so the caret lands at the left margin.
class TapToTypeHelper {
  const TapToTypeHelper._();

  static const int maxLinesPerTap = 80;

  /// Pure formula for computing how many `\n` lines to insert.
  static int computeLineCount({
    required double tapY,
    required double lastBottom,
    required double lineHeight,
  }) {
    if (tapY <= lastBottom || lineHeight <= 0) return 0;
    final raw = ((tapY - lastBottom) / lineHeight).floor() + 1;
    return raw.clamp(0, maxLinesPerTap);
  }

  /// Inserts [lineCount] real `\n` characters at the end of [controller]'s
  /// document as a single atomic Delta (1 undo step), preserving block
  /// attributes on the previous last line and clearing list/indent/alignment
  /// on all newly inserted blank lines.
  static void insertBlankLines({
    required QuillController controller,
    required UnifiedHistory history,
    required int lineCount,
  }) {
    if (lineCount <= 0) return;

    final plain = controller.document.toPlainText();
    final lastOffset = math.max(0, plain.length - 1);
    final lastLineAttrs = _lastLineBlockAttributes(controller, lastOffset);

    final hasClearedAttrs =
        lastLineAttrs.containsKey(Attribute.list.key) ||
        lastLineAttrs.containsKey(Attribute.indent.key) ||
        lastLineAttrs.containsKey(Attribute.align.key);

    final delta = Delta();
    if (lastOffset > 0) {
      delta.retain(lastOffset);
    }

    if (hasClearedAttrs || lastLineAttrs.isNotEmpty) {
      // Terminate the previous last line with its own preserved block attrs.
      delta.insert('\n', lastLineAttrs.isEmpty ? null : lastLineAttrs);
      if (lineCount > 1) {
        delta.insert('\n' * (lineCount - 1));
      }
      // Clear carried-over list/indent/align on the document's final trailing
      // newline so the new caret line starts cleanly at the left margin.
      final clearMap = <String, dynamic>{
        if (lastLineAttrs.containsKey(Attribute.list.key))
          Attribute.list.key: null,
        if (lastLineAttrs.containsKey(Attribute.indent.key))
          Attribute.indent.key: null,
        if (lastLineAttrs.containsKey(Attribute.align.key))
          Attribute.align.key: null,
        if (lastLineAttrs.containsKey(Attribute.header.key))
          Attribute.header.key: null,
      };
      if (clearMap.isNotEmpty) {
        delta.retain(1, clearMap);
      }
    } else {
      delta.insert('\n' * lineCount);
    }

    final newCaretOffset = lastOffset + lineCount;
    history.runTextGroup(() {
      controller.compose(
        delta,
        TextSelection.collapsed(offset: newCaretOffset),
        ChangeSource.local,
      );
      controller.updateSelection(
        TextSelection.collapsed(offset: newCaretOffset),
        ChangeSource.local,
      );
    });
  }

  static TapToTypeResult handleTap({
    required Offset globalTapPosition,
    required GlobalKey<EditorState> editorKey,
    required QuillController controller,
    required UnifiedHistory history,
    required FocusNode focusNode,
  }) {
    final editorState = editorKey.currentState;
    if (editorState == null) {
      return const TapToTypeResult(
        insertedLines: 0,
        tapY: 0,
        lastBottom: 0,
        lineHeight: 0,
        reason: 'editorState null',
      );
    }

    final renderEditor = editorState.renderEditor;
    final localTap = renderEditor.globalToLocal(globalTapPosition);

    final plainText = controller.document.toPlainText();
    final lastOffset = math.max(0, plainText.length - 1);
    final endPosition = TextPosition(offset: lastOffset);
    final isStrictlyEmpty = plainText == '\n';

    // BUG-19: Compute the actual pitch (text line height + top/bottom paragraph
    // spacing) of a newly inserted plain paragraph from the active Quill styles
    // and MediaQuery TextScaler, avoiding hardcoded line heights.
    final lineHeight = _paragraphPitch(
      editorState,
      endPosition,
      ParagraphPreset.body1,
    );

    // BUG-21 & BUG-22:
    // - For non-empty documents (including real blank lines like "\n\n"), use
    //   the actual visual bottom of `renderEditor.lastChild` so large font
    //   sizes (e.g. 64pt) and wrapped text lines are never treated as empty.
    // - For a strictly empty document ("\n"), Quill renders the placeholder
    //   inside `lastChild`, which may wrap onto 2+ lines at large text scales
    //   or narrow viewports and vanish as soon as "\n" is inserted. Measure
    //   only the first empty paragraph's real pitch instead of the wrapped
    //   placeholder height.
    final lastChild = renderEditor.lastChild;
    final double lastBottom;
    if (lastChild != null && lastChild.hasSize) {
      final childOffset = (lastChild.parentData as BoxParentData).offset;
      if (isStrictlyEmpty) {
        final lastLineAttrs = _lastLineBlockAttributes(controller, lastOffset);
        final firstLinePreset = ParagraphPreset.fromHeaderValue(
          lastLineAttrs[Attribute.header.key],
        );
        final firstLinePitch = _paragraphPitch(
          editorState,
          endPosition,
          firstLinePreset,
        );
        lastBottom = childOffset.dy + firstLinePitch;
      } else {
        lastBottom = childOffset.dy + lastChild.size.height;
      }
    } else {
      lastBottom = renderEditor.getLocalRectForCaret(endPosition).bottom;
    }

    final lineCount = computeLineCount(
      tapY: localTap.dy,
      lastBottom: lastBottom,
      lineHeight: lineHeight,
    );

    if (lineCount <= 0) {
      return TapToTypeResult(
        insertedLines: 0,
        tapY: localTap.dy,
        lastBottom: lastBottom,
        lineHeight: lineHeight,
        reason: 'inside text bounds',
      );
    }

    insertBlankLines(
      controller: controller,
      history: history,
      lineCount: lineCount,
    );

    focusNode.requestFocus();
    editorState.requestKeyboard();

    return TapToTypeResult(
      insertedLines: lineCount,
      tapY: localTap.dy,
      lastBottom: lastBottom,
      lineHeight: lineHeight,
      reason: 'ok',
    );
  }

  static Map<String, dynamic> _lastLineBlockAttributes(
    QuillController controller,
    int lastOffset,
  ) {
    final res = controller.document.queryChild(lastOffset);
    final node = res.node;
    Line? line;
    if (node is Line) {
      line = node;
    } else if (node is Block) {
      final child = node.queryChild(res.offset, true).node;
      if (child is Line) line = child;
    }
    if (line == null || line.style.isEmpty) {
      return const <String, dynamic>{};
    }
    final map = <String, dynamic>{};
    for (final entry in line.style.attributes.entries) {
      map[entry.key] = entry.value.value;
    }
    return map;
  }

  /// Computes the vertical pitch of a single-line paragraph for [preset] from
  /// the editor's active [DefaultStyles] and [TextScaler]:
  /// `scaledFontSize * height + verticalSpacing.top + bottom`.
  static double _paragraphPitch(
    EditorState editorState,
    TextPosition fallbackPosition,
    ParagraphPreset preset,
  ) {
    final styles = editorState.widget.config.customStyles;
    final paraBlock = switch (preset) {
      ParagraphPreset.h1 => styles?.h1 ?? styles?.paragraph,
      ParagraphPreset.h2 => styles?.h2 ?? styles?.paragraph,
      ParagraphPreset.h3 => styles?.h3 ?? styles?.paragraph,
      ParagraphPreset.body2 => styles?.h4 ?? styles?.paragraph,
      ParagraphPreset.body1 => styles?.paragraph,
    };
    if (paraBlock != null) {
      final baseFontSize =
          paraBlock.style.fontSize ?? preset.fontSize.toDouble();
      final lineHeightFactor = paraBlock.style.height ?? preset.lineHeight;
      final scaledFontSize = MediaQuery.textScalerOf(
        editorState.context,
      ).scale(baseFontSize);
      final spacing =
          paraBlock.verticalSpacing.top + paraBlock.verticalSpacing.bottom;
      final pitch = scaledFontSize * lineHeightFactor + spacing;
      if (pitch > 0) return pitch;
    }

    final preferred = editorState.renderEditor.preferredLineHeight(
      fallbackPosition,
    );
    return math.max(preferred, 16.0);
  }
}
