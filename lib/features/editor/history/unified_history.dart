// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../../../domain/stroke.dart';

sealed class HistoryEntry {
  String get tag;
}

/// Stores only the local inverse [undoDelta] (not a full-document snapshot)
/// plus selection and pending [Style] anchors, so undo/redo applies O(change)
/// local patches and restores pending caret styles (e.g. empty heading bold).
class TextHistoryEntry extends HistoryEntry {
  TextHistoryEntry({
    required this.undoDelta,
    required this.beforeSelection,
    required this.afterSelection,
    required this.beforeToggledStyle,
    required this.afterToggledStyle,
  });

  Delta undoDelta;
  final TextSelection beforeSelection;
  TextSelection afterSelection;
  final Style beforeToggledStyle;
  Style afterToggledStyle;

  @override
  String get tag => 'T';
}

class InkAddHistoryEntry extends HistoryEntry {
  InkAddHistoryEntry({required this.stroke});

  final Stroke stroke;

  @override
  String get tag => 'I';
}

class InkBatchHistoryEntry extends HistoryEntry {
  InkBatchHistoryEntry({required this.before, required this.after});

  final List<Stroke> before;
  final List<Stroke> after;

  @override
  String get tag => 'I*';
}

/// Single unified undo/redo history for both [QuillController] text edits and
/// ink [Stroke] edits.
///
/// Performance & correctness properties:
/// - **PERF-1:** Stores only local inverted [Delta]s and applies local
///   `document.compose()` patches on undo/redo (no full-document snapshots).
/// - **PERF-2:** Cursor/selection changes perform O(1) work with zero Delta
///   copies and zero JSON serialization.
/// - **BUG-8:** Rapid typing merges within [mergeIntervalMs] only when edits
///   are contiguous in position.
/// - **BUG-11:** Cancelling edits within the merge window (e.g. insert X then
///   delete X) collapse to a no-op Delta and drop the empty undo entry instead
///   of leaving a broken step on the stack.
/// - **BUG-12:** Restores `quillController.toggledStyle` on undo/redo so empty
///   headings and pending styles stay synchronized with the toolbar.
class UnifiedHistory extends ChangeNotifier {
  UnifiedHistory({
    required this.quillController,
    List<Stroke> initialStrokes = const <Stroke>[],
    this.mergeIntervalMs = 400,
    this.maxStack = 200,
    this.onDocumentMutated,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _strokes.addAll(initialStrokes);
    quillController.document.history
      ..clear()
      ..ignoreChange = false
      ..lastRecorded = 0;

    _lastSelection = quillController.selection;
    _lastToggledStyle = quillController.toggledStyle;
    quillController.addListener(_onControllerChanged);
    _changesSub = quillController.document.changes.listen((_) {
      _drainPendingDocumentChanges();
    });
  }

  final QuillController quillController;
  final int mergeIntervalMs;
  final int maxStack;

  /// Fired whenever the document actually mutates (including undo/redo),
  /// allowing the editor to mark dirty without serializing JSON on cursor moves.
  final VoidCallback? onDocumentMutated;
  final DateTime Function() _clock;

  final List<Stroke> _strokes = <Stroke>[];
  int _strokesRevision = 0;

  final List<HistoryEntry> _undoStack = <HistoryEntry>[];
  final List<HistoryEntry> _redoStack = <HistoryEntry>[];

  late final StreamSubscription<DocChange> _changesSub;
  late TextSelection _lastSelection;
  late Style _lastToggledStyle;

  bool _applyingFromHistory = false;
  bool _forceNewGroup = true;
  bool _selectionMovedSinceLastEdit = false;
  int _groupDepth = 0;
  bool _groupHasEntry = false;
  int _lastTextRecordedMs = 0;
  int? _lastEditOffset;

  List<Stroke> get strokes => List<Stroke>.unmodifiable(_strokes);

  /// Live read-only view of the strokes, without copying (for painting and
  /// hit testing on every pointer move).
  List<Stroke> get strokesView => UnmodifiableListView<Stroke>(_strokes);
  int get strokesRevision => _strokesRevision;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;
  int get undoLength => _undoStack.length;
  int get redoLength => _redoStack.length;

  List<String> get undoTags => _undoStack.map((e) => e.tag).toList();
  List<String> get redoTags => _redoStack.map((e) => e.tag).toList();

  void beginTextGroup() {
    _drainPendingDocumentChanges();
    if (_groupDepth == 0) {
      _forceNewGroup = true;
      _groupHasEntry = false;
      _lastToggledStyle = quillController.toggledStyle;
    }
    _groupDepth++;
  }

  void endTextGroup() {
    _drainPendingDocumentChanges();
    if (_groupDepth > 0) {
      _groupDepth--;
      if (_groupDepth == 0) {
        // Capture the final selection and toggledStyle at the end of the group
        // (e.g. TapToType updating selection after compose, BUG-20; or empty
        // heading preset setting pending bold, BUG-12).
        if (_groupHasEntry &&
            _undoStack.isNotEmpty &&
            _undoStack.last is TextHistoryEntry) {
          final entry = _undoStack.last as TextHistoryEntry;
          entry.afterSelection = quillController.selection;
          entry.afterToggledStyle = quillController.toggledStyle;
        }
        _lastSelection = quillController.selection;
        _lastEditOffset = _lastSelection.extentOffset;
        _lastToggledStyle = quillController.toggledStyle;
        _forceNewGroup = true;
        _groupHasEntry = false;
      }
    }
  }

  T runTextGroup<T>(T Function() action) {
    beginTextGroup();
    try {
      return action();
    } finally {
      endTextGroup();
    }
  }

  void breakTextMerge() {
    _forceNewGroup = true;
  }

  void _onControllerChanged() {
    if (_applyingFromHistory) return;

    final quillUndo = quillController.document.history.stack.undo;
    if (quillUndo.isEmpty) {
      // Pure selection or toggledStyle change: O(1), zero Delta copies.
      final currentSelection = quillController.selection;
      if (currentSelection != _lastSelection) {
        _selectionMovedSinceLastEdit = true;
        _lastSelection = currentSelection;
      }
      _lastToggledStyle = quillController.toggledStyle;
      return;
    }

    _drainPendingDocumentChanges();
  }

  void _drainPendingDocumentChanges() {
    if (_applyingFromHistory) return;

    final quillHistory = quillController.document.history;
    final pending = quillHistory.stack.undo;
    if (pending.isEmpty) return;

    final drained = List<Delta>.from(pending);
    pending.clear();
    quillHistory.stack.redo.clear();
    quillHistory.lastRecorded = 0;

    final currentSelection = quillController.selection;
    final currentToggled = quillController.toggledStyle;
    final nowMs = _clock().millisecondsSinceEpoch;
    final inGroup = _groupDepth > 0;

    var combinedUndo = drained.first;
    for (var i = 1; i < drained.length; i++) {
      combinedUndo = drained[i].compose(combinedUndo);
    }
    if (_isNoOpDelta(combinedUndo)) {
      _lastSelection = currentSelection;
      _lastToggledStyle = currentToggled;
      return;
    }

    _redoStack.clear();

    final editOffset = _leadingRetainOffset(combinedUndo);
    final isContiguous =
        !_selectionMovedSinceLastEdit &&
        _isContiguousEdit(editOffset, currentSelection);

    final canMergeWithTop =
        _undoStack.isNotEmpty &&
        _undoStack.last is TextHistoryEntry &&
        ((inGroup && _groupHasEntry) ||
            (!inGroup &&
                !_forceNewGroup &&
                isContiguous &&
                (nowMs - _lastTextRecordedMs) <= mergeIntervalMs));

    var droppedEmpty = false;
    if (canMergeWithTop) {
      final top = _undoStack.last as TextHistoryEntry;
      final merged = combinedUndo.compose(top.undoDelta);
      if (_isNoOpDelta(merged)) {
        // BUG-11: Edits cancelled each other out -> drop empty undo entry.
        _undoStack.removeLast();
        _forceNewGroup = true;
        _groupHasEntry = false;
        droppedEmpty = true;
      } else {
        top.undoDelta = merged;
        top.afterSelection = currentSelection;
        top.afterToggledStyle = currentToggled;
      }
    } else {
      _pushUndo(
        TextHistoryEntry(
          undoDelta: combinedUndo,
          beforeSelection: _lastSelection,
          afterSelection: currentSelection,
          beforeToggledStyle: _lastToggledStyle,
          afterToggledStyle: currentToggled,
        ),
      );
      if (inGroup) {
        _groupHasEntry = true;
      }
    }

    _lastSelection = currentSelection;
    _lastToggledStyle = currentToggled;
    _lastEditOffset = currentSelection.extentOffset;
    _lastTextRecordedMs = nowMs;
    _selectionMovedSinceLastEdit = false;
    if (!inGroup && !droppedEmpty) {
      _forceNewGroup = false;
    }
    onDocumentMutated?.call();
    notifyListeners();
  }

  static bool _isNoOpDelta(Delta delta) {
    if (delta.isEmpty) return true;
    for (final op in delta.toList()) {
      if (!op.isRetain || op.attributes != null) {
        return false;
      }
    }
    return true;
  }

  static int _leadingRetainOffset(Delta delta) {
    final ops = delta.toList();
    if (ops.isEmpty) return 0;
    final first = ops.first;
    if (first.isRetain && first.attributes == null) {
      return first.length ?? 0;
    }
    return 0;
  }

  bool _isContiguousEdit(int editOffset, TextSelection currentSelection) {
    final prev = _lastEditOffset;
    if (prev == null) return false;
    final diff = (editOffset - prev).abs();
    return diff <= 1 ||
        (editOffset <= prev && currentSelection.extentOffset >= editOffset);
  }

  /// Applies a length-preserving [delta] (for example rewriting an embed's
  /// payload in place) without creating an undo step and without marking the
  /// document as edited by the user. Existing undo entries stay valid because
  /// no offset moves.
  void composeUnrecorded(Delta delta) {
    _drainPendingDocumentChanges();
    final quillHistory = quillController.document.history;
    _applyingFromHistory = true;
    quillHistory.ignoreChange = true;
    try {
      quillController.document.compose(delta, ChangeSource.local);
      quillController.updateSelection(
        quillController.selection,
        ChangeSource.local,
      );
      _lastSelection = quillController.selection;
    } finally {
      quillHistory.ignoreChange = false;
      quillHistory.lastRecorded = 0;
      _applyingFromHistory = false;
    }
  }

  void commitStroke(Stroke stroke) {
    _drainPendingDocumentChanges();
    _strokes.add(stroke);
    _strokesRevision++;
    _redoStack.clear();
    _pushUndo(InkAddHistoryEntry(stroke: stroke));
    _forceNewGroup = true;
    _selectionMovedSinceLastEdit = false;
    onDocumentMutated?.call();
    notifyListeners();
  }

  /// Removes the strokes with [ids] as one undo step (one eraser gesture).
  void removeStrokes(Set<String> ids) {
    if (ids.isEmpty || !_strokes.any((s) => ids.contains(s.id))) return;
    replaceAllStrokes(_strokes.where((s) => !ids.contains(s.id)).toList());
  }

  void replaceAllStrokes(List<Stroke> nextStrokes) {
    _drainPendingDocumentChanges();
    final before = List<Stroke>.from(_strokes);
    final after = List<Stroke>.from(nextStrokes);
    _strokes
      ..clear()
      ..addAll(after);
    _strokesRevision++;
    _redoStack.clear();
    _pushUndo(InkBatchHistoryEntry(before: before, after: after));
    _forceNewGroup = true;
    _selectionMovedSinceLastEdit = false;
    onDocumentMutated?.call();
    notifyListeners();
  }

  void undo() {
    _drainPendingDocumentChanges();
    if (_undoStack.isEmpty) return;
    final entry = _undoStack.removeLast();
    _forceNewGroup = true;
    _selectionMovedSinceLastEdit = false;

    switch (entry) {
      case TextHistoryEntry():
        final redoDelta = _applyLocalTextDelta(
          entry.undoDelta,
          entry.beforeSelection,
          entry.beforeToggledStyle,
        );
        if (!_isNoOpDelta(redoDelta)) {
          _redoStack.add(
            TextHistoryEntry(
              undoDelta: redoDelta,
              beforeSelection: entry.beforeSelection,
              afterSelection: entry.afterSelection,
              beforeToggledStyle: entry.beforeToggledStyle,
              afterToggledStyle: entry.afterToggledStyle,
            ),
          );
        }
      case InkAddHistoryEntry():
        final idx = _strokes.lastIndexWhere((s) => s.id == entry.stroke.id);
        if (idx >= 0) {
          _strokes.removeAt(idx);
          _strokesRevision++;
        }
        _redoStack.add(entry);
      case InkBatchHistoryEntry():
        _strokes
          ..clear()
          ..addAll(entry.before);
        _strokesRevision++;
        _redoStack.add(entry);
    }
    onDocumentMutated?.call();
    notifyListeners();
  }

  void redo() {
    _drainPendingDocumentChanges();
    if (_redoStack.isEmpty) return;
    final entry = _redoStack.removeLast();
    _forceNewGroup = true;
    _selectionMovedSinceLastEdit = false;

    switch (entry) {
      case TextHistoryEntry():
        final undoDelta = _applyLocalTextDelta(
          entry.undoDelta,
          entry.afterSelection,
          entry.afterToggledStyle,
        );
        if (!_isNoOpDelta(undoDelta)) {
          _undoStack.add(
            TextHistoryEntry(
              undoDelta: undoDelta,
              beforeSelection: entry.beforeSelection,
              afterSelection: entry.afterSelection,
              beforeToggledStyle: entry.beforeToggledStyle,
              afterToggledStyle: entry.afterToggledStyle,
            ),
          );
        }
      case InkAddHistoryEntry():
        _strokes.add(entry.stroke);
        _strokesRevision++;
        _undoStack.add(entry);
      case InkBatchHistoryEntry():
        _strokes
          ..clear()
          ..addAll(entry.after);
        _strokesRevision++;
        _undoStack.add(entry);
    }
    onDocumentMutated?.call();
    notifyListeners();
  }

  Delta _applyLocalTextDelta(
    Delta delta,
    TextSelection targetSelection,
    Style targetToggledStyle,
  ) {
    if (_isNoOpDelta(delta)) return Delta();
    final quillHistory = quillController.document.history;
    _applyingFromHistory = true;
    quillHistory.ignoreChange = true;
    try {
      final base = quillController.document.toDelta();
      final inverse = delta.invert(base);
      quillController.document.compose(delta, ChangeSource.local);

      final maxOffset = (quillController.document.length - 1).clamp(0, 1 << 30);
      final clampedSelection = TextSelection(
        baseOffset: targetSelection.baseOffset.clamp(0, maxOffset),
        extentOffset: targetSelection.extentOffset.clamp(0, maxOffset),
      );
      quillController.updateSelection(clampedSelection, ChangeSource.local);
      quillController.forceToggledStyle(targetToggledStyle);
      _lastSelection = quillController.selection;
      _lastToggledStyle = quillController.toggledStyle;
      _lastEditOffset = _lastSelection.extentOffset;
      return inverse;
    } finally {
      quillHistory.ignoreChange = false;
      quillHistory.lastRecorded = 0;
      _applyingFromHistory = false;
    }
  }

  void _pushUndo(HistoryEntry entry) {
    _undoStack.add(entry);
    if (_undoStack.length > maxStack) {
      _undoStack.removeAt(0);
    }
  }

  @override
  void dispose() {
    _changesSub.cancel();
    quillController.removeListener(_onControllerChanged);
    super.dispose();
  }
}
