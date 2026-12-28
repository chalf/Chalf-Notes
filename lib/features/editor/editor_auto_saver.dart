import 'dart:async';

import '../../data/note_repository.dart';
import '../../domain/note.dart';

enum SaveStatus {
  idle,
  dirty,
  draftSaved,
  saved,
}

typedef NoteSnapshotBuilder = Note Function(DateTime now);

/// Manages the two-tier save lifecycle modeled after Samsung Notes:
/// - 10 seconds after the last edit: writes a versioned draft (`draft_json`).
/// - On leaving the editor or `AppLifecycleState.paused`: performs an official
///   save and clears `draft_json`.
/// - Empty new notes are never persisted.
class EditorAutoSaver {
  EditorAutoSaver({
    required this.repository,
    required this.buildSnapshot,
    this.draftDelay = const Duration(seconds: 10),
    this.onStatusChanged,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final NoteRepository repository;
  final NoteSnapshotBuilder buildSnapshot;
  final Duration draftDelay;
  final void Function(SaveStatus status)? onStatusChanged;
  final DateTime Function() _clock;

  Timer? _draftTimer;
  bool _isDirty = false;
  bool _hasPendingDraft = false;
  bool _isDisposed = false;
  SaveStatus _status = SaveStatus.idle;
  Future<void>? _inFlight;

  SaveStatus get status => _status;
  bool get isDirty => _isDirty;

  void _setStatus(SaveStatus next) {
    if (_status == next) return;
    _status = next;
    onStatusChanged?.call(next);
  }

  /// Marks the note as modified and resets the 10-second draft auto-save timer.
  void markDirty() {
    if (_isDisposed) return;
    _isDirty = true;
    _setStatus(SaveStatus.dirty);
    _draftTimer?.cancel();
    _draftTimer = Timer(draftDelay, () {
      saveDraft();
    });
  }

  /// Marks that the editor recovered an existing draft so leaving without new
  /// edits still promotes the draft to an official save.
  void markRecoveredDraft() {
    _hasPendingDraft = true;
    _setStatus(SaveStatus.draftSaved);
  }

  Future<bool> saveDraft() async {
    if (_isDisposed || !_isDirty) return false;
    final previous = _inFlight;
    if (previous != null) {
      await previous;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final now = _clock();
      final snapshot = buildSnapshot(now);
      final draft = NoteDraft(
        title: snapshot.title,
        bodyDeltaJson: snapshot.bodyDeltaJson,
        strokes: snapshot.strokes,
        pageWidth: snapshot.pageWidth,
        savedAt: now,
      );
      final saved = await repository.saveDraft(
        baseNote: snapshot,
        draft: draft,
      );
      if (saved) {
        _hasPendingDraft = true;
        if (!_isDisposed) {
          _setStatus(SaveStatus.draftSaved);
        }
      }
      return saved;
    } finally {
      completer.complete();
      if (_inFlight == completer.future) {
        _inFlight = null;
      }
    }
  }

  Future<bool> saveOfficial() async {
    _draftTimer?.cancel();
    _draftTimer = null;
    if (!_isDirty && !_hasPendingDraft) return false;

    final previous = _inFlight;
    if (previous != null) {
      await previous;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final now = _clock();
      final snapshot = buildSnapshot(now);
      final saved = await repository.saveNote(snapshot);
      _isDirty = false;
      _hasPendingDraft = false;
      if (saved && !_isDisposed) {
        _setStatus(SaveStatus.saved);
      }
      return saved;
    } finally {
      completer.complete();
      if (_inFlight == completer.future) {
        _inFlight = null;
      }
    }
  }

  void cancelTimer() {
    _draftTimer?.cancel();
    _draftTimer = null;
  }

  void dispose() {
    _isDisposed = true;
    cancelTimer();
  }
}
