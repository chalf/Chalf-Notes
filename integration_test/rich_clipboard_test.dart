// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late NoteRepository repo;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = NoteRepository(db);
  });
  tearDown(() => db.close());
  Widget buildApp() => ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      noteRepositoryProvider.overrideWithValue(repo),
    ],
    child: const ChalfNotesApp(),
  );
  Future<void> flushIo(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  for (final acrossNotes in [false, true]) {
    testWidgets('rich text paste acrossNotes=$acrossNotes keeps heading, '
        'inline styles, undo and saved content', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      final now = DateTime(2026, 12, 30);
      const heading = [
        {
          'insert': 'Abc',
          'attributes': {'bold': true, 'size': '21', 'color': '#FF0000'},
        },
        {
          'insert': '\n',
          'attributes': {'header': 1},
        },
      ];
      for (final title in ['Source', 'Target']) {
        await repo.saveNote(
          Note(
            id: title,
            title: title,
            bodyDeltaJson: jsonEncode([
              if (title == 'Source') ...heading,
              {'insert': '\n'},
            ]),
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: title.toLowerCase(),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
      await tester.pumpWidget(buildApp());
      await flushIo(tester);
      Future<void> open(String title) async {
        await tester.tap(find.text(title));
        await flushIo(tester);
      }

      Future<void> close() async {
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);
      }

      QuillEditor editor() =>
          tester.widget<QuillEditor>(find.byType(QuillEditor));
      void checkRenderedWord() {
        final lines = tester
            .widgetList<RichText>(
              find.descendant(
                of: find.byType(QuillEditor),
                matching: find.byType(RichText),
              ),
            )
            .where((line) => line.text.toPlainText() == 'Abc');
        expect(lines.length, acrossNotes ? 1 : 2);
        final span = lines.last.text;
        final leaf = span.getSpanForPosition(const TextPosition(offset: 1))!;
        final style = span.style!.merge(leaf.style);
        expect(style.fontWeight, FontWeight.bold);
        expect(style.fontSize, 21);
        expect(style.color, const Color(0xFFFF0000));
      }

      Offset point(int offset) {
        final render = editor().config.editorKey!.currentState!.renderEditor;
        final box = render.getLocalRectForCaret(TextPosition(offset: offset));
        return render.localToGlobal(box.center);
      }

      Future<void> hold(int offset) async {
        final gesture = await tester.startGesture(point(offset));
        await tester.pump(const Duration(milliseconds: 800));
        await gesture.up();
        await flushIo(tester);
      }

      MaterialLocalizations labels() =>
          MaterialLocalizations.of(tester.element(find.byType(QuillEditor)));
      Future<void> choose(String label) async {
        final item = find.text(label);
        for (var i = 0; i < 30 && item.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(item);
        await flushIo(tester);
      }

      await open('Source');
      await hold(1);
      await choose(labels().copyButtonLabel);
      expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, 'Abc');
      if (acrossNotes) {
        await close();
        await open('Target');
      }
      final c = editor().controller;
      final start = acrossNotes ? 0 : 4;
      // Open the menu directly, even on a newly opened, unfocused note.
      await hold(start);
      expect(editor().focusNode.hasFocus, isTrue);
      expect(await Clipboard.hasStrings(), isTrue);
      expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, 'Abc');
      final original = c.document.toDelta().toJson();
      await choose(labels().pasteButtonLabel);
      final expected = [if (!acrossNotes) ...heading, ...heading];
      expect(c.document.toDelta().toJson(), expected);
      checkRenderedWord();
      expect(c.selection.extentOffset, start + 3);
      await tester.tap(find.byIcon(Icons.undo_rounded));
      await tester.pumpAndSettle();
      expect(c.document.toDelta().toJson(), original);
      await tester.tap(find.byIcon(Icons.redo_rounded));
      await tester.pumpAndSettle();
      expect(c.document.toDelta().toJson(), expected);
      await close();
      await open(acrossNotes ? 'Target' : 'Source');
      expect(editor().controller.document.toDelta().toJson(), expected);
      checkRenderedWord();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });
  }
}
