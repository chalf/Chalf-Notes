import 'package:drift/drift.dart';

import '../domain/note.dart';
import '../domain/search_fold.dart';
import 'database/app_database.dart';
import 'note_json_codec.dart';

class NoteRepository {
  NoteRepository(this._db);

  final AppDatabase _db;

  /// Caches `(rawDraftJson, officialBodyDeltaJson, useDraftForDisplay)` per
  /// note ID so repeated queries on notes with drafts run in O(1) without
  /// re-decoding JSON, while immediately detecting corrupted drafts or
  /// unreadable official Deltas (BUG-36, BUG-45, PERF-7).
  final Map<String, (String, String, bool)> _draftValidityCache =
      <String, (String, String, bool)>{};

  Stream<List<Note>> watchAllNotes({
    NoteSortOrder sortOrder = NoteSortOrder.updatedDesc,
  }) {
    return watchNotes(sortOrder: sortOrder);
  }

  /// Watches notes ordered by [sortOrder], optionally filtered by [searchQuery]
  /// using SQLite `instr(plain_folded, :q) > 0` as a fast pre-filter followed
  /// by exact [SearchFold.hasMatchInNote] cluster-boundary verification on the
  /// effective content (valid draft if present, else official note) (R10, BUG-24, BUG-25).
  Stream<List<Note>> watchNotes({
    NoteSortOrder sortOrder = NoteSortOrder.updatedDesc,
    String searchQuery = '',
  }) {
    final query = _db.select(_db.notes)..orderBy(_orderTerms(sortOrder));
    final foldedQuery = SearchFold.foldQuery(searchQuery);
    if (foldedQuery.isNotEmpty) {
      // BUG-36: Include rows with non-null draft_json (normally 0–1 rows) so
      // _rowMatchesFoldedQuery can fall back to official content if a draft was
      // corrupted mid-session while plain_folded still holds the draft text.
      query.where(
        (t) =>
            FunctionCallExpression<int>('instr', [
              t.plainFolded,
              Variable.withString(foldedQuery),
            ]).isBiggerThanValue(0) |
            t.draftJson.isNotNull(),
      );
    }
    return query.watch().map((rows) {
      if (foldedQuery.isEmpty) {
        return rows.map(_mapRow).toList();
      }
      return <Note>[
        for (final row in rows)
          if (_rowMatchesFoldedQuery(row, searchQuery, foldedQuery))
            _mapRow(row),
      ];
    });
  }

  Future<List<Note>> searchNotes(
    String searchQuery, {
    NoteSortOrder sortOrder = NoteSortOrder.updatedDesc,
  }) async {
    final query = _db.select(_db.notes)..orderBy(_orderTerms(sortOrder));
    final foldedQuery = SearchFold.foldQuery(searchQuery);
    if (foldedQuery.isNotEmpty) {
      // BUG-36: Include rows with non-null draft_json (normally 0–1 rows) so
      // _rowMatchesFoldedQuery can fall back to official content if a draft was
      // corrupted mid-session while plain_folded still holds the draft text.
      query.where(
        (t) =>
            FunctionCallExpression<int>('instr', [
              t.plainFolded,
              Variable.withString(foldedQuery),
            ]).isBiggerThanValue(0) |
            t.draftJson.isNotNull(),
      );
    }
    final rows = await query.get();
    if (foldedQuery.isEmpty) {
      return rows.map(_mapRow).toList();
    }
    return <Note>[
      for (final row in rows)
        if (_rowMatchesFoldedQuery(row, searchQuery, foldedQuery)) _mapRow(row),
    ];
  }

  /// Rebuilds `plain_folded` for all stored notes using their effective
  /// content (valid draft if present, else official note) without altering
  /// timestamps or drafts (BUG-28).
  Future<int> rebuildSearchIndex() async {
    final rows = await _db.select(_db.notes).get();
    var updated = 0;
    await _db.batch((b) {
      for (final row in rows) {
        final note = _mapRow(row);
        final (effTitle, effBody) = _effectiveTitleAndBody(note);
        final rebuilt = SearchFold.foldForIndex(effTitle, effBody);
        if (rebuilt != row.plainFolded) {
          b.update(
            _db.notes,
            NotesCompanion(plainFolded: Value(rebuilt)),
            where: (t) => t.id.equals(row.id),
          );
          updated++;
        }
      }
    });
    return updated;
  }

  (String, String) _effectiveTitleAndBody(Note note) {
    return NoteJsonCodec.resolveDisplayedContent(
      officialTitle: note.title,
      officialBodyDeltaJson: note.bodyDeltaJson,
      rawDraftJson: note.draftJson,
    );
  }

  /// Fast O(1) cluster-boundary check directly on `row.plainFolded` without
  /// JSON-decoding `bodyDeltaJson` or re-folding the note body (PERF-6, PERF-7).
  /// Uses the exact same display-priority rule as `EditorScreen` (BUG-45):
  /// a draft is only used for search when BOTH the official Delta is readable
  /// AND `draftJson` is valid; otherwise search matches the official content.
  bool _rowMatchesFoldedQuery(
    NoteRow row,
    String rawQuery,
    String foldedQuery,
  ) {
    final rawDraft = row.draftJson;
    if (rawDraft != null) {
      bool useDraft;
      final cached = _draftValidityCache[row.id];
      if (cached != null &&
          cached.$1 == rawDraft &&
          cached.$2 == row.bodyDeltaJson) {
        useDraft = cached.$3;
      } else {
        final fromOpen = _db.initialValidatedDrafts[row.id];
        if (fromOpen != null &&
            fromOpen.$1 == rawDraft &&
            fromOpen.$2 == row.bodyDeltaJson) {
          useDraft = fromOpen.$3;
          _draftValidityCache[row.id] = fromOpen;
        } else {
          useDraft =
              NoteJsonCodec.tryDecodeDraft(rawDraft) != null &&
              NoteJsonCodec.tryParseDeltaJson(row.bodyDeltaJson) != null;
          _draftValidityCache[row.id] = (
            rawDraft,
            row.bodyDeltaJson,
            useDraft,
          );
        }
      }
      if (!useDraft) {
        return SearchFold.hasMatchInNote(
          title: row.title,
          bodyPlain: Note.extractSearchTextFromDeltaJson(row.bodyDeltaJson),
          query: rawQuery,
        );
      }
    }
    return SearchFold.hasClusterMatchInFoldedIndex(
      row.plainFolded,
      foldedQuery,
    );
  }

  /// Repairs `plain_folded` to match the official note content when a row is
  /// found to carry an invalid `draft_json`, without modifying `updated_at` or
  /// official note fields (BUG-36, BUG-37).
  Future<void> repairCorruptedDraftIndex(String id) async {
    final row = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.draftJson == null) return;
    if (NoteJsonCodec.tryDecodeDraft(row.draftJson) != null) return;

    final officialBody = Note.extractSearchTextFromDeltaJson(row.bodyDeltaJson);
    final rebuilt = SearchFold.foldForIndex(row.title, officialBody);
    if (rebuilt != row.plainFolded) {
      await (_db.update(_db.notes)..where((t) => t.id.equals(id))).write(
        NotesCompanion(plainFolded: Value(rebuilt)),
      );
    }
  }

  Future<List<Note>> getAllNotes({
    NoteSortOrder sortOrder = NoteSortOrder.updatedDesc,
  }) async {
    final query = _db.select(_db.notes)..orderBy(_orderTerms(sortOrder));
    final rows = await query.get();
    return rows.map(_mapRow).toList();
  }

  Future<Note?> getNoteById(String id) async {
    final row = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _mapRow(row);
  }

  Future<bool> noteExists(String id) async {
    final row = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row != null;
  }

  /// Returns the subset of [tokens] already recorded in SQLite
  /// `recovery_receipts` (BUG-73).
  Future<Set<String>> getConfirmedRecoveryTokens(
    Iterable<String> tokens,
  ) async {
    final list = tokens.where((t) => t.isNotEmpty).toSet().toList();
    if (list.isEmpty) return const <String>{};
    final placeholders = List<String>.filled(list.length, '?').join(', ');
    final rows = await _db
        .customSelect(
          'SELECT token FROM recovery_receipts WHERE token IN ($placeholders)',
          variables: list.map((t) => Variable<String>(t)).toList(),
        )
        .get();
    return rows.map((r) => r.read<String>('token')).toSet();
  }

  Future<void> _recordRecoveryReceipts(
    String noteId,
    Set<String> tokens,
  ) async {
    for (final token in tokens) {
      if (token.isEmpty) continue;
      await _db.customStatement(
        'INSERT OR IGNORE INTO recovery_receipts (token, note_id) VALUES (?, ?)',
        <Object?>[token, noteId],
      );
    }
  }

  /// Official save: persists full note content and clears any pending draft.
  /// Refuses to create a brand-new database record for an empty note, and
  /// refuses invalid Deltas or strokes (BUG-38).
  Future<bool> saveNote(Note note) {
    return saveNoteWithRecoveryReceipts(note, const <String>{});
  }

  /// Official save that atomically records [confirmedRecoveryTokens] inside
  /// `recovery_receipts` in the same SQLite transaction (BUG-73).
  Future<bool> saveNoteWithRecoveryReceipts(
    Note note,
    Set<String> confirmedRecoveryTokens,
  ) async {
    if (!NoteJsonCodec.isValidNoteForSave(note)) {
      return false;
    }
    final exists = await noteExists(note.id);
    if (!exists && note.isContentEmpty) {
      return false;
    }

    final plain = Note.extractSearchTextFromDeltaJson(note.bodyDeltaJson);
    final folded = NoteJsonCodec.foldPlainText(note.title, plain);
    final official = note.copyWith(plainFolded: folded, clearDraft: true);
    if (confirmedRecoveryTokens.isEmpty) {
      await _db.into(_db.notes).insertOnConflictUpdate(_toRow(official));
    } else {
      await _db.transaction(() async {
        await _db.into(_db.notes).insertOnConflictUpdate(_toRow(official));
        await _recordRecoveryReceipts(note.id, confirmedRecoveryTokens);
      });
    }
    _draftValidityCache.remove(note.id);
    _db.initialValidatedDrafts.remove(note.id);
    return true;
  }

  /// Undo deletion without promoting a draft or changing the sort order.
  /// Ensures `plainFolded` matches the effective content (valid draft or
  /// official note) so list search remains consistent (BUG-25, BUG-28).
  Future<void> restoreNote(Note note) async {
    _draftValidityCache.remove(note.id);
    _db.initialValidatedDrafts.remove(note.id);
    final (effTitle, effBody) = _effectiveTitleAndBody(note);
    final normalized = note.copyWith(
      plainFolded: SearchFold.foldForIndex(effTitle, effBody),
    );
    await _db.into(_db.notes).insert(_toRow(normalized));
  }

  NotesCompanion _toRow(Note note) {
    return NotesCompanion(
      id: Value(note.id),
      title: Value(note.title),
      bodyDeltaJson: Value(note.bodyDeltaJson),
      strokesJson: Value(NoteJsonCodec.encodeStrokes(note.strokes)),
      pageWidth: Value(note.pageWidth),
      plainFolded: Value(note.plainFolded),
      createdAt: Value(note.createdAt),
      updatedAt: Value(note.updatedAt),
      draftJson: Value(note.draftJson),
    );
  }

  /// 10-second auto-save draft: stores versioned draft JSON without creating a
  /// record for an empty new note.
  ///
  /// Validates [draft] through [NoteJsonCodec.tryEncodeValidatedDraft] BEFORE
  /// mutating SQLite, `plain_folded`, or `_draftValidityCache` so invalid
  /// inputs are cleanly rejected and cached vs uncached repositories never
  /// diverge (BUG-38).
  Future<bool> saveDraft({
    required Note baseNote,
    required NoteDraft draft,
  }) async {
    final encodedDraft = NoteJsonCodec.tryEncodeValidatedDraft(draft);
    if (encodedDraft == null) {
      return false;
    }

    final draftPlain = Note.extractSearchTextFromDeltaJson(draft.bodyDeltaJson);
    final isDraftEmpty =
        draft.title.trim().isEmpty &&
        draftPlain.trim().isEmpty &&
        !Note.hasEmbedsInDeltaJson(draft.bodyDeltaJson) &&
        draft.strokes.isEmpty;

    final existingRow = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(baseNote.id))).getSingleOrNull();
    final exists = existingRow != null;
    if (!exists && isDraftEmpty) {
      return false;
    }

    if (exists) {
      // BUG-25 & BUG-45: Index the exact content EditorScreen will display
      // (draft only when official Delta is readable; official text otherwise).
      final officialReadable =
          NoteJsonCodec.tryParseDeltaJson(existingRow.bodyDeltaJson) != null;
      final folded = officialReadable
          ? NoteJsonCodec.foldPlainText(draft.title, draftPlain)
          : NoteJsonCodec.foldPlainText(
              existingRow.title,
              Note.extractSearchTextFromDeltaJson(existingRow.bodyDeltaJson),
            );
      if (draft.confirmedRecoveryTokens.isEmpty) {
        await (_db.update(_db.notes)..where((t) => t.id.equals(baseNote.id)))
            .write(
              NotesCompanion(
                draftJson: Value(encodedDraft),
                plainFolded: Value(folded),
              ),
            );
      } else {
        await _db.transaction(() async {
          await (_db.update(_db.notes)..where((t) => t.id.equals(baseNote.id)))
              .write(
                NotesCompanion(
                  draftJson: Value(encodedDraft),
                  plainFolded: Value(folded),
                ),
              );
          await _recordRecoveryReceipts(
            baseNote.id,
            draft.confirmedRecoveryTokens,
          );
        });
      }
      final entry = (encodedDraft, existingRow.bodyDeltaJson, officialReadable);
      _draftValidityCache[baseNote.id] = entry;
      _db.initialValidatedDrafts[baseNote.id] = entry;
      return true;
    }

    // First auto-save of a new non-empty note: create the row with draftJson
    // so content is recoverable if the app is killed before official save.
    final folded = NoteJsonCodec.foldPlainText(draft.title, draftPlain);
    final newRow = NotesCompanion(
      id: Value(baseNote.id),
      title: Value(draft.title),
      bodyDeltaJson: Value(draft.bodyDeltaJson),
      strokesJson: Value(NoteJsonCodec.encodeStrokes(draft.strokes)),
      pageWidth: Value(draft.pageWidth),
      plainFolded: Value(folded),
      createdAt: Value(baseNote.createdAt),
      updatedAt: Value(draft.savedAt),
      draftJson: Value(encodedDraft),
    );
    if (draft.confirmedRecoveryTokens.isEmpty) {
      await _db.into(_db.notes).insert(newRow);
    } else {
      await _db.transaction(() async {
        await _db.into(_db.notes).insert(newRow);
        await _recordRecoveryReceipts(
          baseNote.id,
          draft.confirmedRecoveryTokens,
        );
      });
    }
    final entry = (encodedDraft, draft.bodyDeltaJson, true);
    _draftValidityCache[baseNote.id] = entry;
    _db.initialValidatedDrafts[baseNote.id] = entry;
    return true;
  }

  Future<int> deleteNote(String id) {
    _draftValidityCache.remove(id);
    _db.initialValidatedDrafts.remove(id);
    return (_db.delete(_db.notes)..where((t) => t.id.equals(id))).go();
  }

  List<OrderingTerm Function($NotesTable)> _orderTerms(NoteSortOrder order) {
    switch (order) {
      case NoteSortOrder.updatedDesc:
        return [(t) => OrderingTerm.desc(t.updatedAt)];
      case NoteSortOrder.updatedAsc:
        return [(t) => OrderingTerm.asc(t.updatedAt)];
      case NoteSortOrder.createdDesc:
        return [(t) => OrderingTerm.desc(t.createdAt)];
      case NoteSortOrder.titleAsc:
        return [
          (t) => OrderingTerm.asc(t.title),
          (t) => OrderingTerm.desc(t.updatedAt),
        ];
    }
  }

  Note _mapRow(NoteRow row) {
    return Note(
      id: row.id,
      title: row.title,
      bodyDeltaJson: row.bodyDeltaJson,
      strokes: NoteJsonCodec.decodeStrokes(row.strokesJson),
      pageWidth: row.pageWidth,
      plainFolded: row.plainFolded,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      draftJson: row.draftJson,
    );
  }
}
