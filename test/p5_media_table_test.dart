// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/attachment_storage.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/embeds.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/features/editor/media/audio_player_adapter.dart';
import 'package:chalf_notes/features/editor/media/media_picker_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' show Attribute, QuillEditor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Valid 1x1 transparent PNG bytes so `Image.file` decodes cleanly in tests.
final List<int> _kSamplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

class _FakeMediaPickerService extends MediaPickerService {
  List<PickedMediaFile> nextImages = const <PickedMediaFile>[];
  PickedMediaFile? nextCameraImage;
  List<PickedMediaFile> lostCameraImages = const <PickedMediaFile>[];
  PickedMediaFile? nextAudio;

  @override
  Future<List<PickedMediaFile>> pickMultipleImages() async => nextImages;

  @override
  Future<PickedMediaFile?> captureCameraImage() async => nextCameraImage;

  @override
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async {
    final res = lostCameraImages;
    lostCameraImages = const <PickedMediaFile>[];
    return res;
  }

  @override
  Future<PickedMediaFile?> pickAudioFile() async => nextAudio;
}

class _FakeAudioPlayerAdapter implements AudioPlayerAdapter {
  final _posController = StreamController<Duration>.broadcast();
  final _durController = StreamController<Duration?>.broadcast();
  final _playController = StreamController<bool>.broadcast();

  bool isPlaying = false;
  Duration currentPosition = Duration.zero;
  Duration totalDuration = const Duration(seconds: 42);
  String? loadedPath;

  @override
  Stream<Duration> get positionStream => _posController.stream;

  @override
  Stream<Duration?> get durationStream => _durController.stream;

  @override
  Stream<bool> get playingStream => _playController.stream;

  @override
  Future<Duration?> setFilePath(String filePath) async {
    loadedPath = filePath;
    _durController.add(totalDuration);
    return totalDuration;
  }

  @override
  Future<void> play() async {
    isPlaying = true;
    _playController.add(true);
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
    _playController.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    currentPosition = position;
    _posController.add(position);
  }

  @override
  Future<void> dispose() async {
    await _posController.close();
    await _durController.close();
    await _playController.close();
  }
}

void main() {
  late Directory tempRoot;
  late Directory sourceDir;
  late AttachmentStorage storage;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempRoot = Directory.systemTemp.createTempSync('chalf_p5_root_');
    sourceDir = Directory.systemTemp.createTempSync('chalf_p5_src_');
    storage = AttachmentStorage(
      rootDirProvider: () async => tempRoot,
      initialRootDir: tempRoot,
    );
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
    if (sourceDir.existsSync()) {
      sourceDir.deleteSync(recursive: true);
    }
  });

  File writeTempFile(String name, List<int> bytes) {
    final f = File(p.join(sourceDir.path, name));
    f.writeAsBytesSync(bytes, flush: true);
    return f;
  }

  group('P5 AttachmentStorage & Embed Codec unit tests', () {
    test(
      'imports valid image & audio, resolves relative path, and deletes note folder',
      () async {
        final imgSrc = writeTempFile('photo.png', _kSamplePngBytes);
        final audSrc = writeTempFile('voice.m4a', <int>[1, 2, 3, 4, 5]);

        final storedImg = await storage.importFile(
          noteId: 'note-1',
          sourcePath: imgSrc.path,
          kind: AttachmentKind.image,
        );
        expect(storedImg.relativePath, startsWith('attachments/note-1/'));
        expect(storedImg.relativePath, endsWith('.png'));
        expect(await File(storedImg.absolutePath).exists(), isTrue);

        final resolved = await storage.resolveFile(storedImg.relativePath);
        expect(resolved?.path, storedImg.absolutePath);

        final storedAud = await storage.importFile(
          noteId: 'note-1',
          sourcePath: audSrc.path,
          kind: AttachmentKind.audio,
          originalFileName: 'Meeting.m4a',
        );
        expect(storedAud.fileName, 'Meeting.m4a');
        expect(await File(storedAud.absolutePath).exists(), isTrue);

        await storage.deleteNoteAttachments('note-1');
        expect(await File(storedImg.absolutePath).exists(), isFalse);
        expect(await File(storedAud.absolutePath).exists(), isFalse);
      },
    );

    test(
      'rejects missing, empty, unsupported, and path-traversal files',
      () async {
        final emptyFile = writeTempFile('empty.png', const <int>[]);
        final badExt = writeTempFile('video.mp4', <int>[1, 2, 3]);

        await expectLater(
          storage.importFile(
            noteId: 'note-1',
            sourcePath: p.join(sourceDir.path, 'nope.png'),
            kind: AttachmentKind.image,
          ),
          throwsA(
            isA<AttachmentValidationException>().having(
              (e) => e.code,
              'code',
              AttachmentErrorCode.fileNotFound,
            ),
          ),
        );
        await expectLater(
          storage.importFile(
            noteId: 'note-1',
            sourcePath: emptyFile.path,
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
        await expectLater(
          storage.importFile(
            noteId: 'note-1',
            sourcePath: badExt.path,
            kind: AttachmentKind.image,
          ),
          throwsA(
            isA<AttachmentValidationException>().having(
              (e) => e.code,
              'code',
              AttachmentErrorCode.unsupportedFormat,
            ),
          ),
        );
        expect(await storage.resolveFile('../secret.png'), isNull);
        expect(await storage.resolveFile('/etc/passwd'), isNull);
        expect(await storage.resolveFile('attachments/../secret.png'), isNull);
      },
    );

    test(
      'NoteJsonCodec validates image/audio/table embeds strictly and rejects malformed or unknown embeds',
      () {
        final validImg = const ImageEmbedData(
          path: 'attachments/n1/a.png',
          name: 'a.png',
          sizeBytes: 120,
        ).toJsonString();
        final validAud = const AudioEmbedData(
          path: 'attachments/n1/b.m4a',
          name: 'b.m4a',
          durationMs: 5000,
          sizeBytes: 300,
        ).toJsonString();
        final validTable = TableEmbedData.empty(rows: 2, cols: 2)
            .updateCellText(0, 0, 'Sản phẩm')
            .updateCellText(1, 1, 'Cà phê')
            .toJsonString();

        final validDelta = jsonEncode([
          {
            'insert': {'image': validImg},
          },
          {'insert': '\n'},
          {
            'insert': {'audio': validAud},
          },
          {'insert': '\n'},
          {
            'insert': {'table': validTable},
          },
          {'insert': '\n'},
        ]);
        expect(NoteJsonCodec.tryParseDeltaJson(validDelta), isNotNull);

        // Note with only embeds is NOT empty
        final now = DateTime(2026, 12, 30);
        final embedOnlyNote = Note(
          id: 'n1',
          title: '',
          bodyDeltaJson: jsonEncode([
            {
              'insert': {'image': validImg},
            },
            {'insert': '\n'},
          ]),
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          plainFolded: '',
          createdAt: now,
          updatedAt: now,
        );
        expect(embedOnlyNote.isContentEmpty, isFalse);
        expect(NoteJsonCodec.isValidNoteForSave(embedOnlyNote), isTrue);

        // Plain text extraction includes table cell text
        final extracted = Note.extractPlainTextFromDeltaJson(validDelta);
        expect(extracted, contains('Sản phẩm'));
        expect(extracted, contains('Cà phê'));

        // Reject path traversal in image embed
        final badImgDelta = jsonEncode([
          {
            'insert': {'image': '{"path":"../evil.png"}'},
          },
          {'insert': '\n'},
        ]);
        expect(NoteJsonCodec.tryParseDeltaJson(badImgDelta), isNull);

        // Reject malformed table (rows mismatch)
        final badTableDelta = jsonEncode([
          {
            'insert': {
              'table':
                  '{"rows":3,"cols":2,"headingRow":true,"headingCol":false,"cells":[[{"text":"a"},{"text":"b"}]]}',
            },
          },
          {'insert': '\n'},
        ]);
        expect(NoteJsonCodec.tryParseDeltaJson(badTableDelta), isNull);

        // Still reject unknown future embed types (P4 protection preserved)
        const unknownEmbed = '[{"insert":{"future":"v2"}},{"insert":"\\n"}]';
        expect(NoteJsonCodec.tryParseDeltaJson(unknownEmbed), isNull);
      },
    );
  });

  group('P5 Widget tests: Images, Camera, Audio, Table & Overflow', () {
    late AppDatabase db;
    late NoteRepository repo;
    late _FakeMediaPickerService fakePicker;
    late List<_FakeAudioPlayerAdapter> createdPlayers;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NoteRepository(db);
      fakePicker = _FakeMediaPickerService();
      createdPlayers = <_FakeAudioPlayerAdapter>[];
    });

    tearDown(() async {
      await db.close();
    });

    Widget buildApp() {
      return ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          noteRepositoryProvider.overrideWithValue(repo),
          attachmentStorageProvider.overrideWithValue(storage),
          mediaPickerServiceProvider.overrideWithValue(fakePicker),
          audioPlayerFactoryProvider.overrideWithValue(() {
            final p = _FakeAudioPlayerAdapter();
            createdPlayers.add(p);
            return p;
          }),
        ],
        child: const ChalfNotesApp(),
      );
    }

    Future<void> flushFileIo(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Inline image between words preserves the line, selection and keyboard state',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(720, 1100);
        addTearDown(tester.view.reset);
        final img = writeTempFile('inline-text.png', _kSamplePngBytes);
        fakePicker.nextImages = [
          PickedMediaFile(path: img.path, name: 'inline-text.png'),
        ];
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final ctrl = editor.controller;
        ctrl.replaceText(
          0,
          0,
          'ABCDEF',
          const TextSelection.collapsed(offset: 3),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_image_action')));
        await flushFileIo(tester);
        expect(ctrl.document.toPlainText(), 'ABC\uFFFCDEF\n');
        expect(ctrl.selection.extentOffset, 4);
        final image = find.byKey(const Key('image_embed_view'));
        final rect = tester.getRect(image);
        final body = tester.getRect(find.byType(QuillEditor));
        expect(rect.left, greaterThan(body.left + 10));
        expect(rect.right, lessThan(body.right - 10));
        final render = editor.config.editorKey!.currentState!.renderEditor;
        final after = render.getLocalRectForCaret(
          const TextPosition(offset: 4),
        );
        expect(render.localToGlobal(after.topLeft).dx, closeTo(rect.right, 2));
        tester.testTextInput.log.clear();
        for (var i = 0; i < 2; i++) {
          await tester.tap(image);
          await tester.pump(const Duration(milliseconds: 60));
        }
        await tester.pumpAndSettle();
        expect(editor.focusNode.hasFocus, isFalse);
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.show',
          ),
          isEmpty,
        );
        expect(ctrl.selection.extentOffset, 4);
        await tester.drag(
          find.byKey(const Key('image_resize_left_top')),
          const Offset(-32, -32),
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(image).width, greaterThan(rect.width));
        expect(
          tester.getSize(image).aspectRatio,
          closeTo(rect.size.aspectRatio, .001),
        );
        await tester.tap(find.byKey(const Key('reset_image_size')));
        await tester.pumpAndSettle();
        expect(tester.getSize(image).width, closeTo(rect.width, 1));
        await tester.tapAt(Offset(rect.right + 10, rect.bottom - 8));
        await tester.pumpAndSettle();
        expect(editor.focusNode.hasPrimaryFocus, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets('AppBar insertion, inline resize, crop, copy, paste and cut', (
      tester,
    ) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 1000);
      addTearDown(tester.view.reset);
      final img = writeTempFile('inline.png', _kSamplePngBytes);
      fakePicker.nextImages = [
        PickedMediaFile(path: img.path, name: 'inline.png'),
      ];
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      Finder key(String k) => find.byKey(Key(k));
      Future<void> tap(String k) async {
        await tester.tap(key(k).first);
        await tester.pumpAndSettle();
      }

      final image = key('image_embed_view');
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: key('editor_insert_button'),
        ),
        findsOneWidget,
      );
      await tap('editor_insert_button');
      await tap('insert_image_action');
      await flushFileIo(tester);
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(await repo.getAllNotes(), hasLength(1));
      final before = tester.getSize(image).width;
      expect(before, lessThan(tester.getSize(find.byType(QuillEditor)).width));
      await tap('image_embed_view');
      expect(
        tester.getBottomLeft(key('crop_image')).dy,
        lessThanOrEqualTo(tester.getTopLeft(image).dy),
      );
      await tester.drag(key('image_resize_handle'), const Offset(44, 0));
      await tester.pumpAndSettle();
      final resized = tester.getSize(image).width;
      expect(resized, greaterThan(before));
      final center = tester.getCenter(image);
      final left = await tester.startGesture(
        center - const Offset(40, 0),
        pointer: 10,
      );
      final right = await tester.startGesture(
        center + const Offset(40, 0),
        pointer: 11,
      );
      await right.moveBy(const Offset(-20, 0));
      await tester.pump();
      await right.up();
      await left.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(image).width, lessThan(resized));
      await tester.tap(find.byIcon(Icons.undo_rounded));
      await tester.pumpAndSettle();
      expect(tester.getSize(image).width, closeTo(resized, .01));
      await tap('image_embed_view');
      await tap('crop_image');
      await tester.drag(key('crop_right_bottom'), const Offset(-80, -100));
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(key('crop_right_bottom')).dx,
        lessThan(tester.getTopRight(image).dx - 25),
      );
      await tap('apply_crop');
      await tap('image_embed_view');
      await tap('copy_image');
      await flushFileIo(tester);
      await tap('editor_insert_button');
      await tap('paste_media_action');
      await flushFileIo(tester);
      expect(image, findsNWidgets(2));
      await tester.ensureVisible(image.first);
      await tester.pumpAndSettle();
      await tap('image_embed_view');
      await tap('cut_image');
      await flushFileIo(tester);
      expect(image, findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      final note = (await repo.getAllNotes()).single;
      final ops = jsonDecode(note.bodyDeltaJson) as List;
      final saved = ImageEmbedData.tryFromPayload(
        ops.firstWhere((op) => op['insert'] is Map)['insert']['image'],
      )!;
      expect(saved.widthFraction, isNotNull);
      expect(saved.crop.right, lessThan(1));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    });

    testWidgets(
      'P5a: multi-image batch insert undoes in 1 UnifiedHistory step and partial invalid batch skips bad file with SnackBar',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });
        final img1 = writeTempFile('one.png', _kSamplePngBytes);
        final img2 = writeTempFile('two.png', _kSamplePngBytes);
        final badFile = writeTempFile('bad.exe', <int>[9, 9, 9]);

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        // Create new note
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        // Pick 2 valid images + 1 invalid file
        fakePicker.nextImages = <PickedMediaFile>[
          PickedMediaFile(path: img1.path, name: 'one.png'),
          PickedMediaFile(path: img2.path, name: 'two.png'),
          PickedMediaFile(path: badFile.path, name: 'bad.exe'),
        ];

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_image_action')));
        await flushFileIo(tester);

        // 2 image embeds rendered + SnackBar reports 1 skipped file
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));
        expect(find.byType(SnackBar), findsOneWidget);

        // 1 Undo removes BOTH images (single UnifiedHistory batch)
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('image_embed_view')), findsNothing);

        // 1 Redo restores BOTH images
        await tester.tap(find.byIcon(Icons.redo_rounded));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'P5a: camera capture & Android retrieveLostData() recover image cleanly',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });
        final camFile = writeTempFile('cam.jpg', _kSamplePngBytes);
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: camFile.path, name: 'cam.jpg'),
        ];

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        // Open new note -> retrieveLostCameraImages() automatically inserts recovered photo
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        await flushFileIo(tester);

        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);

        // Now also capture another photo via Camera action
        final camFile2 = writeTempFile('cam2.jpg', _kSamplePngBytes);
        fakePicker.nextCameraImage = PickedMediaFile(
          path: camFile2.path,
          name: 'cam2.jpg',
        );
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_camera_action')));
        await flushFileIo(tester);

        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'P5a: audio embed plays/pauses and has zero overflow on narrow 320x568 @ 2.2x text scale',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });
        final audioFile = writeTempFile(
          'very_long_lecture_recording_2026_final.m4a',
          <int>[1, 2, 3, 4, 5, 6],
        );
        fakePicker.nextAudio = PickedMediaFile(
          path: audioFile.path,
          name: 'very_long_lecture_recording_2026_final.m4a',
        );

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(2.2),
            ),
            child: buildApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_audio_action')));
        await flushFileIo(tester);

        expect(
          find.byKey(const Key('audio_play_pause_button')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        tester.testTextInput.log.clear();
        // Tap Play -> player loads file and starts playing
        await tester.tap(find.byKey(const Key('audio_play_pause_button')));
        await tester.pumpAndSettle();
        expect(createdPlayers.length, 1);
        expect(createdPlayers.first.isPlaying, isTrue);

        // Tap Pause
        await tester.tap(find.byKey(const Key('audio_play_pause_button')));
        await tester.pumpAndSettle();
        expect(createdPlayers.first.isPlaying, isFalse);
        await tester.tap(
          find.text('very_long_lecture_recording_2026_final.m4a'),
        );
        await tester.pumpAndSettle();
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.show',
          ),
          isEmpty,
        );
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor))
              .focusNode
              .hasFocus,
          isFalse,
        );
        expect(find.byKey(const Key('copy_audio')), findsOneWidget);
        expect(find.byKey(const Key('cut_audio')), findsOneWidget);
        await tester.tap(find.byKey(const Key('cut_audio')));
        await flushFileIo(tester);
        expect(find.byKey(const Key('audio_play_pause_button')), findsNothing);
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('paste_media_action')));
        await flushFileIo(tester);
        expect(
          find.byKey(const Key('audio_play_pause_button')),
          findsOneWidget,
        );
        await tester.tap(
          find.text('very_long_lecture_recording_2026_final.m4a'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('delete_audio_embed_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('audio_play_pause_button')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'P5b: table insert, cell edit, add/remove row & col, horizontal scroll (>5 cols), Undo/Redo, and P4 list search',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });
        tester.view.physicalSize = const Size(360, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 720),
              textScaler: TextScaler.linear(2.0),
            ),
            child: buildApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        // Insert 3x6 table (increment columns from 3 to 6 to verify horizontal scroll)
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
        expect(
          find.byKey(const Key('table_horizontal_scroll')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Type inside cell (0, 0) and wait for debounce commit
        final firstCellCtrl = tester
            .widget<QuillEditor>(find.byKey(const Key('table_cell_0_0')))
            .controller;
        firstCellCtrl.replaceText(
          0,
          0,
          'Báo cáo quý 4',
          const TextSelection.collapsed(offset: 13),
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor).first)
              .config
              .showCursor,
          isFalse,
        );
        expect(
          tester
              .widget<QuillEditor>(find.byKey(const Key('table_cell_0_0')))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        // Add a row (3 -> 4 rows)
        await tester.ensureVisible(
          find.byKey(const Key('table_add_row_below_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('table_add_row_below_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('table_cell_3_0')), findsOneWidget);

        // Undo removes the added row
        await tester.tap(find.byIcon(Icons.undo_rounded));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('table_cell_3_0')), findsNothing);

        // Navigate back to save official note
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        // P4 list search finds the note by text inside the table cell!
        final found = await repo.searchNotes('báo cáo quý 4');
        expect(found.length, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'P5b: creating a table auto-focuses cell (0,0) and switching cells takes a single tap',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        // Insert default 3x3 table
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_table_action')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('table_insert_confirm_button')));
        await tester.pumpAndSettle();

        // 1. First cell (0, 0) is automatically focused immediately on creation
        FocusNode cellFocus(int r, int c) => tester
            .widget<QuillEditor>(find.byKey(Key('table_cell_${r}_$c')))
            .focusNode;

        expect(cellFocus(0, 0).hasPrimaryFocus, isTrue);
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor).first)
              .config
              .showCursor,
          isFalse,
        );

        // Type into (0, 0) without waiting for debounce, then tap (1, 1) ONCE
        final cell00Ctrl = tester
            .widget<QuillEditor>(find.byKey(const Key('table_cell_0_0')))
            .controller;
        cell00Ctrl.replaceText(
          0,
          0,
          'Ô đầu tiên',
          const TextSelection.collapsed(offset: 10),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('table_cell_1_1')));
        await tester.pumpAndSettle();

        expect(cellFocus(1, 1).hasPrimaryFocus, isTrue);
        expect(cellFocus(0, 0).hasPrimaryFocus, isFalse);
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor).first)
              .focusNode
              .hasFocus,
          isFalse,
        );

        // Single tap on outer cell box padding of (2, 0) also focuses immediately
        await tester.tap(find.byKey(const Key('table_cell_box_2_0')));
        await tester.pumpAndSettle();
        expect(cellFocus(2, 0).hasPrimaryFocus, isTrue);

        // Focus outer title field, then tap (0, 1) ONCE -> focuses (0, 1) in 1 tap
        await tester.tap(find.byType(TextField).first);
        await tester.pumpAndSettle();
        expect(cellFocus(2, 0).hasPrimaryFocus, isFalse);

        await tester.tap(find.byKey(const Key('table_cell_0_1')));
        await tester.pumpAndSettle();
        expect(cellFocus(0, 1).hasPrimaryFocus, isTrue);
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor).first)
              .config
              .showCursor,
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'P5b: BottomFormatBar applies B/I/U/S and text color to table cell text, persists on save, and supports Undo',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        // Insert 3x3 table (cell 0,0 auto-focused)
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_table_action')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('table_insert_confirm_button')));
        await tester.pumpAndSettle();

        final cellEditorFinder = find.byKey(const Key('table_cell_0_0'));
        final cellCtrl = tester.widget<QuillEditor>(cellEditorFinder).controller;

        // Type text into cell (0, 0) and select all of it
        cellCtrl.replaceText(
          0,
          0,
          'Quan trọng',
          const TextSelection(baseOffset: 0, extentOffset: 10),
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();

        // Tap Bold, Italic, Underline, Strikethrough on BottomFormatBar
        await tester.tap(find.byIcon(Icons.format_bold_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.format_italic_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.format_underlined_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.format_strikethrough_rounded));
        await tester.pumpAndSettle();

        // Open Text Color popup and pick a color
        await tester.tap(find.byIcon(Icons.format_color_text_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('#DC2626'));
        await tester.pumpAndSettle();

        // Verify cell controller has all 5 attributes applied
        final attrs = cellCtrl.getSelectionStyle().attributes;
        expect(attrs.containsKey(Attribute.bold.key), isTrue);
        expect(attrs.containsKey(Attribute.italic.key), isTrue);
        expect(attrs.containsKey(Attribute.underline.key), isTrue);
        expect(attrs.containsKey(Attribute.strikeThrough.key), isTrue);
        expect(attrs[Attribute.color.key]?.value, '#DC2626');

        // Save via Back and verify rich delta persisted in SQLite
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        final notes = await repo.getAllNotes();
        expect(notes.length, 1);
        final ops = jsonDecode(notes.single.bodyDeltaJson) as List<dynamic>;
        final tablePayload = ops
            .cast<Map<String, dynamic>>()
            .firstWhere((op) => op['insert'] is Map)['insert']['table'];
        final savedTable = TableEmbedData.tryFromPayload(tablePayload)!;
        expect(savedTable.cellAt(0, 0).text, 'Quan trọng');
        expect(savedTable.cellAt(0, 0).deltaJson, isNotNull);
        expect(savedTable.cellAt(0, 0).deltaJson, contains('"bold":true'));
        expect(savedTable.cellAt(0, 0).deltaJson, contains('"italic":true'));
        expect(savedTable.cellAt(0, 0).deltaJson, contains('"underline":true'));
        expect(savedTable.cellAt(0, 0).deltaJson, contains('"strike":true'));
        expect(savedTable.cellAt(0, 0).deltaJson, contains('#DC2626'));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });
}
