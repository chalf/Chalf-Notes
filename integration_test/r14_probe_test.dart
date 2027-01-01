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
  for (final action in ['wrap', 'shift', 'select']) {
    testWidgets('R14 $action', (tester) async {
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
      final text = action == 'wrap'
          ? 'Ghi chú tiếng Việt có nhiều dòng và tự xuống dòng. ' * 5
          : 'Intro';
      ctrl.replaceText(0, 0, text, TextSelection.collapsed(offset: 0));
      await tester.pumpAndSettle();
      if (action == 'wrap') {
        final r = editor.config.editorKey!.currentState!.renderEditor;
        Offset loc(TextPosition p) =>
            r.localToGlobal(r.getLocalRectForCaret(p).center);
        final first = loc(const TextPosition(offset: 0));
        final p = Offset(
          tester.getRect(find.byType(QuillEditor)).right - 4,
          first.dy,
        );
        final intended = r.getPositionForOffset(p);
        await tester.tapAt(p);
        await tester.pumpAndSettle();
        debugPrint(
          'R14 wrap point=$p intended=$intended before=${loc(intended)} selection=${ctrl.selection} after=${loc(ctrl.selection.extent)}',
        );
        expect(loc(ctrl.selection.extent).dy, closeTo(first.dy, 4));
        return;
      }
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
      if (action == 'select') {
        addTearDown(() => SystemChrome.setPreferredOrientations([]));
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
        ]);
        for (var k = 0; k < 25; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final word = loc(pos + 2);
        await tester.longPressAt(word);
        await tester.pumpAndSettle();
        debugPrint(
          'R14 select tap=$word page=${tester.getRect(page)} pos=$pos selection=${c.selection}',
        );
        expect(c.selection.start, pos);
        expect(c.selection.end, pos + 5);
      } else {
        await tester.tapAt(loc(pos));
        await tester.pumpAndSettle();
        expect(c.selection.extentOffset, pos);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        debugPrint(
          'R14 shift pos=$pos selection=${c.selection} center=${loc(c.selection.extentOffset)}',
        );
        expect(c.selection.isCollapsed, isFalse);
        expect(c.selection.baseOffset, pos);
        expect(
          tester
              .getRect(find.byType(Scaffold).last)
              .contains(loc(c.selection.extentOffset)),
          isTrue,
        );
      }
      expect(jsonEncode(c.document.toDelta().toJson()), before);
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
