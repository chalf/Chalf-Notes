// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/search_fold.dart';
import 'package:chalf_notes/features/editor/editor_screen.dart';
import 'package:chalf_notes/features/editor/search/note_search_controller.dart';
import 'package:chalf_notes/features/editor/search/search_highlight_layer.dart';
import 'package:chalf_notes/features/editor/toolbar_bottom/bottom_format_bar.dart';
import 'package:chalf_notes/features/note_list/note_list_screen.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

Note _makeNote({
  required String id,
  required String title,
  required String bodyText,
  DateTime? updatedAt,
}) {
  final now = updatedAt ?? DateTime(2026, 12, 29, 10, 0);
  final deltaJson = jsonEncode([
    {'insert': '$bodyText\n'},
  ]);
  return Note(
    id: id,
    title: title,
    bodyDeltaJson: deltaJson,
    strokes: const [],
    pageWidth: kDefaultPageWidth,
    plainFolded: NoteJsonCodec.foldPlainText(title, bodyText),
    createdAt: now,
    updatedAt: now,
  );
}

class _ToggleRejectSaveRepository extends NoteRepository {
  _ToggleRejectSaveRepository(super.db);

  bool rejectSaves = true;
  bool throwOnSave = false;
  Duration saveDelay = Duration.zero;

  @override
  Future<bool> saveNote(Note note) async {
    if (saveDelay > Duration.zero) {
      await Future<void>.delayed(saveDelay);
    }
    if (throwOnSave) {
      throw StateError('Simulated saveNote failure');
    }
    if (rejectSaves) return false;
    return super.saveNote(note);
  }
}

void main() {
  group('P4 SearchFold unit tests (R1–R7)', () {
    test('matches Unicode case-insensitively including Vietnamese accents', () {
      final hits1 = SearchFold.findPhrase('TRƯỜNG HỌC lớn', 'trường học');
      expect(hits1, [const SearchMatch(start: 0, end: 10)]);

      final hits2 = SearchFold.findPhrase('Việt Nam và VIỆT NAM', 'việt');
      expect(hits2.length, 2);
      expect('Việt Nam và VIỆT NAM'.substring(hits2[0].start, hits2[0].end), 'Việt');
      expect('Việt Nam và VIỆT NAM'.substring(hits2[1].start, hits2[1].end), 'VIỆT');
    });

    test('distinguishes Vietnamese diacritics (R3)', () {
      expect(SearchFold.findPhrase('việt nam', 'viet'), isEmpty);
      expect(SearchFold.findPhrase('Việt', 'Viet'), isEmpty);
      expect(SearchFold.findPhrase('trường học', 'truong hoc'), isEmpty);
      expect(SearchFold.findPhrase('đường đi', 'duong di'), isEmpty);
      expect(SearchFold.findPhrase('cơm', 'com'), isEmpty);
    });

    test('matches NFD combining marks against NFC precomposed text (R4)', () {
      final nfd = unorm.nfd('trường học');
      final nfc = unorm.nfc('trường học');
      expect(nfd.length, greaterThan(nfc.length));

      // NFC query on NFD document
      final hitsNfdDoc = SearchFold.findPhrase('Đi $nfd hôm nay', nfc);
      expect(hitsNfdDoc.length, 1);
      final extracted = 'Đi $nfd hôm nay'.substring(
        hitsNfdDoc.first.start,
        hitsNfdDoc.first.end,
      );
      expect(extracted, nfd);

      // NFD query on NFC document
      final hitsNfcDoc = SearchFold.findPhrase('Đi $nfc hôm nay', nfd);
      expect(hitsNfcDoc.length, 1);
      expect(
        'Đi $nfc hôm nay'.substring(hitsNfcDoc.first.start, hitsNfcDoc.first.end),
        nfc,
      );
    });

    test('enforces exact phrase order and adjacency (R1)', () {
      expect(SearchFold.findPhrase('trường đại học', 'trường học'), isEmpty);
      expect(SearchFold.findPhrase('học trường', 'trường học'), isEmpty);
      expect(SearchFold.findPhrase('trường học', 'trường').length, 1);
    });

    test('collapses whitespace runs and handles crossLines (R5)', () {
      const text = 'trường   học; trường\t\u00A0học; trường\nhọc';
      final withCross = SearchFold.findPhrase(text, '  trường   học  ', crossLines: true);
      expect(withCross.length, 3);
      expect(text.substring(withCross[0].start, withCross[0].end), 'trường   học');
      expect(text.substring(withCross[1].start, withCross[1].end), 'trường\t\u00A0học');
      expect(text.substring(withCross[2].start, withCross[2].end), 'trường\nhọc');

      final withoutCross = SearchFold.findPhrase(text, 'trường học', crossLines: false);
      expect(withoutCross.length, 2);
    });

    test('empty or whitespace-only query returns empty list', () {
      expect(SearchFold.findPhrase('trường học', ''), isEmpty);
      expect(SearchFold.findPhrase('trường học', '   \t\n  '), isEmpty);
    });

    test('returns non-overlapping left-to-right matches (R7)', () {
      final hits = SearchFold.findPhrase('aaaaa', 'aa');
      expect(hits, const [
        SearchMatch(start: 0, end: 2),
        SearchMatch(start: 2, end: 4),
      ]);
    });

    test('passes full mandatory test string from spec §4.10.2', () {
      final nfdPhrase = unorm.nfd('trường học');
      final doc =
          'Trường học Việt Nam. TRƯỜNG HỌC lớn; trường  học; trường\nhọc; truong hoc; $nfdPhrase';

      final hitsCross = SearchFold.findPhrase(doc, 'trường học', crossLines: true);
      expect(hitsCross.length, 5);
      expect(
        hitsCross.map((m) => doc.substring(m.start, m.end)).toList(),
        ['Trường học', 'TRƯỜNG HỌC', 'trường  học', 'trường\nhọc', nfdPhrase],
      );

      final hitsNoCross = SearchFold.findPhrase(doc, 'trường học', crossLines: false);
      expect(hitsNoCross.length, 4);
    });

    test('BUG-29: normalizes decomposed Hangul Jamo bidirectionally', () {
      final nfdHan = unorm.nfd('한');
      expect(nfdHan.length, 3);

      expect(
        SearchFold.findPhrase(nfdHan, '한'),
        const [SearchMatch(start: 0, end: 3)],
      );
      expect(
        SearchFold.findPhrase('한', nfdHan),
        const [SearchMatch(start: 0, end: 1)],
      );
      expect(
        SearchFold.findPhrase('A $nfdHan B', '한'),
        const [SearchMatch(start: 2, end: 5)],
      );
    });

    test('BUG-24b: combining mark after base char is not split by bare query', () {
      expect(SearchFold.findPhrase('x\u0301', 'x'), isEmpty);
      expect(
        SearchFold.hasMatchInNote(title: '', bodyPlain: 'x\u0301', query: 'x'),
        isFalse,
      );
      expect(
        SearchFold.hasClusterMatchInFoldedIndex('x\u0301', 'x'),
        isFalse,
      );
    });

    test('BUG-34: normalizes canonical split vowels (Bengali U+09C7 U+09BE <-> U+09CB) bidirectionally', () {
      const nfcVo = '\u09CB';
      const nfdVo = '\u09C7\u09BE';
      expect(unorm.nfd(nfcVo), nfdVo);

      expect(
        SearchFold.findPhrase(nfdVo, nfcVo),
        const [SearchMatch(start: 0, end: 2)],
      );
      expect(
        SearchFold.findPhrase(nfcVo, nfdVo),
        const [SearchMatch(start: 0, end: 1)],
      );
      // With base consonant ক (U+0995): কো
      expect(
        SearchFold.findPhrase('\u0995\u09C7\u09BE', '\u0995\u09CB'),
        const [SearchMatch(start: 0, end: 3)],
      );
      expect(
        SearchFold.findPhrase('\u0995\u09CB', '\u0995\u09C7\u09BE'),
        const [SearchMatch(start: 0, end: 2)],
      );
    });
  });

  group('P4 DB list search tests (R10)', () {
    late AppDatabase db;
    late NoteRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('instr(plain_folded, :q) matches NFC/NFD, Unicode case, and rejects wrong diacritics or split words', () async {
      await repo.saveNote(
        _makeNote(
          id: 'n1',
          title: 'Ghi chú ở TRƯỜNG HỌC',
          bodyText: 'Học sinh Việt Nam chăm chỉ.',
        ),
      );
      await repo.saveNote(
        _makeNote(
          id: 'n2',
          title: 'Đại học',
          bodyText: 'Đây là trường đại học bách khoa.',
        ),
      );
      await repo.saveNote(
        _makeNote(
          id: 'n3',
          title: 'Khong dau',
          bodyText: 'truong hoc viet nam',
        ),
      );
      await repo.saveNote(
        _makeNote(
          id: 'n4',
          title: 'NFD note',
          bodyText: 'Đến ${unorm.nfd("trường học")} sớm.',
        ),
      );

      // Exact phrase + Unicode case + NFD == NFC
      final res1 = await repo.searchNotes('trường học');
      expect(res1.map((n) => n.id).toSet(), {'n1', 'n4'});

      // NFD query matches NFC note and NFD note
      final resNfd = await repo.searchNotes(unorm.nfd('Trường Học'));
      expect(resNfd.map((n) => n.id).toSet(), {'n1', 'n4'});

      // Diacritic-sensitive: "viet" must NOT match "Việt"
      final resViet = await repo.searchNotes('viet');
      expect(resViet.map((n) => n.id).toSet(), {'n3'});

      final resVietAccent = await repo.searchNotes('VIỆT');
      expect(resVietAccent.map((n) => n.id).toSet(), {'n1'});

      // Phrase order: "trường đại học" only matches n2, not n1
      final resUni = await repo.searchNotes('trường đại học');
      expect(resUni.map((n) => n.id).toSet(), {'n2'});
    });

    test('BUG-24b: DB search matches editor on x + combining acute U+0301', () async {
      await repo.saveNote(
        _makeNote(id: 'n-comb', title: '', bodyText: 'x\u0301'),
      );
      expect(await repo.searchNotes('x'), isEmpty);
    });

    test('BUG-25: draft updates search index without altering official note or sort order', () async {
      final t0 = DateTime(2026, 12, 29, 9, 0);
      final base = _makeNote(
        id: 'n-draft',
        title: 'Ghi chú',
        bodyText: 'trường học',
        updatedAt: t0,
      );
      await repo.saveNote(base);
      expect((await repo.searchNotes('trường')).map((n) => n.id), ['n-draft']);

      // Save draft replacing content with "mới"
      final draft = NoteDraft(
        title: 'Ghi chú nháp',
        bodyDeltaJson: jsonEncode([
          {'insert': 'mới hoàn toàn\n'},
        ]),
        strokes: const [],
        pageWidth: kDefaultPageWidth,
        savedAt: DateTime(2026, 12, 29, 10, 0),
      );
      await repo.saveDraft(baseNote: base, draft: draft);

      // Search must now match draft content, not stale official content
      expect((await repo.searchNotes('mới')).map((n) => n.id), ['n-draft']);
      expect(await repo.searchNotes('trường'), isEmpty);

      // Official updatedAt and title remain intact
      final stored = (await repo.getNoteById('n-draft'))!;
      expect(stored.updatedAt, t0);
      expect(stored.title, 'Ghi chú');
      expect(stored.draftJson, isNotNull);

      // Delete + Undo restoreNote keeps draft searchable
      await repo.deleteNote('n-draft');
      await repo.restoreNote(stored);
      expect((await repo.searchNotes('mới')).map((n) => n.id), ['n-draft']);
      expect(await repo.searchNotes('trường'), isEmpty);

      // Official save clears draft and indexes official content
      final officialUpdated = stored.copyWith(
        title: 'Bản chính thức',
        bodyDeltaJson: jsonEncode([
          {'insert': 'nội dung cuối\n'},
        ]),
        clearDraft: true,
      );
      await repo.saveNote(officialUpdated);
      expect((await repo.searchNotes('nội dung cuối')).map((n) => n.id), ['n-draft']);
      expect(await repo.searchNotes('mới'), isEmpty);
    });

    test('BUG-28: rebuildSearchIndex & restoreNote repair stale NFD plain_folded without touching updatedAt', () async {
      final t0 = DateTime(2026, 12, 20, 8, 0);
      final nfdBody = unorm.nfd('việt nam');
      final stale = Note(
        id: 'n-p3',
        title: 'Cũ',
        bodyDeltaJson: jsonEncode([
          {'insert': '$nfdBody\n'},
        ]),
        strokes: const [],
        pageWidth: kDefaultPageWidth,
        plainFolded: 'cũ $nfdBody', // simulated pre-P4 NFD index
        createdAt: t0,
        updatedAt: t0,
      );

      // restoreNote normalizes immediately
      await repo.restoreNote(stale);
      expect((await repo.searchNotes('việt')).map((n) => n.id), ['n-p3']);
      expect((await repo.getNoteById('n-p3'))!.updatedAt, t0);

      // Also verify rebuildSearchIndex repairs a raw stale row directly in SQLite
      await db.customStatement(
        'UPDATE notes SET plain_folded = ? WHERE id = ?',
        ['cũ $nfdBody', 'n-p3'],
      );
      expect(await repo.searchNotes('việt'), isEmpty);

      final rebuiltCount = await repo.rebuildSearchIndex();
      expect(rebuiltCount, 1);
      expect((await repo.searchNotes('việt')).map((n) => n.id), ['n-p3']);
      expect((await repo.getNoteById('n-p3'))!.updatedAt, t0);
    });

    test('PERF-6: 501 notes x 2000 chars list search & watchNotes complete rapidly with cluster verification', () async {
      final block = 'Trường học Việt Nam xanh sạch đẹp. ' * 58; // ~2030 chars
      await db.batch((b) {
        for (var i = 0; i < 500; i++) {
          final n = _makeNote(
            id: 'bulk-$i',
            title: 'Ghi chú $i',
            bodyText: block,
          );
          b.insert(
            db.notes,
            NotesCompanion.insert(
              id: n.id,
              title: Value(n.title),
              bodyDeltaJson: n.bodyDeltaJson,
              plainFolded: Value(n.plainFolded),
              createdAt: n.createdAt,
              updatedAt: n.updatedAt,
            ),
          );
        }
        final big = _makeNote(
          id: 'bulk-big',
          title: 'Ghi chú lớn',
          bodyText: block * 10,
        );
        b.insert(
          db.notes,
          NotesCompanion.insert(
            id: big.id,
            title: Value(big.title),
            bodyDeltaJson: big.bodyDeltaJson,
            plainFolded: Value(big.plainFolded),
            createdAt: big.createdAt,
            updatedAt: big.updatedAt,
          ),
        );
      });

      // Warm-up
      await repo.searchNotes('trường');

      final sw = Stopwatch()..start();
      final hits = await repo.searchNotes('trường');
      sw.stop();
      expect(hits.length, 501);
      expect(sw.elapsedMilliseconds, lessThan(80));

      final swWatch = Stopwatch()..start();
      final watched = await repo.watchNotes(searchQuery: 'trường').first;
      swWatch.stop();
      expect(watched.length, 501);
      expect(swWatch.elapsedMilliseconds, lessThan(80));

      final none = await repo.searchNotes('zzz');
      expect(none, isEmpty);
    });

    test('BUG-35: reopening a v2 SQLite file upgrades to v3 and rebuilds decomposed Bengali plain_folded', () async {
      final tempDir = await Directory.systemTemp.createTemp('chalf_p4_v2_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final dbFile = File('${tempDir.path}/legacy_v2.sqlite');

      // Seed a raw v2 SQLite database with decomposed Bengali U+09C7 U+09BE
      // stored in plain_folded (simulating early-P4 v2 before BUG-34 fix).
      final seedDb = NativeDatabase(dbFile);
      final rawExec = AppDatabase(seedDb);
      final t0 = DateTime(2026, 12, 29, 12, 0);
      final validDraft = NoteJsonCodec.encodeDraft(
        NoteDraft(
          title: '\u09C7\u09BE',
          bodyDeltaJson: jsonEncode([
            {'insert': 'draft body\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: t0,
        ),
      );
      await rawExec.into(rawExec.notes).insert(
            NotesCompanion.insert(
              id: 'v2-bengali',
              title: const Value('\u09C7\u09BE'),
              bodyDeltaJson: jsonEncode([
                {'insert': 'official\n'},
              ]),
              plainFolded: const Value('\u09C7\u09BE draft body'),
              createdAt: t0,
              updatedAt: t0,
              draftJson: Value(validDraft),
            ),
          );
      // Force user_version back to 2 with stale plain_folded
      await rawExec.customStatement(
        "UPDATE notes SET plain_folded = '\u09C7\u09BE draft body' WHERE id = 'v2-bengali'",
      );
      await rawExec.customStatement('PRAGMA user_version = 2');
      await rawExec.close();

      // Reopen via AppDatabase (schemaVersion 3) -> triggers onUpgrade(2 -> 3)
      final upgradedDb = AppDatabase(NativeDatabase(dbFile));
      addTearDown(upgradedDb.close);
      final upgradedRepo = NoteRepository(upgradedDb);

      final hits = await upgradedRepo.searchNotes('\u09CB');
      expect(hits.map((n) => n.id), ['v2-bengali']);

      // Verify updatedAt and draftJson were preserved untouched
      final loaded = (await upgradedRepo.getNoteById('v2-bengali'))!;
      expect(loaded.updatedAt, t0);
      expect(loaded.draftJson, validDraft);
    });

    test('BUG-36: corrupted draft_json falls back to official note in both searchNotes and watchNotes', () async {
      final official = _makeNote(
        id: 'n-corrupt-draft',
        title: 'trường',
        bodyText: 'nội dung chính thức',
      );
      await repo.saveNote(official);

      // Save a valid draft containing only 'mới' (which updates plain_folded to 'mới')
      await repo.saveDraft(
        baseNote: official,
        draft: NoteDraft(
          title: '',
          bodyDeltaJson: jsonEncode([
            {'insert': 'mới\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 29, 14, 0),
        ),
      );
      expect((await repo.searchNotes('mới')).map((n) => n.id), ['n-corrupt-draft']);
      expect(await repo.searchNotes('trường'), isEmpty);

      // Simulate storage corruption of draft_json mid-session across all 4
      // malformed variants: '{', '', '{}', and '{"version":1,"bodyDelta":"bad"}'
      for (final badDraft in <String>[
        '{',
        '',
        '{}',
        '{"version":1,"bodyDelta":"bad"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","attributes":{"header":"bad"}}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","delete":2}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","retain":2}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","attributes":{"list":123}}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n"}],"strokes":[{}],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":{"unknown":"test"}},{"insert":"\\n"}],"pageWidth":1000,"strokes":[],"savedAt":"2026-12-30T01:00:00Z"}',
      ]) {
        await db.customStatement(
          "UPDATE notes SET draft_json = ?, plain_folded = 'mới' WHERE id = 'n-corrupt-draft'",
          [badDraft],
        );

        expect(
          (await repo.searchNotes('trường')).map((n) => n.id),
          ['n-corrupt-draft'],
          reason: 'searchNotes failed for badDraft=$badDraft',
        );
        expect(
          (await repo.watchNotes(searchQuery: 'trường').first).map((n) => n.id),
          ['n-corrupt-draft'],
          reason: 'watchNotes(trường) failed for badDraft=$badDraft',
        );
        expect(
          await repo.searchNotes('mới'),
          isEmpty,
          reason: 'searchNotes(mới) leaked for badDraft=$badDraft',
        );
        expect(
          await repo.watchNotes(searchQuery: 'mới').first,
          isEmpty,
          reason: 'watchNotes(mới) leaked for badDraft=$badDraft',
        );
      }
    });

    test('BUG-38: saveDraft rejects invalid Delta before mutating DB or cache; cached and fresh repositories agree 100%', () async {
      final official = _makeNote(
        id: 'bug38-note',
        title: 'Official',
        bodyText: 'important',
      );
      await repo.saveNote(official);

      // Attempt saveDraft with invalid empty Delta array '[]'
      final accepted = await repo.saveDraft(
        baseNote: official,
        draft: NoteDraft(
          title: 'new',
          bodyDeltaJson: '[]',
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 30, 2, 0),
        ),
      );
      expect(accepted, isFalse);

      // Same repository instance (cached)
      expect((await repo.searchNotes('Official')).map((n) => n.id), ['bug38-note']);
      expect((await repo.watchNotes(searchQuery: 'Official').first).map((n) => n.id), ['bug38-note']);
      expect(await repo.searchNotes('new'), isEmpty);
      expect(await repo.watchNotes(searchQuery: 'new').first, isEmpty);

      // Fresh repository instance on the exact same DB connection (uncached)
      final freshRepo = NoteRepository(db);
      expect((await freshRepo.searchNotes('Official')).map((n) => n.id), ['bug38-note']);
      expect((await freshRepo.watchNotes(searchQuery: 'Official').first).map((n) => n.id), ['bug38-note']);
      expect(await freshRepo.searchNotes('new'), isEmpty);
      expect(await freshRepo.watchNotes(searchQuery: 'new').first, isEmpty);
    });

    test('BUG-39: Delta without trailing newline is deterministically rejected at runtime (not just debug assert)', () {
      expect(NoteJsonCodec.tryParseDeltaJson('[{"insert":"abc"}]'), isNull);
      expect(NoteJsonCodec.tryParseDeltaJson('[{"insert":"x"}]'), isNull);
      expect(
        NoteJsonCodec.tryDecodeDraft(
          '{"version":1,"title":"T","bodyDelta":[{"insert":"abc"}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        ),
        isNull,
      );

      expect(NoteJsonCodec.tryParseDeltaJson('[{"insert":"\\n"}]'), isNotNull);
      expect(NoteJsonCodec.tryParseDeltaJson('[{"insert":"abc\\n"}]'), isNotNull);
    });

    test('PERF-7: 501 notes all carrying active drafts query in O(D) without D^2 cache seeding and stay consistent across update/delete/restore', () async {
      final block = 'Trường học Việt Nam xanh sạch đẹp. ' * 58;
      final t0 = DateTime(2026, 12, 30, 3, 0);
      final validDraftRaw = NoteJsonCodec.encodeDraft(
        NoteDraft(
          title: 'Nháp',
          bodyDeltaJson: jsonEncode([
            {'insert': '$block\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: t0,
        ),
      );
      final folded = NoteJsonCodec.foldPlainText('Nháp', block);

      await db.batch((b) {
        final officialBody = jsonEncode([
          {'insert': 'gốc\n'},
        ]);
        for (var i = 0; i < 501; i++) {
          b.insert(
            db.notes,
            NotesCompanion.insert(
              id: 'draft-bulk-$i',
              title: Value('Gốc $i'),
              bodyDeltaJson: officialBody,
              plainFolded: Value(folded),
              createdAt: t0,
              updatedAt: t0,
              draftJson: Value(validDraftRaw),
            ),
          );
          db.initialValidatedDrafts['draft-bulk-$i'] = (
            validDraftRaw,
            officialBody,
            true,
          );
        }
      });

      // Fresh repository reuses db.initialValidatedDrafts in O(1) per row
      final freshRepo = NoteRepository(db);
      final swCold = Stopwatch()..start();
      expect(await freshRepo.searchNotes('zzz'), isEmpty);
      swCold.stop();
      expect(swCold.elapsedMilliseconds, lessThan(80));

      // Repeated queries stay O(D)
      final swWarm = Stopwatch()..start();
      expect((await freshRepo.searchNotes('trường')).length, 501);
      expect(await freshRepo.searchNotes('zzz'), isEmpty);
      swWarm.stop();
      expect(swWarm.elapsedMilliseconds, lessThan(80));

      // Update draft, delete, and Undo restoreNote after cache is populated
      final target = (await freshRepo.getNoteById('draft-bulk-0'))!;
      await freshRepo.saveDraft(
        baseNote: target,
        draft: NoteDraft(
          title: 'Độc nhất',
          bodyDeltaJson: jsonEncode([
            {'insert': 'từ khóa riêng biệt\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: t0,
        ),
      );
      expect(
        (await freshRepo.searchNotes('riêng biệt')).map((n) => n.id),
        ['draft-bulk-0'],
      );

      final updatedTarget = (await freshRepo.getNoteById('draft-bulk-0'))!;
      await freshRepo.deleteNote('draft-bulk-0');
      expect(await freshRepo.searchNotes('riêng biệt'), isEmpty);

      await freshRepo.restoreNote(updatedTarget);
      expect(
        (await freshRepo.searchNotes('riêng biệt')).map((n) => n.id),
        ['draft-bulk-0'],
      );
    });
  });

  group('P4 NoteSearchController unit tests (R7, R8, BUG-24, BUG-27, PERF-5)', () {
    test('cycles next/previous and resets cleanly on close', () {
      final controller = NoteSearchController(
        readSnapshot: () => ('Trường học', 'Đến TRƯỜNG HỌC và trường học.'),
        debounceDuration: Duration.zero,
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'trường học');
      expect(controller.isOpen, isTrue);
      expect(controller.hits.length, 3);
      expect(controller.counterLabel, '1/3');
      expect(controller.activeHit?.hasTitle, isTrue);
      expect(controller.activeHit?.hasBody, isFalse);

      controller.next();
      expect(controller.counterLabel, '2/3');
      expect(controller.activeHit?.hasTitle, isFalse);
      expect(controller.activeHit?.hasBody, isTrue);

      controller.next();
      expect(controller.counterLabel, '3/3');

      // Wraps around to 1/3
      controller.next();
      expect(controller.counterLabel, '1/3');

      // Wraps backwards to 3/3
      controller.previous();
      expect(controller.counterLabel, '3/3');

      controller.close();
      expect(controller.isOpen, isFalse);
      expect(controller.hits, isEmpty);
      expect(controller.counterLabel, '');
    });

    test('BUG-24a: matches phrase spanning title into body as one unified hit', () {
      final controller = NoteSearchController(
        readSnapshot: () => ('trường', 'học và trường học'),
        debounceDuration: Duration.zero,
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'trường học');
      expect(controller.hits.length, 2);
      expect(controller.hits[0].titleRange, const TextRange(start: 0, end: 6));
      expect(controller.hits[0].bodyRange, const TextRange(start: 0, end: 3));
      expect(controller.hits[1].titleRange, isNull);
      expect(controller.hits[1].bodyRange, const TextRange(start: 7, end: 17));
    });

    test('BUG-27: changing query immediately clears stale hits & disables next()', () async {
      final controller = NoteSearchController(
        readSnapshot: () => ('', 'hit one and hit two'),
        debounceDuration: const Duration(milliseconds: 150),
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'hit');
      expect(controller.counterLabel, '1/2');

      // Type new query: must immediately invalidate stale hits before debounce
      controller.setQuery('zzz');
      expect(controller.isSearching, isTrue);
      expect(controller.hasHits, isFalse);
      expect(controller.counterLabel, '');

      // Calling next() while pending is a no-op
      controller.next();
      expect(controller.currentIndex, -1);

      // Immediate flush (Enter) resolves directly to 0/0 without ever hitting 2/2
      controller.setQuery('zzz', immediate: true);
      expect(controller.isSearching, isFalse);
      expect(controller.counterLabel, '0/0');
    });

    test('PERF-5: offloads large document (>= 4000 chars) to isolate and caches folded text', () async {
      final bigBody = '${'trường học ABC 1234\n' * 300}kết thúc';
      expect(bigBody.length, greaterThanOrEqualTo(4000));

      final controller = NoteSearchController(
        readSnapshot: () => ('Tiêu đề', bigBody),
        debounceDuration: Duration.zero,
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'trường học');
      expect(controller.isSearching, isTrue);

      // Wait for compute() isolate to finish
      for (var i = 0; i < 40 && controller.isSearching; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(controller.isSearching, isFalse);
      expect(controller.hits.length, 300);

      // Subsequent query uses cached FoldedText synchronously (no isolate wait)
      controller.setQuery('kết thúc', immediate: true);
      expect(controller.isSearching, isFalse);
      expect(controller.hits.length, 1);
      expect(controller.counterLabel, '1/1');
    });

    test('BUG-32: document edits, rapid keystrokes, and deletions preserve active hit instead of resetting to 1/N', () async {
      var body = List.filled(40, 'hit').join('\n'); // 40 lines, length 159
      final controller = NoteSearchController(
        readSnapshot: () => ('', body),
        debounceDuration: const Duration(milliseconds: 50),
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'hit');
      expect(controller.counterLabel, '1/40');

      // Navigate to 40/40
      controller.previous();
      expect(controller.counterLabel, '40/40');
      final navBeforeEdit = controller.navigationEpoch;

      // Rapid consecutive edits at offset 159 ('!', '!!') within debounce
      body = '$body!';
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 15));
      body = '$body!';
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(controller.counterLabel, '40/40');
      // Document edits must not bump navigationEpoch (prevents scroll jump)
      expect(controller.navigationEpoch, navBeforeEdit);

      // Undo/delete the 40th 'hit' -> clamps to nearest remaining hit 39/39
      body = List.filled(39, 'hit').join('\n');
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.counterLabel, '39/39');
    });

    test('BUG-32 (prepend): inserting/removing hits before selected B keeps B selected', () async {
      var body = 'hit A\nhit B\nhit C\n';
      final controller = NoteSearchController(
        readSnapshot: () => ('', body),
        debounceDuration: const Duration(milliseconds: 30),
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'hit');
      expect(controller.counterLabel, '1/3');

      // Select B at 2/3 (offset 6..9)
      controller.next();
      expect(controller.counterLabel, '2/3');
      expect(controller.activeHit?.bodyRange, const TextRange(start: 6, end: 9));

      // Prepend 'hit X\n' at top -> B shifts to 3/4 (offset 12..15)
      body = 'hit X\nhit A\nhit B\nhit C\n';
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(controller.counterLabel, '3/4');
      expect(controller.activeHit?.bodyRange, const TextRange(start: 12, end: 15));

      // Delete 'hit X\nhit A\n' before B -> B shifts to 1/2 (offset 0..3)
      body = 'hit B\nhit C\n';
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(controller.counterLabel, '1/2');
      expect(controller.activeHit?.bodyRange, const TextRange(start: 0, end: 3));
    });

    test('BUG-32 (title repetitive paste): selection-aware diff distinguishes pasting at end vs start of "hit hit"', () async {
      var title = 'hit hit';
      final controller = NoteSearchController(
        readSnapshot: () => (title, ''),
        debounceDuration: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'hit');
      expect(controller.counterLabel, '1/2');
      expect(controller.activeHit?.titleRange, const TextRange(start: 0, end: 3));

      // 1. Paste ' hit' at the END (caret 7 -> 11): first hit stays at 1/3 [0..3)
      const beforeEndPaste = TextEditingValue(
        text: 'hit hit',
        selection: TextSelection.collapsed(offset: 7),
      );
      title = 'hit hit hit';
      const afterEndPaste = TextEditingValue(
        text: 'hit hit hit',
        selection: TextSelection.collapsed(offset: 11),
      );
      controller.onTitleValueChanged(beforeEndPaste, afterEndPaste);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(controller.counterLabel, '1/3');
      expect(controller.activeHit?.titleRange, const TextRange(start: 0, end: 3));

      // 2. Paste 'hit ' at the START (caret 0 -> 4): active hit shifts to 2/4 [4..7)
      const beforeStartPaste = TextEditingValue(
        text: 'hit hit hit',
        selection: TextSelection.collapsed(offset: 0),
      );
      title = 'hit hit hit hit';
      const afterStartPaste = TextEditingValue(
        text: 'hit hit hit hit',
        selection: TextSelection.collapsed(offset: 4),
      );
      controller.onTitleValueChanged(beforeStartPaste, afterStartPaste);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(controller.counterLabel, '2/4');
      expect(controller.activeHit?.titleRange, const TextRange(start: 4, end: 7));
    });
  });

  group('P4 Widget tests: NoteList search, R10 carryover, R9 non-mutation, and overflow', () {
    late AppDatabase db;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets('list search filters notes and carries query into EditorScreen (R10)', (tester) async {
      final repo = NoteRepository(db);
      await repo.saveNote(
        _makeNote(
          id: 'note-vn',
          title: 'Kế hoạch',
          bodyText: 'Đi trường học và về TRƯỜNG HỌC.',
        ),
      );
      await repo.saveNote(
        _makeNote(
          id: 'note-other',
          title: 'Mua sắm',
          bodyText: 'Mua rau và hoa quả.',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Kế hoạch'), findsOneWidget);
      expect(find.text('Mua sắm'), findsOneWidget);

      // Open search on NoteListScreen
      await tester.tap(find.byKey(const Key('note_list_search_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('note_list_search_field')),
        'trường học',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('Kế hoạch'), findsOneWidget);
      expect(find.text('Mua sắm'), findsNothing);

      // Tap matching note -> opens EditorScreen with search pre-filled & hits found
      await tester.tap(find.text('Kế hoạch'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('editor_search_field')), findsOneWidget);
      expect(find.byKey(const Key('editor_search_counter')), findsOneWidget);
      expect(find.text('1/2'), findsOneWidget);
      expect(find.byKey(const Key('body_search_highlight_layer')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('in-note search navigates hits without mutating document or undo stack (R7, R9)', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-r9',
        title: 'Ghi chú',
        bodyText: 'Trường học Việt Nam và TRƯỜNG HỌC lớn.',
      );
      await repo.saveNote(note);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open search
      await tester.tap(find.byKey(const Key('editor_search_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('editor_search_field')),
        'trường học',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('1/2'), findsOneWidget);
      expect(find.byKey(const Key('body_search_highlight_layer')), findsOneWidget);

      // Next -> 2/2, Prev -> 1/2
      await tester.tap(find.byKey(const Key('editor_search_next')));
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('editor_search_prev')));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      // R9: Undo button remains disabled (no undo entry created by highlighting)
      final undoButton = tester.widget<IconButton>(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.icon is Icon && (w.icon as Icon).icon == Icons.undo_rounded,
        ),
      );
      expect(undoButton.onPressed, isNull);

      // R9: Closing search removes highlight layer cleanly
      await tester.tap(find.byKey(const Key('editor_search_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editor_search_field')), findsNothing);
      expect(find.byKey(const Key('body_search_highlight_layer')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('search bars have zero overflow on 320dp narrow screen at 2.0x and 2.5x text scale', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-overflow',
        title: 'Tiêu đề rất dài để kiểm tra không bị tràn chữ',
        bodyText: 'Trường học Việt Nam và TRƯỜNG HỌC lớn.',
      );
      await repo.saveNote(note);

      final errors = <FlutterErrorDetails>[];
      final oldHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = oldHandler);

      for (final scale in [2.0, 2.5]) {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 1. NoteListScreen search mode
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: MaterialApp(
              locale: const Locale('vi'),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                ),
                child: child!,
              ),
              home: const NoteListScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('note_list_search_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('note_list_search_field')),
          'trường học',
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();

        // 2. EditorScreen search bar open with active counter
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: MaterialApp(
              locale: const Locale('vi'),
              localizationsDelegates: const [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
                ...FlutterQuillLocalizations.localizationsDelegates,
              ],
              supportedLocales: const [Locale('vi'), Locale('en')],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                ),
                child: child!,
              ),
              home: EditorScreen(
                noteId: note.id,
                initialSearchQuery: 'trường học',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        FlutterError.onError = oldHandler;
        expect(
          errors,
          isEmpty,
          reason: 'Unexpected layout/overflow errors at scale $scale: $errors',
        );
        FlutterError.onError = (details) => errors.add(details);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      }
      FlutterError.onError = oldHandler;
    });

    testWidgets('BUG-24a UI: cross title+body phrase shows 1/1 and highlights both title and body', (tester) async {
      final repo = NoteRepository(db);
      await repo.saveNote(
        _makeNote(id: 'note-cross', title: 'trường', bodyText: 'học'),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('note_list_search_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('note_list_search_field')),
        'trường học',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('trường'), findsOneWidget);
      await tester.tap(find.text('trường'));
      await tester.pumpAndSettle();

      expect(find.text('1/1'), findsOneWidget);
      expect(find.byKey(const Key('title_search_highlight_layer')), findsOneWidget);
      expect(find.byKey(const Key('body_search_highlight_layer')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-26: resizing viewport recomputes body highlight coordinates accurately', (tester) async {
      final repo = NoteRepository(db);
      final body = '${'abc ' * 23}hit hit';
      final firstHitOffset = body.indexOf('hit');
      final note = _makeNote(id: 'note-resize', title: 'T', bodyText: body);
      await repo.saveNote(note);

      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Rect firstPaintRect() {
        final paint = tester.widget<CustomPaint>(
          find.byKey(const Key('body_search_highlight_layer')),
        );
        final painter = paint.painter! as SearchHighlightPainter;
        return painter.hitRects[0]!.first;
      }

      Rect actualCaretRect() {
        final editorState = tester.state<EditorState>(find.byType(QuillRawEditor));
        return editorState.renderEditor.getLocalRectForCaret(
          TextPosition(offset: firstHitOffset),
        );
      }

      final widePaint = firstPaintRect();
      final wideCaret = actualCaretRect();
      expect((widePaint.left - wideCaret.left).abs(), lessThan(2.0));
      expect((widePaint.top - wideCaret.top).abs(), lessThan(2.0));

      // Shrink viewport from 800 -> 360 so text wraps to different coordinates
      await tester.binding.setSurfaceSize(const Size(360, 1000));
      await tester.pumpAndSettle();

      final narrowPaint = firstPaintRect();
      final narrowCaret = actualCaretRect();
      expect(narrowCaret.top, greaterThan(wideCaret.top));
      expect((narrowPaint.left - narrowCaret.left).abs(), lessThan(2.0));
      expect((narrowPaint.top - narrowCaret.top).abs(), lessThan(2.0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-27 UI: pressing search Enter during debounce executes new query instead of jumping to stale hit', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug27',
        title: '',
        bodyText: 'hit first and hit second',
      );
      await repo.saveNote(note);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      // Change query to 'zzz' and submit immediately within 150ms debounce
      await tester.enterText(find.byKey(const Key('editor_search_field')), 'zzz');
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('2/2'), findsNothing);
      expect(find.byKey(const Key('body_search_highlight_layer')), findsNothing);

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('0/0'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-30: landscape 640x360 with 24px top padding and 180px keyboard has zero overflow when searching', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug30',
        title: 'Landscape',
        bodyText: 'Some text with hit inside.',
      );
      await repo.saveNote(note);

      final errors = <FlutterErrorDetails>[];
      final oldHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.binding.setSurfaceSize(const Size(640, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24),
                viewInsets: const EdgeInsets.only(bottom: 180),
                textScaler: TextScaler.noScaling,
              ),
              child: child!,
            ),
            home: EditorScreen(noteId: note.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open search and type 'hit'
      await tester.tap(find.byKey(const Key('editor_search_button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('editor_search_field')), 'hit');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(errors, isEmpty, reason: 'Unexpected overflow: $errors');
      expect(find.byType(BottomFormatBar), findsNothing);
      expect(find.text('1/1'), findsOneWidget);

      // Closing search restores BottomFormatBar cleanly
      await tester.tap(find.byKey(const Key('editor_search_close')));
      await tester.pumpAndSettle();
      FlutterError.onError = oldHandler;
      expect(errors, isEmpty, reason: 'Unexpected overflow after close: $errors');
      expect(find.byType(BottomFormatBar), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-30 (inset 230): landscape 640x360 with 24px top padding and 230px keyboard has zero overflow and >= 1 visible editor line', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug30-230',
        title: 'Landscape',
        bodyText: 'Line one\nLine two with hit inside\nLine three',
      );
      await repo.saveNote(note);

      final errors = <FlutterErrorDetails>[];
      final oldHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.binding.setSurfaceSize(const Size(640, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24),
                viewInsets: const EdgeInsets.only(bottom: 230),
                textScaler: TextScaler.noScaling,
              ),
              child: child!,
            ),
            home: EditorScreen(noteId: note.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('editor_search_button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('editor_search_field')), 'hit');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      FlutterError.onError = oldHandler;
      expect(errors, isEmpty, reason: 'Unexpected overflow at inset 230: $errors');
      expect(find.text('1/1'), findsOneWidget);

      // Verify the note scroll viewport leaves height for at least 1 full text line (>= 28px)
      final scrollBox = tester.renderObject<RenderBox>(
        find.byType(SingleChildScrollView).first,
      );
      expect(scrollBox.size.height, greaterThanOrEqualTo(48.0));
    });

    testWidgets('BUG-31: paints all 200 visible hits across multi-frame batches without scrolling or pressing Next', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug31',
        title: '',
        bodyText: 'a ' * 200,
      );
      await repo.saveNote(note);

      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'a'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1/200'), findsOneWidget);
      final paint = tester.widget<CustomPaint>(
        find.byKey(const Key('body_search_highlight_layer')),
      );
      final painter = paint.painter! as SearchHighlightPainter;
      expect(painter.hitRects.length, 200);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-32 UI: editing at 40/40 keeps 40/40 and does not scroll back to top', (tester) async {
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug32',
        title: 'Title',
        bodyText: List.filled(40, 'hit').join('\n'),
      );
      await repo.saveNote(note);

      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/40'), findsOneWidget);

      // Jump to 40/40 (scrolls down to bottom of note)
      await tester.tap(find.byKey(const Key('editor_search_prev')));
      await tester.pumpAndSettle();
      expect(find.text('40/40'), findsOneWidget);

      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(SingleChildScrollView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final scrollAtBottom = scrollable.position.pixels;
      expect(scrollAtBottom, greaterThan(100.0));

      // Insert '!' right after the last 'hit' at offset 159
      final quillEditor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      quillEditor.controller.replaceText(
        159,
        0,
        '!',
        const TextSelection.collapsed(offset: 160),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('40/40'), findsOneWidget);
      expect(scrollable.position.pixels, greaterThan(100.0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-33: opening keyboard (inset 0 -> 400) scrolls obscured active hit into view without hijacking manual scroll', (tester) async {
      final repo = NoteRepository(db);
      final body = '${List.filled(15, 'abc').join('\n')}\nhit';
      final hitOffset = body.indexOf('hit');
      final note = _makeNote(id: 'note-bug33', title: 'T', bodyText: body);
      await repo.saveNote(note);

      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final insetNotifier = ValueNotifier<double>(0);
      addTearDown(insetNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: ValueListenableBuilder<double>(
            valueListenable: insetNotifier,
            builder: (context, bottomInset, _) => MaterialApp(
              locale: const Locale('vi'),
              localizationsDelegates: const [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
                ...FlutterQuillLocalizations.localizationsDelegates,
              ],
              supportedLocales: const [Locale('vi'), Locale('en')],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  viewInsets: EdgeInsets.only(bottom: bottomInset),
                  textScaler: TextScaler.noScaling,
                ),
                child: child!,
              ),
              home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      double hitGlobalBottom() {
        final editorState = tester.state<EditorState>(find.byType(QuillRawEditor));
        final local = editorState.renderEditor.getLocalRectForCaret(
          TextPosition(offset: hitOffset),
        );
        return editorState.renderEditor.localToGlobal(local.bottomLeft).dy;
      }

      double viewportGlobalBottom() {
        final scrollBox = tester.renderObject<RenderBox>(
          find.byType(SingleChildScrollView).first,
        );
        return scrollBox.localToGlobal(Offset.zero).dy + scrollBox.size.height;
      }

      // Initially visible above bottom = 1000
      expect(hitGlobalBottom(), lessThanOrEqualTo(viewportGlobalBottom()));

      // Keyboard opens: bottom inset rises from 0 -> 400
      insetNotifier.value = 400;
      await tester.pumpAndSettle();

      // Active hit must now be scrolled above the reduced viewport bottom!
      expect(hitGlobalBottom(), lessThanOrEqualTo(viewportGlobalBottom()));

      // Manual drag up to top must NOT be forcibly scrolled back down
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, 300),
      );
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(SingleChildScrollView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(scrollable.position.pixels, equals(0.0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-32 UI (prepend + Undo/Redo): inserting/deleting hit before B preserves B selection and highlight', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-bug32-prepend',
        title: '',
        bodyText: 'hit A\nhit B\nhit C',
      );
      await repo.saveNote(note);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/3'), findsOneWidget);

      // Select B (2/3)
      await tester.tap(find.byKey(const Key('editor_search_next')));
      await tester.pumpAndSettle();
      expect(find.text('2/3'), findsOneWidget);

      int activeHighlightHitIndex() {
        final paint = tester.widget<CustomPaint>(
          find.byKey(const Key('body_search_highlight_layer')),
        );
        return (paint.painter! as SearchHighlightPainter).activeHitIndex;
      }

      Rect activeHighlightRect() {
        final paint = tester.widget<CustomPaint>(
          find.byKey(const Key('body_search_highlight_layer')),
        );
        final painter = paint.painter! as SearchHighlightPainter;
        return painter.hitRects[painter.activeHitIndex]!.first;
      }

      Rect caretRectAt(int offset) {
        final editorState = tester.state<EditorState>(find.byType(QuillRawEditor));
        return editorState.renderEditor.getLocalRectForCaret(
          TextPosition(offset: offset),
        );
      }

      expect(activeHighlightHitIndex(), 1);
      expect(
        (activeHighlightRect().top - caretRectAt(6).top).abs(),
        lessThan(2.0),
      );

      // 1. Insert 'hit X\n' at offset 0 -> B moves to 3/4 (offset 12)
      final quillController =
          tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
      quillController.replaceText(
        0,
        0,
        'hit X\n',
        const TextSelection.collapsed(offset: 6),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('3/4'), findsOneWidget);
      expect(activeHighlightHitIndex(), 2);
      expect(
        (activeHighlightRect().top - caretRectAt(12).top).abs(),
        lessThan(2.0),
      );

      // 2. Undo -> removes 'hit X\n', B returns to 2/3 (offset 6)
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.icon is Icon && (w.icon as Icon).icon == Icons.undo_rounded,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('2/3'), findsOneWidget);
      expect(activeHighlightHitIndex(), 1);
      expect(
        (activeHighlightRect().top - caretRectAt(6).top).abs(),
        lessThan(2.0),
      );

      // 3. Redo -> re-inserts 'hit X\n', B returns to 3/4 (offset 12)
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.icon is Icon && (w.icon as Icon).icon == Icons.redo_rounded,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('3/4'), findsOneWidget);
      expect(activeHighlightHitIndex(), 2);
      expect(
        (activeHighlightRect().top - caretRectAt(12).top).abs(),
        lessThan(2.0),
      );

      // 4. Delete 'hit X\nhit A\n' (12 chars) before B -> B moves to 1/2 (offset 0)
      quillController.replaceText(
        0,
        12,
        '',
        const TextSelection.collapsed(offset: 0),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('1/2'), findsOneWidget);
      expect(activeHighlightHitIndex(), 0);
      expect(
        (activeHighlightRect().top - caretRectAt(0).top).abs(),
        lessThan(2.0),
      );
    });

    testWidgets('BUG-32 UI (title paste): pasting " hit" at end of title "hit hit" keeps 1/3, pasting at start moves to 2/4', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final note = _makeNote(
        id: 'note-title-paste',
        title: 'hit hit',
        bodyText: 'body',
      );
      await repo.saveNote(note);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: const Locale('vi'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              ...FlutterQuillLocalizations.localizationsDelegates,
            ],
            supportedLocales: const [Locale('vi'), Locale('en')],
            home: EditorScreen(noteId: note.id, initialSearchQuery: 'hit'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      final titleField = tester.widget<TextField>(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'hit hit'),
      );
      final titleCtrl = titleField.controller!;

      // Move caret to end (offset 7) and paste ' hit' in one atomic value update
      titleCtrl.selection = const TextSelection.collapsed(offset: 7);
      await tester.pump();
      titleCtrl.value = const TextEditingValue(
        text: 'hit hit hit',
        selection: TextSelection.collapsed(offset: 11),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('1/3'), findsOneWidget);

      // Move caret to start (offset 0) and paste 'hit ' -> shifts to 2/4
      titleCtrl.selection = const TextSelection.collapsed(offset: 0);
      await tester.pump();
      titleCtrl.value = const TextEditingValue(
        text: 'hit hit hit hit',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('2/4'), findsOneWidget);
    });

    testWidgets('BUG-37: malformed draft_json ({}, bad delta, {, empty) opens official note and never overwrites it on Back or paused; valid user-cleared draft still recovers', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final t0 = DateTime(2026, 12, 29, 8, 30);

      for (final badDraft in <String>[
        '{',
        '',
        '{}',
        '{"version":1,"bodyDelta":"bad"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","attributes":{"header":"bad"}}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","delete":2}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","retain":2}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n","attributes":{"list":123}}],"strokes":[],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":"\\n"}],"strokes":[{}],"pageWidth":1000,"savedAt":"2026-12-30T01:00:00Z"}',
        '{"version":1,"title":"","bodyDelta":[{"insert":{"unknown":"test"}},{"insert":"\\n"}],"pageWidth":1000,"strokes":[],"savedAt":"2026-12-30T01:00:00Z"}',
      ]) {
        final id = 'bug37-${badDraft.hashCode}';
        final official = _makeNote(
          id: id,
          title: 'Official',
          bodyText: 'important',
          updatedAt: t0,
        );
        await repo.saveNote(official);
        // Save valid draft 'new', then corrupt draft_json while leaving draft index
        await repo.saveDraft(
          baseNote: official,
          draft: NoteDraft(
            title: 'new',
            bodyDeltaJson: jsonEncode([
              {'insert': 'new\n'},
            ]),
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            savedAt: DateTime(2026, 12, 29, 9, 0),
          ),
        );
        await db.customStatement(
          'UPDATE notes SET draft_json = ? WHERE id = ?',
          [badDraft, id],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Open note from list
        await tester.tap(find.text('Official'));
        await tester.pumpAndSettle();

        // Editor must display official content, NOT blank!
        expect(find.text('Official'), findsOneWidget, reason: 'badDraft=$badDraft');
        final quillCtrl =
            tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
        expect(
          quillCtrl.document.toPlainText().trim(),
          'important',
          reason: 'badDraft=$badDraft',
        );

        // Simulate legal AppLifecycleState sequence to paused and back without editing
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        // Tap Back without editing
        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.icon is Icon &&
                (w.icon as Icon).icon == Icons.arrow_back_rounded,
          ),
        );
        await tester.pumpAndSettle();

        // Official note, updatedAt, raw draft_json, and search index must all stay intact!
        final after = (await repo.getNoteById(id))!;
        expect(after.title, 'Official', reason: 'badDraft=$badDraft');
        expect(
          after.bodyPlainText.trim(),
          'important',
          reason: 'badDraft=$badDraft',
        );
        expect(after.updatedAt, t0, reason: 'badDraft=$badDraft');
        expect(after.draftJson, badDraft, reason: 'badDraft=$badDraft');
        expect(
          (await repo.searchNotes('Official')).any((n) => n.id == id),
          isTrue,
          reason: 'search Official failed after Back for badDraft=$badDraft',
        );
        expect(
          (await repo.searchNotes('important')).any((n) => n.id == id),
          isTrue,
          reason: 'search important failed after Back for badDraft=$badDraft',
        );

        // Delete row before next loop iteration so 'Official' tap stays unique
        await repo.deleteNote(id);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      }

      // Contrast: a valid draft where the user intentionally deleted all text
      // MUST still recover as empty and promote on Back!
      final clearedBase = _makeNote(
        id: 'valid-cleared',
        title: 'Official',
        bodyText: 'important',
        updatedAt: t0,
      );
      await repo.saveNote(clearedBase);
      await repo.saveDraft(
        baseNote: clearedBase,
        draft: NoteDraft(
          title: '',
          bodyDeltaJson: kEmptyDeltaJson,
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 29, 9, 30),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      final clearedQuill =
          tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
      expect(clearedQuill.document.toPlainText().trim(), isEmpty);

      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      final promoted = (await repo.getNoteById('valid-cleared'))!;
      expect(promoted.title, '');
      expect(promoted.bodyPlainText.trim(), '');
      expect(promoted.draftJson, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-40: built-in Quill line-height preserves body on title edit; truly unsupported Delta opens in read-only protection without overwriting DB on draft timer, paused, or Back', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final t0 = DateTime(2026, 12, 29, 7, 0);

      // Part A: Built-in Quill line-height: 1.5 opens, edits title, and keeps body intact
      const lineHeightDelta =
          '[{"insert":"important"},{"insert":"\\n","attributes":{"line-height":1.5}}]';
      await db.into(db.notes).insert(
            NotesCompanion.insert(
              id: 'bug40-lh',
              title: const Value('Official'),
              bodyDeltaJson: lineHeightDelta,
              plainFolded: const Value('official important'),
              createdAt: t0,
              updatedAt: t0,
            ),
          );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('unreadable_note_banner')), findsNothing);
      final lhQuill =
          tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
      expect(lhQuill.document.toPlainText().trim(), 'important');

      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Official'),
        'changed',
      );
      await tester.pump();

      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      final savedLh = (await repo.getNoteById('bug40-lh'))!;
      expect(savedLh.title, 'changed');
      expect(savedLh.bodyPlainText.trim(), 'important');
      expect(savedLh.bodyDeltaJson.contains('line-height'), isTrue);
      await repo.deleteNote('bug40-lh');

      // Part B: Truly unsupported official Delta enters read-only protection mode
      const unknownAttrDelta =
          '[{"insert":"important"},{"insert":"\\n","attributes":{"future-attr":"v2"}}]';
      await db.into(db.notes).insert(
            NotesCompanion.insert(
              id: 'bug40-readonly',
              title: const Value('Official'),
              bodyDeltaJson: unknownAttrDelta,
              plainFolded: const Value('official important'),
              createdAt: t0,
              updatedAt: t0,
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      // Shows warning banner and displays extracted plain text 'important'
      expect(find.byKey(const Key('unreadable_note_banner')), findsOneWidget);
      final roQuill =
          tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
      expect(roQuill.readOnly, isTrue);
      expect(roQuill.document.toPlainText().trim(), 'important');

      // Title field is readOnly; even programmatic mutation + 11s draft timer + paused + Back
      // must NOT overwrite the original SQLite row!
      final roTitleField = tester.widget<TextField>(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Official'),
      );
      expect(roTitleField.readOnly, isTrue);
      roTitleField.controller!.text = 'changed';
      await tester.pump(const Duration(seconds: 11));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      final untouched = (await repo.getNoteById('bug40-readonly'))!;
      expect(untouched.title, 'Official');
      expect(untouched.bodyDeltaJson, unknownAttrDelta);
      expect(untouched.draftJson, isNull);
      expect(untouched.updatedAt, t0);

      // Reopen and create a non-destructive plain-text copy (BUG-43)
      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('recover_unreadable_note_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('unreadable_note_banner')), findsNothing);
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Official'),
        'Recovered',
      );
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      // Original unreadable note stays 100% intact; new copy has 'Recovered' / 'important'
      final originalStillIntact = (await repo.getNoteById('bug40-readonly'))!;
      expect(originalStillIntact.title, 'Official');
      expect(originalStillIntact.bodyDeltaJson, unknownAttrDelta);
      expect(originalStillIntact.updatedAt, t0);

      final allAfterRecover = await repo.getAllNotes();
      final recoveredCopy = allAfterRecover.firstWhere((n) => n.title == 'Recovered');
      expect(recoveredCopy.id, isNot('bug40-readonly'));
      expect(recoveredCopy.bodyPlainText.trim(), 'important');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-42: unreadable official note with valid draft (older, newer, or empty) stays read-only across paused/Back/timer and lets user open draft as a non-destructive copy', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final officialTime = DateTime(2026, 12, 29, 12, 0);
      const futureDelta =
          '[{"insert":{"future":"key"}},{"insert":"important"},{"insert":"\\n"}]';

      final scenarios = <(String, NoteDraft)>[
        (
          'older',
          NoteDraft(
            title: 'Old draft',
            bodyDeltaJson: jsonEncode([
              {'insert': 'draft\n'},
            ]),
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            savedAt: DateTime(2026, 12, 20, 12, 0),
          ),
        ),
        (
          'newer',
          NoteDraft(
            title: 'New draft',
            bodyDeltaJson: jsonEncode([
              {'insert': 'newer draft\n'},
            ]),
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            savedAt: DateTime(2026, 12, 30, 12, 0),
          ),
        ),
        (
          'empty',
          NoteDraft(
            title: '',
            bodyDeltaJson: kEmptyDeltaJson,
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            savedAt: DateTime(2026, 12, 30, 12, 5),
          ),
        ),
      ];

      for (final (label, draft) in scenarios) {
        final id = 'bug42-$label';
        final encodedDraft = NoteJsonCodec.encodeDraft(draft);
        await db.into(db.notes).insert(
              NotesCompanion.insert(
                id: id,
                title: const Value('Official'),
                bodyDeltaJson: futureDelta,
                plainFolded: const Value('official important'),
                createdAt: officialTime,
                updatedAt: officialTime,
                draftJson: Value(encodedDraft),
              ),
            );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Official'));
        await tester.pumpAndSettle();

        // Must enter read-only protection mode and expose non-destructive draft copy
        expect(
          find.byKey(const Key('unreadable_note_banner')),
          findsOneWidget,
          reason: 'scenario=$label',
        );
        expect(
          find.byKey(const Key('open_draft_as_copy_button')),
          findsOneWidget,
          reason: 'scenario=$label',
        );

        // 11s draft timer + paused + Back without user action must leave DB untouched
        await tester.pump(const Duration(seconds: 11));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.icon is Icon &&
                (w.icon as Icon).icon == Icons.arrow_back_rounded,
          ),
        );
        await tester.pumpAndSettle();

        final stored = (await repo.getNoteById(id))!;
        expect(stored.bodyDeltaJson, futureDelta, reason: 'scenario=$label');
        expect(stored.draftJson, encodedDraft, reason: 'scenario=$label');
        expect(stored.updatedAt, officialTime, reason: 'scenario=$label');

        // For non-empty draft, verify 'Open draft as copy' creates a separate editable note
        if (label == 'older') {
          await tester.tap(find.text('Official'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('open_draft_as_copy_button')));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('unreadable_note_banner')), findsNothing);
          final copyQuill =
              tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
          expect(copyQuill.readOnly, isFalse);
          expect(copyQuill.document.toPlainText().trim(), 'draft');

          final originalAfterCopy = (await repo.getNoteById(id))!;
          expect(originalAfterCopy.bodyDeltaJson, futureDelta);
          expect(originalAfterCopy.draftJson, encodedDraft);
          expect(originalAfterCopy.updatedAt, officialTime);
        }

        // Clean up notes before next scenario
        for (final n in await repo.getAllNotes()) {
          await repo.deleteNote(n.id);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      }
    });

    testWidgets('BUG-43: truncated JSON and embed-only Delta disable plain-text recovery button and never replace original data with empty newline', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final t0 = DateTime(2026, 12, 29, 15, 0);

      for (final (label, rawDelta) in <(String, String)>[
        ('truncated-json', '[{"insert":"important'),
        ('embed-only', '[{"insert":{"unknown":"x"}},{"insert":"\\n"}]'),
      ]) {
        final id = 'bug43-$label';
        await db.into(db.notes).insert(
              NotesCompanion.insert(
                id: id,
                title: const Value('Original'),
                bodyDeltaJson: rawDelta,
                plainFolded: const Value('original'),
                createdAt: t0,
                updatedAt: t0,
              ),
            );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Original'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('unreadable_note_banner')), findsOneWidget);
        final recoverBtn = tester.widget<TextButton>(
          find.byKey(const Key('recover_unreadable_note_button')),
        );
        // Must be disabled when no text could be extracted!
        expect(recoverBtn.onPressed, isNull, reason: 'label=$label');

        // Attempting to tap disabled button + 11s timer + paused + Back
        await tester.tap(find.byKey(const Key('recover_unreadable_note_button')));
        await tester.pump(const Duration(seconds: 11));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.icon is Icon &&
                (w.icon as Icon).icon == Icons.arrow_back_rounded,
          ),
        );
        await tester.pumpAndSettle();

        final stored = (await repo.getNoteById(id))!;
        expect(stored.title, 'Original', reason: 'label=$label');
        expect(stored.bodyDeltaJson, rawDelta, reason: 'label=$label');
        expect(stored.updatedAt, t0, reason: 'label=$label');

        await repo.deleteNote(id);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      }
    });

    testWidgets('BUG-41: Back keeps editor and unsaved content open with error feedback when save fails (both repository rejection and invalid runtime attribute), and succeeds on retry', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final toggleRepo = _ToggleRejectSaveRepository(db);
      toggleRepo.rejectSaves = false;
      final note = _makeNote(
        id: 'bug41-note',
        title: 'Official',
        bodyText: 'important',
      );
      await toggleRepo.saveNote(note);
      toggleRepo.rejectSaves = true;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            noteRepositoryProvider.overrideWithValue(toggleRepo),
          ],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      // Edit document: prepend 'new '
      final quillCtrl =
          tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
      quillCtrl.replaceText(
        0,
        0,
        'new ',
        const TextSelection.collapsed(offset: 4),
      );
      await tester.pump();

      // 1. Repository rejects save -> Back MUST NOT close editor!
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EditorScreen), findsOneWidget);
      expect(quillCtrl.document.toPlainText().trim(), 'new important');
      expect(find.byType(SnackBar), findsOneWidget);

      // 2. Also test codec rejection via out-of-domain runtime attribute (indent: 99 > 16)
      toggleRepo.rejectSaves = false;
      final lastNewlineOffset = quillCtrl.document.length - 1;
      quillCtrl.formatText(
        lastNewlineOffset,
        1,
        Attribute.clone(Attribute.indent, 99),
      );
      await tester.pump();

      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      // Still open with unsaved text intact!
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(quillCtrl.document.toPlainText().trim(), 'new important');

      // 3. Remove invalid attribute and retry Back -> saves and closes cleanly!
      quillCtrl.formatText(
        lastNewlineOffset,
        1,
        Attribute.clone(Attribute.indent, null),
      );
      await tester.pump();

      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.icon is Icon &&
              (w.icon as Icon).icon == Icons.arrow_back_rounded,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EditorScreen), findsNothing);
      final saved = (await toggleRepo.getNoteById('bug41-note'))!;
      expect(saved.bodyPlainText.trim(), 'new important');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-44: deleting newly created copy (plain-text or draft) shows Undo SnackBar and restores copy ID + unsaved edits while keeping original intact', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final t0 = DateTime(2026, 12, 29, 12, 0);
      const futureDelta =
          '[{"insert":{"future":"key"}},{"insert":"important"},{"insert":"\\n"}]';
      final validDraft = NoteJsonCodec.encodeDraft(
        NoteDraft(
          title: 'Draft Copy',
          bodyDeltaJson: jsonEncode([
            {'insert': 'draft text\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 30, 1, 0),
        ),
      );

      for (final buttonKey in const [
        Key('recover_unreadable_note_button'),
        Key('open_draft_as_copy_button'),
      ]) {
        const origId = 'bug44-orig';
        await db.into(db.notes).insert(
              NotesCompanion.insert(
                id: origId,
                title: const Value('Official'),
                bodyDeltaJson: futureDelta,
                plainFolded: const Value('official important'),
                createdAt: t0,
                updatedAt: t0,
                draftJson: Value(validDraft),
              ),
            );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Official'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(buttonKey));
        await tester.pumpAndSettle();

        final allAfterCopy = await repo.getAllNotes();
        expect(allAfterCopy.length, 2);
        final createdCopy = allAfterCopy.firstWhere((n) => n.id != origId);

        // Make an unsaved edit on the copy before deleting
        final copyQuill =
            tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;
        copyQuill.replaceText(
          0,
          0,
          'unsaved ',
          const TextSelection.collapsed(offset: 8),
        );
        await tester.pump();

        // Tap Delete inside the copy's EditorScreen
        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.icon is Icon &&
                (w.icon as Icon).icon == Icons.delete_outline_rounded,
          ),
        );
        await tester.pumpAndSettle();

        expect((await repo.getAllNotes()).length, 1);
        expect(find.byType(SnackBarAction), findsOneWidget);

        // Tap Undo -> restores exact copy ID + unsaved edit while keeping original intact
        await tester.tap(find.byType(SnackBarAction));
        await tester.pumpAndSettle();

        final restoredCopy = (await repo.getNoteById(createdCopy.id))!;
        final restoredDraft = NoteJsonCodec.tryDecodeDraft(restoredCopy.draftJson);
        expect(restoredDraft, isNotNull);
        expect(
          Note.extractPlainTextFromDeltaJson(restoredDraft!.bodyDeltaJson),
          startsWith('unsaved '),
        );

        final origAfter = (await repo.getNoteById(origId))!;
        expect(origAfter.bodyDeltaJson, futureDelta);
        expect(origAfter.draftJson, validDraft);

        for (final n in await repo.getAllNotes()) {
          await repo.deleteNote(n.id);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      }
    });

    testWidgets('BUG-45: list search and editor search agree (R10) when official Delta is unreadable and a valid draft exists', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final repo = NoteRepository(db);
      final t0 = DateTime(2026, 12, 29, 12, 0);
      const futureDelta =
          '[{"insert":{"future":"key"}},{"insert":"important"},{"insert":"\\n"}]';
      final validDraft = NoteJsonCodec.encodeDraft(
        NoteDraft(
          title: 'OtherTitle',
          bodyDeltaJson: jsonEncode([
            {'insert': 'draft\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 30, 1, 0),
        ),
      );

      // Even if plain_folded was stale with 'otherTitle draft', search must match
      // official 'important' (what EditorScreen displays) and NOT 'draft'.
      await db.into(db.notes).insert(
            NotesCompanion.insert(
              id: 'bug45-note',
              title: const Value('Official'),
              bodyDeltaJson: futureDelta,
              plainFolded: const Value('othertitle draft'),
              createdAt: t0,
              updatedAt: t0,
              draftJson: Value(validDraft),
            ),
          );

      expect(await repo.searchNotes('draft'), isEmpty);
      expect(
        await tester.runAsync(() => repo.watchNotes(searchQuery: 'draft').first),
        isEmpty,
      );
      expect((await repo.searchNotes('important')).map((n) => n.id), ['bug45-note']);
      expect(
        (await tester.runAsync(
          () => repo.watchNotes(searchQuery: 'important').first,
        ))!
            .map((n) => n.id),
        ['bug45-note'],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('note_list_search_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('note_list_search_field')),
        'important',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.text('Official'), findsOneWidget);
      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      // Editor carries over 'important' and finds 1/1 in the displayed text!
      expect(find.text('1/1'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets('BUG-46 & BUG-47: copy creation catches saveNote exceptions with SnackBar/retry and prevents duplicate copies on rapid double-tap during slow save', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final customRepo = _ToggleRejectSaveRepository(db)
        ..rejectSaves = false
        ..throwOnSave = true;
      final t0 = DateTime(2026, 12, 29, 12, 0);
      const futureDelta =
          '[{"insert":{"future":"key"}},{"insert":"important"},{"insert":"\\n"}]';
      final validDraft = NoteJsonCodec.encodeDraft(
        NoteDraft(
          title: 'Draft Copy',
          bodyDeltaJson: jsonEncode([
            {'insert': 'draft text\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          savedAt: DateTime(2026, 12, 30, 1, 0),
        ),
      );

      await db.into(db.notes).insert(
            NotesCompanion.insert(
              id: 'bug46-47-orig',
              title: const Value('Official'),
              bodyDeltaJson: futureDelta,
              plainFolded: const Value('official important'),
              createdAt: t0,
              updatedAt: t0,
              draftJson: Value(validDraft),
            ),
          );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            noteRepositoryProvider.overrideWithValue(customRepo),
          ],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Official'));
      await tester.pumpAndSettle();

      // BUG-46: StateError thrown by saveNote -> caught cleanly, SnackBar shown, stays protected
      await tester.tap(find.byKey(const Key('recover_unreadable_note_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('unreadable_note_banner')), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
      expect((await customRepo.getAllNotes()).length, 1);

      // BUG-47: Slow 300ms save + rapid double-tap on both buttons -> only 1 copy created!
      customRepo
        ..throwOnSave = false
        ..saveDelay = const Duration(milliseconds: 300);

      await tester.tap(find.byKey(const Key('recover_unreadable_note_button')));
      await tester.pump(const Duration(milliseconds: 90));
      await tester.tap(
        find.byKey(const Key('recover_unreadable_note_button')),
        warnIfMissed: false,
      );
      await tester.tap(
        find.byKey(const Key('open_draft_as_copy_button')),
        warnIfMissed: false,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect((await customRepo.getAllNotes()).length, 2);
      expect(find.byKey(const Key('unreadable_note_banner')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets(
      'BUG-48: AppBar Back (90ms/260ms), system Back (90ms), and Delete (90ms) during 300ms copy save preserve NoteListScreen, keep original intact, and re-enable after save failure',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        const futureDelta =
            '[{"insert":{"future":"key"}},{"insert":"important"},{"insert":"\\n"}]';
        final validDraft = NoteJsonCodec.encodeDraft(
          NoteDraft(
            title: 'Draft Copy',
            bodyDeltaJson: jsonEncode([
              {'insert': 'draft text\n'},
            ]),
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            savedAt: DateTime(2026, 12, 30, 1, 0),
          ),
        );

        Future<void> runScenario({
          required String origId,
          required Future<void> Function(WidgetTester tester) interruptAction,
        }) async {
          await db.delete(db.notes).go();
          final t0 = DateTime(2026, 12, 29, 12, 0);
          await db.into(db.notes).insert(
                NotesCompanion.insert(
                  id: origId,
                  title: const Value('Official'),
                  bodyDeltaJson: futureDelta,
                  plainFolded: const Value('official important'),
                  createdAt: t0,
                  updatedAt: t0,
                  draftJson: Value(validDraft),
                ),
              );

          final customRepo = _ToggleRejectSaveRepository(db)
            ..rejectSaves = false
            ..saveDelay = const Duration(milliseconds: 300);

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                noteRepositoryProvider.overrideWithValue(customRepo),
              ],
              child: const ChalfNotesApp(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('Official'));
          await tester.pumpAndSettle();

          // Start slow 300ms plain-text copy save.
          await tester.tap(
            find.byKey(const Key('recover_unreadable_note_button')),
          );

          await interruptAction(tester);

          // Wait for copy save and route transition to finish.
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pumpAndSettle();

          // Copy editor is open (no unreadable banner), original note is intact,
          // and exactly one copy was created.
          expect(find.byKey(const Key('unreadable_note_banner')), findsNothing);
          final notes = await customRepo.getAllNotes();
          expect(notes.length, 2);
          final orig = notes.firstWhere((n) => n.id == origId);
          expect(orig.bodyDeltaJson, futureDelta);
          expect(orig.draftJson, validDraft);

          // Copy editor MUST still be able to pop back to NoteListScreen.
          final navState = tester.state<NavigatorState>(find.byType(Navigator));
          expect(navState.canPop(), isTrue);

          // Pressing Back on copy editor returns to NoteListScreen.
          await tester.tap(find.byIcon(Icons.arrow_back_rounded));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('note_list_search_button')),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        }

        // 1. Control: wait for save without interruption.
        await runScenario(
          origId: 'bug48-control',
          interruptAction: (_) async {},
        );

        // 2. AppBar Back at 90ms.
        await runScenario(
          origId: 'bug48-back-90',
          interruptAction: (t) async {
            await t.pump(const Duration(milliseconds: 90));
            final backBtn = t.widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.arrow_back_rounded),
            );
            expect(backBtn.onPressed, isNull);
            await t.tap(
              find.byIcon(Icons.arrow_back_rounded),
              warnIfMissed: false,
            );
          },
        );

        // 3. AppBar Back at 260ms.
        await runScenario(
          origId: 'bug48-back-260',
          interruptAction: (t) async {
            await t.pump(const Duration(milliseconds: 260));
            final backBtn = t.widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.arrow_back_rounded),
            );
            expect(backBtn.onPressed, isNull);
            await t.tap(
              find.byIcon(Icons.arrow_back_rounded),
              warnIfMissed: false,
            );
          },
        );

        // 4. System Back at 90ms (PopScope.onPopInvokedWithResult).
        await runScenario(
          origId: 'bug48-sysback-90',
          interruptAction: (t) async {
            await t.pump(const Duration(milliseconds: 90));
            await t.binding.handlePopRoute();
            await t.pump();
          },
        );

        // 5. AppBar Delete at 90ms.
        await runScenario(
          origId: 'bug48-delete-90',
          interruptAction: (t) async {
            await t.pump(const Duration(milliseconds: 90));
            final deleteBtn = t.widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.delete_outline_rounded),
            );
            expect(deleteBtn.onPressed, isNull);
            await t.tap(
              find.byIcon(Icons.delete_outline_rounded),
              warnIfMissed: false,
            );
          },
        );

        // 6. After save failure, Back and Delete re-enable cleanly.
        await db.delete(db.notes).go();
        final t0 = DateTime(2026, 12, 29, 12, 0);
        await db.into(db.notes).insert(
              NotesCompanion.insert(
                id: 'bug48-fail-recover',
                title: const Value('Official'),
                bodyDeltaJson: futureDelta,
                plainFolded: const Value('official important'),
                createdAt: t0,
                updatedAt: t0,
                draftJson: Value(validDraft),
              ),
            );
        final failRepo = _ToggleRejectSaveRepository(db)
          ..rejectSaves = false
          ..throwOnSave = true;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(failRepo),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Official'));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('recover_unreadable_note_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        // Both Back and Delete are re-enabled after save failure.
        final backBtnAfterFail = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.arrow_back_rounded),
        );
        final deleteBtnAfterFail = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.delete_outline_rounded),
        );
        expect(backBtnAfterFail.onPressed, isNotNull);
        expect(deleteBtnAfterFail.onPressed, isNotNull);

        // Back navigates cleanly to NoteListScreen.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('note_list_search_button')),
          findsOneWidget,
        );

        // Reopen and Delete works cleanly.
        await tester.tap(find.text('Official'));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.delete_outline_rounded));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('note_list_search_button')),
          findsOneWidget,
        );
        expect((await failRepo.getAllNotes()), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });
}
