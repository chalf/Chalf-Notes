// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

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
import 'fixtures/tap_pages.dart';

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
  testWidgets('BUG-107: tapping blank PDF paper uses the note body', (
    tester,
  ) async {
    final testRoot = await (await getTemporaryDirectory()).createTemp('p107_');
    final pdfFile = await File(
      p.join(testRoot.path, 'Chalf-P3-107.pdf'),
    ).writeAsBytes(tapPagesPdf());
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
    final page = find.byKey(const Key('pdf_background_page_0'));
    await _waitFor(tester, page);
    await _waitFor(
      tester,
      find.descendant(of: page, matching: find.byType(RawImage)),
    );
    await tester.pumpAndSettle();
    final body = tester.widget<QuillEditor>(find.byType(QuillEditor).first);
    String plain() => body.controller.document.toPlainText();
    final before = plain();
    final rect = tester.getRect(page);
    final point = Offset(
      rect.left + rect.width * .75,
      rect.top + rect.height * .25,
    );
    expect(tester.getRect(find.byType(Scaffold).last).contains(point), isTrue);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 450));
    final after = plain();
    final separate = find
        .byKey(const Key('pdf_page_text_input_1'))
        .evaluate()
        .length;
    final added =
        '\n'.allMatches(after).length - '\n'.allMatches(before).length;
    debugPrint(
      'BUG-107 tap=$point page=$rect noteFocus=${body.focusNode.hasFocus} separateInputs=$separate addedLines=$added',
    );
    expect(
      separate,
      0,
      reason: 'A normal tap must not create a floating annotation.',
    );
    expect(body.focusNode.hasFocus, isTrue);
    expect(
      added,
      greaterThan(0),
      reason: 'The tap is below the last body line.',
    );
    await tester.tap(find.byIcon(Icons.undo_rounded));
    await tester.pumpAndSettle();
    expect(plain(), before);
    expect(page, findsOneWidget);
  });
}
