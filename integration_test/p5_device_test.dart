// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/attachment_storage.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/features/editor/media/media_picker_service.dart';
import 'package:chalf_notes/features/pdf_reader/pdf_reader_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' show PdfViewer;

final List<int> _kSamplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// Minimal valid single-page PDF 1.4 with a real page content stream for
/// native PDFium (`pdfrx`) inspection, thumbnail rendering, and viewer check.
Uint8List _buildMinimalPdfBytes() {
  const obj1 = '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n';
  const obj2 = '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n';
  const obj3 =
      '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n';
  const obj4 =
      '4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n';
  const streamBody = 'BT /F1 18 Tf 40 320 Td (Chalf Notes P5c PDF) Tj ET\n';
  final obj5 =
      '5 0 obj\n<< /Length ${streamBody.length} >>\nstream\n${streamBody}endstream\nendobj\n';
  const header = '%PDF-1.4\n';
  final offsets = <int>[];
  final buf = StringBuffer(header);
  for (final obj in [obj1, obj2, obj3, obj4, obj5]) {
    offsets.add(buf.length);
    buf.write(obj);
  }
  final xrefPos = buf.length;
  buf.write('xref\n0 6\n0000000000 65535 f \n');
  for (final off in offsets) {
    buf.write('${off.toString().padLeft(10, '0')} 00000 n \n');
  }
  buf.write('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$xrefPos\n%%EOF\n');
  return Uint8List.fromList(utf8.encode(buf.toString()));
}

/// Minimal valid 16-bit mono 8 kHz PCM WAV (0.1s silence) for real audio
/// playback verification on Android ExoPlayer and iOS AVPlayer.
Uint8List _buildMinimalWavBytes() {
  const sampleRate = 8000;
  const numSamples = 800; // 0.1s
  const dataSize = numSamples * 2;
  final bytes = ByteData(44 + dataSize);
  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      bytes.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataSize, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little); // PCM chunk size
  bytes.setUint16(20, 1, Endian.little); // PCM format
  bytes.setUint16(22, 1, Endian.little); // mono
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  bytes.setUint32(40, dataSize, Endian.little);
  return bytes.buffer.asUint8List();
}

class _DeviceMockMediaPicker extends MediaPickerService {
  List<PickedMediaFile> nextImages = const <PickedMediaFile>[];
  PickedMediaFile? nextCameraImage;
  PickedMediaFile? nextAudio;
  PickedMediaFile? nextPdf;

  @override
  Future<List<PickedMediaFile>> pickMultipleImages() async => nextImages;

  @override
  Future<PickedMediaFile?> captureCameraImage() async => nextCameraImage;

  @override
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async =>
      const <PickedMediaFile>[];

  @override
  Future<PickedMediaFile?> pickAudioFile() async => nextAudio;

  @override
  Future<PickedMediaFile?> pickPdfFile() async => nextPdf;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'P5 device verification: image, camera, audio, table, Undo/Redo, and search',
    (tester) async {
      final docsDir = await getApplicationDocumentsDirectory();
      final testRoot = Directory(
        p.join(
          docsDir.path,
          'p5_integration_test_${DateTime.now().millisecondsSinceEpoch}',
        ),
      )..createSync(recursive: true);
      final srcDir = Directory(p.join(testRoot.path, 'src'))
        ..createSync(recursive: true);

      final img1 = File(p.join(srcDir.path, 'gallery_1.png'))
        ..writeAsBytesSync(_kSamplePngBytes, flush: true);
      final img2 = File(p.join(srcDir.path, 'gallery_2.png'))
        ..writeAsBytesSync(_kSamplePngBytes, flush: true);
      final camImg = File(p.join(srcDir.path, 'camera_1.png'))
        ..writeAsBytesSync(_kSamplePngBytes, flush: true);
      final wavFile = File(p.join(srcDir.path, 'sample_voice.wav'))
        ..writeAsBytesSync(_buildMinimalWavBytes(), flush: true);
      final pdfFile = File(p.join(srcDir.path, 'sample_doc.pdf'))
        ..writeAsBytesSync(_buildMinimalPdfBytes(), flush: true);

      final db = AppDatabase(NativeDatabase.memory());
      final repo = NoteRepository(db);
      final storage = AttachmentStorage(
        rootDirProvider: () async => testRoot,
        initialRootDir: testRoot,
      );
      final picker = _DeviceMockMediaPicker();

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
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (find.byKey(const Key('editor_insert_button')).evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const Key('editor_insert_button')),
        findsOneWidget,
        reason:
            'Editor did not become ready after tapping FAB '
            '(QuillEditor count=${find.byType(QuillEditor).evaluate().length}, '
            'FAB count=${find.byType(FloatingActionButton).evaluate().length})',
      );

      // 1. Insert 2 gallery images -> 1 Undo removes both, 1 Redo restores both
      picker.nextImages = <PickedMediaFile>[
        PickedMediaFile(path: img1.path, name: 'gallery_1.png'),
        PickedMediaFile(path: img2.path, name: 'gallery_2.png'),
      ];
      await tester.tap(find.byKey(const Key('editor_insert_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_image_action')));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));

      await tester.tap(find.byIcon(Icons.undo_rounded));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('image_embed_view')), findsNothing);

      await tester.tap(find.byIcon(Icons.redo_rounded));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));

      final firstImage = find.byKey(const Key('image_embed_view')).first;
      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      final images = find.byKey(const Key('image_embed_view'));
      expect(
        tester.getTopLeft(firstImage).dx,
        closeTo(tester.getTopLeft(find.byType(QuillEditor)).dx, 1),
      );
      expect(
        tester.getBottomLeft(images.last).dy,
        closeTo(tester.getBottomLeft(firstImage).dy, 1),
      );
      expect(
        tester.getTopLeft(images.last).dx,
        closeTo(tester.getTopRight(firstImage).dx, 1),
      );
      await tester.ensureVisible(firstImage);
      await tester.pumpAndSettle();
      await tester.tap(firstImage);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('crop_image')), findsOneWidget);
      expect(editor.focusNode.hasFocus, isFalse);
      final width = tester.getSize(firstImage).width;
      await tester.drag(
        find.byKey(const Key('image_resize_handle')),
        const Offset(46, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(firstImage).width, greaterThan(width));

      final enlarged = tester.getSize(firstImage).width;
      final center = tester.getCenter(firstImage);
      final topFinger = await tester.startGesture(
        center - const Offset(0, 26),
        pointer: 81,
      );
      final bottomFinger = await tester.startGesture(
        center + const Offset(0, 26),
        pointer: 82,
      );
      await bottomFinger.moveBy(const Offset(0, -20));
      await tester.pump();
      await bottomFinger.up();
      await topFinger.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(firstImage).width, lessThan(enlarged));
      expect(editor.focusNode.hasFocus, isFalse);

      // 2. Capture camera photo
      picker.nextCameraImage = PickedMediaFile(
        path: camImg.path,
        name: 'camera_1.png',
      );
      await tester.tap(find.byKey(const Key('editor_insert_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_camera_action')));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('image_embed_view')), findsNWidgets(3));

      // 3. Insert WAV audio and test real player play/pause
      picker.nextAudio = PickedMediaFile(
        path: wavFile.path,
        name: 'sample_voice.wav',
      );
      await tester.tap(find.byKey(const Key('editor_insert_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_audio_action')));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('audio_play_pause_button')), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('audio_play_pause_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('audio_play_pause_button')));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      expect(editor.focusNode.hasFocus, isFalse);
      await tester.tap(find.text('sample_voice.wav'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('copy_audio')), findsOneWidget);
      expect(editor.focusNode.hasFocus, isFalse);
      // 4. Insert 3x6 table, type in cell, add row, save and search
      await tester.tap(find.byKey(const Key('editor_insert_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_table_action')));
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byKey(const Key('table_cols_inc')));
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key('table_insert_confirm_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('table_embed_container')), findsOneWidget);
      expect(find.byKey(const Key('table_horizontal_scroll')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('table_cell_0_0')));
      await tester.pumpAndSettle();
      final cell = tester.widget<QuillEditor>(
        find.byKey(const Key('table_cell_0_0')),
      );
      expect(cell.focusNode.hasPrimaryFocus, isTrue);
      cell.controller.replaceText(
        0,
        0,
        'Bảng kiểm thử P5',
        const TextSelection.collapsed(offset: 16),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<QuillEditor>(find.byType(QuillEditor).first)
            .focusNode
            .hasFocus,
        isFalse,
      );
      expect(
        tester
            .widget<QuillEditor>(find.byType(QuillEditor).first)
            .config
            .showCursor,
        isFalse,
      );
      expect(cell.controller.document.toPlainText().trim(), 'Bảng kiểm thử P5');

      // 4b. P5c: Insert PDF (real PDFium inspection + spread PDF pages directly
      //     behind QuillEditor so user can type on top of PDF pages).
      picker.nextPdf = PickedMediaFile(
        path: pdfFile.path,
        name: 'sample_doc.pdf',
      );
      await tester.tap(find.byKey(const Key('editor_insert_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('insert_pdf_action')));
      // TEST-1: Wait with a clear deadline for the page layer or a load error,
      // and log the body Delta if neither appears, instead of asserting right
      // after one settle.
      final layer = find.byKey(const Key('pdf_background_pages_layer'));
      final loadError = find.byIcon(Icons.error_outline_rounded);
      final layerDeadline = DateTime.now().add(const Duration(seconds: 15));
      while (layer.evaluate().isEmpty &&
          loadError.evaluate().isEmpty &&
          DateTime.now().isBefore(layerDeadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (layer.evaluate().isEmpty) {
        final delta = tester
            .widget<QuillEditor>(find.byType(QuillEditor).first)
            .controller
            .document
            .toDelta()
            .toJson();
        debugPrint('TEST-1 PDF layer missing after 15 s. Delta: $delta');
      }
      expect(loadError, findsNothing);
      expect(layer, findsOneWidget);
      expect(find.byKey(const Key('pdf_background_page_0')), findsOneWidget);
      // Samsung Notes: a PDF is a plain background, with no header or
      // remove button (only Undo removes it).
      expect(find.byKey(const Key('pdf_background_header_strip')), findsNothing);
      expect(
        find.byKey(const Key('pdf_remove_background_button')),
        findsNothing,
      );

      final page = find.byKey(const Key('pdf_background_page_0'));
      final bitmap = find.descendant(of: page, matching: find.byType(RawImage));
      for (var i = 0; i < 50 && bitmap.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final bodyWidth = tester.getSize(find.byType(QuillEditor).first).width;
      expect(tester.getSize(bitmap).width, closeTo(bodyWidth, 0.1));
      expect(tester.getSize(bitmap).height, closeTo(bodyWidth * 4 / 3, 0.1));

      // Save via Back and verify P4 search finds table cell text
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      final matches = await repo.searchNotes('bảng kiểm thử p5');
      expect(matches.length, 1);

      // 5. Verify native Kotlin/Swift system clipboard channel responds cleanly
      //    and treats a plain URL string as non-image.
      await Clipboard.setData(
        const ClipboardData(text: 'https://example.com/pic.png'),
      );
      const clipChannel = MethodChannel('com.chalf.notes/system_clipboard');
      final hasImage = await clipChannel.invokeMethod<bool>(
        'hasClipboardImage',
      );
      expect(hasImage, isFalse);
      final readResult = await clipChannel.invokeMethod<Map<Object?, Object?>>(
        'readClipboardImage',
      );
      expect(readResult?['status'], 'none');

      // 6. Verify native external PDF channel is registered on Android & iOS.
      const extPdfChannel = MethodChannel('com.chalf.notes/external_pdf');
      final initialExternalPdf = await extPdfChannel
          .invokeMethod<Map<Object?, Object?>>('consumeInitialExternalPdf');
      expect(initialExternalPdf, isNull);

      // The independent reader accepts pinch gestures without editing the note.
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(MaterialPageRoute<void>(
        builder: (_) => PdfReaderScreen(filePath: pdfFile.path, title: 'PDF'),
      ));
      await tester.pumpAndSettle();
      final viewer = find.byType(PdfViewer);
      final controller = tester.widget<PdfViewer>(viewer).controller!;
      for (var i = 0; i < 50 && !controller.isReady; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(controller.isReady, isTrue);
      await tester.pumpAndSettle();
      final pdfCenter = tester.getCenter(viewer);
      final initialZoom = controller.currentZoom;
      final left = await tester.startGesture(pdfCenter - const Offset(30, 0));
      final right = await tester.startGesture(pdfCenter + const Offset(30, 0));
      for (var i = 0; i < 8; i++) {
        await left.moveBy(const Offset(-10, 0));
        await right.moveBy(const Offset(10, 0));
        await tester.pump(const Duration(milliseconds: 30));
      }
      final enlargedZoom = controller.currentZoom;
      expect(enlargedZoom, greaterThan(initialZoom));
      for (var i = 0; i < 6; i++) {
        await left.moveBy(const Offset(10, 0));
        await right.moveBy(const Offset(-10, 0));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await left.up();
      await right.up();
      expect(controller.currentZoom, lessThan(enlargedZoom));
      nav.pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    },
  );
}
