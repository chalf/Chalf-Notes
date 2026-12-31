// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/attachment_storage.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/embeds.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:chalf_notes/features/editor/active_editor_registry.dart';
import 'package:chalf_notes/features/editor/editor_screen.dart';
import 'package:chalf_notes/features/editor/media/media_picker_service.dart';
import 'package:chalf_notes/features/editor/media/pdf_metadata_service.dart';
import 'package:chalf_notes/features/editor/pdf/note_quill_controller.dart';
import 'package:chalf_notes/features/editor/pdf/pdf_background_pages_layer.dart';
import 'package:chalf_notes/features/editor/search/note_search_controller.dart';
import 'package:chalf_notes/features/pdf_reader/external_pdf_service.dart';
import 'package:chalf_notes/features/pdf_reader/pdf_reader_screen.dart';
import 'package:chalf_notes/features/pdf_reader/pdf_reading_progress.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show ChangeSource, Document, QuillEditor;
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _kSamplePng = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  ),
);

/// Minimal structurally valid PDF 1.4 bytes with `%PDF-1.4` header.
final Uint8List _kMinimalPdfBytes = Uint8List.fromList(
  utf8.encode(
    '%PDF-1.4\n'
    '1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n'
    '2 0 obj<</Type/Pages/Count 1/Kids[3 0 R]>>endobj\n'
    '3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\n'
    'xref\n0 4\n0000000000 65535 f \n'
    'trailer<</Size 4/Root 1 0 R>>\nstartxref\n155\n%%EOF\n',
  ),
);

class _FakePdfPickerService extends MediaPickerService {
  PickedMediaFile? nextPdf;

  @override
  Future<PickedMediaFile?> pickPdfFile() async => nextPdf;

  @override
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async =>
      const <PickedMediaFile>[];
}

class _FakePdfMetadataService implements PdfMetadataService {
  PdfInspectionResult? nextResult;
  Completer<PdfInspectionResult?>? pendingCompleter;

  @override
  Future<PdfInspectionResult?> inspectAndRenderThumbnail(
    String filePath,
  ) async {
    final completer = pendingCompleter;
    if (completer != null) {
      pendingCompleter = null;
      return completer.future;
    }
    return nextResult;
  }
}

class _FakeExternalPdfService implements ExternalPdfService {
  final StreamController<ExternalPdfRequest> _controller =
      StreamController<ExternalPdfRequest>.broadcast();
  final StreamController<String> _alreadyOpenController =
      StreamController<String>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();

  final List<ExternalPdfRequest> pendingQueue = <ExternalPdfRequest>[];
  final List<String> ackedRequestIds = <String>[];
  final List<({String? sourceKey, String? path})> releasedCalls =
      <({String? sourceKey, String? path})>[];
  bool isReady = false;

  void emit(ExternalPdfRequest req) => _controller.add(req);
  void emitAlreadyOpen(String sourceKey) =>
      _alreadyOpenController.add(sourceKey);
  void emitError(String code) => _errorController.add(code);

  @override
  Stream<ExternalPdfRequest> get incomingStream => _controller.stream;

  @override
  Stream<String> get alreadyOpenStream => _alreadyOpenController.stream;

  @override
  Stream<String> get errorStream => _errorController.stream;

  @override
  Future<List<ExternalPdfRequest>> markReadyAndConsumePending() async {
    isReady = true;
    return List<ExternalPdfRequest>.from(pendingQueue);
  }

  @override
  Future<ExternalPdfRequest?> consumeInitialExternalPdf() async {
    isReady = true;
    return pendingQueue.isEmpty ? null : pendingQueue.removeAt(0);
  }

  @override
  Future<void> acknowledgeRequest(String requestId) async {
    ackedRequestIds.add(requestId);
    pendingQueue.removeWhere((r) => r.requestId == requestId);
  }

  @override
  Future<void> releaseExternalPdf({String? sourceKey, String? path}) async {
    releasedCalls.add((sourceKey: sourceKey, path: path));
  }

  @override
  void dispose() {
    _controller.close();
    _alreadyOpenController.close();
    _errorController.close();
  }
}

void main() {
  late Directory tempRoot;
  late Directory sourceDir;
  late AttachmentStorage storage;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ActivePdfReaderRegistry.resetForTest();
    ActiveEditorRegistry.resetForTest();
    tempRoot = Directory.systemTemp.createTempSync('chalf_p5c_root_');
    sourceDir = Directory.systemTemp.createTempSync('chalf_p5c_src_');
    storage = AttachmentStorage(
      rootDirProvider: () async => tempRoot,
      initialRootDir: tempRoot,
    );
  });

  tearDown(() {
    ActivePdfReaderRegistry.resetForTest();
    ActiveEditorRegistry.resetForTest();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    if (sourceDir.existsSync()) sourceDir.deleteSync(recursive: true);
  });

  File writeTempFile(String name, List<int> bytes) {
    final f = File(p.join(sourceDir.path, name));
    f.writeAsBytesSync(bytes, flush: true);
    return f;
  }

  group('P5c PDF AttachmentStorage, Thumbnail Ratio & Progress unit tests', () {
    test(
      'imports valid PDF, saves static thumbnail, clones, extracts paths, and prunes cleanly',
      () async {
        final pdfSrc = writeTempFile('handbook.pdf', _kMinimalPdfBytes);
        final stored = await storage.importFile(
          noteId: 'pdf-note-1',
          sourcePath: pdfSrc.path,
          kind: AttachmentKind.pdf,
          originalFileName: 'Handbook 2026.pdf',
        );
        expect(stored.relativePath, startsWith('attachments/pdf-note-1/'));
        expect(stored.relativePath, endsWith('.pdf'));
        expect(File(stored.absolutePath).existsSync(), isTrue);

        final thumbRel = await storage.savePdfThumbnailBytes(
          noteId: 'pdf-note-1',
          pdfRelativePath: stored.relativePath,
          pngBytes: _kSamplePng,
        );
        expect(thumbRel, isNotNull);
        expect(thumbRel, endsWith('_thumb.png'));
        expect((await storage.resolveFile(thumbRel!))?.existsSync(), isTrue);

        final embed = PdfEmbedData(
          path: stored.relativePath,
          name: stored.fileName,
          pageCount: 12,
          sizeBytes: stored.sizeBytes,
          lastPageIndex: 3,
          thumbnailPath: thumbRel,
        );
        final parsed = PdfEmbedData.tryFromPayload(embed.toJsonString());
        expect(parsed, isNotNull);
        expect(parsed!.pageCount, 12);
        expect(parsed.lastPageIndex, 3);
        expect(parsed.thumbnailPath, thumbRel);

        final deltaJson = jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'insert': <String, dynamic>{
              NoteEmbedTypes.pdf: embed.toJsonString(),
            },
          },
          <String, dynamic>{'insert': '\n'},
        ]);
        expect(NoteJsonCodec.tryParseDeltaJson(deltaJson), isNotNull);

        final paths = Note.extractAttachmentPathsFromDeltaJson(deltaJson);
        expect(paths, equals(<String>{stored.relativePath, thumbRel}));

        final clonedDelta = await storage.cloneDeltaAttachments(
          targetNoteId: 'pdf-note-copy',
          bodyDeltaJson: deltaJson,
        );
        final clonedPaths = Note.extractAttachmentPathsFromDeltaJson(
          clonedDelta,
        );
        expect(clonedPaths.length, 2);
        for (final rel in clonedPaths) {
          expect(rel, startsWith('attachments/pdf-note-copy/'));
          expect((await storage.resolveFile(rel))?.existsSync(), isTrue);
        }

        final removed = await storage.pruneNoteAttachments(
          'pdf-note-1',
          const <String>{},
        );
        expect(removed, 2);
      },
    );

    test('rejects fake/corrupt PDF without %PDF- header and empty files', () async {
      final fakePdf = writeTempFile('fake.pdf', utf8.encode('not a pdf'));
      final emptyPdf = writeTempFile('empty.pdf', const <int>[]);

      await expectLater(
        storage.importFile(
          noteId: 'pdf-note-err',
          sourcePath: fakePdf.path,
          kind: AttachmentKind.pdf,
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.unsupportedFormat,
          ),
        ),
      );
      await expectLater(
        storage.importFile(
          noteId: 'pdf-note-err',
          sourcePath: emptyPdf.path,
          kind: AttachmentKind.pdf,
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.emptyFile,
          ),
        ),
      );
    });

    test('computeThumbnailSize preserves exact aspect ratio for tall and wide pages', () {
      final tall = PdfrxPdfMetadataService.computeThumbnailSize(600, 1800);
      expect(tall.height, 512);
      expect(tall.width, 171); // 600 * (512/1800) = 170.67 -> 171, not 320!

      final wide = PdfrxPdfMetadataService.computeThumbnailSize(1800, 600);
      expect(wide.width, 320);
      expect(wide.height, 107);

      final a4 = PdfrxPdfMetadataService.computeThumbnailSize(595, 842);
      expect(a4.width, 320);
      expect(a4.height, 453);

      // Extreme aspect ratio (600 x 20000) must not be clamped to 0.05 (30x512).
      final extremeTall = PdfrxPdfMetadataService.computeThumbnailSize(
        600,
        20000,
      );
      expect(extremeTall.height, 512);
      expect(extremeTall.width, 15);
    });

    test(
      'BUG-83: ActiveEditorRegistry releases closed editors across 20 IDs and handles overlapping same-ID editors',
      () {
        final tokens = <(String, Object)>[];
        for (var i = 0; i < 20; i++) {
          final id = 'note-$i';
          final tok = ActiveEditorRegistry.register(
            id,
            inserter: (_) => true,
            readSnapshot: () => null,
          );
          tokens.add((id, tok));
          expect(ActiveEditorRegistry.isNoteOpen(id), isTrue);
        }
        expect(ActiveEditorRegistry.debugOpenEditorCount, 20);

        for (final (id, tok) in tokens) {
          ActiveEditorRegistry.unregister(id, tok);
          expect(ActiveEditorRegistry.isNoteOpen(id), isFalse);
        }
        expect(ActiveEditorRegistry.debugOpenEditorCount, 0);

        // Two overlapping editors with the same ID: closing the older one must
        // not unregister the newer one.
        final tok1 = ActiveEditorRegistry.register(
          'dup-id',
          inserter: (_) => false,
          readSnapshot: () => null,
        );
        final tok2 = ActiveEditorRegistry.register(
          'dup-id',
          inserter: (_) => true,
          readSnapshot: () => null,
        );
        expect(ActiveEditorRegistry.debugOpenEditorCount, 2);
        ActiveEditorRegistry.unregister('dup-id', tok1);
        expect(ActiveEditorRegistry.isNoteOpen('dup-id'), isTrue);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 1);
        ActiveEditorRegistry.unregister('dup-id', tok2);
        expect(ActiveEditorRegistry.isNoteOpen('dup-id'), isFalse);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 0);
      },
    );

    test('PdfReadingProgressStore persists page outside Delta/Undo', () async {
      expect(await PdfReadingProgressStore.getLastPage('attachments/n1/a.pdf'), isNull);
      await PdfReadingProgressStore.setLastPage('attachments/n1/a.pdf', 7);
      expect(await PdfReadingProgressStore.getLastPage('attachments/n1/a.pdf'), 7);
    });

    test(
      'PdfBackgroundPagesLayer preserves exact aspect ratio for landscape and ultra-tall pages on width change',
      () {
        // Wide landscape page (1200 x 300, ratio 0.25) at width 320 -> height 80 (not clamped to 120).
        expect(
          PdfBackgroundPagesLayer.computeFittedPageHeight(
            const Size(1200, 300),
            320,
          ),
          closeTo(80.0, 0.01),
        );
        // Ultra-tall page (600 x 4000, ratio 6.667) at width 300 -> height 2000 (not clamped to 1200).
        expect(
          PdfBackgroundPagesLayer.computeFittedPageHeight(
            const Size(600, 4000),
            300,
          ),
          closeTo(2000.0, 0.01),
        );
        // Resizing note width to 600 recomputes proportionally -> height 4000.
        expect(
          PdfBackgroundPagesLayer.computeFittedPageHeight(
            const Size(600, 4000),
            600,
          ),
          closeTo(4000.0, 0.01),
        );
        // Uniform render pixel scaling preserves exact ratio within max texture bounds.
        final px = PdfBackgroundPagesLayer.computeRenderPixelSize(
          300,
          2000,
          2.0,
        );
        expect(px.heightPx, 2880);
        expect(px.widthPx, 432); // 300/2000 * 2880 = 432

        // PERF-11: A reduced DPR below 1 is honoured (was raised back to 1).
        final reduced = PdfBackgroundPagesLayer.computeRenderPixelSize(
          360,
          480,
          0.5,
        );
        expect(reduced.widthPx, 180);
        expect(reduced.heightPx, 240);
      },
    );
  });

  group('BUG-104 in-note search order across embeds', () {
    test(
      'PDF annotation hits follow page 1..50, multi-match order and next/previous; table cells keep row/column order',
      () {
        final pdfTexts = <PdfPageText>[
          for (var page = 1; page <= 50; page++)
            PdfPageText(
              page: page,
              x: 0.2,
              y: 0.3,
              font: 0.036,
              text: page == 1 ? 'match and match' : 'match',
            ),
        ];
        final pdf = PdfEmbedData(
          path: 'attachments/n/a.pdf',
          name: 'a.pdf',
          pageCount: 50,
          texts: pdfTexts,
        );
        var table = TableEmbedData.empty(rows: 3, cols: 3);
        for (var r = 0; r < 3; r++) {
          for (var c = 0; c < 3; c++) {
            table = table.updateCellText(r, c, 'cell match');
          }
        }

        // Body: "intro match\n" + [table @12] + "\n" + [pdf @14] + "\nend match"
        final controller = NoteSearchController(
          readSnapshot: () => ('', 'intro match\n\uFFFC\n\uFFFC\nend match'),
          readTables: () => [TableSearchSource(embedOffset: 12, table: table)],
          readPdfTexts: () => [PdfTextSearchSource(embedOffset: 14, pdf: pdf)],
          debounceDuration: Duration.zero,
        );
        addTearDown(controller.dispose);

        controller.open(initialQuery: 'match');
        final hits = controller.hits;
        // 1 intro + 9 cells + 51 PDF (page 1 has two) + 1 end = 62.
        expect(hits, hasLength(62));

        expect(hits.first.bodyRange, isNotNull);
        expect(hits.last.bodyRange, isNotNull);

        final cellHits = hits.sublist(1, 10);
        expect(
          cellHits.map((h) => (h.tableRow, h.tableCol)).toList(),
          [
            for (var r = 0; r < 3; r++)
              for (var c = 0; c < 3; c++) (r, c),
          ],
        );

        final pdfHits = hits.sublist(10, 61);
        expect(pdfHits.map((h) => h.pdfPage).toList(), [
          1,
          1,
          for (var page = 2; page <= 50; page++) page,
        ]);
        expect(pdfHits[0].pdfTextRange!.start, lessThan(
          pdfHits[1].pdfTextRange!.start,
        ));

        // Navigation walks the same order: hit 11 is page 1, hit 13 is page 2.
        for (var i = 0; i < 10; i++) {
          controller.next();
        }
        expect(controller.activeHit?.pdfPage, 1);
        controller.next();
        controller.next();
        expect(controller.activeHit?.pdfPage, 2);
        controller.previous();
        controller.previous();
        controller.previous();
        expect(controller.activeHit?.tableRow, 2);
        expect(controller.activeHit?.tableCol, 2);
      },
    );
  });

  group('Samsung behavior: invisible PDF anchors survive text edits', () {
    const payload = '{"path":"attachments/n/a.pdf","name":"a.pdf","top":40}';
    NoteQuillController build() => NoteQuillController(
      document: Document.fromJson([
        {'insert': 'Hello\n'},
        {
          'insert': {NoteEmbedTypes.pdf: payload},
        },
        {'insert': '\nWorld\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );
    int anchors(NoteQuillController c) => c.document
        .toDelta()
        .toList()
        .where((op) => op.data is Map)
        .length;

    test('deleting a range across the anchor keeps the PDF payload', () {
      final c = build();
      addTearDown(c.dispose);
      c.replaceText(2, 8, '', const TextSelection.collapsed(offset: 2));
      expect(anchors(c), 1);
      expect(c.document.toPlainText(), startsWith('Herld\n'));
      expect(jsonEncode(c.document.toDelta().toJson()), contains('\\"top\\":40'));
    });

    test('pasting a copied Delta with an anchor does not duplicate the PDF', () {
      final c = build();
      addTearDown(c.dispose);
      final copied = c.document.toDelta().slice(0, 8);
      c.replaceText(
        c.document.length - 1,
        0,
        copied,
        null,
      );
      expect(anchors(c), 1);
      expect(c.document.toPlainText(), contains('Hello'));
      // A copied Delta holding only the anchor pastes nothing.
      final onlyAnchor = Delta()..insert({NoteEmbedTypes.pdf: payload});
      final before = c.document.toPlainText();
      c.replaceText(0, 0, onlyAnchor, null);
      expect(c.document.toPlainText(), before);
      expect(anchors(c), 1);
    });
  });

  group('BUG-105 active embed hit survives edits', () {
    PdfEmbedData pdf50() => PdfEmbedData(
      path: 'attachments/n/a.pdf',
      name: 'a.pdf',
      pageCount: 50,
      texts: [
        for (var page = 1; page <= 50; page++)
          PdfPageText(
            page: page,
            x: 0.2,
            y: 0.3,
            font: 0.036,
            text: page == 40 ? 'match one match two' : 'match',
          ),
      ],
    );

    test('title edit keeps page 40 and the second match inside it', () async {
      var title = 'hello';
      var body = 'intro\n\uFFFC\n';
      var pdfOffset = 6;
      var table = TableEmbedData.empty(rows: 2, cols: 2);
      for (var r = 0; r < 2; r++) {
        for (var c = 0; c < 2; c++) {
          table = table.updateCellText(r, c, 'cell match');
        }
      }
      final controller = NoteSearchController(
        readSnapshot: () => (title, body),
        readTables: () => [TableSearchSource(embedOffset: 0, table: table)],
        readPdfTexts: () =>
            [PdfTextSearchSource(embedOffset: pdfOffset, pdf: pdf50())],
        debounceDuration: const Duration(milliseconds: 10),
      );
      addTearDown(controller.dispose);

      controller.open(initialQuery: 'match');
      // 4 cells + 49 single PDF matches + 2 matches on page 40 = 55.
      expect(controller.hits, hasLength(55));

      // Go to the second match on page 40: 4 cells + pages 1..39 + 1.
      for (var i = 0; i < 4 + 39 + 1; i++) {
        controller.next();
      }
      expect(controller.activeHit?.pdfPage, 40);
      final activeRange = controller.activeHit!.pdfTextRange!;
      expect(activeRange.start, greaterThan(0));

      Future<void> editTitle(String next) async {
        final before = TextEditingValue(
          text: title,
          selection: TextSelection.collapsed(offset: title.length),
        );
        title = next;
        controller.onTitleValueChanged(
          before,
          TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }

      await editTitle('hello there');
      expect(controller.hits, hasLength(55));
      expect(controller.activeHit?.pdfPage, 40);
      expect(controller.activeHit?.pdfTextRange, activeRange);

      // Body text inserted before the PDF shifts its offset; same hit stays.
      body = 'intro more\n\uFFFC\n';
      pdfOffset = 11;
      controller.onDocumentChanged();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(controller.activeHit?.pdfPage, 40);
      expect(controller.activeHit?.pdfTextRange, activeRange);

      // A table cell hit is restored to the same row/column as well.
      controller.close();
      controller.open(initialQuery: 'match');
      controller.next();
      controller.next();
      controller.next();
      expect(
        (controller.activeHit?.tableRow, controller.activeHit?.tableCol),
        (1, 1),
      );
      await editTitle('hello there again');
      expect(
        (controller.activeHit?.tableRow, controller.activeHit?.tableCol),
        (1, 1),
      );
    });
  });

  group('P5c PDF Widget, Reader & Review Regression tests', () {
    late AppDatabase db;
    late NoteRepository repo;
    late _FakePdfPickerService fakePicker;
    late _FakePdfMetadataService fakeMetadata;
    late _FakeExternalPdfService fakeExternalPdf;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
      fakePicker = _FakePdfPickerService();
      fakeMetadata = _FakePdfMetadataService();
      fakeExternalPdf = _FakeExternalPdfService();
    });

    tearDown(() async {
      fakeExternalPdf.dispose();
      await db.close();
    });

    Widget buildApp() {
      return ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          noteRepositoryProvider.overrideWithValue(repo),
          attachmentStorageProvider.overrideWithValue(storage),
          mediaPickerServiceProvider.overrideWithValue(fakePicker),
          pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
          pdfBackgroundDocumentServiceProvider.overrideWithValue(
            _FakePdfBackgroundDocumentService(),
          ),
          externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
          pdfReaderViewerBuilderProvider.overrideWithValue(
            (ctx, ctrl, searcher, onPage, onLoaded) => const Center(
              key: Key('stub_pdf_viewer'),
              child: Text('PDF Canvas'),
            ),
          ),
        ],
        child: const ChalfNotesApp(),
      );
    }

    Future<void> flushIo(WidgetTester tester) async {
      for (var i = 0; i < 25; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
    }

    Future<void> disposeTree(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    }

    testWidgets('PDF backgrounds follow note width without cropping or stretching',
        (tester) async {
      final source = writeTempFile('mixed.pdf', _kMinimalPdfBytes);
      final file = (await tester.runAsync(() => storage.importFile(
        noteId: 'mixed',
        sourcePath: source.path,
        kind: AttachmentKind.pdf,
        originalFileName: 'mixed.pdf',
      )))!;
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final service = _MixedPageService();
      for (final width in [360.0, 720.0]) {
        await tester.pumpWidget(ProviderScope(
          overrides: [
            pdfBackgroundDocumentServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Center(
              child: SizedBox(
                width: width,
                child: SingleChildScrollView(
                  controller: scroll,
                  child: PdfBackgroundPagesLayer(
                    entries: [
                      PdfBackgroundEntry(
                        documentOffset: 0,
                        data: PdfEmbedData(
                          path: file.relativePath,
                          name: 'mixed.pdf',
                          pageCount: 2,
                        ),
                      ),
                    ],
                    storage: storage,
                    scrollController: scroll,
                    contentWidth: width,
                  ),
                ),
              ),
            ),
          ),
        ));
        await flushIo(tester);
        for (var i = 0; i < service.pageCount; i++) {
          final page = find.byKey(Key('pdf_background_page_$i'));
          final original = service.pageSizes[i];
          expect(tester.getSize(page).width, width);
          expect(tester.getSize(page).height,
              closeTo(width * original.height / original.width, 0.01));
        }
      }
      await disposeTree(tester);
    });

    testWidgets(
      'inserts PDF as full-width background, supports 1-step Undo/Redo, persists on save/reopen, and has zero overflow at 320x568 @ 2.5x',
      (tester) async {
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 2.5;

        final pdfSrc = writeTempFile(
          'very_long_lecture_slides_chapter_01.pdf',
          _kMinimalPdfBytes,
        );
        fakePicker.nextPdf = PickedMediaFile(
          path: pdfSrc.path,
          name: 'very_long_lecture_slides_chapter_01.pdf',
        );
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 18,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_page_0')), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_page_1')), findsOneWidget);
        // Samsung Notes: no header or remove button on an inserted PDF.
        expect(find.byKey(const Key('pdf_background_header_strip')), findsNothing);
        expect(find.byKey(const Key('pdf_remove_background_button')), findsNothing);
        expect(find.byKey(const Key('pdf_embed_card')), findsNothing);
        final ex = tester.takeException();
        expect(ex, isNull, reason: ex?.toString());

        // User can type directly on top of the spread PDF pages.
        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.replaceText(
          0,
          0,
          'Note on page 1',
          const TextSelection.collapsed(offset: 14),
        );
        await flushIo(tester);
        expect(editor.controller.document.toPlainText(), contains('Note on page 1'));
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);

        // Undo text edit first, then 1-step Undo removes all spread PDF pages.
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsNothing);

        // 1-step Redo restores all spread PDF pages.
        await tester.tap(find.byIcon(Icons.redo_rounded));
        await flushIo(tester);
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_page_0')), findsOneWidget);

        // Save via Back and reopen -> PDF card persists cleanly.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        final savedNotes = await repo.getAllNotes();
        expect(savedNotes.length, 1);
        final savedPaths = Note.extractAttachmentPathsFromDeltaJson(
          savedNotes.single.bodyDeltaJson,
        );
        expect(savedPaths.length, 2); // .pdf + _thumb.png

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'rejects corrupted PDF without modifying note, and inserts password-protected PDF with locked badge',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final brokenSrc = writeTempFile('corrupt.pdf', _kMinimalPdfBytes);
        fakePicker.nextPdf = PickedMediaFile(
          path: brokenSrc.path,
          name: 'corrupt.pdf',
        );
        fakeMetadata.nextResult = null;

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        expect(find.byKey(const Key('pdf_background_pages_layer')), findsNothing);
        expect(find.byType(SnackBar), findsOneWidget);

        final lockedSrc = writeTempFile('secret.pdf', _kMinimalPdfBytes);
        fakePicker.nextPdf = PickedMediaFile(
          path: lockedSrc.path,
          name: 'secret.pdf',
        );
        fakeMetadata.nextResult = const PdfInspectionResult(
          pageCount: 0,
          isPasswordProtected: true,
        );

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        expect(find.byKey(const Key('pdf_unlock_background_button')), findsOneWidget);
        expect(find.byIcon(Icons.lock_outline_rounded), findsWidgets);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-77 & BUG-80: delivers queued and late external PDFs, acks each once, blocks duplicate sourceKey, and deletes temp copies on close',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final tempA = writeTempFile('ext_a.pdf', _kMinimalPdfBytes);
        final tempB1 = writeTempFile('ext_b1.pdf', _kMinimalPdfBytes);
        final tempB2 = writeTempFile('ext_b2.pdf', _kMinimalPdfBytes);

        // Pre-readiness queued item (arrived before first frame).
        fakeExternalPdf.pendingQueue.add(
          ExternalPdfRequest(
            requestId: 'req-1',
            sourceKey: 'file:/docs/a.pdf',
            path: tempA.path,
            fileName: 'a.pdf',
          ),
        );

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        expect(fakeExternalPdf.isReady, isTrue);
        expect(fakeExternalPdf.ackedRequestIds, equals(<String>['req-1']));
        expect(find.text('a.pdf'), findsOneWidget);
        expect(
          ActivePdfReaderRegistry.isOpen(
            tempA.path,
            sourceKey: 'file:/docs/a.pdf',
          ),
          isTrue,
        );

        // Re-delivering the exact same requestId is ignored.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'req-1',
            sourceKey: 'file:/docs/a.pdf',
            path: tempA.path,
            fileName: 'a.pdf',
          ),
        );
        await tester.pump();
        expect(fakeExternalPdf.ackedRequestIds.length, 1);

        // Late arrival after readiness (simulating slow FIFO on cold start).
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'req-2',
            sourceKey: 'file:/docs/b.pdf',
            path: tempB1.path,
            fileName: 'b.pdf',
          ),
        );
        await flushIo(tester);
        expect(fakeExternalPdf.ackedRequestIds, equals(<String>['req-1', 'req-2']));
        expect(find.text('b.pdf'), findsOneWidget);

        // Duplicate sourceKey with a different UUID temp path -> blocked & released!
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'req-3',
            sourceKey: 'file:/docs/b.pdf',
            path: tempB2.path,
            fileName: 'b.pdf',
          ),
        );
        await flushIo(tester);
        expect(
          fakeExternalPdf.releasedCalls.any((c) => c.path == tempB2.path),
          isTrue,
        );

        // Close B -> tempB1 deleted, A still open and tempA still exists.
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(tempB1.existsSync(), isFalse);
        expect(tempA.existsSync(), isTrue);
        expect(find.text('a.pdf'), findsOneWidget);

        // Close A -> tempA deleted, back to note list (only 2 Backs needed!).
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(tempA.existsSync(), isFalse);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-78: deleting note saved from external PDF shows Undo SnackBar, restores note+edits+files on Undo, and deletes files after dismiss',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final extPdf = writeTempFile('contract.pdf', _kMinimalPdfBytes);
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 4,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      key: const Key('open_reader_btn'),
                      onPressed: () {
                        Navigator.of(ctx).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => PdfReaderScreen(
                              filePath: extPdf.path,
                              title: 'contract.pdf',
                              showSaveToNoteAction: true,
                              viewerBuilder: (c, ctrl, s, onP, onL) {
                                WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => onL(4),
                                );
                                return const Text('PDF Stub');
                              },
                            ),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open_reader_btn')));
        await flushIo(tester);

        // Save PDF as new note -> replaces reader with EditorScreen.
        await tester.tap(find.byKey(const Key('pdf_save_to_note_button')));
        await flushIo(tester);

        final createdNotes = await repo.getAllNotes();
        expect(createdNotes.length, 1);
        final savedNoteId = createdNotes.single.id;
        final savedPaths = Note.extractAttachmentPathsFromDeltaJson(
          createdNotes.single.bodyDeltaJson,
        );
        expect(savedPaths.length, 2);

        // Delete immediately from editor -> must show SnackBarAction (Undo).
        await tester.tap(find.byIcon(Icons.delete_outline_rounded));
        await tester.pumpAndSettle();
        final confirmDelete = find.byType(FilledButton);
        if (confirmDelete.evaluate().isNotEmpty) {
          await tester.tap(confirmDelete.last);
        }
        await tester.pumpAndSettle();
        await flushIo(tester);

        expect(await repo.getAllNotes(), isEmpty);
        expect(find.byType(SnackBarAction), findsOneWidget);

        // Tap Undo -> restores exact note ID and keeps PDF + thumbnail files!
        await tester.tap(find.byType(SnackBarAction));
        await flushIo(tester);

        final restoredNotes = await repo.getAllNotes();
        expect(restoredNotes.length, 1);
        expect(restoredNotes.single.id, savedNoteId);
        for (final rel in savedPaths) {
          expect((await storage.resolveFile(rel))?.existsSync(), isTrue);
        }

        // Now reopen that note, delete again, and let SnackBar expire -> files deleted!
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => PdfReaderScreen(
              filePath: extPdf.path,
              title: 'contract2.pdf',
              showSaveToNoteAction: true,
              viewerBuilder: (c, ctrl, s, onP, onL) {
                WidgetsBinding.instance.addPostFrameCallback((_) => onL(4));
                return const Text('PDF Stub 2');
              },
            ),
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_save_to_note_button')));
        await flushIo(tester);
        final allAfterSecond = await repo.getAllNotes();
        expect(allAfterSecond.length, 2);
        final secondNote = allAfterSecond.firstWhere((n) => n.id != savedNoteId);
        final secondNoteDir = Directory(
          p.join(tempRoot.path, 'attachments', secondNote.id),
        );
        expect(secondNoteDir.existsSync(), isTrue);

        await tester.tap(find.byIcon(Icons.delete_outline_rounded));
        await tester.pumpAndSettle();
        if (find.byType(FilledButton).evaluate().isNotEmpty) {
          await tester.tap(find.byType(FilledButton).last);
        }
        await tester.pumpAndSettle();
        await flushIo(tester);

        // Let SnackBar dismiss without tapping Undo (advance past any exit
        // animation first, then past the 4s display duration).
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(await repo.getNoteById(secondNote.id), isNull);
        expect(secondNoteDir.existsSync(), isFalse);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-79: corrupted PDF cannot be saved from PdfReaderScreen (0 rows, 0 files, stays on reader); password PDF is allowed',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final corruptPdf = writeTempFile(
          'broken.pdf',
          utf8.encode('%PDF-1.4 broken'),
        );
        fakeMetadata.nextResult = null; // Corrupted PDF

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: MaterialApp(
              home: PdfReaderScreen(
                filePath: corruptPdf.path,
                title: 'broken.pdf',
                showSaveToNoteAction: true,
                viewerBuilder: (c, ctrl, s, onP, onL) => const Text('Broken'),
              ),
            ),
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_save_to_note_button')));
        await flushIo(tester);

        expect(await repo.getAllNotes(), isEmpty);
        final attachDir = Directory(p.join(tempRoot.path, 'attachments'));
        expect(
          !attachDir.existsSync() || attachDir.listSync(recursive: true).isEmpty,
          isTrue,
        );
        expect(find.byType(QuillEditor), findsNothing);
        expect(find.byType(PdfReaderScreen), findsOneWidget);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-81: pressing Back while PDF thumbnail generation is in flight leaves 0 orphan files and 0 orphan note directories',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final pdfSrc = writeTempFile('slow_meta.pdf', _kMinimalPdfBytes);
        fakePicker.nextPdf = PickedMediaFile(
          path: pdfSrc.path,
          name: 'slow_meta.pdf',
        );
        final completer = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = completer;

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );

        // User hits Back while inspectAndRenderThumbnail is still awaiting!
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // Now inspection completes with valid thumbnail PNG bytes.
        completer.complete(
          PdfInspectionResult(
            pageCount: 5,
            isPasswordProtected: false,
            thumbnailPngBytes: _kSamplePng,
          ),
        );
        await flushIo(tester);

        expect(await repo.getAllNotes(), isEmpty);
        final attachDir = Directory(p.join(tempRoot.path, 'attachments'));
        final remaining = attachDir.existsSync()
            ? attachDir.listSync(recursive: true)
            : <FileSystemEntity>[];
        expect(remaining, isEmpty);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'inserting external PDF into an open note with unsaved edits preserves unsaved text and appends PDF card',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime.now();
        final existingNote = Note(
          id: 'open-note-1',
          title: 'Meeting Notes',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Agenda\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'meeting notes agenda',
          createdAt: now,
          updatedAt: now,
        );
        await repo.saveNote(existingNote);

        final extPdf = writeTempFile('slides.pdf', _kMinimalPdfBytes);
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 10,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        // Open existing note in EditorScreen.
        await tester.tap(find.text('Meeting Notes'));
        await flushIo(tester);

        // Push external PDF reader on top of the open EditorScreen.
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => PdfReaderScreen(
              filePath: extPdf.path,
              title: 'slides.pdf',
              showSaveToNoteAction: true,
              viewerBuilder: (c, ctrl, s, onP, onL) {
                WidgetsBinding.instance.addPostFrameCallback((_) => onL(10));
                return const Text('Slides Stub');
              },
            ),
          ),
        );
        await flushIo(tester);

        // Open overflow menu -> Insert into existing note -> select open note.
        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_target_note_open-note-1')));
        await flushIo(tester);

        // Popped back to the live EditorScreen with the PDF pages spread in background!
        expect(find.byType(EditorScreen), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_page_0')), findsOneWidget);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-82 & BUG-84: unreadable future/truncated drafts are blocked & preserved byte-for-byte; valid draft shows draft title & badge and keeps draft text',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final origTime = DateTime(2026, 12, 30, 10, 0);
        const futureDraftJson = '{"version":999,"title":"Future"}';
        const truncatedDraftJson = '{"version":1,"title":"Cut';
        final validDraft = NoteDraft(
          title: 'Renamed draft',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'DRAFT text\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          savedAt: origTime,
        );
        final validDraftJson = NoteJsonCodec.tryEncodeValidatedDraft(validDraft)!;

        final futureNote = Note(
          id: 'note-future-draft',
          title: 'Future Official',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Official body\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'future official official body',
          createdAt: origTime,
          updatedAt: origTime,
          draftJson: futureDraftJson,
        );
        final truncatedNote = Note(
          id: 'note-trunc-draft',
          title: 'Truncated Official',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Official 2\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'truncated official official 2',
          createdAt: origTime,
          updatedAt: origTime,
          draftJson: truncatedDraftJson,
        );
        final renamedNote = Note(
          id: 'note-valid-draft',
          title: 'Meeting Notes',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Old official\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'meeting notes old official',
          createdAt: origTime,
          updatedAt: origTime,
          draftJson: validDraftJson,
        );

        await repo.saveNote(futureNote);
        await repo.saveNote(truncatedNote);
        await repo.saveNote(renamedNote);
        await db.customStatement(
          'UPDATE notes SET draft_json = ? WHERE id = ?',
          <Object>[futureDraftJson, futureNote.id],
        );
        await db.customStatement(
          'UPDATE notes SET draft_json = ? WHERE id = ?',
          <Object>[truncatedDraftJson, truncatedNote.id],
        );
        await repo.saveDraft(baseNote: renamedNote, draft: validDraft);

        final extPdf = writeTempFile('attach.pdf', _kMinimalPdfBytes);
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 3,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: MaterialApp(
              home: PdfReaderScreen(
                filePath: extPdf.path,
                title: 'attach.pdf',
                showSaveToNoteAction: true,
                viewerBuilder: (c, ctrl, s, onP, onL) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => onL(3));
                  return const Text('Stub');
                },
              ),
            ),
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);

        // BUG-84: Picker shows draft title "Renamed draft" (NOT "Meeting Notes").
        expect(find.text('Renamed draft'), findsOneWidget);
        expect(find.text('Meeting Notes'), findsNothing);

        // BUG-82: Unreadable future & truncated draft rows are disabled.
        final futureTile = tester.widget<ListTile>(
          find.byKey(const Key('pdf_target_note_note-future-draft')),
        );
        expect(futureTile.enabled, isFalse);
        final truncTile = tester.widget<ListTile>(
          find.byKey(const Key('pdf_target_note_note-trunc-draft')),
        );
        expect(truncTile.enabled, isFalse);

        // Tapping the disabled future-draft row does nothing & preserves draft byte-for-byte.
        await tester.tap(
          find.byKey(const Key('pdf_target_note_note-future-draft')),
        );
        await tester.pumpAndSettle();
        final reloadedFuture = await repo.getNoteById('note-future-draft');
        expect(reloadedFuture!.draftJson, futureDraftJson);
        expect(reloadedFuture.updatedAt, origTime);

        // Tapping the valid draft note inserts PDF into its draft while keeping
        // "Renamed draft" and "DRAFT text".
        await tester.tap(
          find.byKey(const Key('pdf_target_note_note-valid-draft')),
        );
        await flushIo(tester);

        final updatedValid = await repo.getNoteById('note-valid-draft');
        final decodedDraft = NoteJsonCodec.tryDecodeDraft(
          updatedValid!.draftJson,
        );
        expect(decodedDraft, isNotNull);
        expect(decodedDraft!.title, 'Renamed draft');
        expect(
          Note.extractPlainTextFromDeltaJson(decodedDraft.bodyDeltaJson),
          contains('DRAFT text'),
        );
        expect(
          Note.extractAttachmentPathsFromDeltaJson(decodedDraft.bodyDeltaJson)
              .length,
          2,
        );

        // Re-verify unreadable future & truncated drafts untouched.
        expect((await repo.getNoteById('note-future-draft'))!.draftJson, futureDraftJson);
        expect((await repo.getNoteById('note-trunc-draft'))!.draftJson, truncatedDraftJson);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-83: closing EditorScreen via Back or tree disposal unregisters from ActiveEditorRegistry',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 1);

        // Back closes the editor and releases it from ActiveEditorRegistry.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 0);

        // Open again and unmount the entire tree -> also releases cleanly.
        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 1);

        await disposeTree(tester);
        expect(ActiveEditorRegistry.debugOpenEditorCount, 0);
      },
    );

    testWidgets(
      'A -> B -> re-open A brings A to front while preserving page positions of both A and B',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final tempA = writeTempFile('front_a.pdf', _kMinimalPdfBytes);
        final tempB = writeTempFile('front_b.pdf', _kMinimalPdfBytes);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
              pdfReaderViewerBuilderProvider.overrideWithValue(
                (ctx, ctrl, searcher, onPage, onLoaded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onLoaded(20);
                  });
                  return const Center(child: Text('Stub Viewer'));
                },
              ),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        // Open A and jump to page 5.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'ab-1',
            sourceKey: 'file:/a.pdf',
            path: tempA.path,
            fileName: 'front_a.pdf',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_page_indicator_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('pdf_goto_page_input')), '5');
        await tester.tap(find.byKey(const Key('pdf_goto_page_confirm')));
        await tester.pumpAndSettle();
        expect(find.text('5/20'), findsOneWidget);

        // Open B and jump to page 2.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'ab-2',
            sourceKey: 'file:/b.pdf',
            path: tempB.path,
            fileName: 'front_b.pdf',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_page_indicator_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('pdf_goto_page_input')), '2');
        await tester.tap(find.byKey(const Key('pdf_goto_page_confirm')));
        await tester.pumpAndSettle();
        expect(find.text('2/20'), findsOneWidget);

        // Re-open A -> A is brought to front still at page 5!
        fakeExternalPdf.emitAlreadyOpen('file:/a.pdf');
        await flushIo(tester);
        expect(find.text('front_a.pdf'), findsOneWidget);
        expect(find.text('5/20'), findsOneWidget);
        expect(tempA.existsSync(), isTrue);

        // Back from A returns to B still at page 2!
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(find.text('front_b.pdf'), findsOneWidget);
        expect(find.text('2/20'), findsOneWidget);
        expect(tempA.existsSync(), isFalse);
        expect(tempB.existsSync(), isTrue);

        // Back from B returns to NoteListScreen and cleans up tempB.
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(tempB.existsSync(), isFalse);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-85: Save & Insert stay locked across A -> B -> A while first save is in flight (exactly 1 row created)',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final tempA = writeTempFile('save_a.pdf', _kMinimalPdfBytes);
        final tempB = writeTempFile('save_b.pdf', _kMinimalPdfBytes);
        final saveCompleter = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = saveCompleter;

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        // Open A and tap Save -> inspection stays pending.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'bug85-a',
            sourceKey: 'file:/save_a.pdf',
            path: tempA.path,
            fileName: 'save_a.pdf',
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_save_to_note_button')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        // Open B, then bring A back to front while first save is still running.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'bug85-b',
            sourceKey: 'file:/save_b.pdf',
            path: tempB.path,
            fileName: 'save_b.pdf',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emitAlreadyOpen('file:/save_a.pdf');
        // Advance past microtask -> route build -> 300ms transition without
        // pumpAndSettle (the in-flight Save spinner is animating).
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 200));

        // Save button & more-actions button on A MUST still be disabled!
        expect(find.text('save_a.pdf'), findsOneWidget);
        final saveBtn = tester.widget<IconButton>(
          find.byKey(const Key('pdf_save_to_note_button')),
        );
        expect(saveBtn.onPressed, isNull);
        final moreBtn = tester.widget<IconButton>(
          find.byKey(const Key('pdf_more_actions_button')),
        );
        expect(moreBtn.onPressed, isNull);

        // Tapping Save again does nothing.
        await tester.tap(find.byKey(const Key('pdf_save_to_note_button')));
        await tester.pump();

        // Complete the first save -> exactly 1 note row and 1 attachment folder.
        saveCompleter.complete(
          PdfInspectionResult(
            pageCount: 2,
            isPasswordProtected: false,
            thumbnailPngBytes: _kSamplePng,
          ),
        );
        await flushIo(tester);

        final notes = await repo.getAllNotes();
        expect(notes.length, 1);
        final attachDir = Directory(p.join(tempRoot.path, 'attachments'));
        expect(attachDir.listSync().length, 1);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-86: A -> B -> A preserves night filter, search query, and State without remounting viewer; night toggle does not remount viewer',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final tempA = writeTempFile('state_a.pdf', _kMinimalPdfBytes);
        final tempB = writeTempFile('state_b.pdf', _kMinimalPdfBytes);
        final initCounts = <String, int>{};

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
              pdfReaderViewerBuilderProvider.overrideWithValue(
                (ctx, ctrl, searcher, onPage, onLoaded) {
                  final reader = ctx.widget as PdfReaderScreen;
                  return _CountingStubViewer(
                    tag: reader.title,
                    onInit: () {
                      initCounts[reader.title] =
                          (initCounts[reader.title] ?? 0) + 1;
                    },
                    onLoaded: () => onLoaded(20),
                  );
                },
              ),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        // Open A, jump to page 5, enable night filter, open search & type "review".
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'bug86-a',
            sourceKey: 'file:/state_a.pdf',
            path: tempA.path,
            fileName: 'state_a.pdf',
          ),
        );
        await flushIo(tester);
        expect(initCounts['state_a.pdf'], 1);

        await tester.tap(find.byKey(const Key('pdf_page_indicator_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('pdf_goto_page_input')), '5');
        await tester.tap(find.byKey(const Key('pdf_goto_page_confirm')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('pdf_night_filter_button')));
        await tester.pumpAndSettle();
        // Toggling night filter must NOT remount the viewer!
        expect(initCounts['state_a.pdf'], 1);
        expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);

        await tester.tap(find.byKey(const Key('pdf_search_toggle_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('pdf_search_input')),
          'review',
        );
        await tester.pumpAndSettle();

        // Open B and jump to page 2.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'bug86-b',
            sourceKey: 'file:/state_b.pdf',
            path: tempB.path,
            fileName: 'state_b.pdf',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_page_indicator_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('pdf_goto_page_input')), '2');
        await tester.tap(find.byKey(const Key('pdf_goto_page_confirm')));
        await tester.pumpAndSettle();

        // Re-open A -> A is reparented with ZERO viewer reload, keeping page 5,
        // night filter ON, and search query "review"!
        fakeExternalPdf.emitAlreadyOpen('file:/state_a.pdf');
        await flushIo(tester);

        expect(find.text('state_a.pdf'), findsOneWidget);
        expect(find.text('5/20'), findsOneWidget);
        expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
        expect(find.byKey(const Key('pdf_search_input')), findsOneWidget);
        final searchField = tester.widget<TextField>(
          find.byKey(const Key('pdf_search_input')),
        );
        expect(searchField.controller?.text, 'review');
        expect(initCounts['state_a.pdf'], 1);

        // Back returns to B at 2/20.
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(find.text('state_b.pdf'), findsOneWidget);
        expect(find.text('2/20'), findsOneWidget);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-82 whitespace/empty draft_json & BUG-87 unreadable official body with valid draft are disabled and preserved; valid empty-body draft succeeds',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final origTime = DateTime(2026, 12, 30, 11, 0);
        final hiddenValidDraft = NoteDraft(
          title: 'Hidden Draft Name',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Hidden draft body\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          savedAt: origTime,
        );
        final validEmptyBodyDraft = NoteDraft(
          title: 'Empty Body Draft',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': '\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          savedAt: origTime,
        );

        final whitespaceDraftNote = Note(
          id: 'note-ws-draft',
          title: 'Whitespace Draft Note',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Official WS\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'whitespace draft note official ws',
          createdAt: origTime,
          updatedAt: origTime,
        );
        final corruptOfficialNote = Note(
          id: 'note-corrupt-official',
          title: 'Corrupt Official Title',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Temp\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'corrupt official title',
          createdAt: origTime,
          updatedAt: origTime,
        );
        final emptyBodyDraftNote = Note(
          id: 'note-empty-draft',
          title: 'Official Empty',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Official\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'official empty',
          createdAt: origTime,
          updatedAt: origTime,
        );

        await repo.saveNote(whitespaceDraftNote);
        await repo.saveNote(corruptOfficialNote);
        await repo.saveNote(emptyBodyDraftNote);

        // Seed 3-space draft_json (BUG-82).
        await db.customStatement(
          'UPDATE notes SET draft_json = ? WHERE id = ?',
          <Object>['   ', whitespaceDraftNote.id],
        );
        // Seed unreadable official body + valid draft (BUG-87).
        await db.customStatement(
          'UPDATE notes SET body_delta_json = ?, draft_json = ? WHERE id = ?',
          <Object>[
            'not-valid-delta',
            NoteJsonCodec.tryEncodeValidatedDraft(hiddenValidDraft)!,
            corruptOfficialNote.id,
          ],
        );
        // Seed valid JSON draft with empty body.
        await repo.saveDraft(
          baseNote: emptyBodyDraftNote,
          draft: validEmptyBodyDraft,
        );

        final extPdf = writeTempFile('check.pdf', _kMinimalPdfBytes);
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 1,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: MaterialApp(
              home: PdfReaderScreen(
                filePath: extPdf.path,
                title: 'check.pdf',
                showSaveToNoteAction: true,
                viewerBuilder: (c, ctrl, s, onP, onL) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => onL(1));
                  return const Text('Stub');
                },
              ),
            ),
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);

        // BUG-82: 3-space draft_json row is disabled.
        final wsTile = tester.widget<ListTile>(
          find.byKey(const Key('pdf_target_note_note-ws-draft')),
        );
        expect(wsTile.enabled, isFalse);

        // BUG-87: Corrupt official body does NOT surface "Hidden Draft Name",
        // shows official title instead, and is disabled.
        expect(find.text('Hidden Draft Name'), findsNothing);
        expect(find.text('Corrupt Official Title'), findsOneWidget);
        final corruptTile = tester.widget<ListTile>(
          find.byKey(const Key('pdf_target_note_note-corrupt-official')),
        );
        expect(corruptTile.enabled, isFalse);

        // Valid empty-body draft IS enabled and succeeds on tap.
        final validEmptyTile = tester.widget<ListTile>(
          find.byKey(const Key('pdf_target_note_note-empty-draft')),
        );
        expect(validEmptyTile.enabled, isTrue);
        await tester.tap(find.byKey(const Key('pdf_target_note_note-empty-draft')));
        await flushIo(tester);

        final updatedEmpty = await repo.getNoteById(emptyBodyDraftNote.id);
        final decoded = NoteJsonCodec.tryDecodeDraft(updatedEmpty!.draftJson);
        expect(decoded, isNotNull);
        expect(
          Note.extractAttachmentPathsFromDeltaJson(decoded!.bodyDeltaJson)
              .length,
          2,
        );

        // Whitespace draft_json & updatedAt remain untouched byte-for-byte.
        final reloadedWs = await repo.getNoteById(whitespaceDraftNote.id);
        expect(reloadedWs!.draftJson, '   ');
        expect(reloadedWs.updatedAt, origTime);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-88: inserting into closed note opens EditorScreen after A -> B -> A, and does not hijack B when staying on B',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime.now();
        final targetNote = Note(
          id: 'bug88-target',
          title: 'Target Note',
          bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'insert': 'Existing body\n'},
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'target note existing body',
          createdAt: now,
          updatedAt: now,
        );
        await repo.saveNote(targetNote);

        final tempA = writeTempFile('b88_a.pdf', _kMinimalPdfBytes);
        final tempB = writeTempFile('b88_b.pdf', _kMinimalPdfBytes);
        final completer1 = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = completer1;

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        // Open A -> pick "Insert into existing note" -> tap Target Note.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b88-1',
            sourceKey: 'file:/b88_a.pdf',
            path: tempA.path,
            fileName: 'b88_a.pdf',
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_target_note_bug88-target')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        // Switch A -> B -> A while inspection is still pending.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b88-2',
            sourceKey: 'file:/b88_b.pdf',
            path: tempB.path,
            fileName: 'b88_b.pdf',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emitAlreadyOpen('file:/b88_a.pdf');
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 200));

        // Now complete inspection -> must open EditorScreen for Target Note!
        completer1.complete(
          PdfInspectionResult(
            pageCount: 2,
            isPasswordProtected: false,
            thumbnailPngBytes: _kSamplePng,
          ),
        );
        await flushIo(tester);

        expect(find.byType(EditorScreen), findsOneWidget);
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        final saved = await repo.getNoteById('bug88-target');
        expect(
          Note.extractAttachmentPathsFromDeltaJson(saved!.bodyDeltaJson).length,
          2,
        );

        // Back from EditorScreen returns to B.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        await flushIo(tester);
        expect(find.text('b88_b.pdf'), findsOneWidget);

        // Counter-check A -> B (staying on C while B's insert finishes): must
        // NOT hijack C!
        final tempC = writeTempFile('b88_c.pdf', _kMinimalPdfBytes);
        final completer2 = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = completer2;

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_target_note_bug88-target')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b88-3',
            sourceKey: 'file:/b88_c.pdf',
            path: tempC.path,
            fileName: 'b88_c.pdf',
          ),
        );
        await flushIo(tester);

        completer2.complete(
          PdfInspectionResult(
            pageCount: 1,
            isPasswordProtected: false,
            thumbnailPngBytes: _kSamplePng,
          ),
        );
        await flushIo(tester);

        // C remains on top (did not hijack C with EditorScreen).
        expect(find.text('b88_c.pdf'), findsOneWidget);
        expect(find.byType(EditorScreen), findsNothing);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-89: target picker sheet and go-to-page dialog owned by A are dismissed on A -> B -> A and never linger after closing A and B',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime.now();
        await repo.saveNote(
          Note(
            id: 'bug89-note',
            title: 'Picker Row',
            bodyDeltaJson: jsonEncode(<Map<String, dynamic>>[
              <String, dynamic>{'insert': 'Body\n'},
            ]),
            strokes: const <Stroke>[],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'picker row body',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final tempA = writeTempFile('b89_a.pdf', _kMinimalPdfBytes);
        final tempB = writeTempFile('b89_b.pdf', _kMinimalPdfBytes);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
              pdfReaderViewerBuilderProvider.overrideWithValue(
                (ctx, ctrl, searcher, onPage, onLoaded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onLoaded(10);
                  });
                  return const Center(child: Text('Stub'));
                },
              ),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        // 1. Target picker bottom sheet: open on A -> receive B -> receive A -> Back -> Back.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-1',
            sourceKey: 'file:/b89_a.pdf',
            path: tempA.path,
            fileName: 'b89_a.pdf',
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);
        expect(
          find.byKey(const Key('pdf_target_note_bug89-note')),
          findsOneWidget,
        );

        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-2',
            sourceKey: 'file:/b89_b.pdf',
            path: tempB.path,
            fileName: 'b89_b.pdf',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emitAlreadyOpen('file:/b89_a.pdf');
        await flushIo(tester);

        // Close A and B.
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);

        // 0 PdfReaderScreens and 0 orphaned picker tiles (even offstage!).
        expect(find.byType(PdfReaderScreen, skipOffstage: false), findsNothing);
        expect(
          find.byKey(
            const Key('pdf_target_note_bug89-note'),
            skipOffstage: false,
          ),
          findsNothing,
        );

        // 2. Go-to-page dialog: open on A2 -> receive B2 -> receive A2 -> Back -> Back.
        final tempA2 = writeTempFile('b89_a2.pdf', _kMinimalPdfBytes);
        final tempB2 = writeTempFile('b89_b2.pdf', _kMinimalPdfBytes);
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-3',
            sourceKey: 'file:/b89_a2.pdf',
            path: tempA2.path,
            fileName: 'b89_a2.pdf',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_page_indicator_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pdf_goto_page_input')), findsOneWidget);

        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-4',
            sourceKey: 'file:/b89_b2.pdf',
            path: tempB2.path,
            fileName: 'b89_b2.pdf',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emitAlreadyOpen('file:/b89_a2.pdf');
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);

        expect(find.byType(PdfReaderScreen, skipOffstage: false), findsNothing);
        expect(
          find.byKey(const Key('pdf_goto_page_input'), skipOffstage: false),
          findsNothing,
        );

        // 3. 3-dot more-actions menu: open on A3 -> receive B3 -> receive A3 -> Back -> Back.
        final tempA3 = writeTempFile('b89_a3.pdf', _kMinimalPdfBytes);
        final tempB3 = writeTempFile('b89_b3.pdf', _kMinimalPdfBytes);
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-5',
            sourceKey: 'file:/b89_a3.pdf',
            path: tempA3.path,
            fileName: 'b89_a3.pdf',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
          findsOneWidget,
        );

        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b89-6',
            sourceKey: 'file:/b89_b3.pdf',
            path: tempB3.path,
            fileName: 'b89_b3.pdf',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emitAlreadyOpen('file:/b89_a3.pdf');
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_reader_back_button')));
        await tester.pumpAndSettle();
        await flushIo(tester);

        expect(find.byType(PdfReaderScreen, skipOffstage: false), findsNothing);
        expect(
          find.byKey(
            const Key('pdf_insert_into_existing_note_action'),
            skipOffstage: false,
          ),
          findsNothing,
        );
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-92 & BUG-107: saved PdfPageText stays pinned at (x%, y%) on page 2 across 400 -> 800 width resize and the paper opens no input field',
      (tester) async {
        final source = writeTempFile('form.pdf', _kMinimalPdfBytes);
        final file = (await tester.runAsync(
          () => storage.importFile(
            noteId: 'bug92',
            sourcePath: source.path,
            kind: AttachmentKind.pdf,
            originalFileName: 'form.pdf',
          ),
        ))!;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final service = _SingleHandleBgService(
          _CountingRenderHandle(pageCount: 2, pageSize: const Size(500, 400)),
        );
        // A note saved by an earlier build carries one page-anchored text.
        const savedTexts = <PdfPageText>[
          PdfPageText(page: 2, x: 0.78, y: 0.40, font: 0.036, text: 'ABC'),
        ];

        Widget buildAtWidth(double width) {
          return ProviderScope(
            overrides: [
              pdfBackgroundDocumentServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: SingleChildScrollView(
                      controller: scroll,
                      child: PdfBackgroundPagesLayer(
                        entries: [
                          PdfBackgroundEntry(
                            documentOffset: 0,
                            data: PdfEmbedData(
                              path: file.relativePath,
                              name: 'form.pdf',
                              pageCount: 2,
                              texts: savedTexts,
                            ),
                          ),
                        ],
                        storage: storage,
                        scrollController: scroll,
                        contentWidth: width,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        Offset relativeTextPosition() {
          final pageRect = tester.getRect(
            find.byKey(const Key('pdf_background_page_1')),
          );
          final textRect = tester.getRect(
            find.byKey(const Key('pdf_page_text_2_0')),
          );
          return Offset(
            (textRect.left - pageRect.left) / pageRect.width,
            (textRect.top - pageRect.top) / pageRect.height,
          );
        }

        await tester.pumpWidget(buildAtWidth(400));
        await flushIo(tester);
        await tester.ensureVisible(
          find.byKey(const Key('pdf_background_page_1')),
        );
        await tester.pumpAndSettle();
        expect(relativeTextPosition().dx, closeTo(0.78, 0.05));
        expect(relativeTextPosition().dy, closeTo(0.40, 0.05));

        // BUG-107: Paper never opens a separate input field.
        final page2 = tester.getRect(
          find.byKey(const Key('pdf_background_page_1')),
        );
        await tester.tapAt(
          Offset(page2.left + page2.width * 0.3, page2.top + page2.height * 0.7),
        );
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);

        // Resize to 800 width: the saved text stays on page 2 at (78%, 40%).
        await tester.pumpWidget(buildAtWidth(800));
        await flushIo(tester);
        expect(relativeTextPosition().dx, closeTo(0.78, 0.05));
        expect(relativeTextPosition().dy, closeTo(0.40, 0.05));
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-93: wrong password does not loop & keeps unlock button; correct password unlocks and updates real pageCount',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final lockedSrc = writeTempFile('locked5.pdf', _kMinimalPdfBytes);
        final pwService = _PasswordProtectedBgService(
          correctPassword: 'secret',
          pageCount: 5,
        );
        fakePicker.nextPdf = PickedMediaFile(
          path: lockedSrc.path,
          name: 'locked5.pdf',
        );
        fakeMetadata.nextResult = const PdfInspectionResult(
          pageCount: 0,
          isPasswordProtected: true,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(pwService),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        // Wrong password -> single attempt, unlock button remains visible!
        await tester.tap(find.byKey(const Key('pdf_unlock_background_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('pdf_bg_password_input')),
          'wrong',
        );
        await tester.tap(find.byKey(const Key('pdf_bg_password_confirm')));
        await flushIo(tester);

        expect(pwService.attempts, 2); // 1 initial (null) + 1 ('wrong')
        expect(find.byKey(const Key('pdf_unlock_background_button')), findsOneWidget);

        // Correct password -> unlocks, hides unlock button, updates header to 5 pages!
        await tester.tap(find.byKey(const Key('pdf_unlock_background_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('pdf_bg_password_input')),
          'secret',
        );
        await tester.tap(find.byKey(const Key('pdf_bg_password_confirm')));
        await flushIo(tester);

        expect(find.byKey(const Key('pdf_unlock_background_button')), findsNothing);
        expect(find.textContaining('5'), findsWidgets);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'PERF-10: 100 landscape pages (600x250) in 360x1000 viewport stops rendering when idle (no cache thrash)',
      (tester) async {
        final source = writeTempFile('landscape100.pdf', _kMinimalPdfBytes);
        final file = (await tester.runAsync(
          () => storage.importFile(
            noteId: 'perf10',
            sourcePath: source.path,
            kind: AttachmentKind.pdf,
            originalFileName: 'landscape100.pdf',
          ),
        ))!;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final handle = _CountingRenderHandle(
          pageCount: 100,
          pageSize: const Size(600, 250),
        );
        final service = _SingleHandleBgService(handle);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pdfBackgroundDocumentServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              home: SizedBox(
                width: 360,
                height: 1000,
                child: SingleChildScrollView(
                  controller: scroll,
                  child: PdfBackgroundPagesLayer(
                    entries: [
                      PdfBackgroundEntry(
                        documentOffset: 0,
                        data: PdfEmbedData(
                          path: file.relativePath,
                          name: 'landscape100.pdf',
                          pageCount: 100,
                        ),
                      ),
                    ],
                    storage: storage,
                    scrollController: scroll,
                    contentWidth: 360,
                  ),
                ),
              ),
            ),
          ),
        );
        await flushIo(tester);

        final countAtFrame15 = handle.renderCount;
        expect(countAtFrame15, greaterThan(0));
        expect(countAtFrame15, lessThanOrEqualTo(10));

        // Pump 15 more idle frames -> renderCount MUST NOT increase!
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        expect(handle.renderCount, countAtFrame15);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-94 & BUG-95: PDF inserted below existing text appears below it; missing PDF shows error state with Retry',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final pdfSrc = writeTempFile('below.pdf', _kMinimalPdfBytes);
        fakePicker.nextPdf = PickedMediaFile(
          path: pdfSrc.path,
          name: 'below.pdf',
        );
        fakeMetadata.nextResult = PdfInspectionResult(
          pageCount: 1,
          isPasswordProtected: false,
          thumbnailPngBytes: _kSamplePng,
        );

        await tester.pumpWidget(buildApp());
        await flushIo(tester);

        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.replaceText(
          0,
          0,
          'First paragraph\nSecond paragraph',
          const TextSelection.collapsed(offset: 32),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        // PDF pages appear BELOW the existing text (not covering y = 0).
        final pdfTop = tester
            .getRect(find.byKey(const Key('pdf_background_page_0')))
            .top;
        final editorTop = tester.getRect(find.byType(QuillEditor)).top;
        expect(pdfTop, greaterThan(editorTop + 20));

        // BUG-95: Missing PDF file renders error icon and reports a problem.
        await disposeTree(tester);
        bool? missingProblem;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _FakePdfBackgroundDocumentService(),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  controller: scroll,
                  child: PdfBackgroundPagesLayer(
                    entries: const [
                      PdfBackgroundEntry(
                        documentOffset: 0,
                        data: PdfEmbedData(
                          path: 'attachments/missing-note/gone.pdf',
                          name: 'gone.pdf',
                          pageCount: 1,
                        ),
                      ),
                    ],
                    storage: storage,
                    scrollController: scroll,
                    contentWidth: 360,
                    onLoadProblemChanged: (value) => missingProblem = value,
                  ),
                ),
              ),
            ),
          ),
        );
        await flushIo(tester);
        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        // BUG-107: Retry lives on the reachable anchor header, fed by this.
        expect(missingProblem, isTrue);
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-107: tapping blank PDF paper adds real body lines at the tapped height (left = right), no separate field, 1 Undo step, no lines on existing text, saved over the page',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final pdfSrc = writeTempFile('b107.pdf', _kMinimalPdfBytes);
        final handle = _CountingRenderHandle(
          pageCount: 2,
          pageSize: const Size(595, 842),
        );
        fakePicker.nextPdf = PickedMediaFile(
          path: pdfSrc.path,
          name: 'b107.pdf',
        );
        fakeMetadata.nextResult = const PdfInspectionResult(
          pageCount: 2,
          isPasswordProtected: false,
        );

        Widget app() => ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            noteRepositoryProvider.overrideWithValue(repo),
            attachmentStorageProvider.overrideWithValue(storage),
            mediaPickerServiceProvider.overrideWithValue(fakePicker),
            pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
            pdfBackgroundDocumentServiceProvider.overrideWithValue(
              _SingleHandleBgService(handle),
            ),
            externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
          ],
          child: const ChalfNotesApp(),
        );

        await tester.pumpWidget(app());
        await flushIo(tester);
        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);

        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final controller = quill.controller;
        controller.replaceText(
          0,
          0,
          'Intro',
          const TextSelection.collapsed(offset: 5),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        final page1 = find.byKey(const Key('pdf_background_page_0'));
        await tester.ensureVisible(page1);
        await tester.pumpAndSettle();
        final pageRect = tester.getRect(page1);
        final before = controller.document.toPlainText();
        int newlines(String text) => '\n'.allMatches(text).length;

        Rect caretRect() {
          final render = quill.config.editorKey!.currentState!.renderEditor;
          final local = render.getLocalRectForCaret(
            TextPosition(offset: controller.selection.extentOffset),
          );
          return Rect.fromPoints(
            render.localToGlobal(local.topLeft),
            render.localToGlobal(local.bottomRight),
          );
        }

        // Tap blank paper on the left at 40% of page 1.
        final tapY = pageRect.top + pageRect.height * 0.4;
        await tester.tapAt(Offset(pageRect.left + pageRect.width * 0.2, tapY));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('pdf_page_text_input_1')), findsNothing);
        expect(quill.focusNode.hasFocus, isTrue);
        final afterLeft = controller.document.toPlainText();
        final added = newlines(afterLeft) - newlines(before);
        expect(added, greaterThan(0));
        expect(controller.selection.isCollapsed, isTrue);
        expect(controller.selection.extentOffset, afterLeft.length - 1);
        // The body caret sits on the tapped line, at the left margin.
        final caret = caretRect();
        expect((caret.center.dy - tapY).abs(), lessThan(40));
        expect(caret.left, lessThan(pageRect.left + 24));

        // One Undo removes the whole group of blank lines.
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), before);

        // The same height on the right gives the same result. The first tap
        // may have scrolled the page, so aim at the same spot on the paper.
        final pageNow = tester.getRect(page1);
        await tester.tapAt(
          Offset(
            pageNow.left + pageNow.width * 0.8,
            pageNow.top + pageNow.height * 0.4,
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), afterLeft);
        expect(find.byKey(const Key('pdf_page_text_input_1')), findsNothing);

        // Typing goes into the note body over the paper.
        final caretOffset = controller.selection.extentOffset;
        controller.replaceText(
          caretOffset,
          0,
          'OverPaper',
          TextSelection.collapsed(offset: caretOffset + 9),
        );
        await tester.pumpAndSettle();
        // The typed word stays on the tapped line over page 1.
        final pageTyped = tester.getRect(page1);
        expect(
          (caretRect().center.dy - (pageTyped.top + pageTyped.height * 0.4))
              .abs(),
          lessThan(40),
        );
        expect(caretRect().center.dy, lessThan(pageTyped.bottom));

        // Tapping an existing line (the first body line) adds nothing.
        final withText = controller.document.toPlainText();
        await tester.tapAt(
          tester.getTopLeft(find.byType(QuillEditor)) + const Offset(8, 6),
        );
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), withText);

        // Save and reopen: the text is still in the body after the PDF anchor.
        await tester.tap(find.byTooltip('Back'));
        await flushIo(tester);
        final notes = (await tester.runAsync(() => repo.getAllNotes()))!;
        expect(notes, hasLength(1));
        final body = notes.single.bodyDeltaJson;
        expect(body, contains('OverPaper'));
        expect(body, contains('b107.pdf'));
        expect(body, isNot(contains('pageTexts')));
        expect(
          body.indexOf('OverPaper'),
          greaterThan(body.indexOf('b107.pdf')),
        );
        await disposeTree(tester);
      },
    );

    testWidgets(
      'Samsung behavior: PDF is a fixed background (typing above never pushes it), has no remove button, survives text deletion, and only Undo removes it',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final pdfSrc = writeTempFile('fixed.pdf', _kMinimalPdfBytes);
        fakePicker.nextPdf = PickedMediaFile(
          path: pdfSrc.path,
          name: 'fixed.pdf',
        );
        fakeMetadata.nextResult = const PdfInspectionResult(
          pageCount: 2,
          isPasswordProtected: false,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _SingleHandleBgService(
                  _CountingRenderHandle(
                    pageCount: 2,
                    pageSize: const Size(595, 842),
                  ),
                ),
              ),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);

        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final controller = quill.controller;
        controller.replaceText(
          0,
          0,
          'Intro',
          const TextSelection.collapsed(offset: 5),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_pdf_action')));
        await flushIo(tester);

        List<PdfEmbedData> pdfs() => controller.document
            .toDelta()
            .toList()
            .map((op) => op.data)
            .whereType<Map>()
            .map((m) => PdfEmbedData.tryFromPayload(m[NoteEmbedTypes.pdf]))
            .whereType<PdfEmbedData>()
            .toList();
        final page = find.byKey(const Key('pdf_background_page_0'));
        double pageTopInBody() =>
            tester.getTopLeft(page).dy -
            tester.getTopLeft(find.byType(QuillEditor)).dy;
        Rect lineRect(int offset) {
          final render = quill.config.editorKey!.currentState!.renderEditor;
          final local = render.getLocalRectForCaret(
            TextPosition(offset: offset),
          );
          return local.shift(render.localToGlobal(Offset.zero));
        }

        // Inserted below the existing text, never over it, with a stored top.
        expect(pdfs(), hasLength(1));
        expect(pdfs().single.top, isNotNull);
        expect(pdfs().single.top!, greaterThan(0));
        expect(find.byKey(const Key('pdf_remove_background_button')), findsNothing);
        expect(find.byKey(const Key('pdf_background_header_strip')), findsNothing);
        final introBottom = lineRect(0).bottom;
        expect(tester.getTopLeft(page).dy, greaterThan(introBottom));
        final fixedTop = pageTopInBody();

        // Typing many lines above does not push the PDF down.
        controller.replaceText(
          0,
          0,
          'A\nB\nC\nD\nE\nF\nG\nH\n',
          const TextSelection.collapsed(offset: 16),
        );
        await tester.pumpAndSettle();
        expect(pageTopInBody(), closeTo(fixedTop, 0.5));
        // The new text now runs over the paper.
        expect(lineRect(14).top, greaterThan(tester.getTopLeft(page).dy));

        // Select all + Delete removes the text but keeps the PDF in place.
        final textBefore = controller.document.toPlainText();
        controller.updateSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: controller.document.length - 1,
          ),
          ChangeSource.local,
        );
        await tester.pumpAndSettle();
        controller.replaceText(
          0,
          controller.document.length - 1,
          '',
          const TextSelection.collapsed(offset: 0),
        );
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), isNot(contains('Intro')));
        expect(pdfs(), hasLength(1));
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsOneWidget);
        expect(pageTopInBody(), closeTo(fixedTop, 0.5));

        // One Undo brings the deleted text back (the PDF was never removed).
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), textBefore);
        expect(pdfs(), hasLength(1));

        // Backspace right after the invisible anchor does not delete the PDF.
        final anchorOffset = controller.document.toPlainText().indexOf('\uFFFC');
        controller.updateSelection(
          TextSelection.collapsed(offset: anchorOffset + 1),
          ChangeSource.local,
        );
        await tester.pumpAndSettle();
        controller.replaceText(
          anchorOffset,
          1,
          '',
          TextSelection.collapsed(offset: anchorOffset),
        );
        await tester.pumpAndSettle();
        expect(pdfs(), hasLength(1));
        expect(pageTopInBody(), closeTo(fixedTop, 0.5));

        // Only Undo removes the inserted PDF: step back through the edits.
        for (var i = 0; i < 6 && pdfs().isNotEmpty; i++) {
          await tester.tap(find.byIcon(Icons.undo_rounded));
          await tester.pumpAndSettle();
        }
        expect(pdfs(), isEmpty);
        expect(find.byKey(const Key('pdf_background_pages_layer')), findsNothing);
        expect(controller.document.toPlainText(), 'Intro\n');
        await disposeTree(tester);
      },
    );

    testWidgets(
      'Samsung behavior: a PDF added while the note was closed (no stored top) is placed once below the text, saved without an Undo step, and then stays fixed',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final src = writeTempFile('closed.pdf', _kMinimalPdfBytes);
        final file = (await tester.runAsync(
          () => storage.importFile(
            noteId: 'closed-pdf',
            sourcePath: src.path,
            kind: AttachmentKind.pdf,
            originalFileName: 'closed.pdf',
          ),
        ))!;
        final pdf = PdfEmbedData(
          path: file.relativePath,
          name: 'closed.pdf',
          pageCount: 1,
        );
        final now = DateTime.utc(2026, 12, 31, 9);
        await tester.runAsync(
          () => repo.saveNote(
            Note(
              id: 'closed-pdf',
              title: 'Closed',
              bodyDeltaJson: jsonEncode([
                {'insert': 'Line one\nLine two\n'},
                {
                  'insert': {NoteEmbedTypes.pdf: pdf.toJsonString()},
                },
                {'insert': '\n'},
              ]),
              strokes: const [],
              pageWidth: 400,
              plainFolded: 'closed line one line two',
              createdAt: now,
              updatedAt: now,
            ),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _SingleHandleBgService(
                  _CountingRenderHandle(
                    pageCount: 1,
                    pageSize: const Size(595, 842),
                  ),
                ),
              ),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);
        await tester.tap(find.text('Closed'));
        await flushIo(tester);

        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final controller = quill.controller;
        PdfEmbedData current() => controller.document
            .toDelta()
            .toList()
            .map((op) => op.data)
            .whereType<Map>()
            .map((m) => PdfEmbedData.tryFromPayload(m[NoteEmbedTypes.pdf]))
            .whereType<PdfEmbedData>()
            .single;
        final page = find.byKey(const Key('pdf_background_page_0'));
        double pageTopInBody() =>
            tester.getTopLeft(page).dy -
            tester.getTopLeft(find.byType(QuillEditor)).dy;

        // Placed where it first appeared (below the two lines) and stored.
        expect(current().top, isNotNull);
        expect(current().top!, greaterThan(20));
        final fixedTop = pageTopInBody();
        expect(fixedTop, closeTo(current().top!, 1));

        // Saving the position is not an Undo step.
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), startsWith('Line one\nLine two\n'));
        expect(current().top, isNotNull);

        // From now on typing above does not move it.
        controller.replaceText(
          0,
          0,
          'X\nY\nZ\n',
          const TextSelection.collapsed(offset: 6),
        );
        await tester.pumpAndSettle();
        expect(pageTopInBody(), closeTo(fixedTop, 0.5));
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-107 & BUG-99: saved pageTexts from earlier builds stay visible, searchable 1/1 and unchanged after editing the body',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final src = writeTempFile('legacy.pdf', _kMinimalPdfBytes);
        final file = (await tester.runAsync(
          () => storage.importFile(
            noteId: 'legacy-107',
            sourcePath: src.path,
            kind: AttachmentKind.pdf,
            originalFileName: 'legacy.pdf',
          ),
        ))!;
        final pdf = PdfEmbedData(
          path: file.relativePath,
          name: 'legacy.pdf',
          pageCount: 1,
          texts: const [
            PdfPageText(page: 1, x: 0.3, y: 0.2, font: 0.036, text: 'Nuggetxyz'),
          ],
        );
        final pdfJson = pdf.toJsonString();
        final now = DateTime.utc(2026, 12, 31, 9);
        await tester.runAsync(
          () => repo.saveNote(
            Note(
              id: 'legacy-107',
              title: 'Legacy',
              bodyDeltaJson: jsonEncode([
                {'insert': 'Body\n'},
                {
                  'insert': {NoteEmbedTypes.pdf: pdfJson},
                },
                {'insert': '\n'},
              ]),
              strokes: const [],
              pageWidth: 400,
              plainFolded: 'legacy body',
              createdAt: now,
              updatedAt: now,
            ),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _SingleHandleBgService(
                  _CountingRenderHandle(
                    pageCount: 1,
                    pageSize: const Size(595, 842),
                  ),
                ),
              ),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);
        await tester.tap(find.text('Legacy'));
        await flushIo(tester);

        expect(find.byKey(const Key('pdf_page_text_1_0')), findsOneWidget);

        await tester.tap(find.byKey(const Key('editor_search_button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('editor_search_field')),
          'Nuggetxyz',
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('editor_search_counter')))
              .data,
          '1/1',
        );
        await tester.tap(find.byKey(const Key('editor_search_close')));
        await tester.pumpAndSettle();

        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        quill.controller.replaceText(
          4,
          0,
          ' edited',
          const TextSelection.collapsed(offset: 11),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back'));
        await flushIo(tester);

        final saved = (await tester.runAsync(
          () => repo.getNoteById('legacy-107'),
        ))!;
        expect(saved.bodyDeltaJson, contains('Body edited'));
        // The old anchor had no fixed position: it is placed once where it
        // first appeared (below "Body") and saved with that `top`. Everything
        // else, including pageTexts, is unchanged.
        final savedPdf = (jsonDecode(saved.bodyDeltaJson) as List)
            .map((op) => (op as Map)['insert'])
            .whereType<Map>()
            .map((m) => m[NoteEmbedTypes.pdf])
            .whereType<String>()
            .single;
        final savedMap = Map<String, dynamic>.of(
          jsonDecode(savedPdf) as Map<String, dynamic>,
        );
        final savedTop = savedMap.remove('top');
        expect(savedTop, isA<num>());
        expect(savedTop as num, greaterThan(0));
        expect(savedMap, jsonDecode(pdfJson));
        final hits = (await tester.runAsync(
          () => repo.searchNotes('Nuggetxyz'),
        ))!;
        expect(hits, hasLength(1));
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-98: deleting open note after A -> B -> A bringToFront shows Undo SnackBar and restores note + unsaved edits + PDF',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime.utc(2026, 12, 31, 10, 0);
        final note = Note(
          id: 'note-b98',
          title: 'Target B98',
          bodyDeltaJson: '[{"insert":"Base text\\n"}]',
          strokes: const [],
          pageWidth: 400,
          plainFolded: 'target b98 base text',
          createdAt: now,
          updatedAt: now,
        );
        await tester.runAsync(() => repo.saveNote(note));

        final fileA = writeTempFile('b98_a.pdf', _kMinimalPdfBytes);
        final fileB = writeTempFile('b98_b.pdf', _kMinimalPdfBytes);
        final inspectGate = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = inspectGate;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _FakePdfBackgroundDocumentService(),
              ),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
              pdfReaderViewerBuilderProvider.overrideWithValue(
                (ctx, ctrl, searcher, onPage, onLoaded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onLoaded(2);
                  });
                  return const Center(child: Text('Stub'));
                },
              ),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        // Open existing note and type unsaved text LIVECHANGE.
        await tester.tap(find.text('Target B98'));
        await flushIo(tester);
        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.replaceText(
          9,
          0,
          ' LIVECHANGE',
          const TextSelection.collapsed(offset: 20),
        );
        await tester.pumpAndSettle();

        // Open external PDF A and trigger "Insert into existing note" -> Target B98.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b98-1',
            path: fileA.path,
            fileName: 'b98_a.pdf',
            sourceKey: 'src-b98-a',
          ),
        );
        await flushIo(tester);

        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_target_note_note-b98')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        // While metadata inspection is paused, open B then bring A back to front.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b98-2',
            path: fileB.path,
            fileName: 'b98_b.pdf',
            sourceKey: 'src-b98-b',
          ),
        );
        await flushIo(tester);

        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b98-3',
            path: fileA.path,
            fileName: 'b98_a.pdf',
            sourceKey: 'src-b98-a',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Complete metadata -> open editor is brought to front over B!
        inspectGate.complete(
          const PdfInspectionResult(pageCount: 2, isPasswordProtected: false),
        );
        await flushIo(tester);

        expect(find.byType(QuillEditor), findsOneWidget);

        // Delete immediately on the brought-to-front editor!
        await tester.tap(find.byIcon(Icons.delete_outline_rounded));
        await flushIo(tester);

        // BUG-98: Undo SnackBarAction MUST appear and restore note + LIVECHANGE + PDF!
        expect(find.byType(SnackBarAction), findsOneWidget);
        await tester.tap(find.byType(SnackBarAction));
        await flushIo(tester);

        final restored = await tester.runAsync(() => repo.getNoteById('note-b98'));
        expect(restored, isNotNull);
        final restoredContent = restored!.draftJson ?? restored.bodyDeltaJson;
        expect(restoredContent, contains('LIVECHANGE'));
        expect(restoredContent, contains('b98_a.pdf'));
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-102: new draft-only note keeps live State, unsaved text and PDF after A -> B -> A, then delete + Undo restores all',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final fileA = writeTempFile('b102_a.pdf', _kMinimalPdfBytes);
        final fileB = writeTempFile('b102_b.pdf', _kMinimalPdfBytes);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              noteRepositoryProvider.overrideWithValue(repo),
              attachmentStorageProvider.overrideWithValue(storage),
              mediaPickerServiceProvider.overrideWithValue(fakePicker),
              pdfMetadataServiceProvider.overrideWithValue(fakeMetadata),
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _FakePdfBackgroundDocumentService(),
              ),
              externalPdfServiceProvider.overrideWithValue(fakeExternalPdf),
              pdfReaderViewerBuilderProvider.overrideWithValue(
                (ctx, ctrl, searcher, onPage, onLoaded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onLoaded(2);
                  });
                  return const Center(child: Text('Stub'));
                },
              ),
            ],
            child: const ChalfNotesApp(),
          ),
        );
        await flushIo(tester);

        // Create a brand-new note with "+" and type, then wait for the draft.
        await tester.tap(find.byType(FloatingActionButton));
        await flushIo(tester);
        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final originalController = quill.controller;
        originalController.replaceText(
          0,
          0,
          'Base text',
          const TextSelection.collapsed(offset: 9),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 11));
        await flushIo(tester);

        final drafted = (await tester.runAsync(() => repo.getAllNotes()))!;
        expect(drafted, hasLength(1));
        final noteId = drafted.single.id;
        expect(drafted.single.draftJson, isNotNull);

        // Unsaved edit after the draft.
        originalController.replaceText(
          9,
          0,
          ' LIVECHANGE',
          const TextSelection.collapsed(offset: 20),
        );
        await tester.pump();

        // Open A and insert it into the new note, holding metadata inspection.
        final inspectGate = Completer<PdfInspectionResult?>();
        fakeMetadata.pendingCompleter = inspectGate;
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b102-1',
            path: fileA.path,
            fileName: 'b102_a.pdf',
            sourceKey: 'src-b102-a',
          ),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(const Key('pdf_more_actions_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pdf_insert_into_existing_note_action')),
        );
        await flushIo(tester);
        await tester.tap(find.byKey(Key('pdf_target_note_$noteId')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        // Switch to B, then recall A while the insert is still pending.
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b102-2',
            path: fileB.path,
            fileName: 'b102_b.pdf',
            sourceKey: 'src-b102-b',
          ),
        );
        await flushIo(tester);
        fakeExternalPdf.emit(
          ExternalPdfRequest(
            requestId: 'b102-3',
            path: fileA.path,
            fileName: 'b102_a.pdf',
            sourceKey: 'src-b102-a',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        inspectGate.complete(
          const PdfInspectionResult(pageCount: 2, isPasswordProtected: false),
        );
        await flushIo(tester);

        // The same live editor State is back on top.
        expect(find.byType(QuillEditor), findsOneWidget);
        final broughtController = tester
            .widget<QuillEditor>(find.byType(QuillEditor))
            .controller;
        expect(identical(broughtController, originalController), isTrue);
        final liveDelta = jsonEncode(
          broughtController.document.toDelta().toJson(),
        );
        expect(liveDelta, contains('Base text LIVECHANGE'));
        expect(liveDelta, contains('b102_a.pdf'));

        // Delete + Undo also restores the unsaved text and the PDF.
        await tester.tap(find.byIcon(Icons.delete_outline_rounded));
        await flushIo(tester);
        expect(find.byType(SnackBarAction), findsOneWidget);
        await tester.tap(find.byType(SnackBarAction));
        await flushIo(tester);

        final restored = await tester.runAsync(() => repo.getNoteById(noteId));
        expect(restored, isNotNull);
        final restoredContent = restored!.draftJson ?? restored.bodyDeltaJson;
        expect(restoredContent, contains('LIVECHANGE'));
        expect(restoredContent, contains('b102_a.pdf'));
        await disposeTree(tester);
      },
    );

    testWidgets(
      'BUG-100 & BUG-101 & BUG-95: 100 thin pages (1000x100) in 360x1000 renders page 15 at full 360dp width and shows page-level retry on null render',
      (tester) async {
        tester.view.physicalSize = const Size(360, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final source = writeTempFile('thin100.pdf', _kMinimalPdfBytes);
        final file = (await tester.runAsync(
          () => storage.importFile(
            noteId: 'b100',
            sourcePath: source.path,
            kind: AttachmentKind.pdf,
            originalFileName: 'thin100.pdf',
          ),
        ))!;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final handle = _CountingRenderHandle(
          pageCount: 100,
          pageSize: const Size(1000, 100),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _SingleHandleBgService(handle),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  controller: scroll,
                  child: PdfBackgroundPagesLayer(
                    entries: [
                      PdfBackgroundEntry(
                        documentOffset: 0,
                        data: PdfEmbedData(
                          path: file.relativePath,
                          name: 'thin100.pdf',
                          pageCount: 100,
                        ),
                      ),
                    ],
                    storage: storage,
                    scrollController: scroll,
                    contentWidth: 360,
                  ),
                ),
              ),
            ),
          ),
        );
        await flushIo(tester);

        // BUG-100: Page 15 (index 14, y = 14 * 48 = 672..708) is inside 360x1000
        // viewport and MUST have a rendered RawImage!
        final page15 = find.byKey(const Key('pdf_background_page_14'));
        final page15Image = find.descendant(
          of: page15,
          matching: find.byType(RawImage),
        );
        expect(page15Image, findsOneWidget);

        // BUG-101: RawImage fills exact 360.0 dp width (no 2 dp border inset!).
        expect(tester.getSize(page15Image).width, closeTo(360.0, 0.01));

        // Idle frames must NOT continue rendering!
        final stableCount = handle.renderCount;
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        expect(handle.renderCount, stableCount);

        // BUG-95: Page-level render returning null shows error + Retry button.
        await disposeTree(tester);
        final failHandle = _FailingOnceRenderHandle();
        final scroll2 = ScrollController();
        addTearDown(scroll2.dispose);
        bool? renderProblem;
        Widget buildFailing(int retryEpoch) {
          return ProviderScope(
            overrides: [
              pdfBackgroundDocumentServiceProvider.overrideWithValue(
                _SingleHandleBgService(failHandle),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  controller: scroll2,
                  child: PdfBackgroundPagesLayer(
                    entries: [
                      PdfBackgroundEntry(
                        documentOffset: 0,
                        data: PdfEmbedData(
                          path: file.relativePath,
                          name: 'thin100.pdf',
                          pageCount: 1,
                        ),
                      ),
                    ],
                    storage: storage,
                    scrollController: scroll2,
                    contentWidth: 360,
                    retryEpoch: retryEpoch,
                    onLoadProblemChanged: (value) => renderProblem = value,
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildFailing(0));
        await flushIo(tester);

        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        expect(renderProblem, isTrue);
        // The anchor header's Retry bumps retryEpoch.
        await tester.pumpWidget(buildFailing(1));
        await flushIo(tester);
        expect(renderProblem, isFalse);
        expect(find.byType(RawImage), findsOneWidget);
        await disposeTree(tester);
      },
    );
  });
}

class _CountingStubViewer extends StatefulWidget {
  const _CountingStubViewer({
    required this.tag,
    required this.onInit,
    required this.onLoaded,
  });

  final String tag;
  final VoidCallback onInit;
  final VoidCallback onLoaded;

  @override
  State<_CountingStubViewer> createState() => _CountingStubViewerState();
}

class _CountingStubViewerState extends State<_CountingStubViewer> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onLoaded());
  }

  @override
  Widget build(BuildContext context) {
    return Center(child: Text('Stub ${widget.tag}'));
  }
}

class _FakePdfBackgroundDocumentService
    implements PdfBackgroundDocumentService {
  @override
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  }) async {
    return null;
  }
}

class _PasswordProtectedBgService implements PdfBackgroundDocumentService {
  _PasswordProtectedBgService({
    required this.correctPassword,
    required this.pageCount,
  });

  final String correctPassword;
  final int pageCount;
  int attempts = 0;

  @override
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  }) async {
    attempts++;
    if (password != correctPassword) {
      throw const PdfBackgroundPasswordRequiredException();
    }
    return _CountingRenderHandle(
      pageCount: pageCount,
      pageSize: const Size(595, 842),
    );
  }
}

class _SingleHandleBgService implements PdfBackgroundDocumentService {
  _SingleHandleBgService(this.handle);
  final PdfBackgroundDocumentHandle handle;

  @override
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  }) async {
    return handle;
  }
}

class _CountingRenderHandle implements PdfBackgroundDocumentHandle {
  _CountingRenderHandle({required this.pageCount, required Size pageSize})
    : pageSizes = List<Size>.filled(pageCount, pageSize);

  @override
  final int pageCount;

  @override
  final List<Size> pageSizes;

  int renderCount = 0;

  @override
  Future<ui.Image?> renderPage(
    int pageIndex, {
    required int widthPx,
    required int heightPx,
  }) async {
    renderCount++;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    picture.dispose();
    return image;
  }

  @override
  Future<void> dispose() async {}
}


class _MixedPageService
    implements PdfBackgroundDocumentService, PdfBackgroundDocumentHandle {
  @override
  final pageSizes = const [Size(1000, 100), Size(600, 20000)];

  @override
  int get pageCount => pageSizes.length;

  @override
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  }) async => this;

  @override
  Future<ui.Image?> renderPage(
    int pageIndex, {
    required int widthPx,
    required int heightPx,
  }) async => null;

  @override
  Future<void> dispose() async {}
}

class _FailingOnceRenderHandle implements PdfBackgroundDocumentHandle {
  bool _failedOnce = false;

  @override
  int get pageCount => 1;

  @override
  List<Size> get pageSizes => const [Size(595, 842)];

  @override
  Future<ui.Image?> renderPage(
    int pageIndex, {
    required int widthPx,
    required int heightPx,
  }) async {
    if (!_failedOnce) {
      _failedOnce = true;
      return null;
    }
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    picture.dispose();
    return image;
  }

  @override
  Future<void> dispose() async {}
}
