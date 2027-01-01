// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show BoxParentData;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../../../domain/embeds.dart';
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

/// Handles taps in the blank space below the document.
/// - Measures the last line, ignoring extra lines in a wrapped placeholder.
/// - If `tapY <= lastBottom`, does nothing (normal editor tap handling).
/// - Otherwise inserts `n = floor((tapY - lastBottom) / lineHeight) + 1` real
///   `\n` characters at the end of the document in a **single atomic Delta**
///   (exact 1 undo step).
/// - Preserves block attributes (e.g. bullet/checklist/indent/align) on the
///   previous last line while stripping list, indent, and alignment from the
///   newly inserted blank lines so the caret lands at the left margin.
class TapToTypeHelper {
  const TapToTypeHelper._();

  /// Up to this many lines a tap inserts real blank lines (P3). Farther taps
  /// insert one invisible gap plus one real line instead (BUG-108), because
  /// thousands of blank lines make every later keystroke slow.
  static const int maxLinesPerTap = 80;

  /// Pure formula for computing how many `\n` lines to insert.
  static int computeLineCount({
    required double tapY,
    required double lastBottom,
    required double lineHeight,
  }) {
    return computeRawLineCount(
      tapY: tapY,
      lastBottom: lastBottom,
      lineHeight: lineHeight,
    ).clamp(0, maxLinesPerTap);
  }

  /// Number of lines needed to reach [tapY], without the per-tap cap.
  static int computeRawLineCount({
    required double tapY,
    required double lastBottom,
    required double lineHeight,
  }) {
    if (tapY <= lastBottom || lineHeight <= 0) return 0;
    return ((tapY - lastBottom) / lineHeight).floor() + 1;
  }

  /// Height of a gap that puts the line after it where the last of
  /// [lineCount] blank lines would be: `(lineCount - 1)` line pitches, minus
  /// the paragraph spacing the gap's own line adds.
  static double gapHeightFor({
    required int lineCount,
    required double lineHeight,
    required double lineSpacing,
  }) {
    return math.max(lineHeight, (lineCount - 1) * lineHeight - lineSpacing);
  }

  /// Largest height of one gap embed written by tap-to-type. Kept well below
  /// [GapEmbedData.maxHeight] so every written gap is valid (BUG-110).
  static const double maxGapChunkHeight = GapEmbedData.maxHeight / 2;

  /// Splits [gapHeight] into gap chunks of at most [maxGapChunkHeight] that,
  /// each on its own line, cover the same vertical space as one gap of
  /// [gapHeight] would (each extra gap line adds [lineSpacing]).
  static List<double> gapChunksFor({
    required double gapHeight,
    required double lineSpacing,
  }) {
    if (gapHeight <= maxGapChunkHeight) return <double>[gapHeight];
    var count = (gapHeight / maxGapChunkHeight).ceil();
    while (true) {
      final each = (gapHeight - (count - 1) * lineSpacing) / count;
      if (each <= maxGapChunkHeight) {
        return List<double>.filled(count, each);
      }
      count++;
    }
  }

  /// Inserts one invisible gap of [gapHeight] (several gaps when it is very
  /// tall, BUG-110) and one real empty line after the end of the document as
  /// a single Undo step, and puts the caret on that line (BUG-108).
  static void insertGapAndLine({
    required QuillController controller,
    required UnifiedHistory history,
    required double gapHeight,
    double lineSpacing = 0,
  }) {
    final plain = controller.document.toPlainText();
    final lastOffset = math.max(0, plain.length - 1);
    final lastLineAttrs = _lastLineBlockAttributes(controller, lastOffset);
    final strictlyEmpty = plain == '\n';

    final delta = Delta();
    if (lastOffset > 0) delta.retain(lastOffset);
    var inserted = 0;
    if (!strictlyEmpty) {
      // Terminate the previous last line with its own block attributes.
      delta.insert('\n', lastLineAttrs.isEmpty ? null : lastLineAttrs);
      inserted++;
    }
    for (final chunk in gapChunksFor(
      gapHeight: gapHeight,
      lineSpacing: lineSpacing,
    )) {
      delta
        ..insert(<String, dynamic>{
          NoteEmbedTypes.gap: GapEmbedData(chunk).toJsonString(),
        })
        ..insert('\n');
      inserted += 2;
    }
    // The caret line is a plain paragraph at the left margin.
    if (lastLineAttrs.isNotEmpty) {
      delta.retain(1, <String, dynamic>{
        for (final key in lastLineAttrs.keys) key: null,
      });
    }

    final newCaretOffset = lastOffset + inserted;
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

  /// When [localTapY] falls inside the gap at [gapOffset] (whose line starts
  /// at [gapLineTop]), splits the gap so a real empty line sits at the tapped
  /// height, as blank lines would, and puts the caret there. One Undo step.
  static void splitGapAt({
    required QuillController controller,
    required UnifiedHistory history,
    required int gapOffset,
    required GapEmbedData gap,
    required double gapLineTop,
    required double localTapY,
    required double lineHeight,
    required double lineSpacing,
  }) {
    final d = math.max(0.0, localTapY - gapLineTop);
    final k = (d / lineHeight).floor();
    final above = k >= 1 ? k * lineHeight - lineSpacing : 0.0;
    final hasAbove = above > 0.5;
    final below =
        gap.height - lineHeight - (hasAbove ? above + lineSpacing : 0.0);
    final hasBelow = below > 0.5;

    final delta = Delta()
      ..retain(gapOffset)
      ..delete(1);
    if (hasAbove) {
      delta
        ..insert(<String, dynamic>{
          NoteEmbedTypes.gap: GapEmbedData(above).toJsonString(),
        })
        ..insert('\n');
    }
    if (hasBelow) {
      delta
        ..insert('\n')
        ..insert(<String, dynamic>{
          NoteEmbedTypes.gap: GapEmbedData(below).toJsonString(),
        });
    }
    final caret = gapOffset + (hasAbove ? 2 : 0);
    history.runTextGroup(() {
      controller.compose(
        delta,
        TextSelection.collapsed(offset: caret),
        ChangeSource.local,
      );
      controller.updateSelection(
        TextSelection.collapsed(offset: caret),
        ChangeSource.local,
      );
    });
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

    final lineCount = computeRawLineCount(
      tapY: localTap.dy,
      lastBottom: lastBottom,
      lineHeight: lineHeight,
    );
    final lineSpacing = _paragraphSpacing(editorState);

    if (lineCount <= 0) {
      // BUG-108: A tap inside an earlier far-tap gap behaves like a tap on
      // blank lines: a real line appears at the tapped height.
      final gapHit = _gapAt(
        controller,
        renderEditor,
        globalTapPosition,
        localTap.dy,
      );
      if (gapHit != null) {
        splitGapAt(
          controller: controller,
          history: history,
          gapOffset: gapHit.offset,
          gap: gapHit.gap,
          gapLineTop: gapHit.lineTop,
          localTapY: localTap.dy,
          lineHeight: lineHeight,
          lineSpacing: lineSpacing,
        );
        focusNode.requestFocus();
        editorState.requestKeyboard();
        return TapToTypeResult(
          insertedLines: 1,
          tapY: localTap.dy,
          lastBottom: lastBottom,
          lineHeight: lineHeight,
          reason: 'gap split',
        );
      }
      return TapToTypeResult(
        insertedLines: 0,
        tapY: localTap.dy,
        lastBottom: lastBottom,
        lineHeight: lineHeight,
        reason: 'inside text bounds',
      );
    }

    if (lineCount <= maxLinesPerTap) {
      insertBlankLines(
        controller: controller,
        history: history,
        lineCount: lineCount,
      );
    } else {
      // BUG-108: One invisible gap instead of hundreds of blank lines.
      insertGapAndLine(
        controller: controller,
        history: history,
        gapHeight: gapHeightFor(
          lineCount: lineCount,
          lineHeight: lineHeight,
          lineSpacing: lineSpacing,
        ),
        lineSpacing: lineSpacing,
      );
    }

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

  /// The `gap` embed whose line contains the tap, if any.
  static ({int offset, GapEmbedData gap, double lineTop})? _gapAt(
    QuillController controller,
    RenderEditor renderEditor,
    Offset globalTapPosition,
    double localTapY,
  ) {
    final position = renderEditor.getPositionForOffset(globalTapPosition);
    final docLength = controller.document.length;
    for (final offset in <int>{position.offset, position.offset - 1}) {
      if (offset < 0 || offset >= docLength) continue;
      final leaf = controller.document.querySegmentLeafNode(offset).leaf;
      if (leaf is! Embed ||
          leaf.value.type != NoteEmbedTypes.gap ||
          leaf.documentOffset != offset) {
        continue;
      }
      final gap = GapEmbedData.tryFromPayload(leaf.value.data);
      if (gap == null) continue;
      final line = renderEditor.childAtPosition(TextPosition(offset: offset));
      if (!line.hasSize) continue;
      final top = renderEditor.globalToLocal(line.localToGlobal(Offset.zero)).dy;
      final bottom = renderEditor
          .globalToLocal(line.localToGlobal(Offset(0, line.size.height)))
          .dy;
      if (localTapY < top || localTapY > bottom) continue;
      return (offset: offset, gap: gap, lineTop: top);
    }
    return null;
  }

  /// Pitch of one plain body line, the step a gap shrinks by on Backspace
  /// (BUG-111).
  static double bodyLinePitch(EditorState editorState) => _paragraphPitch(
    editorState,
    const TextPosition(offset: 0),
    ParagraphPreset.body1,
  );

  /// Top + bottom paragraph spacing that Quill adds around each body line.
  static double _paragraphSpacing(EditorState editorState) {
    final paragraph = editorState.widget.config.customStyles?.paragraph;
    if (paragraph == null) return 0;
    return paragraph.verticalSpacing.top + paragraph.verticalSpacing.bottom;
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
