import 'package:drift/drift.dart';

import '../domain/note.dart';
import 'database/app_database.dart';
import 'note_json_codec.dart';

class NoteRepository {
  NoteRepository(this._db);

  final AppDatabase _db;

  Stream<List<Note>> watchAllNotes({
    NoteSortOrder sortOrder = NoteSortOrder.updatedDesc,
  }) {
    final query = _db.select(_db.notes)..orderBy(_orderTerms(sortOrder));
    return query.watch().map((rows) => rows.map(_mapRow).toList());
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

  /// Official save: persists full note content and clears any pending draft.
  /// Refuses to create a brand-new database record for an empty note.
  Future<bool> saveNote(Note note) async {
    final exists = await noteExists(note.id);
    if (!exists && note.isContentEmpty) {
      return false;
    }

    final plain = note.bodyPlainText;
    final folded = NoteJsonCodec.foldPlainText(note.title, plain);
    final official = note.copyWith(plainFolded: folded, clearDraft: true);
    await _db.into(_db.notes).insertOnConflictUpdate(_toRow(official));
    return true;
  }

  /// Undo deletion without promoting a draft or changing the sort order.
  Future<void> restoreNote(Note note) async {
    await _db.into(_db.notes).insert(_toRow(note));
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
  Future<bool> saveDraft({
    required Note baseNote,
    required NoteDraft draft,
  }) async {
    final draftPlain = Note.extractPlainTextFromDeltaJson(draft.bodyDeltaJson);
    final isDraftEmpty =
        draft.title.trim().isEmpty &&
        draftPlain.trim().isEmpty &&
        draft.strokes.isEmpty;

    final exists = await noteExists(baseNote.id);
    if (!exists && isDraftEmpty) {
      return false;
    }

    final encodedDraft = NoteJsonCodec.encodeDraft(draft);
    if (exists) {
      await (_db.update(_db.notes)..where((t) => t.id.equals(baseNote.id)))
          .write(NotesCompanion(draftJson: Value(encodedDraft)));
      return true;
    }

    // First auto-save of a new non-empty note: create the row with draftJson
    // so content is recoverable if the app is killed before official save.
    final folded = NoteJsonCodec.foldPlainText(draft.title, draftPlain);
    await _db
        .into(_db.notes)
        .insert(
          NotesCompanion(
            id: Value(baseNote.id),
            title: Value(draft.title),
            bodyDeltaJson: Value(draft.bodyDeltaJson),
            strokesJson: Value(NoteJsonCodec.encodeStrokes(draft.strokes)),
            pageWidth: Value(draft.pageWidth),
            plainFolded: Value(folded),
            createdAt: Value(baseNote.createdAt),
            updatedAt: Value(draft.savedAt),
            draftJson: Value(encodedDraft),
          ),
        );
    return true;
  }

  Future<int> deleteNote(String id) {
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
