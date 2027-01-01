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
import 'dart:typed_data';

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
  for (final tall in [false, true])
    testWidgets('R12 tall=$tall', (tester) async {
      final testRoot = await (await getTemporaryDirectory()).createTemp(
        'p107_',
      );
      final pdfFile = await File(
        p.join(testRoot.path, 'Chalf-P3-107.pdf'),
      ).writeAsBytes(tapPagesPdf(tall));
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
      for (final i in [tall ? 499 : 9]) {
        final page = find.byKey(Key('pdf_background_page_$i'));
        await tester.ensureVisible(page);
        await tester.pumpAndSettle();
        await _waitFor(
          tester,
          find.descendant(of: page, matching: find.byType(RawImage)),
        );
        final rect = tester.getRect(page);
        final point = Offset(rect.center.dx, rect.top + 100);
        expect(
          tester.getRect(find.byType(Scaffold).last).contains(point),
          isTrue,
        );
        final before = body.controller.document.length;
        await tester.tapAt(point);
        await tester.pumpAndSettle();
        final render = body.config.editorKey!.currentState!.renderEditor;
        final caret = render.getLocalRectForCaret(
          TextPosition(offset: body.controller.selection.extentOffset),
        );
        final dy =
            render.localToGlobal(caret.center).dy - tester.getRect(page).top;
        debugPrint(
          'PROBE page=${i + 1} rect=$rect tap=$point added=${body.controller.document.length - before} caretRelativeY=$dy',
        );
        final c = body.controller;
        if (tall) {
          final pos = c.selection.extentOffset;
          c.replaceText(
            pos,
            0,
            'Việt',
            TextSelection.collapsed(offset: pos + 4),
          );
          await tester.pumpAndSettle();
          debugPrint(
            'R12 gap=${jsonEncode(c.document.toDelta().toJson()).split("gap").last}',
          );
          await tester.tap(find.byIcon(Icons.arrow_back_rounded));
          await tester.pumpAndSettle();
          final notes = await repo.getAllNotes();
          debugPrint(
            'R12 saved=${notes.length} editor=${find.byType(QuillEditor).evaluate().length} snack=${find.byType(SnackBar).evaluate().length}',
          );
          expect(notes, hasLength(1));
        } else {
          expect(dy, closeTo(100, 40));
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          await tester.pumpAndSettle();
          final box = render.getLocalRectForCaret(
            TextPosition(offset: c.selection.extentOffset),
          );
          final center = render.localToGlobal(box.center);
          debugPrint(
            'R12 after backspace center=$center box=$box page=${tester.getRect(page)}',
          );
          expect(
            tester.getRect(find.byType(Scaffold).last).contains(center),
            isTrue,
          );
          expect(box.height, lessThan(100));
        }
      }
    });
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
