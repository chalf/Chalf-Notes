import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../../domain/note.dart';
import '../../domain/search_fold.dart';
import '../note_json_codec.dart';

part 'app_database.g.dart';

@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get bodyDeltaJson => text().named('body_delta_json')();
  TextColumn get strokesJson =>
      text().named('strokes_json').withDefault(const Constant('[]'))();
  RealColumn get pageWidth =>
      real().named('page_width').withDefault(const Constant(1000.0))();
  TextColumn get plainFolded =>
      text().named('plain_folded').withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().named('created_at')();
  DateTimeColumn get updatedAt => dateTime().named('updated_at')();
  TextColumn get draftJson => text().named('draft_json').nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [Notes])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? _openConnection());

  /// Stores `(rawDraftJson, officialBodyDeltaJson, useDraftForDisplay)`
  /// outcomes computed during `beforeOpen` so [NoteRepository] can reuse them
  /// in O(1) without re-decoding drafts on cold start (BUG-45, PERF-7).
  final Map<String, (String, String, bool)> initialValidatedDrafts =
      <String, (String, String, bool)>{};

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 4) {
        // BUG-28, BUG-35, BUG-53 & BUG-60: Rebuild plain_folded using canonical
        // cell-bounded search text for all pre-v4 notes (both official and
        // valid drafts) while preserving updated_at, created_at, and draft_json.
        await _rebuildSearchIndexes(onlyWithDraft: false);
      }
    },
    beforeOpen: (details) async {
      // BUG-73: Atomic recovery receipt store so official notes, new notes,
      // and drafts share one idempotent confirmation ledger across sessions.
      await customStatement(
        'CREATE TABLE IF NOT EXISTS recovery_receipts ('
        'token TEXT PRIMARY KEY, '
        'note_id TEXT NOT NULL'
        ')',
      );
      // BUG-36: Repair plain_folded for any row carrying a corrupted draft_json
      // (typically 0 rows in normal operation) so official content stays indexed.
      await _rebuildSearchIndexes(onlyWithDraft: true);
    },
  );

  Future<void> _rebuildSearchIndexes({required bool onlyWithDraft}) async {
    final query = select(notes);
    if (onlyWithDraft) {
      query.where((t) => t.draftJson.isNotNull());
    }
    final rows = await query.get();
    if (rows.isEmpty) return;

    await batch((b) {
      for (final row in rows) {
        final rawDraft = row.draftJson;
        final officialReadable =
            NoteJsonCodec.tryParseDeltaJson(row.bodyDeltaJson) != null;
        final draft = NoteJsonCodec.tryDecodeDraft(rawDraft);
        final useDraft = officialReadable && draft != null;
        if (rawDraft != null) {
          initialValidatedDrafts[row.id] = (
            rawDraft,
            row.bodyDeltaJson,
            useDraft,
          );
        }
        if (onlyWithDraft && useDraft) {
          continue;
        }
        final effectiveTitle = useDraft ? draft.title : row.title;
        final effectiveBody = useDraft
            ? Note.extractSearchTextFromDeltaJson(draft.bodyDeltaJson)
            : Note.extractSearchTextFromDeltaJson(row.bodyDeltaJson);
        final rebuilt = SearchFold.foldForIndex(
          effectiveTitle,
          effectiveBody,
        );
        if (rebuilt != row.plainFolded) {
          b.update(
            notes,
            NotesCompanion(plainFolded: Value(rebuilt)),
            where: (t) => t.id.equals(row.id),
          );
        }
      }
    });
  }

  static QueryExecutor _openConnection() {
    return driftDatabase(name: 'chalf_notes');
  }
}
