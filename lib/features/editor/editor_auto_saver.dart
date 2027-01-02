import 'dart:async';

import '../../data/note_json_codec.dart';
import '../../data/note_repository.dart';
import '../../domain/note.dart';

enum SaveStatus { idle, dirty, draftSaved, saved }

/// Detailed outcome of [EditorAutoSaver.saveOfficialWithOutcome] so callers
/// can distinguish a clean/no-op or empty-discard exit from a real persistence
/// failure and keep the editor open on failure (BUG-41).
enum OfficialSaveOutcome {
  saved,
  noChanges,
  discardedEmpty,
  blocked,
  failed,
}

enum _DeleteState { none, deleting, deleted }

typedef NoteSnapshotBuilder = Note Function(DateTime now);

/// Manages draft and official saves.
/// - 10 seconds after the last edit: writes a versioned draft (`draft_json`).
/// - On leaving the editor or `AppLifecycleState.paused`: performs an official
///   save and clears `draft_json`.
/// - Empty new notes are never persisted.
class EditorAutoSaver {
  EditorAutoSaver({
    required this.repository,
    required this._isNewNote,
    required this.buildSnapshot,
    this.draftDelay = const Duration(seconds: 10),
    this.onStatusChanged,
    this.readConfirmedRecoveryTokens,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final NoteRepository repository;
  final NoteSnapshotBuilder buildSnapshot;
  final Duration draftDelay;
  final void Function(SaveStatus status)? onStatusChanged;
  final Set<String> Function()? readConfirmedRecoveryTokens;
  final DateTime Function() _clock;

  Timer? _draftTimer;
  bool _isNewNote;
  int _revision = 0;
  bool _isDirty = false;
  bool _hasPendingDraft = false;
  _DeleteState _deleteState = _DeleteState.none;
  bool _isDisposed = false;
  SaveStatus _status = SaveStatus.idle;
  Future<void>? _inFlight;

  SaveStatus get status => _status;
  bool get isDirty => _isDirty;
  bool get isDeleting => _deleteState == _DeleteState.deleting;
  bool get isDeleted => _deleteState == _DeleteState.deleted;
  bool get _blocksSaves => _isDisposed || _deleteState != _DeleteState.none;

  void _setStatus(SaveStatus next) {
    if (_status == next) return;
    _status = next;
    onStatusChanged?.call(next);
  }

  /// Marks the note as modified and resets the 10-second draft auto-save timer.
  void markDirty() {
    if (_blocksSaves) return;
    _revision++;
    _isDirty = true;
    _setStatus(SaveStatus.dirty);
    if (!_timerLocked) _scheduleDraftTimer();
  }

  bool _timerLocked = false;

  /// Holds the draft timer while a finger or pen is on the page, so a draft
  /// is never written in the middle of a stroke.
  void lockDraftTimer() {
    _timerLocked = true;
    _draftTimer?.cancel();
    _draftTimer = null;
  }

  /// Releases [lockDraftTimer] and, if there are unsaved edits, writes the
  /// draft 10 seconds later.
  void unlockDraftTimer() {
    if (!_timerLocked) return;
    _timerLocked = false;
    if (_isDirty && !_blocksSaves) _scheduleDraftTimer();
  }

  void _scheduleDraftTimer() {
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

  /// Cancels any pending debounce timer and persists the current draft
  /// immediately. Returns `true` only when SQLite confirmed the write (BUG-67).
  /// Re-arms the draft timer if persistence fails while the note is still dirty.
  Future<bool> flushDraftNow() async {
    cancelTimer();
    final saved = await saveDraft();
    if (!saved && _isDirty && !_blocksSaves) {
      _scheduleDraftTimer();
    }
    return saved;
  }

  /// Persists an explicit candidate [snapshot] as a draft BEFORE committing
  /// unconfirmed edits into the live editor (BUG-71, BUG-73, BUG-74).
  ///
  /// Returns `true` only when SQLite confirmed the write. On any failure
  /// (returning `false` OR throwing an exception), leaves `_isDirty` untouched
  /// and re-arms the 10-second draft timer when the editor still has unsaved
  /// changes so user text edits are never lost.
  Future<bool> flushDraftSnapshotNow(
    Note snapshot, {
    Set<String> confirmedRecoveryTokens = const <String>{},
  }) async {
    cancelTimer();
    while (_inFlight != null) {
      await _inFlight;
    }
    if (_blocksSaves) return false;
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final now = _clock();
      final draft = NoteDraft(
        title: snapshot.title,
        bodyDeltaJson: snapshot.bodyDeltaJson,
        strokes: snapshot.strokes,
        pageWidth: snapshot.pageWidth,
        savedAt: now,
        confirmedRecoveryTokens: confirmedRecoveryTokens,
      );
      var saved = false;
      try {
        saved = await repository.saveDraft(
          baseNote: snapshot,
          draft: draft,
        );
      } catch (_) {
        saved = false;
      }
      if (saved) {
        _hasPendingDraft = true;
        if (!_isDisposed) {
          _setStatus(SaveStatus.draftSaved);
        }
      } else if (_isDirty && !_blocksSaves) {
        _scheduleDraftTimer();
      }
      return saved;
    } finally {
      completer.complete();
      if (_inFlight == completer.future) {
        _inFlight = null;
      }
    }
  }

  Future<bool> saveDraft() async {
    while (_inFlight != null) {
      await _inFlight;
    }
    if (_blocksSaves || !_isDirty) return false;
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final revision = _revision;
      final now = _clock();
      final snapshot = buildSnapshot(now);
      final draft = NoteDraft(
        title: snapshot.title,
        bodyDeltaJson: snapshot.bodyDeltaJson,
        strokes: snapshot.strokes,
        pageWidth: snapshot.pageWidth,
        savedAt: now,
        confirmedRecoveryTokens:
            readConfirmedRecoveryTokens?.call() ?? const <String>{},
      );
      final bool saved;
      try {
        saved = await repository.saveDraft(
          baseNote: snapshot,
          draft: draft,
        );
      } catch (_) {
        return false;
      }
      if (saved) {
        _hasPendingDraft = true;
        if (!_isDisposed && revision == _revision) {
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
    return await saveOfficialWithOutcome() == OfficialSaveOutcome.saved;
  }

  Future<OfficialSaveOutcome> saveOfficialWithOutcome() async {
    _draftTimer?.cancel();
    _draftTimer = null;

    while (_inFlight != null) {
      await _inFlight;
    }
    if (_blocksSaves) {
      return OfficialSaveOutcome.blocked;
    }
    if (!_isDirty && !_hasPendingDraft) {
      return OfficialSaveOutcome.noChanges;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final revision = _revision;
      final now = _clock();
      final snapshot = buildSnapshot(now);
      // The first draft may already have created a row for this session.
      final discard = _isNewNote && snapshot.isContentEmpty;
      if (discard) {
        if (_hasPendingDraft) {
          try {
            await repository.deleteNote(snapshot.id);
          } catch (_) {
            return OfficialSaveOutcome.failed;
          }
        }
      } else {
        bool persisted;
        try {
          persisted = await repository.saveNote(snapshot);
        } catch (_) {
          persisted = false;
        }
        if (!persisted) {
          return OfficialSaveOutcome.failed;
        }
        _isNewNote = false;
      }
      _hasPendingDraft = false;
      // A later edit already scheduled its own draft via markDirty().
      if (revision == _revision) {
        _isDirty = false;
        if (!_isDisposed) {
          _setStatus(discard ? SaveStatus.idle : SaveStatus.saved);
        }
      }
      return discard
          ? OfficialSaveOutcome.discardedEmpty
          : OfficialSaveOutcome.saved;
    } finally {
      completer.complete();
      if (_inFlight == completer.future) {
        _inFlight = null;
      }
    }
  }

  /// Serializes note deletion with any in-flight draft/official save (BUG-16)
  /// and captures any unsaved live edits as a draft on the returned [Note] so
  /// Undo (`restoreNote`) preserves the exact pre-delete state (BUG-15).
  ///
  /// If reading or deleting fails and the row still exists in DB (BUG-17),
  /// restores normal saving state and re-arms the draft timer before rethrowing.
  Future<Note?> deleteNote(String noteId) async {
    if (_deleteState != _DeleteState.none) return null;
    _deleteState = _DeleteState.deleting;
    cancelTimer();

    // Capture live editor content synchronously before any async gap.
    final now = _clock();
    final liveSnapshot = buildSnapshot(now);
    final hadUnsavedEdits = _isDirty;

    while (_inFlight != null) {
      await _inFlight;
    }

    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      final stored = await repository.getNoteById(noteId);
      await repository.deleteNote(noteId);
      _deleteState = _DeleteState.deleted;
      _isDirty = false;
      _hasPendingDraft = false;

      if (stored == null) return null;
      if (!hadUnsavedEdits) return stored;

      final liveDraft = NoteDraft(
        title: liveSnapshot.title,
        bodyDeltaJson: liveSnapshot.bodyDeltaJson,
        strokes: liveSnapshot.strokes,
        pageWidth: liveSnapshot.pageWidth,
        savedAt: now,
      );
      return stored.copyWith(draftJson: NoteJsonCodec.encodeDraft(liveDraft));
    } catch (_) {
      var stillExists = true;
      try {
        stillExists = await repository.noteExists(noteId);
      } catch (_) {
        stillExists = true;
      }

      if (stillExists) {
        _deleteState = _DeleteState.none;
        if (hadUnsavedEdits && !_isDisposed) {
          _isDirty = true;
          _setStatus(SaveStatus.dirty);
          _scheduleDraftTimer();
        }
      } else {
        _deleteState = _DeleteState.deleted;
        _isDirty = false;
        _hasPendingDraft = false;
      }
      rethrow;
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
