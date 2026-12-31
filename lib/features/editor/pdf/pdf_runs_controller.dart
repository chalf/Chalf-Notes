// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../domain/embeds.dart';

/// One inserted PDF: an invisible anchor in the Quill document plus the run
/// of page backgrounds painted behind the note body.
///
/// Like Samsung Notes, the pages are a fixed background. They sit at
/// [PdfEmbedData.top] in the body and never move when text above them grows
/// or shrinks. The anchor only keeps the PDF in the document so Undo/Redo,
/// saving, search and attachment cleanup keep working.
class PdfRun {
  PdfRun({required this.data, required this.documentOffset});

  /// Key on the invisible anchor, used once to place PDFs without a stored
  /// [PdfEmbedData.top].
  final GlobalKey anchorKey = GlobalKey();

  PdfEmbedData data;
  int documentOffset;
  bool readOnly = false;
  int _mounts = 0;

  /// Anchor position measured for a PDF without a stored top, until the
  /// editor writes it into the document.
  double? measuredTop;

  /// Top of the first page in the body stack, after keeping runs apart.
  /// Null until the run has a position.
  double? runTop;

  /// Height of all pages in this run, as reported by the page layer.
  double runHeight = 0;

  // Unlock and load state shared by the action chip and the page layer.
  String? password;
  bool requiresPassword = false;
  bool isUnlocked = false;
  int? actualPageCount;
  bool hasLoadProblem = false;
  int retryEpoch = 0;

  double? get preferredTop => data.top ?? measuredTop;

  double? get runBottom => runTop == null ? null : runTop! + runHeight;
}

/// Places PDF page runs behind the note body at their stored positions.
///
/// Anchors attach their run while mounted. Runs are keyed by attachment path,
/// so an anchor that Quill rebuilds or moves keeps its unlock state. When a
/// later run's stored top would overlap an earlier run (for example after the
/// note became wider and the pages taller), it is pushed just below it.
class PdfRunsController extends ChangeNotifier {
  static const double runGap = 12.0;

  final Map<String, PdfRun> _runs = <String, PdfRun>{};

  /// Called after a frame when a run without a stored top has been measured,
  /// so the editor can save that position into the document once.
  void Function(PdfRun run, double top)? onPlaceRun;

  /// Bottom of the lowest run in body stack coordinates, or 0.
  double contentBottom = 0;

  /// Runs sorted by where their pages start.
  List<PdfRun> get orderedRuns {
    final sorted = _runs.values.toList()
      ..sort((a, b) {
        final at = a.preferredTop ?? double.infinity;
        final bt = b.preferredTop ?? double.infinity;
        final byTop = at.compareTo(bt);
        return byTop != 0
            ? byTop
            : a.documentOffset.compareTo(b.documentOffset);
      });
    return sorted;
  }

  bool get isEmpty => _runs.isEmpty;

  bool get hasUnplacedRuns => _runs.values.any((r) => r.data.top == null);

  PdfRun attach({
    required PdfEmbedData data,
    required int documentOffset,
    required bool readOnly,
  }) {
    final run = _runs.putIfAbsent(
      data.path,
      () =>
          PdfRun(data: data, documentOffset: documentOffset)
            ..requiresPassword = data.isPasswordProtected,
    );
    run._mounts++;
    update(run, data: data, documentOffset: documentOffset, readOnly: readOnly);
    markChanged();
    return run;
  }

  void update(
    PdfRun run, {
    required PdfEmbedData data,
    required int documentOffset,
    required bool readOnly,
  }) {
    final changed =
        run.documentOffset != documentOffset ||
        run.data.top != data.top ||
        run.readOnly != readOnly;
    run
      ..data = data
      ..documentOffset = documentOffset
      ..readOnly = readOnly;
    if (data.top != null) run.measuredTop = null;
    if (changed) markChanged();
  }

  void detach(PdfRun run) {
    run._mounts--;
    if (run._mounts > 0) return;
    if (identical(_runs[run.data.path], run)) {
      _runs.remove(run.data.path);
    }
    markChanged();
  }

  /// Requests a relayout and repaint after a run changed (height, unlock,
  /// retry, load problem, attach or detach).
  void markChanged() => _notifyAfterFrame();

  bool _notifyScheduled = false;

  void _notifyAfterFrame() {
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (_disposed) return;
      relayout();
      notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Recomputes [PdfRun.runTop] for every run from its stored top. Returns
  /// true when a position or [contentBottom] changed.
  bool relayout() {
    var changed = false;
    double? previousBottom;
    for (final run in orderedRuns) {
      final preferred = run.preferredTop;
      if (preferred == null) {
        if (run.runTop != null) {
          run.runTop = null;
          changed = true;
        }
        continue;
      }
      final top = previousBottom == null
          ? preferred
          : math.max(preferred, previousBottom + runGap);
      if (run.runTop == null || (top - run.runTop!).abs() > 0.5) {
        run.runTop = top;
        changed = true;
      }
      previousBottom = top + run.runHeight;
    }
    final nextBottom = previousBottom ?? 0.0;
    if ((nextBottom - contentBottom).abs() > 0.5) {
      contentBottom = nextBottom;
      changed = true;
    }
    return changed;
  }

  /// Measures the anchors of runs that have no stored top, relative to
  /// [stackBox], and asks the editor to save those positions.
  bool measure(RenderBox stackBox) {
    if (!stackBox.attached || !stackBox.hasSize) return false;
    var measuredAny = false;
    for (final run in _runs.values) {
      if (run.data.top != null || run.measuredTop != null) continue;
      final box = run.anchorKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box
          .localToGlobal(Offset.zero, ancestor: stackBox)
          .dy
          .roundToDouble();
      final measured = math.max(0.0, top);
      run.measuredTop = measured;
      measuredAny = true;
      final place = onPlaceRun;
      if (place != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_disposed) place(run, measured);
        });
      }
    }
    final changed = relayout() || measuredAny;
    if (changed) notifyListeners();
    return changed;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _runs.clear();
    super.dispose();
  }
}

/// Calls [onLayout] after every layout of [child], so the editor can place
/// PDFs that arrived without a stored top.
class PdfLayoutObserver extends SingleChildRenderObjectWidget {
  const PdfLayoutObserver({super.key, required this.onLayout, super.child});

  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderPdfLayoutObserver(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPdfLayoutObserver renderObject,
  ) {
    renderObject.onLayout = onLayout;
  }
}

class RenderPdfLayoutObserver extends RenderProxyBox {
  RenderPdfLayoutObserver(this.onLayout);

  VoidCallback onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}
