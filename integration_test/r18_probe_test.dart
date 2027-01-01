// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/embeds.dart';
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
  for (final action in ['old-gap', 'old-join', 'join', 'old-end', 'end']) {
    testWidgets('R18 after Delete $action', (tester) async {
      final legacy = action.startsWith('old-');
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

      final file = await storage.importFile(
        noteId: 'old-pdf',
        sourcePath: pdfFile.path,
        kind: AttachmentKind.pdf,
        originalFileName: 'old.pdf',
      );
      final pdf = PdfEmbedData(
        path: file.relativePath,
        name: 'old.pdf',
        pageCount: 500,
        top: 48,
      );
      final now = DateTime.now();
      await repo.saveNote(
        Note(
          id: 'old-pdf',
          title: 'Old PDF',
          bodyDeltaJson: jsonEncode([
            {'insert': legacy ? 'Intro' : 'Intro\n'},
            {
              'insert': {NoteEmbedTypes.pdf: pdf.toJsonString()},
            },
            if (action.endsWith('gap')) ...[
              {'insert': '\n'},
              {
                'insert': {
                  NoteEmbedTypes.gap: GapEmbedData(4000).toJsonString(),
                },
              },
            ],
            {
              'insert': action.endsWith('redo')
                  ? '\n\n\nTiếng Việt\n'
                  : '\nTiếng Việt\n',
            },
          ]),
          strokes: const [],
          pageWidth: 400,
          plainFolded: 'old pdf',
          createdAt: now,
          updatedAt: now,
        ),
      );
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

      final page = find.byKey(const Key('pdf_background_page_0'));
      Future<QuillEditor> open() async {
        await _waitFor(tester, find.text('Old PDF'));
        await tester.tap(find.text('Old PDF'));
        await _waitFor(tester, page);
        await _waitFor(
          tester,
          find.descendant(of: page, matching: find.byType(RawImage)),
        );
        await tester.pumpAndSettle();
        return tester.widget<QuillEditor>(find.byType(QuillEditor).first);
      }

      final body = await open();
      final c = body.controller;
      final r = body.config.editorKey!.currentState!.renderEditor;
      String delta() => jsonEncode(c.document.toDelta().toJson());
      final original = delta();
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> tap(int offset) async {
        final rect = r.getLocalRectForCaret(TextPosition(offset: offset));
        await tester.tapAt(r.localToGlobal(rect.center));
        await tester.pumpAndSettle();
        expect(c.selection.extentOffset, offset);
      }

      await tap(4);
      await key(LogicalKeyboardKey.arrowRight);
      expect(c.selection.extentOffset, 5);
      await key(LogicalKeyboardKey.delete);
      final changed = delta();
      expect(changed, isNot(original));
      expect(c.selection.extentOffset, 5);
      for (final icon in [Icons.undo_rounded, Icons.redo_rounded]) {
        await tester.tap(find.byIcon(icon));
        await tester.pumpAndSettle();
        expect(delta(), icon == Icons.undo_rounded ? original : changed);
        expect(c.selection.extentOffset, 5);
      }
      const joined = 'IntroTiếng Việt';
      if (action.endsWith('gap')) {
        final op = c.document.toDelta().toJson().firstWhere(
          (e) =>
              e['insert'] is Map &&
              (e['insert'] as Map).containsKey(NoteEmbedTypes.gap),
        );
        final h = GapEmbedData.tryFromPayload(
          op['insert'][NoteEmbedTypes.gap],
        )!.height;
        debugPrint('R18 $action height=$h');
        expect(h, inExclusiveRange(3940, 3990));
      } else {
        expect(c.document.toPlainText(), '$joined\n\uFFFC\n');
      }
      if (action.endsWith('end')) {
        await tap(joined.length);
        await key(LogicalKeyboardKey.arrowRight);
        final pos = c.selection.extentOffset;
        final rect = r.getLocalRectForCaret(c.selection.extent);
        debugPrint('R18 $action pos=$pos rect=$rect');
        c.replaceText(pos, 0, 'Z', TextSelection.collapsed(offset: pos + 1));
        await tester.pumpAndSettle();
      }
      final text = c.document.toPlainText();
      debugPrint('R18 $action text=${jsonEncode(text)}');
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      final opened = await open();
      final re = opened.controller.document.toPlainText();
      debugPrint('R18 $action reopened=${jsonEncode(re)}');
      expect(re, text);
      if (action.endsWith('end')) expect(text, '${joined}Z\n\uFFFC\n');
      if (!action.endsWith('end')) {
        expect(
          jsonEncode(opened.controller.document.toDelta().toJson()),
          changed,
        );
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
