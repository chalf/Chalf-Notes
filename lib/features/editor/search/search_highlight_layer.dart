// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import 'note_search_controller.dart';

/// Result of an incremental body-highlight measurement pass (BUG-31, PERF-4).
class BodyHighlightMeasureResult {
  const BodyHighlightMeasureResult({
    required this.mutated,
    required this.activeRect,
    required this.hasMoreWork,
  });

  final bool mutated;
  final Rect? activeRect;

  /// True when visible (or near-visible buffer) hits remain unmeasured due to
  /// the per-frame budget, signaling the caller to schedule another pass on the
  /// next frame until all visible hits are painted (BUG-31).
  final bool hasMoreWork;
}

/// Non-mutating highlight overlay painter (rules R7, R9, PERF-4).
///
/// Renders cached hit rectangles keyed by hit index. Switching [activeHitIndex]
/// repaints in O(visible) without re-measuring any text geometry, and optional
/// [visibleLocalYRange] culls off-screen cached rectangles during paint.
class SearchHighlightPainter extends CustomPainter {
  const SearchHighlightPainter({
    required this.hitRects,
    required this.activeHitIndex,
    required this.brightness,
    required this.version,
    this.visibleLocalYRange,
  });

  final Map<int, List<Rect>> hitRects;
  final int activeHitIndex;
  final Brightness brightness;
  final int version;
  final (double, double)? visibleLocalYRange;

  @override
  void paint(Canvas canvas, Size size) {
    if (hitRects.isEmpty) return;

    final isDark = brightness == Brightness.dark;
    final normalPaint = Paint()
      ..color = isDark
          ? const Color(0x55FFD54F)
          : const Color(0x66FFCA28)
      ..style = PaintingStyle.fill;
    final activePaint = Paint()
      ..color = isDark
          ? const Color(0x99FFB74D)
          : const Color(0xAAFF9800)
      ..style = PaintingStyle.fill;
    final activeBorderPaint = Paint()
      ..color = isDark
          ? const Color(0xFFFFCA28)
          : const Color(0xFFE65100)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    final yRange = visibleLocalYRange;
    final minY = yRange?.$1;
    final maxY = yRange?.$2;

    for (final entry in hitRects.entries) {
      final isActive = entry.key == activeHitIndex;
      for (final rect in entry.value) {
        if (rect.width <= 0 || rect.height <= 0) continue;
        if (minY != null && maxY != null) {
          if (rect.bottom < minY || rect.top > maxY) continue;
        }
        final rrect = RRect.fromRectAndRadius(
          rect.inflate(1.0),
          const Radius.circular(3),
        );
        canvas.drawRRect(rrect, isActive ? activePaint : normalPaint);
        if (isActive) {
          canvas.drawRRect(rrect, activeBorderPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant SearchHighlightPainter oldDelegate) {
    return oldDelegate.version != version ||
        oldDelegate.activeHitIndex != activeHitIndex ||
        oldDelegate.brightness != brightness ||
        oldDelegate.visibleLocalYRange != visibleLocalYRange;
  }
}

/// Incrementally measures and caches local highlight rectangles for body hits
/// currently visible in the viewport plus [activeIndex] (PERF-4, BUG-31).
///
/// Prioritizes strictly visible hits before the surrounding scroll buffer and
/// sets [BodyHighlightMeasureResult.hasMoreWork] when the per-frame budget
/// ([maxMeasurePerCall]) is reached before all visible hits are cached.
BodyHighlightMeasureResult measureVisibleBodyHits({
  required RenderEditor renderEditor,
  required String bodyPlain,
  required List<NoteSearchHit> allHits,
  required int activeIndex,
  required Map<int, List<Rect>> cache,
  Rect? viewportGlobalRect,
  int maxMeasurePerCall = 80,
}) {
  if (allHits.isEmpty || bodyPlain.isEmpty) {
    return const BodyHighlightMeasureResult(
      mutated: false,
      activeRect: null,
      hasMoreWork: false,
    );
  }

  var mutated = false;
  Rect? activeRect;

  void ensureMeasured(int idx) {
    if (idx < 0 || idx >= allHits.length) return;
    final hit = allHits[idx];
    final range = hit.bodyRange;
    if (range == null || range.isCollapsed) return;

    final existing = cache[idx];
    if (existing != null) {
      if (idx == activeIndex && existing.isNotEmpty) {
        activeRect = existing.first;
      }
      return;
    }

    final maxOffset = math.max(0, bodyPlain.length - 1);
    final start = range.start.clamp(0, maxOffset);
    final end = range.end.clamp(start, bodyPlain.length);
    if (end <= start) {
      cache[idx] = const <Rect>[];
      return;
    }

    final rects = _rectsForRange(
      renderEditor: renderEditor,
      bodyPlain: bodyPlain,
      start: start,
      end: end,
    );
    cache[idx] = rects;
    mutated = true;
    if (idx == activeIndex && rects.isNotEmpty) {
      activeRect = rects.first;
    }
  }

  // 1. Always measure the active hit first so scrolling & emphasis are instant.
  if (activeIndex >= 0 && activeIndex < allHits.length) {
    ensureMeasured(activeIndex);
  }

  // 2. Determine strictly visible offset window [strictMin, strictMax] and
  // surrounding buffer [bufferMin, bufferMax] in O(1).
  var strictMin = 0;
  var strictMax = bodyPlain.length;
  var bufferMin = 0;
  var bufferMax = bodyPlain.length;

  if (viewportGlobalRect != null && renderEditor.hasSize) {
    try {
      final editorTopLeft = renderEditor.localToGlobal(Offset.zero);
      final editorBottomRight = renderEditor.localToGlobal(
        Offset(renderEditor.size.width, renderEditor.size.height),
      );
      if (viewportGlobalRect.bottom >= editorTopLeft.dy &&
          viewportGlobalRect.top <= editorBottomRight.dy) {
        final topY = viewportGlobalRect.top.clamp(
          editorTopLeft.dy,
          editorBottomRight.dy,
        );
        final bottomY = viewportGlobalRect.bottom.clamp(
          editorTopLeft.dy,
          editorBottomRight.dy,
        );
        final topPos = renderEditor.getPositionForOffset(
          Offset(editorTopLeft.dx + 2, topY),
        );
        final bottomPos = renderEditor.getPositionForOffset(
          Offset(
            math.max(editorTopLeft.dx + 2, editorBottomRight.dx - 2),
            bottomY,
          ),
        );
        strictMin = math.max(0, topPos.offset - 16);
        strictMax = math.min(bodyPlain.length, bottomPos.offset + 16);
        bufferMin = math.max(0, strictMin - 280);
        bufferMax = math.min(bodyPlain.length, strictMax + 280);
      } else {
        // Editor body is currently scrolled completely off-screen.
        strictMin = bodyPlain.length + 1;
        strictMax = bodyPlain.length;
        bufferMin = strictMin;
        bufferMax = strictMax;
      }
    } catch (_) {
      // Fallback to full range when layout geometry is not yet ready.
    }
  }

  int lowerBoundForOffset(int minOffset) {
    var lo = 0;
    var hi = allHits.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      final bRange = allHits[mid].bodyRange;
      if (bRange == null || bRange.end < minOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  var measuredThisCall = 0;
  var hasMoreWork = false;

  // 3. Priority pass: strictly visible hits [strictMin, strictMax] (BUG-31).
  if (strictMin <= strictMax) {
    final startIdx = lowerBoundForOffset(strictMin);
    for (var i = startIdx; i < allHits.length; i++) {
      final bRange = allHits[i].bodyRange;
      if (bRange == null) continue;
      if (bRange.start > strictMax) break;
      if (!cache.containsKey(i)) {
        if (measuredThisCall >= maxMeasurePerCall) {
          hasMoreWork = true;
          break;
        }
        ensureMeasured(i);
        measuredThisCall++;
      }
    }
  }

  // 4. Secondary pass: pre-warm nearby scroll buffer if budget remains.
  if (!hasMoreWork &&
      measuredThisCall < maxMeasurePerCall &&
      bufferMin <= bufferMax &&
      (bufferMin < strictMin || bufferMax > strictMax)) {
    final bufStartIdx = lowerBoundForOffset(bufferMin);
    for (var i = bufStartIdx; i < allHits.length; i++) {
      final bRange = allHits[i].bodyRange;
      if (bRange == null) continue;
      if (bRange.start > bufferMax) break;
      if (!cache.containsKey(i)) {
        if (measuredThisCall >= maxMeasurePerCall) {
          hasMoreWork = true;
          break;
        }
        ensureMeasured(i);
        measuredThisCall++;
      }
    }
  }

  return BodyHighlightMeasureResult(
    mutated: mutated,
    activeRect: activeRect,
    hasMoreWork: hasMoreWork,
  );
}

List<Rect> _rectsForRange({
  required RenderEditor renderEditor,
  required String bodyPlain,
  required int start,
  required int end,
}) {
  try {
    final maxCaret = math.max(0, bodyPlain.length - 1);
    final startRect = renderEditor.getLocalRectForCaret(
      TextPosition(offset: start.clamp(0, maxCaret)),
    );
    final endRect = renderEditor.getLocalRectForCaret(
      TextPosition(
        offset: end.clamp(0, maxCaret),
        affinity: TextAffinity.upstream,
      ),
    );

    // Fast path: match lies on a single visual line (no wrapping, no newlines).
    final hasNewline = bodyPlain.substring(start, end).contains('\n');
    if (!hasNewline &&
        (startRect.top - endRect.top).abs() < 2.0 &&
        endRect.left > startRect.left) {
      return <Rect>[
        Rect.fromLTRB(
          startRect.left,
          math.min(startRect.top, endRect.top),
          endRect.left,
          math.max(startRect.bottom, endRect.bottom),
        ),
      ];
    }

    // Multi-line or cross-paragraph path: group character spans by visual line.
    final result = <Rect>[];
    double? lineLeft;
    double? lineRight;
    double? lineTop;
    double? lineBottom;

    void flushLine() {
      if (lineLeft != null &&
          lineRight != null &&
          lineTop != null &&
          lineBottom != null &&
          lineRight! > lineLeft!) {
        result.add(Rect.fromLTRB(lineLeft!, lineTop!, lineRight!, lineBottom!));
      }
      lineLeft = null;
      lineRight = null;
      lineTop = null;
      lineBottom = null;
    }

    for (var pos = start; pos < end; pos++) {
      if (bodyPlain.codeUnitAt(pos) == 0x0A) {
        flushLine();
        continue;
      }
      final r0 = renderEditor.getLocalRectForCaret(
        TextPosition(offset: pos.clamp(0, maxCaret)),
      );
      final nextOffset = (pos + 1).clamp(0, maxCaret);
      final r1Upstream = renderEditor.getLocalRectForCaret(
        TextPosition(offset: nextOffset, affinity: TextAffinity.upstream),
      );
      final r1Downstream = renderEditor.getLocalRectForCaret(
        TextPosition(offset: nextOffset, affinity: TextAffinity.downstream),
      );

      double charRight;
      if ((r1Upstream.top - r0.top).abs() < 2.0 &&
          r1Upstream.left > r0.left) {
        charRight = r1Upstream.left;
      } else if ((r1Downstream.top - r0.top).abs() < 2.0 &&
          r1Downstream.left > r0.left) {
        charRight = r1Downstream.left;
      } else {
        charRight = r0.left + math.max(6.0, r0.height * 0.45);
      }

      if (lineTop != null && (r0.top - lineTop!).abs() >= 2.0) {
        flushLine();
      }

      lineLeft = lineLeft == null ? r0.left : math.min(lineLeft!, r0.left);
      lineRight = lineRight == null ? charRight : math.max(lineRight!, charRight);
      lineTop = lineTop == null ? r0.top : math.min(lineTop!, r0.top);
      lineBottom =
          lineBottom == null ? r0.bottom : math.max(lineBottom!, r0.bottom);
    }
    flushLine();
    return result;
  } catch (_) {
    return const <Rect>[];
  }
}

/// Computes local highlight rectangles for title hits (including cross-boundary
/// title+body hits) using a matching [TextPainter] without mutating the title
/// [TextEditingController] (R9, BUG-24).
(Map<int, List<Rect>>, Rect?) computeTitleHighlightRects({
  required String title,
  required TextStyle style,
  required TextScaler textScaler,
  required TextDirection textDirection,
  required double maxWidth,
  required double topPadding,
  required List<NoteSearchHit> allHits,
  required int activeIndex,
}) {
  if (allHits.isEmpty || title.isEmpty || maxWidth <= 0) {
    return (const <int, List<Rect>>{}, null);
  }

  final hasTitleHit = allHits.any((h) => h.hasTitle);
  if (!hasTitleHit) return (const <int, List<Rect>>{}, null);

  final painter = TextPainter(
    text: TextSpan(text: title, style: style),
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout(maxWidth: maxWidth);

  final result = <int, List<Rect>>{};
  Rect? activeRect;

  for (var i = 0; i < allHits.length; i++) {
    final range = allHits[i].titleRange;
    if (range == null || range.isCollapsed) continue;

    final start = range.start.clamp(0, title.length);
    final end = range.end.clamp(start, title.length);
    if (end <= start) continue;

    final textBoxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
    );
    final rects = <Rect>[
      for (final tb in textBoxes) tb.toRect().shift(Offset(0, topPadding)),
    ];
    if (rects.isNotEmpty) {
      result[i] = rects;
      if (i == activeIndex && activeRect == null) {
        activeRect = rects.first;
      }
    }
  }

  painter.dispose();
  return (result, activeRect);
}
