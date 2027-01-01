// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/attachment_storage.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/embeds.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/features/editor/media/system_clipboard_service.dart';
import 'package:chalf_notes/features/editor/pdf/note_quill_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show
        ChangeSource,
        Document,
        // ignore: experimental_member_use
        QuillClipboardConfig,
        QuillControllerConfig,
        QuillEditor,
        QuillRawEditorState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _kValidPngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  ),
);

/// Real, complete, decodable 1x1 JPEG bytes.
final Uint8List _kValidJpegBytes = Uint8List.fromList(
  base64Decode(
    '/9j/4AAQSkZJRgABAQAASABIAAD/4QBARXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAAqACAAQAAAABAAAAAaADAAQAAAABAAAAAQAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/+IRrElDQ19QUk9GSUxFAAEBAAARnGFwcGwCAAAAbW50ckdSQVlYWVogB9wACAAXAA8ALgAPYWNzcEFQUEwAAAAAbm9uZQAAAAAAAAAAAAAAAAAAAAAAAPbWAAEAAAAA0y1hcHBsAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFZGVzYwAAAMAAAAB5ZHNjbQAAATwAAAgaY3BydAAACVgAAAAjd3RwdAAACXwAAAAUa1RSQwAACZAAAAgMZGVzYwAAAAAAAAAfR2VuZXJpYyBHcmF5IEdhbW1hIDIuMiBQcm9maWxlAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAG1sdWMAAAAAAAAAHwAAAAxza1NLAAAALgAAAYRkYURLAAAAOgAAAbJjYUVTAAAAOAAAAex2aVZOAAAAQAAAAiRwdEJSAAAASgAAAmR1a1VBAAAALAAAAq5mckZVAAAAPgAAAtpodUhVAAAANAAAAxh6aFRXAAAAGgAAA0xrb0tSAAAAIgAAA2ZuYk5PAAAAOgAAA4hjc0NaAAAAKAAAA8JoZUlMAAAAJAAAA+pyb1JPAAAAKgAABA5kZURFAAAATgAABDhpdElUAAAATgAABIZzdlNFAAAAOAAABNR6aENOAAAAGgAABQxqYUpQAAAAJgAABSZlbEdSAAAAKgAABUxwdFBPAAAAUgAABXZubE5MAAAAQAAABchlc0VTAAAATAAABgh0aFRIAAAAMgAABlR0clRSAAAAJAAABoZmaUZJAAAARgAABqpockhSAAAAPgAABvBwbFBMAAAASgAABy5hckVHAAAALAAAB3hydVJVAAAAOgAAB6RlblVTAAAAPAAAB94AVgFhAGUAbwBiAGUAYwBuAOEAIABzAGkAdgDhACAAZwBhAG0AYQAgADIALAAyAEcAZQBuAGUAcgBpAHMAawAgAGcAcgDlACAAMgAsADIAIABnAGEAbQBtAGEALQBwAHIAbwBmAGkAbABHAGEAbQBtAGEAIABkAGUAIABnAHIAaQBzAG8AcwAgAGcAZQBuAOgAcgBpAGMAYQAgADIALgAyAEMepQB1ACAAaADsAG4AaAAgAE0A4AB1ACAAeADhAG0AIABDAGgAdQBuAGcAIABHAGEAbQBtAGEAIAAyAC4AMgBQAGUAcgBmAGkAbAAgAEcAZQBuAOkAcgBpAGMAbwAgAGQAYQAgAEcAYQBtAGEAIABkAGUAIABDAGkAbgB6AGEAcwAgADIALAAyBBcEMAQzBDAEOwRMBD0EMAAgAEcAcgBhAHkALQQzBDAEPAQwACAAMgAuADIAUAByAG8AZgBpAGwAIABnAOkAbgDpAHIAaQBxAHUAZQAgAGcAcgBpAHMAIABnAGEAbQBtAGEAIAAyACwAMgDBAGwAdABhAGwA4QBuAG8AcwAgAHMAegD8AHIAawBlACAAZwBhAG0AbQBhACAAMgAuADKQGnUocHCWjlFJXqYAMgAuADKCcl9pY8+P8Md8vBgAINaMwMkAIKwQucgAIAAyAC4AMgAg1QS4XNMMx3wARwBlAG4AZQByAGkAcwBrACAAZwByAOUAIABnAGEAbQBtAGEAIAAyACwAMgAtAHAAcgBvAGYAaQBsAE8AYgBlAGMAbgDhACABYQBlAGQA4QAgAGcAYQBtAGEAIAAyAC4AMgXSBdAF3gXUACAF0AXkBdUF6AAgBdsF3AXcBdkAIAAyAC4AMgBHAGEAbQBhACAAZwByAGkAIABnAGUAbgBlAHIAaQBjAQMAIAAyACwAMgBBAGwAbABnAGUAbQBlAGkAbgBlAHMAIABHAHIAYQB1AHMAdAB1AGYAZQBuAC0AUAByAG8AZgBpAGwAIABHAGEAbQBtAGEAIAAyACwAMgBQAHIAbwBmAGkAbABvACAAZwByAGkAZwBpAG8AIABnAGUAbgBlAHIAaQBjAG8AIABkAGUAbABsAGEAIABnAGEAbQBtAGEAIAAyACwAMgBHAGUAbgBlAHIAaQBzAGsAIABnAHIA5QAgADIALAAyACAAZwBhAG0AbQBhAHAAcgBvAGYAaQBsZm6QGnBwXqZ8+2VwADIALgAyY8+P8GWHTvZOAIIsMLAw7DCkMKww8zDeACAAMgAuADIAIDDXMO0w1TChMKQw6wOTA7UDvQO5A7oDzAAgA5MDugPBA7kAIAOTA6wDvAO8A7EAIAAyAC4AMgBQAGUAcgBmAGkAbAAgAGcAZQBuAOkAcgBpAGMAbwAgAGQAZQAgAGMAaQBuAHoAZQBuAHQAbwBzACAAZABhACAARwBhAG0AbQBhACAAMgAsADIAQQBsAGcAZQBtAGUAZQBuACAAZwByAGkAagBzACAAZwBhAG0AbQBhACAAMgAsADIALQBwAHIAbwBmAGkAZQBsAFAAZQByAGYAaQBsACAAZwBlAG4A6QByAGkAYwBvACAAZABlACAAZwBhAG0AbQBhACAAZABlACAAZwByAGkAcwBlAHMAIAAyACwAMg4jDjEOBw4qDjUOQQ4BDiEOIQ4yDkAOAQ4jDiIOTA4XDjEOSA4nDkQOGwAgADIALgAyAEcAZQBuAGUAbAAgAEcAcgBpACAARwBhAG0AYQAgADIALAAyAFkAbABlAGkAbgBlAG4AIABoAGEAcgBtAGEAYQBuACAAZwBhAG0AbQBhACAAMgAsADIAIAAtAHAAcgBvAGYAaQBpAGwAaQBHAGUAbgBlAHIAaQENAGsAaQAgAEcAcgBhAHkAIABHAGEAbQBtAGEAIAAyAC4AMgAgAHAAcgBvAGYAaQBsAFUAbgBpAHcAZQByAHMAYQBsAG4AeQAgAHAAcgBvAGYAaQBsACAAcwB6AGEAcgBvAVsAYwBpACAAZwBhAG0AbQBhACAAMgAsADIGOgYnBkUGJwAgADIALgAyACAGRAZIBkYAIAYxBkUGJwYvBkoAIAY5BicGRQQeBDEESQQwBE8AIARBBDUEQAQwBE8AIAQzBDAEPAQ8BDAAIAAyACwAMgAtBD8EQAQ+BEQEOAQ7BEwARwBlAG4AZQByAGkAYwAgAEcAcgBhAHkAIABHAGEAbQBtAGEAIAAyAC4AMgAgAFAAcgBvAGYAaQBsAGUAAHRleHQAAAAAQ29weXJpZ2h0IEFwcGxlIEluYy4sIDIwMTIAAFhZWiAAAAAAAADzUQABAAAAARbMY3VydgAAAAAAAAQAAAAABQAKAA8AFAAZAB4AIwAoAC0AMgA3ADsAQABFAEoATwBUAFkAXgBjAGgAbQByAHcAfACBAIYAiwCQAJUAmgCfAKQAqQCuALIAtwC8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',
  ),
);

/// 8-byte PNG signature with no image chunks (BUG-69).
final Uint8List _kTruncatedPngSignature = Uint8List.fromList(const <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
]);

/// Truncated JPEG header with no scan data (BUG-69).
final Uint8List _kTruncatedJpegHeader = Uint8List.fromList(const <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
  0x49,
  0x46,
  0x00,
  0x01,
]);

class _FakeSystemClipboardService implements SystemClipboardService {
  bool hasImage = false;
  SystemClipboardImageResult nextResult =
      const SystemClipboardImageResult.none();
  Completer<SystemClipboardImageResult>? pendingRead;
  int readCalls = 0;

  @override
  Future<bool> hasClipboardImage() async => hasImage;

  @override
  Future<SystemClipboardImageResult> readClipboardImage() async {
    readCalls++;
    final pending = pendingRead;
    if (pending != null) {
      pendingRead = null;
      return pending.future;
    }
    return nextResult;
  }
}

void main() {
  late Directory tempRoot;
  late AttachmentStorage storage;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempRoot = Directory.systemTemp.createTempSync('chalf_p5a_clip_');
    storage = AttachmentStorage(
      rootDirProvider: () async => tempRoot,
      initialRootDir: tempRoot,
    );
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('AttachmentStorage.importBytes unit tests', () {
    test('imports valid PNG and JPEG bytes and sniffs extension', () async {
      final png = await storage.importBytes(
        noteId: 'clip-note',
        bytes: _kValidPngBytes,
        kind: AttachmentKind.image,
        originalFileName: 'pasted.png',
        mimeType: 'image/png',
      );
      expect(png.relativePath, startsWith('attachments/clip-note/'));
      expect(png.relativePath, endsWith('.png'));
      expect(png.sizeBytes, _kValidPngBytes.length);
      expect(File(png.absolutePath).existsSync(), isTrue);

      final jpg = await storage.importBytes(
        noteId: 'clip-note',
        bytes: _kValidJpegBytes,
        kind: AttachmentKind.image,
        mimeType: 'image/jpeg',
      );
      expect(jpg.relativePath, endsWith('.jpg'));
      expect(jpg.fileName, 'clipboard.jpg');
      expect(File(jpg.absolutePath).existsSync(), isTrue);
    });

    test('rejects empty, oversized, corrupted, and invalid noteId', () async {
      await expectLater(
        storage.importBytes(
          noteId: 'clip-note',
          bytes: Uint8List(0),
          kind: AttachmentKind.image,
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.emptyFile,
          ),
        ),
      );

      final corrupted = Uint8List.fromList(utf8.encode('not an image file'));
      await expectLater(
        storage.importBytes(
          noteId: 'clip-note',
          bytes: corrupted,
          kind: AttachmentKind.image,
          originalFileName: 'fake.png',
          mimeType: 'image/png',
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.unsupportedFormat,
          ),
        ),
      );

      final oversized = Uint8List(AttachmentStorage.maxImageBytes + 1);
      oversized.setRange(0, _kValidPngBytes.length, _kValidPngBytes);
      await expectLater(
        storage.importBytes(
          noteId: 'clip-note',
          bytes: oversized,
          kind: AttachmentKind.image,
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.fileTooLarge,
          ),
        ),
      );

      await expectLater(
        storage.importBytes(
          noteId: '../escape',
          bytes: _kValidPngBytes,
          kind: AttachmentKind.image,
        ),
        throwsA(
          isA<AttachmentValidationException>().having(
            (e) => e.code,
            'code',
            AttachmentErrorCode.invalidPath,
          ),
        ),
      );

      // BUG-69: Rejects valid signatures with truncated/missing image data.
      for (final broken in <Uint8List>[
        _kTruncatedPngSignature,
        _kValidPngBytes.sublist(0, 25),
        _kTruncatedJpegHeader,
      ]) {
        await expectLater(
          storage.importBytes(
            noteId: 'clip-note',
            bytes: broken,
            kind: AttachmentKind.image,
            originalFileName: 'truncated.png',
          ),
          throwsA(
            isA<AttachmentValidationException>().having(
              (e) => e.code,
              'code',
              AttachmentErrorCode.unsupportedFormat,
            ),
          ),
        );
      }
    });
  });

  group('P5a System Clipboard Image Paste widget tests', () {
    late AppDatabase db;
    late NoteRepository repo;
    late _FakeSystemClipboardService fakeClipboard;
    String? mockPlatformTextClipboard;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
      fakeClipboard = _FakeSystemClipboardService();
      mockPlatformTextClipboard = null;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            switch (call.method) {
              case 'Clipboard.getData':
                if (mockPlatformTextClipboard == null) return null;
                return <String, dynamic>{'text': mockPlatformTextClipboard};
              case 'Clipboard.hasStrings':
                return <String, dynamic>{
                  'value':
                      mockPlatformTextClipboard != null &&
                      mockPlatformTextClipboard!.isNotEmpty,
                };
              case 'Clipboard.setData':
                final args = call.arguments as Map<dynamic, dynamic>?;
                mockPlatformTextClipboard = args?['text'] as String?;
                return null;
              default:
                return null;
            }
          });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      await db.close();
    });

    Widget buildApp() {
      return ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          noteRepositoryProvider.overrideWithValue(repo),
          attachmentStorageProvider.overrideWithValue(storage),
          systemClipboardServiceProvider.overrideWithValue(fakeClipboard),
        ],
        child: const ChalfNotesApp(),
      );
    }

    Future<void> flushIo(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
      }
      await tester.pumpAndSettle();
    }

    test(
      'partial multiline copy preserves both paragraphs and mixed styles',
      () async {
        final source = NoteQuillController(
          document: Document.fromJson([
            {'insert': 'A'},
            {
              'insert': 'bc',
              'attributes': {'italic': true},
            },
            {
              'insert': '\n',
              'attributes': {'header': 2},
            },
            {
              'insert': 'Đỏ',
              'attributes': {'color': '#FF0000'},
            },
            {'insert': ' xyz'},
            {
              'insert': '\n',
              'attributes': {'header': 1},
            },
          ]),
          selection: const TextSelection(baseOffset: 1, extentOffset: 6),
        );
        // ignore: experimental_member_use
        expect(source.clipboardSelection(true), isTrue);
        source.dispose();
        late final NoteQuillController target;
        target = NoteQuillController(
          config: QuillControllerConfig(
            // ignore: experimental_member_use
            clipboardConfig: QuillClipboardConfig(
              // ignore: experimental_member_use
              enableExternalRichPaste: false,
              // ignore: experimental_member_use
              onClipboardPaste: () async =>
                  target.pasteCopiedText(mockPlatformTextClipboard),
            ),
          ),
          document: Document.fromJson([
            {'insert': 'XY\n'},
          ]),
          selection: const TextSelection.collapsed(offset: 1),
        );
        addTearDown(target.dispose);
        mockPlatformTextClipboard = 'bc\r\nĐỏ';
        // ignore: experimental_member_use
        await target.clipboardPaste();
        expect(target.document.toDelta().toJson(), [
          {'insert': 'X'},
          {
            'insert': 'bc',
            'attributes': {'italic': true},
          },
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {
            'insert': 'Đỏ',
            'attributes': {'color': '#FF0000'},
          },
          {'insert': 'Y'},
          {
            'insert': '\n',
            'attributes': {'header': 1},
          },
        ]);
        expect(target.selection.extentOffset, 6);
        mockPlatformTextClipboard = 'external';
        // ignore: experimental_member_use
        await target.clipboardPaste();
        expect(target.document.toPlainText(), 'Xbc\nĐỏexternalY\n');
      },
    );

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
                {'insert': 'old\n'},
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
        await open('Source');
        editor().controller.updateSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
          ChangeSource.local,
        );
        // ignore: experimental_member_use
        expect(editor().controller.clipboardSelection(true), isTrue);
        await tester.pump();
        expect(mockPlatformTextClipboard, 'Abc');
        if (acrossNotes) {
          await close();
          await open('Target');
        }
        final c = editor().controller;
        final start = acrossNotes ? 0 : 4;
        c.updateSelection(
          TextSelection(baseOffset: start + 3, extentOffset: start),
          ChangeSource.local,
        );
        final original = c.document.toDelta().toJson();
        // ignore: experimental_member_use
        await tester.runAsync(() => c.clipboardPaste());
        await flushIo(tester);
        final expected = [if (!acrossNotes) ...heading, ...heading];
        expect(c.document.toDelta().toJson(), expected);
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
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
    }

    testWidgets(
      'pastes image inline between two words, supports 1-step Undo/Redo, and persists after clipboard changes',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'clip-between',
            title: 'Clipboard Note',
            bodyDeltaJson: '[{"insert":"Hello World\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'clipboard note hello world',
            createdAt: now,
            updatedAt: now,
          ),
        );

        fakeClipboard.hasImage = true;
        fakeClipboard.nextResult = SystemClipboardImageResult.image(
          bytes: _kValidPngBytes,
          mimeType: 'image/png',
          fileName: 'browser_pic.png',
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Clipboard Note'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final controller = editor.controller;
        controller.updateSelection(
          const TextSelection.collapsed(offset: 6),
          ChangeSource.local,
        );
        await tester.pump();

        // Trigger paste through QuillController.clipboardPaste (same path as
        // Ctrl+V / Cmd+V and long-press Paste).
        final handled = await tester.runAsync(
          // ignore: experimental_member_use
          () => controller.clipboardPaste(),
        );
        expect(handled, isTrue);
        await flushIo(tester);

        // Image is inline between "Hello " and "World" on the same line.
        var ops = controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Hello ');
        expect(ops[1]['insert'], isA<Map<String, dynamic>>());
        final insertedImg = ImageEmbedData.tryFromPayload(
          (ops[1]['insert'] as Map<String, dynamic>)[NoteEmbedTypes.image],
        )!;
        expect(insertedImg.path, startsWith('attachments/clip-between/'));
        expect(insertedImg.widthFraction, isNull);
        expect(ops[2]['insert'], 'World\n');
        expect(storage.resolveFileSync(insertedImg.path)?.existsSync(), isTrue);

        // 1-step Undo removes the image and restores "Hello World\n".
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(controller.document.toPlainText(), 'Hello World\n');

        // 1-step Redo restores the inline image at exact position.
        await tester.tap(find.byIcon(Icons.redo_rounded));
        await tester.pumpAndSettle();
        ops = controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Hello ');
        expect(
          (ops[1]['insert'] as Map<String, dynamic>).containsKey(
            NoteEmbedTypes.image,
          ),
          isTrue,
        );
        expect(ops[2]['insert'], 'World\n');

        // Change clipboard to unrelated text, save by navigating back, reopen.
        fakeClipboard.hasImage = false;
        fakeClipboard.nextResult = const SystemClipboardImageResult.none();
        mockPlatformTextClipboard = 'Replaced clipboard text';

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        await tester.tap(find.text('Clipboard Note'));
        await tester.pumpAndSettle();

        final reopenedEditor = tester.widget<QuillEditor>(
          find.byType(QuillEditor),
        );
        final reopenedOps = reopenedEditor.controller.document
            .toDelta()
            .toJson();
        expect(reopenedOps.length, 3);
        expect(reopenedOps[0]['insert'], 'Hello ');
        final persistedImg = ImageEmbedData.tryFromPayload(
          (reopenedOps[1]['insert']
              as Map<String, dynamic>)[NoteEmbedTypes.image],
        )!;
        expect(persistedImg.path, insertedImg.path);
        expect(persistedImg.widthFraction, isNull);
        expect(reopenedOps[2]['insert'], 'World\n');
        expect(
          storage.resolveFileSync(persistedImg.path)?.existsSync(),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'context menu shows Paste when clipboard has only an image and tapping it inserts image',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'clip-menu',
            title: 'Menu Paste Note',
            bodyDeltaJson: '[{"insert":"Alpha Beta\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'menu paste note alpha beta',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // No plain text in system clipboard — ONLY an image!
        mockPlatformTextClipboard = null;
        fakeClipboard.hasImage = true;
        fakeClipboard.nextResult = SystemClipboardImageResult.image(
          bytes: _kValidPngBytes,
          mimeType: 'image/png',
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Menu Paste Note'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.focusNode.requestFocus();
        await tester.pumpAndSettle();

        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 6),
          ChangeSource.local,
        );
        await tester.pump();

        final rawState = tester.state<QuillRawEditorState>(
          find.byType(QuillEditor).evaluate().first.widget is QuillEditor
              ? find.byWidgetPredicate((w) => w.runtimeType.toString() == 'QuillRawEditor')
              : find.byType(QuillEditor),
        );
        rawState.showToolbar();
        await tester.pumpAndSettle();

        // Paste button MUST appear even though Clipboard.hasStrings() is false.
        final pasteFinder = find.text('Paste');
        expect(pasteFinder, findsOneWidget);
        await tester.tap(pasteFinder);
        await tester.pump();
        await flushIo(tester);

        final ops = editor.controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Alpha ');
        expect(
          (ops[1]['insert'] as Map<String, dynamic>).containsKey(
            NoteEmbedTypes.image,
          ),
          isTrue,
        );
        expect(ops[2]['insert'], 'Beta\n');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'plain text and URL string on clipboard preserve normal text paste',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'clip-url',
            title: 'URL Paste Note',
            bodyDeltaJson: '[{"insert":"See \\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'url paste note see',
            createdAt: now,
            updatedAt: now,
          ),
        );

        fakeClipboard.hasImage = false;
        fakeClipboard.nextResult = const SystemClipboardImageResult.none();
        mockPlatformTextClipboard = 'https://example.com/photo.png';

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('URL Paste Note'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 4),
          ChangeSource.local,
        );
        await tester.pump();

        // ignore: experimental_member_use
        await tester.runAsync(() => editor.controller.clipboardPaste());
        await tester.pumpAndSettle();

        expect(
          editor.controller.document.toPlainText(),
          'See https://example.com/photo.png\n',
        );
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            jsonEncode(editor.controller.document.toDelta().toJson()),
          ),
          isEmpty,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'unreadable, oversized, unsupported, or corrupted clipboard image shows error SnackBar and keeps selected text untouched',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'clip-err',
            title: 'Error Guard Note',
            bodyDeltaJson: '[{"insert":"Hello World\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'error guard note hello world',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Error Guard Note'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        const selection = TextSelection(baseOffset: 6, extentOffset: 11);
        editor.controller.updateSelection(selection, ChangeSource.local);
        await tester.pump();

        final errorCases = <SystemClipboardImageResult>[
          const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.readFailed,
          ),
          const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.tooLarge,
          ),
          const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.unsupported,
          ),
          SystemClipboardImageResult.image(
            bytes: Uint8List.fromList(utf8.encode('corrupted bytes')),
            mimeType: 'image/png',
            fileName: 'broken.png',
          ),
        ];

        for (final errorCase in errorCases) {
          fakeClipboard.hasImage = true;
          fakeClipboard.nextResult = errorCase;

          // ignore: experimental_member_use
          final handled = await editor.controller.clipboardPaste();
          expect(handled, isTrue);
          await tester.pumpAndSettle();

          expect(find.byType(SnackBar), findsOneWidget);
          expect(editor.controller.document.toPlainText(), 'Hello World\n');
          expect(editor.controller.selection, selection);
        }

        // Let the last SnackBar auto-dismiss cleanly before unmounting.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'pasting valid image over selected text replaces selection in 1 Undo step, and IME contentInsertion inserts inline',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'clip-replace',
            title: 'Replace Selection Note',
            bodyDeltaJson: '[{"insert":"Hello World\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'replace selection note hello world',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Replace Selection Note'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.updateSelection(
          const TextSelection(baseOffset: 6, extentOffset: 11),
          ChangeSource.local,
        );
        await tester.pump();

        fakeClipboard.hasImage = true;
        fakeClipboard.nextResult = SystemClipboardImageResult.image(
          bytes: _kValidPngBytes,
          mimeType: 'image/png',
        );

        // ignore: experimental_member_use
        await tester.runAsync(() => editor.controller.clipboardPaste());
        await flushIo(tester);

        var ops = editor.controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Hello ');
        expect(
          (ops[1]['insert'] as Map<String, dynamic>).containsKey(
            NoteEmbedTypes.image,
          ),
          isTrue,
        );
        expect(ops[2]['insert'], '\n');

        // 1-step Undo removes the image and restores "World".
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(editor.controller.document.toPlainText(), 'Hello World\n');

        // Test IME contentInsertionConfiguration path.
        final rawState = tester.state<QuillRawEditorState>(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == 'QuillRawEditor',
          ),
        );
        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 6),
          ChangeSource.local,
        );
        await tester.pump();

        rawState.insertContent(
          KeyboardInsertedContent.fromJson(<String, dynamic>{
            'uri': 'content://ime/sticker.png',
            'mimeType': 'image/png',
            'data': _kValidPngBytes,
          }),
        );
        await tester.pump();
        await flushIo(tester);

        ops = editor.controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Hello ');
        expect(
          (ops[1]['insert'] as Map<String, dynamic>).containsKey(
            NoteEmbedTypes.image,
          ),
          isTrue,
        );
        expect(ops[2]['insert'], 'World\n');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-69: truncated PNG/JPEG signatures never replace selected text or leave files on disk',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug69-note',
            title: 'BUG-69 Guard',
            bodyDeltaJson: '[{"insert":"Hello World\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-69 guard hello world',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-69 Guard'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        const selection = TextSelection(baseOffset: 6, extentOffset: 11);
        editor.controller.updateSelection(selection, ChangeSource.local);
        await tester.pump();

        for (final broken in <Uint8List>[
          _kTruncatedPngSignature,
          _kValidPngBytes.sublist(0, 25),
          _kTruncatedJpegHeader,
        ]) {
          fakeClipboard.hasImage = true;
          fakeClipboard.nextResult = SystemClipboardImageResult.image(
            bytes: broken,
            mimeType: 'image/png',
            fileName: 'truncated.png',
          );

          // ignore: experimental_member_use
          final handled = await tester.runAsync(
            // ignore: experimental_member_use
            () => editor.controller.clipboardPaste(),
          );
          expect(handled, isTrue);
          await tester.pumpAndSettle();

          expect(find.byType(SnackBar), findsOneWidget);
          expect(editor.controller.document.toPlainText(), 'Hello World\n');
          expect(editor.controller.selection, selection);
          final noteDir = Directory('${tempRoot.path}/attachments/bug69-note');
          expect(noteDir.existsSync(), isFalse);
        }

        // Control: valid JPEG replaces selection cleanly.
        fakeClipboard.hasImage = true;
        fakeClipboard.nextResult = SystemClipboardImageResult.image(
          bytes: _kValidJpegBytes,
          mimeType: 'image/jpeg',
          fileName: 'valid.jpg',
        );
        await tester.runAsync(
          // ignore: experimental_member_use
          () => editor.controller.clipboardPaste(),
        );
        await flushIo(tester);
        final ops = editor.controller.document.toDelta().toJson();
        expect(ops.length, 3);
        expect(ops[0]['insert'], 'Hello ');
        expect(
          (ops[1]['insert'] as Map<String, dynamic>).containsKey(
            NoteEmbedTypes.image,
          ),
          isTrue,
        );

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-70: slow clipboard paste aborts without overwriting text when selection or document changes in flight',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug70-note',
            title: 'BUG-70 Async Guard',
            bodyDeltaJson: '[{"insert":"Hello World\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-70 async guard hello world',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-70 Async Guard'));
        await tester.pumpAndSettle();

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));

        // Scenario 1: Caret at offset 0 -> start slow paste -> user selects
        // "World" while clipboard is still reading -> paste must NOT delete "World".
        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 0),
          ChangeSource.local,
        );
        await tester.pump();

        final slow1 = Completer<SystemClipboardImageResult>();
        fakeClipboard.hasImage = true;
        fakeClipboard.pendingRead = slow1;

        // ignore: experimental_member_use
        final pasteFuture1 = editor.controller.clipboardPaste();
        await tester.pump();

        const laterSelection = TextSelection(baseOffset: 6, extentOffset: 11);
        editor.controller.updateSelection(laterSelection, ChangeSource.local);
        await tester.pump();

        slow1.complete(
          SystemClipboardImageResult.image(
            bytes: _kValidPngBytes,
            mimeType: 'image/png',
          ),
        );
        await pasteFuture1;
        await flushIo(tester);

        expect(editor.controller.document.toPlainText(), 'Hello World\n');
        expect(editor.controller.selection, laterSelection);

        // Scenario 2: User types during slow clipboard read -> paste aborts
        // without overwriting user's new text or leaving orphan files.
        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 11),
          ChangeSource.local,
        );
        await tester.pump();

        final slow2 = Completer<SystemClipboardImageResult>();
        fakeClipboard.pendingRead = slow2;
        // ignore: experimental_member_use
        final pasteFuture2 = editor.controller.clipboardPaste();
        await tester.pump();

        editor.controller.replaceText(
          11,
          0,
          '!',
          const TextSelection.collapsed(offset: 12),
        );
        await tester.pump();

        slow2.complete(
          SystemClipboardImageResult.image(
            bytes: _kValidPngBytes,
            mimeType: 'image/png',
          ),
        );
        await pasteFuture2;
        await flushIo(tester);

        expect(editor.controller.document.toPlainText(), 'Hello World!\n');
        final noteDir = Directory('${tempRoot.path}/attachments/bug70-note');
        expect(noteDir.existsSync(), isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });
}
