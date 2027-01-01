// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';
import 'package:flutter/services.dart';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/attachment_storage.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/features/editor/media/media_picker_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'dart:convert';

class _PdfPicker extends MediaPickerService {
  _PdfPicker(this.file);
  final File file;
  @override
  Future<PickedMediaFile?> pickPdfFile() async =>
      PickedMediaFile(path: file.path, name: 'Chalf-P3-107.pdf');

  @override
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async => [];
}

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (target.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(target, findsOneWidget);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final action in ['one', 'repeat', 'type']) {
    testWidgets('R15 Delete $action', (tester) async {
      final testRoot = await (await getTemporaryDirectory()).createTemp(
        'p107_',
      );
      final pdfFile = await File(
        p.join(testRoot.path, 'Chalf-P3-107.pdf'),
      ).writeAsBytes(tapPagesPdf(false));
      final picker = _PdfPicker(pdfFile);
      final db = AppDatabase(NativeDatabase.memory());
      final repo = NoteRepository(db);
      final storage = AttachmentStorage(
        rootDirProvider: () async => testRoot,
        initialRootDir: testRoot,
      );

      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await db.close();
        if (testRoot.existsSync()) {
          testRoot.deleteSync(recursive: true);
        }
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            noteRepositoryProvider.overrideWithValue(repo),
            attachmentStorageProvider.overrideWithValue(storage),
            mediaPickerServiceProvider.overrideWithValue(picker),
          ],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open a new note
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor).first);
      final ctrl = editor.controller;
      ctrl.replaceText(0, 0, 'Intro', const TextSelection.collapsed(offset: 5));
      await tester.pumpAndSettle();
      final insert = find.byKey(const Key('editor_insert_button'));
      await _waitFor(tester, insert);
      await tester.tap(insert);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_pdf_action')));
      final first = find.byKey(const Key('pdf_background_page_0'));
      await _waitFor(tester, first);
      await _waitFor(
        tester,
        find.descendant(of: first, matching: find.byType(RawImage)),
      );
      await tester.pumpAndSettle();
      final body = tester.widget<QuillEditor>(find.byType(QuillEditor).first);
      final page = find.byKey(const Key('pdf_background_page_9'));
      await tester.ensureVisible(page);
      await tester.pumpAndSettle();
      final paper = tester.getRect(page);
      await tester.tapAt(Offset(paper.center.dx, paper.top + 160));
      await tester.pumpAndSettle();
      final c = body.controller;
      final pos = c.selection.extentOffset;
      c.replaceText(
        pos,
        0,
        'Tiếng Việt',
        TextSelection.collapsed(offset: pos + 10),
      );
      await tester.pumpAndSettle();
      final before = jsonEncode(c.document.toDelta().toJson());
      final r = body.config.editorKey!.currentState!.renderEditor;
      Offset loc(int p) => r.localToGlobal(
        r.getLocalRectForCaret(TextPosition(offset: p)).center,
      );
      await tester.tapAt(loc(pos));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(c.selection.extentOffset, 5);
      final old = loc(5);
      final originalY = loc(pos).dy - tester.getRect(page).top;
      final heights = <double>[];
      final textPositions = <double>[];
      for (var i = 1; i <= (action == 'repeat' ? 4 : 1); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        final a = c.selection.extentOffset;
        heights.add(r.getLocalRectForCaret(c.selection.extent).height);
        final idx = c.document.toPlainText().indexOf('Tiếng Việt');
        expect(idx, greaterThan(0));
        textPositions.add(loc(idx).dy - tester.getRect(page).top);
        debugPrint(
          'R15 $action Delete $i old=$old now=${loc(a)} height=${heights.last} textY=${textPositions.last} originalY=$originalY delta=${jsonEncode(c.document.toDelta().toJson())}',
        );
      }
      final actual = loc(c.selection.extentOffset);
      if (action == 'type') {
        final offset = c.selection.extentOffset;
        c.replaceText(
          offset,
          0,
          'Z',
          TextSelection.collapsed(offset: offset + 1),
        );
        await tester.pumpAndSettle();
        debugPrint(
          'R15 typed at ${loc(c.selection.extentOffset)} text=${jsonEncode(c.document.toPlainText())}',
        );
        expect(c.document.toPlainText(), startsWith('IntroZ'));
      }
      final after = jsonEncode(c.document.toDelta().toJson());
      if (action == 'one' && after != before) {
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(jsonEncode(c.document.toDelta().toJson()), before);
        await tester.tap(find.byIcon(Icons.redo_rounded));
        await tester.pumpAndSettle();
        expect(jsonEncode(c.document.toDelta().toJson()), after);
      }
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      final note = (await repo.getAllNotes()).single;
      expect(note.bodyDeltaJson, after);
      await tester.tap(find.textContaining('Intro').first);
      await _waitFor(tester, find.byType(QuillEditor));
      await _waitFor(tester, page);
      await tester.pumpAndSettle();
      final opened = tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller;
      expect(jsonEncode(opened.document.toDelta().toJson()), after);
      debugPrint('R15 $action reopened OK');
      if (action == 'one') expect(actual.dx, closeTo(old.dx, 2));
      if (action == 'repeat') {
        expect(textPositions.last, greaterThan(originalY - 200));
        expect(heights, everyElement(lessThan(60)));
      }
    });
  }
}

Uint8List tapPagesPdf(bool tall) {
  String stream(String color) {
    final data = '$color rg 12 382 36 6 re f\n';
    return '<< /Length ${data.length} >>\nstream\n${data}endstream';
  }

  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(500, (i) => "${i + 3} 0 R").join(" ")}] /Count 500 >>',
    for (var i = 0; i < 500; i++)
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 ${i == 1
          ? 200
          : tall
          ? 1800
          : 400}] /Resources << >> /Contents ${i == 1 ? 504 : 503} 0 R >>',
    stream('0 0.35 0.9'),
    stream('0 0.65 0.35'),
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final start = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$start\n%%EOF\n',
  );
  return ascii.encode(pdf.toString());
}
