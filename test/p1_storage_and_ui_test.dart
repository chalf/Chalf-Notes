import 'dart:async';
import 'dart:convert';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:chalf_notes/features/editor/editor_auto_saver.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Note _makeNote({
  required String id,
  String title = '',
  String bodyText = '',
  List<Stroke> strokes = const <Stroke>[],
  DateTime? createdAt,
  DateTime? updatedAt,
}) {
  final now = createdAt ?? DateTime(2026, 12, 28, 10, 0);
  final deltaJson = jsonEncode([
    {'insert': '$bodyText\n'},
  ]);
  return Note(
    id: id,
    title: title,
    bodyDeltaJson: deltaJson,
    strokes: strokes,
    pageWidth: kDefaultPageWidth,
    plainFolded: NoteJsonCodec.foldPlainText(title, bodyText),
    createdAt: now,
    updatedAt: updatedAt ?? now,
  );
}

class _DelayedRepository extends NoteRepository {
  _DelayedRepository(super.db);
  final readGate = Completer<void>();
  final writeGate = Completer<void>();
  final writing = Completer<void>();

  @override
  Future<Note?> getNoteById(String id) async {
    await readGate.future;
    return _makeNote(id: id, title: 'Loaded');
  }

  @override
  Future<bool> saveNote(Note note) async {
    writing.complete();
    await writeGate.future;
    return super.saveNote(note);
  }
}

void main() {
  group('P1 regression', () {
    late AppDatabase db;
    late NoteRepository repo;
    late Note note;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
      note = _makeNote(id: 'p1', title: 'Original');
    });
    tearDown(() => db.close());

    for (final origin in ['draft', 'existing', 'paused']) {
      test('empty $origin note survives only after official save', () async {
        final saver = EditorAutoSaver(
          repository: repo,
          isNewNote: origin != 'existing',
          buildSnapshot: (_) => note,
        );
        addTearDown(saver.dispose);
        if (origin == 'existing') {
          await repo.saveNote(note);
        } else {
          saver.markDirty();
          if (origin == 'paused') {
            expect(await saver.saveOfficial(), isTrue);
          } else {
            expect(await saver.saveDraft(), isTrue);
            expect((await repo.getNoteById(note.id))?.draftJson, isNotNull);
          }
        }
        note = _makeNote(id: note.id);
        saver.markDirty();
        final saved = await saver.saveOfficial();
        final stored = await repo.getNoteById(note.id);
        if (origin == 'draft') {
          expect(stored, isNull);
          expect(saved, isFalse);
        } else {
          expect(stored!.isContentEmpty, isTrue);
          expect(saved, isTrue);
        }
      });
    }

    test(
      'edits during official save stay dirty and reach the next draft',
      () async {
        final delayed = _DelayedRepository(db);
        final saver = EditorAutoSaver(
          repository: delayed,
          isNewNote: true,
          buildSnapshot: (_) => note,
        );
        addTearDown(saver.dispose);
        saver.markDirty();
        final pending = saver.saveOfficial();
        await delayed.writing.future;
        note = _makeNote(id: note.id, title: 'Next');
        saver.markDirty();
        delayed.writeGate.complete();
        await pending;
        expect(saver.isDirty, isTrue);
        expect(saver.status, SaveStatus.dirty);
        await saver.saveDraft();
        final stored = await repo.getNoteById(note.id);
        expect(NoteJsonCodec.tryDecodeDraft(stored!.draftJson!)!.title, 'Next');
      },
    );

    Future<void> openList(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [noteRepositoryProvider.overrideWithValue(repo)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> closeList(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }

    testWidgets('back during loading disposes the editor safely', (
      tester,
    ) async {
      await repo.saveNote(note);
      final delayed = _DelayedRepository(db);
      repo = delayed;
      await openList(tester);
      await tester.tap(find.text(note.title));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();
      expect(find.text(note.title), findsOneWidget);
      delayed.readGate.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
      await closeList(tester);
    });

    testWidgets('title selection leaves updatedAt unchanged, typing saves', (
      tester,
    ) async {
      await repo.saveNote(note);
      await openList(tester);
      for (final edit in [false, true]) {
        await tester.tap(find.text(note.title));
        await tester.pumpAndSettle();
        final title = find.byType(TextField).first;
        await tester.tap(title);
        await tester.pump();
        if (edit) await tester.enterText(title, 'Original!');
        await tester.tap(find.byTooltip('Quay lại'));
        await tester.pumpAndSettle();
        final stored = await repo.getNoteById(note.id);
        if (edit) {
          expect(stored!.title, 'Original!');
        } else {
          expect(stored!.updatedAt, note.updatedAt);
        }
      }
      await closeList(tester);
    });

    Future<Note> seedDraft() async {
      await repo.saveNote(note);
      await repo.saveDraft(
        baseNote: note,
        draft: NoteDraft(
          title: 'Draft',
          bodyDeltaJson: kEmptyDeltaJson,
          strokes: const [],
          pageWidth: note.pageWidth,
          savedAt: DateTime(2026, 12, 29),
        ),
      );
      return (await repo.getNoteById(note.id))!;
    }

    test(
      'repository restores deleted row including its pending draft',
      () async {
        final before = await seedDraft();
        await repo.deleteNote(before.id);
        await repo.restoreNote(before);
        final after = await repo.getNoteById(before.id);
        expect(after!.draftJson, before.draftJson);
        expect(after.updatedAt, before.updatedAt);
        expect(after.plainFolded, before.plainFolded);
        expect(after.title, before.title);
      },
    );

    testWidgets('undo restores the draft and timestamp', (tester) async {
      final before = await seedDraft();
      await openList(tester);
      await tester.tap(find.byTooltip('Xóa ghi chú'));
      await tester.pumpAndSettle();
      expect(await repo.getNoteById(note.id), isNull);
      await tester.tap(find.text('Hoàn tác'));
      await tester.pumpAndSettle();
      final after = await repo.getNoteById(note.id);
      expect(after!.draftJson, before.draftJson);
      expect(after.updatedAt, before.updatedAt);
      await closeList(tester);
    });
  });

  group('NoteJsonCodec (versioned JSON)', () {
    test('round-trips Note with version=1, delta, and raw strokes', () {
      final stroke = const Stroke(
        id: 'st-1',
        tool: 'fountain',
        colorArgb: 0xFFEF806C,
        sizeLevel: 15,
        points: [
          StrokePoint(x: 10.5, y: 20.0, pressure: 0.4, timestampMs: 0),
          StrokePoint(x: 35.0, y: 42.5, pressure: 0.7, timestampMs: 16),
        ],
      );
      final original = _makeNote(
        id: 'note-1',
        title: 'Ghi chú tiếng Việt',
        bodyText: 'Trường học Việt Nam',
        strokes: [stroke],
      );

      final encoded = NoteJsonCodec.encodeNote(original);
      final rawMap = jsonDecode(encoded) as Map<String, dynamic>;
      expect(rawMap['version'], NoteJsonCodec.currentVersion);

      final decoded = NoteJsonCodec.decodeNote(encoded);
      expect(decoded.id, original.id);
      expect(decoded.title, original.title);
      expect(decoded.bodyPlainText, 'Trường học Việt Nam\n');
      expect(decoded.strokes.length, 1);
      expect(decoded.strokes.first.points.length, 2);
      expect(decoded.strokes.first.colorArgb, 0xFFEF806C);
    });

    test('rejects unsupported future schema version', () {
      final futureJson = jsonEncode({'version': 99, 'id': 'x'});
      expect(() => NoteJsonCodec.decodeNote(futureJson), throwsFormatException);
    });

    test('round-trips NoteDraft with version=1', () {
      final draft = NoteDraft(
        title: 'Nháp 1',
        bodyDeltaJson: jsonEncode([
          {'insert': 'Nội dung nháp\n'},
        ]),
        strokes: const <Stroke>[],
        pageWidth: 1000.0,
        savedAt: DateTime(2026, 12, 28, 12, 0),
      );
      final raw = NoteJsonCodec.encodeDraft(draft);
      expect((jsonDecode(raw) as Map)['version'], 1);

      final decoded = NoteJsonCodec.tryDecodeDraft(raw);
      expect(decoded, isNotNull);
      expect(decoded!.title, 'Nháp 1');
      expect(
        Note.extractPlainTextFromDeltaJson(decoded.bodyDeltaJson),
        'Nội dung nháp\n',
      );
    });
  });

  group('NoteRepository + Drift AppDatabase', () {
    late AppDatabase db;
    late NoteRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('does not create DB record for empty new note', () async {
      final empty = _makeNote(id: 'empty-1', title: '   ', bodyText: '  ');
      expect(await repo.saveNote(empty), isFalse);
      expect(await repo.getAllNotes(), isEmpty);

      final emptyDraft = NoteDraft(
        title: '',
        bodyDeltaJson: kEmptyDeltaJson,
        strokes: const <Stroke>[],
        pageWidth: 1000,
        savedAt: DateTime(2026, 12, 28),
      );
      expect(await repo.saveDraft(baseNote: empty, draft: emptyDraft), isFalse);
      expect(await repo.getAllNotes(), isEmpty);
    });

    test('CRUD and sorting work as expected', () async {
      final n1 = _makeNote(
        id: '1',
        title: 'Beta',
        bodyText: 'B',
        createdAt: DateTime(2026, 12, 28, 8, 0),
        updatedAt: DateTime(2026, 12, 28, 9, 0),
      );
      final n2 = _makeNote(
        id: '2',
        title: 'Alpha',
        bodyText: 'A',
        createdAt: DateTime(2026, 12, 28, 7, 0),
        updatedAt: DateTime(2026, 12, 28, 11, 0),
      );

      expect(await repo.saveNote(n1), isTrue);
      expect(await repo.saveNote(n2), isTrue);

      final byUpdatedDesc = await repo.getAllNotes(
        sortOrder: NoteSortOrder.updatedDesc,
      );
      expect(byUpdatedDesc.map((n) => n.id), ['2', '1']);

      final byUpdatedAsc = await repo.getAllNotes(
        sortOrder: NoteSortOrder.updatedAsc,
      );
      expect(byUpdatedAsc.map((n) => n.id), ['1', '2']);

      final byTitleAsc = await repo.getAllNotes(
        sortOrder: NoteSortOrder.titleAsc,
      );
      expect(byTitleAsc.map((n) => n.id), ['2', '1']);

      await repo.deleteNote('1');
      final remaining = await repo.getAllNotes();
      expect(remaining.map((n) => n.id), ['2']);
    });

    test('saveDraft stores draftJson and saveNote clears it', () async {
      final note = _makeNote(id: 'n1', title: 'Bản gốc', bodyText: 'Cũ');
      await repo.saveNote(note);

      final draft = NoteDraft(
        title: 'Bản nháp',
        bodyDeltaJson: jsonEncode([
          {'insert': 'Mới\n'},
        ]),
        strokes: const <Stroke>[],
        pageWidth: 1000,
        savedAt: DateTime(2026, 12, 28, 12, 30),
      );
      expect(await repo.saveDraft(baseNote: note, draft: draft), isTrue);

      final withDraft = await repo.getNoteById('n1');
      expect(withDraft?.title, 'Bản gốc');
      expect(withDraft?.draftJson, isNotNull);

      final official = _makeNote(id: 'n1', title: 'Bản nháp', bodyText: 'Mới');
      await repo.saveNote(official);

      final afterOfficial = await repo.getNoteById('n1');
      expect(afterOfficial?.title, 'Bản nháp');
      expect(afterOfficial?.draftJson, isNull);
    });
  });

  group('EditorAutoSaver (10s draft + official save)', () {
    late AppDatabase db;
    late NoteRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('debounces draft save and clears draft on official save', () async {
      var title = 'Đang viết';
      var body = 'Nội dung 1';
      final saver = EditorAutoSaver(
        repository: repo,
        isNewNote: true,
        draftDelay: const Duration(milliseconds: 60),
        buildSnapshot: (now) => _makeNote(
          id: 'auto-1',
          title: title,
          bodyText: body,
          updatedAt: now,
        ),
      );

      saver.markDirty();
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(await repo.getNoteById('auto-1'), isNull);

      // Edit again before delay expires -> resets timer
      body = 'Nội dung 2';
      saver.markDirty();
      await Future<void>.delayed(const Duration(milliseconds: 90));

      final drafted = await repo.getNoteById('auto-1');
      expect(drafted, isNotNull);
      expect(drafted!.draftJson, isNotNull);
      expect(saver.status, SaveStatus.draftSaved);

      // Official save promotes & clears draftJson
      title = 'Hoàn tất';
      saver.markDirty();
      expect(await saver.saveOfficial(), isTrue);

      final official = await repo.getNoteById('auto-1');
      expect(official!.title, 'Hoàn tất');
      expect(official.draftJson, isNull);
      expect(saver.status, SaveStatus.saved);

      saver.dispose();
    });
  });

  group('P1 UI Flow — NoteListScreen & EditorScreen', () {
    testWidgets('empty note is not saved; non-empty note is saved and listed', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      final db = AppDatabase(NativeDatabase.memory());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Empty state
      expect(find.text('Chưa có ghi chú nào'), findsOneWidget);

      // Open settings, switch to English and Dark theme
      await tester.tap(find.byTooltip('Cài đặt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();

      // Switch back to Vietnamese and close sheet
      await tester.tap(find.text('Tiếng Việt'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('Cài đặt'))).pop();
      await tester.pumpAndSettle();

      // Open new note and immediately go back without typing -> must NOT save
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();
      expect(find.text('Chưa có ghi chú nào'), findsOneWidget);

      // Open new note, enter title, go back -> must save and show in list
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Ghi chú P1');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();

      expect(find.text('Ghi chú P1'), findsOneWidget);

      // Delete from list
      await tester.tap(find.byTooltip('Xóa ghi chú'));
      await tester.pumpAndSettle();
      expect(find.text('Chưa có ghi chú nào'), findsOneWidget);

      // Cleanly unmount ProviderScope & flush Drift's zero-duration stream
      // close timer before testWidgets invariant check.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.runAsync(() => db.close());
    });
  });
}
