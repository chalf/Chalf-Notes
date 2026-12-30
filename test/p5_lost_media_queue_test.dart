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
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/features/editor/editor_auto_saver.dart';
import 'package:chalf_notes/features/editor/media/media_picker_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

final List<int> _kPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

class _OneShotLostPickerService extends MediaPickerService {
  List<PickedMediaFile> lostCameraImages = const <PickedMediaFile>[];
  Completer<void>? pendingRetrieveGate;
  Completer<void>? onRetrieveStarted;
  Completer<List<PickedMediaFile>>? pendingPickImages;
  Completer<PickedMediaFile?>? pendingCaptureCamera;

  @override
  Future<List<PickedMediaFile>> pickMultipleImages() async {
    final pending = pendingPickImages;
    if (pending != null) {
      pendingPickImages = null;
      return pending.future;
    }
    return const <PickedMediaFile>[];
  }

  @override
  Future<PickedMediaFile?> captureCameraImage() async {
    final pending = pendingCaptureCamera;
    if (pending != null) {
      pendingCaptureCamera = null;
      return pending.future;
    }
    return null;
  }

  @override
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async {
    final res = lostCameraImages;
    lostCameraImages = const <PickedMediaFile>[];
    onRetrieveStarted?.complete();
    onRetrieveStarted = null;
    final gate = pendingRetrieveGate;
    if (gate != null) {
      pendingRetrieveGate = null;
      await gate.future;
    }
    return res;
  }
}

enum _DraftFailureMode { none, returnFalse, throwError }

class _FlakyDraftRepository extends NoteRepository {
  _FlakyDraftRepository(super.db);

  _DraftFailureMode failureMode = _DraftFailureMode.none;
  Completer<bool>? pendingSaveDraftBeforeWrite;
  Completer<void>? pendingSaveDraftAfterWrite;
  Completer<void>? onSaveDraftEntered;
  Completer<void>? onSaveDraftWritten;
  Completer<void>? pendingSaveNoteAfterWrite;
  Completer<void>? onSaveNoteWritten;

  @override
  Future<bool> saveNoteWithRecoveryReceipts(
    Note note,
    Set<String> confirmedRecoveryTokens,
  ) async {
    final ok = await super.saveNoteWithRecoveryReceipts(
      note,
      confirmedRecoveryTokens,
    );
    if (confirmedRecoveryTokens.isNotEmpty) {
      onSaveNoteWritten?.complete();
      onSaveNoteWritten = null;
      final after = pendingSaveNoteAfterWrite;
      if (after != null) {
        pendingSaveNoteAfterWrite = null;
        await after.future;
      }
    }
    return ok;
  }

  @override
  Future<bool> saveDraft({
    required Note baseNote,
    required NoteDraft draft,
  }) async {
    onSaveDraftEntered?.complete();
    onSaveDraftEntered = null;

    final before = pendingSaveDraftBeforeWrite;
    if (before != null) {
      pendingSaveDraftBeforeWrite = null;
      final allow = await before.future;
      if (!allow) return false;
    }

    switch (failureMode) {
      case _DraftFailureMode.returnFalse:
        return false;
      case _DraftFailureMode.throwError:
        throw StateError('Simulated SQLite draft write failure');
      case _DraftFailureMode.none:
        final ok = await super.saveDraft(baseNote: baseNote, draft: draft);
        onSaveDraftWritten?.complete();
        onSaveDraftWritten = null;
        final after = pendingSaveDraftAfterWrite;
        if (after != null) {
          pendingSaveDraftAfterWrite = null;
          await after.future;
        }
        return ok;
    }
  }
}

void main() {
  late Directory tempRoot;
  late Directory sourceDir;
  late AttachmentStorage storage;
  late AppDatabase db;
  late _FlakyDraftRepository repo;
  late _OneShotLostPickerService fakePicker;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempRoot = Directory.systemTemp.createTempSync('chalf_bug67_68_root_');
    sourceDir = Directory.systemTemp.createTempSync('chalf_bug67_68_src_');
    storage = AttachmentStorage(
      rootDirProvider: () async => tempRoot,
      initialRootDir: tempRoot,
    );
    db = AppDatabase(NativeDatabase.memory());
    repo = _FlakyDraftRepository(db);
    fakePicker = _OneShotLostPickerService();
  });

  tearDown(() async {
    await db.close();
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

  Widget buildApp() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        noteRepositoryProvider.overrideWithValue(repo),
        attachmentStorageProvider.overrideWithValue(storage),
        mediaPickerServiceProvider.overrideWithValue(fakePicker),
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

  Future<void> waitForCompleter(
    WidgetTester tester,
    Completer<void> completer,
  ) async {
    for (var i = 0; i < 40 && !completer.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
    }
    expect(completer.isCompleted, isTrue);
  }

  group('BUG-67: Persist draft before confirming recovered lost photos', () {
    testWidgets(
      'auto-insert and "insert here" flush draft immediately so abrupt session termination never loses photos',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'note-a',
            title: 'Note A',
            bodyDeltaJson: '[{"insert":"Body A\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'note a body a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'note-b',
            title: 'Note B',
            bodyDeltaJson: '[{"insert":"Body B\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'note b body b',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // Case 1: Auto-insert into matching owner Note A, then kill session
        // immediately without Back, paused, or waiting 10s.
        final camA = writeTempFile('cam_a.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: camA.path, name: 'cam_a.png'),
        ];

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Note A'));
        await flushIo(tester);

        // Queue cleared ONLY because draft is already persisted in SQLite.
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final noteAAfterAuto = (await repo.getNoteById('note-a'))!;
        expect(noteAAfterAuto.draftJson, isNotNull);
        final draftA = NoteJsonCodec.tryDecodeDraft(noteAAfterAuto.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(draftA.bodyDeltaJson).length,
          1,
        );

        // Abruptly tear down widget tree (no Back, no paused, no 10s wait).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));

        // Reopen app on same DB -> Note A still has the recovered image!
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Note A'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // Case 2: "Insert into this note" on Note B, then kill session immediately.
        final camB = writeTempFile('cam_b.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: camB.path, name: 'cam_b.png'),
        ];
        await tester.tap(find.text('Note B'));
        await flushIo(tester);

        expect(find.byKey(const Key('lost_media_here_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('lost_media_here_button')));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final noteBAfterHere = (await repo.getNoteById('note-b'))!;
        expect(noteBAfterHere.draftJson, isNotNull);
        final draftB = NoteJsonCodec.tryDecodeDraft(noteBAfterHere.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(draftB.bodyDeltaJson).length,
          1,
        );

        // Abruptly unmount and reopen Note B -> image is still present!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Note B'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'keeps pending batch when saveDraft returns false or throws, and retries without duplicating embeds',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'note-retry',
            title: 'Retry Draft Note',
            bodyDeltaJson: '[{"insert":"Hello\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'retry draft note hello',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final cam = writeTempFile('retry_cam.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('note-retry');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: cam.path, name: 'retry_cam.png'),
        ];

        // 1. saveDraft returns false on auto-insert -> batch stays queued & retry dialog opens.
        repo.failureMode = _DraftFailureMode.returnFalse;
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Retry Draft Note'));
        await flushIo(tester);

        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);
        expect(find.byKey(const Key('lost_media_here_button')), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);

        // 2. saveDraft throws on retry -> still queued, still only 1 image embed!
        repo.failureMode = _DraftFailureMode.throwError;
        await tester.tap(find.byKey(const Key('lost_media_here_button')));
        await flushIo(tester);

        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);
        expect(find.byKey(const Key('lost_media_here_button')), findsOneWidget);

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final pathsBeforeSuccess = Note.extractAttachmentPathsFromDeltaJson(
          jsonEncode(editor.controller.document.toDelta().toJson()),
        );
        // BUG-71: Unconfirmed images are NOT committed into the live editor
        // until saveDraft succeeds.
        expect(pathsBeforeSuccess, isEmpty);

        // 3. saveDraft succeeds on retry -> queue clears, STILL exactly 1 image embed!
        repo.failureMode = _DraftFailureMode.none;
        await tester.tap(find.byKey(const Key('lost_media_here_button')));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final savedNote = (await repo.getNoteById('note-retry'))!;
        final savedDraft = NoteJsonCodec.tryDecodeDraft(savedNote.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            savedDraft.bodyDeltaJson,
          ).length,
          1,
        );

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-71: after saveDraft failure, Later does not duplicate on reopen, Discard saves 0 images, and prior user edits stay intact',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug71-later',
            title: 'BUG-71 Later',
            bodyDeltaJson: '[{"insert":"Base later\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-71 later base later',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'bug71-discard',
            title: 'BUG-71 Discard',
            bodyDeltaJson: '[{"insert":"Base discard\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-71 discard base discard',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // --- Case 1: saveDraft returns false, then throws, then user picks Later ---
        final cam1 = writeTempFile('bug71_cam1.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug71-later');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: cam1.path, name: 'bug71_cam1.png'),
        ];

        repo.failureMode = _DraftFailureMode.returnFalse;
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-71 Later'));
        await flushIo(tester);

        repo.failureMode = _DraftFailureMode.throwError;
        await tester.tap(find.byKey(const Key('lost_media_here_button')));
        await flushIo(tester);

        // Now DB works again, but user chooses "Later" and presses Back.
        repo.failureMode = _DraftFailureMode.none;
        await tester.tap(find.byKey(const Key('lost_media_later_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // Official note MUST have 0 images; queue still has 1 batch.
        final laterAfterBack = (await repo.getNoteById('bug71-later'))!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            laterAfterBack.bodyDeltaJson,
          ),
          isEmpty,
        );
        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);

        // Reopen BUG-71 Later -> auto-inserts and saves EXACTLY 1 image (not 2!).
        await tester.tap(find.text('BUG-71 Later'));
        await flushIo(tester);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final laterReopened = (await repo.getNoteById('bug71-later'))!;
        final laterDraft = NoteJsonCodec.tryDecodeDraft(
          laterReopened.draftJson,
        )!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            laterDraft.bodyDeltaJson,
          ).length,
          1,
        );
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // --- Case 2: saveDraft fails on multi-image batch, user picks Discard ---
        final cam2 = writeTempFile('bug71_cam2.png', _kPngBytes);
        final cam3 = writeTempFile('bug71_cam3.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug71-discard');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: cam2.path, name: 'bug71_cam2.png'),
          PickedMediaFile(path: cam3.path, name: 'bug71_cam3.png'),
        ];

        repo.failureMode = _DraftFailureMode.returnFalse;
        await tester.tap(find.text('BUG-71 Discard'));
        await flushIo(tester);

        // DB works again, user picks Discard, presses Back, and reopens.
        repo.failureMode = _DraftFailureMode.none;
        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final discardAfterBack = (await repo.getNoteById('bug71-discard'))!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            discardAfterBack.bodyDeltaJson,
          ),
          isEmpty,
        );
        expect(discardAfterBack.draftJson, isNull);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });

  group('BUG-68: Multi-batch pending lost-media queue & staging', () {
    testWidgets(
      'new lost-picker batch does not overwrite a deferred batch, and staged files survive cache deletion',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'owner-a',
            title: 'Owner A',
            bodyDeltaJson: '[{"insert":"Note A\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'owner a note a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'owner-b',
            title: 'Owner B',
            bodyDeltaJson: '[{"insert":"Note B\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'owner b note b',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // 1. Receive first.png for Owner A while opening Owner B, choose "Later".
        final firstFile = writeTempFile('first.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('owner-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: firstFile.path, name: 'first.png'),
        ];

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Owner B'));
        await flushIo(tester);

        expect(find.byKey(const Key('lost_media_later_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('lost_media_later_button')));
        await flushIo(tester);

        // Simulate OS clearing the temporary picker cache file after deferral.
        firstFile.deleteSync();
        expect(firstFile.existsSync(), isFalse);

        final queueAfterFirst = await fakePicker.readPendingLostMediaQueue();
        expect(queueAfterFirst.length, 1);
        expect(queueAfterFirst.first.ownerNoteId, 'owner-a');

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // 2. Now receive second.png for Owner B while opening Owner A.
        final secondFile = writeTempFile('second.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('owner-b');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: secondFile.path, name: 'second.png'),
        ];

        await tester.tap(find.text('Owner A'));
        await flushIo(tester);

        // Owner A's deferred batch auto-inserted from staged copy & flushed!
        // Owner B's batch is still queued and opens the dialog.
        expect(find.byKey(const Key('lost_media_discard_button')), findsOneWidget);
        final noteA = (await repo.getNoteById('owner-a'))!;
        final draftA = NoteJsonCodec.tryDecodeDraft(noteA.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(draftA.bodyDeltaJson).length,
          1,
        );

        // Discard ONLY Owner B's batch; Owner A already kept its recovered photo.
        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'discarding a previous batch with a failed file preserves a newer batch for another note',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'note-1',
            title: 'Note One',
            bodyDeltaJson: '[{"insert":"One\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'note one one',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'note-2',
            title: 'Note Two',
            bodyDeltaJson: '[{"insert":"Two\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'note two two',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // Batch 1 for Note One: 1 valid + 1 missing file -> valid saved, missing deferred.
        final good1 = writeTempFile('good1.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('note-1');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: good1.path, name: 'good1.png'),
          PickedMediaFile(
            path: p.join(sourceDir.path, 'missing1.png'),
            name: 'missing1.png',
          ),
        ];

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Note One'));
        await flushIo(tester);

        // Retry dialog opens for the 1 missing file; choose "Later".
        expect(find.byKey(const Key('lost_media_later_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('lost_media_later_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // Batch 2 arrives for Note Two while opening Note Two.
        final good2 = writeTempFile('good2.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('note-2');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: good2.path, name: 'good2.png'),
        ];

        await tester.tap(find.text('Note Two'));
        await flushIo(tester);

        // Queue has 2 batches: Batch 1 (missing1.png for Note One) appears first.
        expect(find.byKey(const Key('lost_media_discard_button')), findsOneWidget);
        // Discard Batch 1 -> Batch 2 (Note Two) immediately auto-inserts and persists!
        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final noteTwo = (await repo.getNoteById('note-2'))!;
        final draftTwo = NoteJsonCodec.tryDecodeDraft(noteTwo.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            draftTwo.bodyDeltaJson,
          ).length,
          1,
        );

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });

  group('BUG-72, BUG-73 & BUG-74 regressions', () {
    test(
      'BUG-74: exception in flushDraftSnapshotNow re-arms draft timer for live editor text without unconfirmed image',
      () async {
        final now = DateTime(2026, 12, 30);
        final liveNote = Note(
          id: 'bug74-note',
          title: 'Draft Title',
          bodyDeltaJson: '[{"insert":"Important user text\\n"}]',
          strokes: const [],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'draft title important user text',
          createdAt: now,
          updatedAt: now,
        );
        final candidateWithUnconfirmedImage = liveNote.copyWith(
          bodyDeltaJson:
              '[{"insert":"Important user text"},{"insert":{"image":"{\\"path\\":\\"attachments/bug74-note/unconfirmed.png\\",\\"name\\":\\"unconfirmed.png\\"}"}},{"insert":"\\n"}]',
        );

        final saver = EditorAutoSaver(
          repository: repo,
          isNewNote: true,
          buildSnapshot: (_) => liveNote,
          draftDelay: const Duration(milliseconds: 60),
        );
        addTearDown(saver.dispose);

        saver.markDirty();
        repo.failureMode = _DraftFailureMode.throwError;
        final saved = await saver.flushDraftSnapshotNow(
          candidateWithUnconfirmedImage,
        );
        expect(saved, isFalse);
        expect(saver.isDirty, isTrue);

        // Repository recovers; wait for re-armed timer with NO further edits.
        repo.failureMode = _DraftFailureMode.none;
        await Future<void>.delayed(const Duration(milliseconds: 120));

        final persisted = await repo.getNoteById('bug74-note');
        expect(persisted, isNotNull);
        expect(persisted!.draftJson, isNotNull);
        final draft = NoteJsonCodec.tryDecodeDraft(persisted.draftJson)!;
        expect(
          Note.extractPlainTextFromDeltaJson(draft.bodyDeltaJson),
          'Important user text\n',
        );
        expect(
          Note.extractAttachmentPathsFromDeltaJson(draft.bodyDeltaJson),
          isEmpty,
        );
      },
    );

    testWidgets(
      'BUG-72: pressing AppBar Back or system Back during in-flight recovery save exits cleanly once with 1 image and never locks navigation',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug72-appbar',
            title: 'BUG-72 AppBar',
            bodyDeltaJson: '[{"insert":"AppBar body\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-72 appbar appbar body',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'bug72-sysback',
            title: 'BUG-72 SysBack',
            bodyDeltaJson: '[{"insert":"SysBack body\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-72 sysback sysback body',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // --- Case 1: AppBar Back while recovery saveDraft is suspended ---
        final cam1 = writeTempFile('bug72_1.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug72-appbar');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: cam1.path, name: 'bug72_1.png'),
        ];

        final hold1 = Completer<bool>();
        final entered1 = Completer<void>();
        repo.pendingSaveDraftBeforeWrite = hold1;
        repo.onSaveDraftEntered = entered1;

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-72 AppBar'));
        await waitForCompleter(tester, entered1);
        await tester.pump();

        // Press AppBar Back while saveDraft is still in flight.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pump();

        // Release saveDraft -> editor commits image, saves official note, pops to list.
        hold1.complete(true);
        await flushIo(tester);

        // Back on note list (no editor, no stuck dialog, empty queue).
        expect(find.byType(QuillEditor), findsNothing);
        expect(find.text('BUG-72 AppBar'), findsOneWidget);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);

        // Reopen -> exactly 1 image, and Back exits normally again!
        await tester.tap(find.text('BUG-72 AppBar'));
        await flushIo(tester);
        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);
        expect(find.byType(QuillEditor), findsNothing);

        // --- Case 2: System Back while recovery saveDraft is suspended ---
        final cam2 = writeTempFile('bug72_2.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug72-sysback');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: cam2.path, name: 'bug72_2.png'),
        ];

        final hold2 = Completer<bool>();
        final entered2 = Completer<void>();
        repo.pendingSaveDraftBeforeWrite = hold2;
        repo.onSaveDraftEntered = entered2;

        await tester.tap(find.text('BUG-72 SysBack'));
        await waitForCompleter(tester, entered2);
        await tester.pump();

        // System Back while saveDraft is in flight.
        await tester.binding.handlePopRoute();
        await tester.pump();

        hold2.complete(true);
        await flushIo(tester);

        expect(find.byType(QuillEditor), findsNothing);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final savedSysBack = (await repo.getNoteById('bug72-sysback'))!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            savedSysBack.bodyDeltaJson,
          ).length,
          1,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-73: reopening after SQLite committed draft but before queue cleared does not duplicate image (including partial failure)',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug73-note',
            title: 'BUG-73 Idempotent',
            bodyDeltaJson: '[{"insert":"Idempotent body\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-73 idempotent idempotent body',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final good = writeTempFile('bug73_good.png', _kPngBytes);
        final missingPath = p.join(sourceDir.path, 'bug73_missing.png');
        await fakePicker.savePendingPickerOwner('bug73-note');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: good.path, name: 'bug73_good.png'),
          PickedMediaFile(path: missingPath, name: 'bug73_missing.png'),
        ];

        final holdAfterWrite = Completer<void>();
        final written = Completer<void>();
        repo.pendingSaveDraftAfterWrite = holdAfterWrite;
        repo.onSaveDraftWritten = written;

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-73 Idempotent'));
        await waitForCompleter(tester, written);

        // At this exact moment: SQLite ALREADY has 1 image in draft_json AND
        // SharedPreferences queue STILL has the batch (2 files)!
        final midNote = (await repo.getNoteById('bug73-note'))!;
        final midDraft = NoteJsonCodec.tryDecodeDraft(midNote.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            midDraft.bodyDeltaJson,
          ).length,
          1,
        );
        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);

        // Simulate abrupt app kill before saveDraft returns / queue updates.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
        holdAfterWrite.complete();

        // Rebuild app on same DB and reopen BUG-73 Idempotent.
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('BUG-73 Idempotent'));
        await flushIo(tester);

        // good.png was NOT duplicated (still 1 image!), and ONLY missing.png
        // remains in the retry dialog!
        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);
        expect(find.byKey(const Key('lost_media_discard_button')), findsOneWidget);
        final queueAfterReopen = await fakePicker.readPendingLostMediaQueue();
        expect(queueAfterReopen.length, 1);
        expect(queueAfterReopen.single.files.length, 1);
        expect(queueAfterReopen.single.files.single.path, missingPath);

        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);

        final finalNote = (await repo.getNoteById('bug73-note'))!;
        final finalDraft = NoteJsonCodec.tryDecodeDraft(finalNote.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            finalDraft.bodyDeltaJson,
          ).length,
          1,
        );

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-73 (Review 7): cross-note recovery from B to A (interrupted session, Back during save, official note without draft, and new batch)',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'r7-note-a',
            title: 'Target Note A',
            bodyDeltaJson: '[{"insert":"Official A\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'target note a official a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'r7-note-b',
            title: 'Other Note B',
            bodyDeltaJson: '[{"insert":"Body B\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'other note b body b',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // --- Ca 1: A interrupted after SQLite draft write -> open B -> "Insert into original" ---
        final img1 = writeTempFile('r7_img1.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('r7-note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img1.path, name: 'r7_img1.png'),
        ];

        final hold1 = Completer<void>();
        final written1 = Completer<void>();
        repo.pendingSaveDraftAfterWrite = hold1;
        repo.onSaveDraftWritten = written1;

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Target Note A'));
        await waitForCompleter(tester, written1);

        // Tear down before saveDraft returns / queue clears.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
        hold1.complete();

        // Rebuild on same DB, open Note B, choose "Insert into original note".
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Other Note B'));
        await flushIo(tester);

        expect(
          find.byKey(const Key('lost_media_original_button')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('lost_media_original_button')));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        final aAfterCa1 = (await repo.getNoteById('r7-note-a'))!;
        final draftCa1 = NoteJsonCodec.tryDecodeDraft(aAfterCa1.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            draftCa1.bodyDeltaJson,
          ).length,
          1,
        );
        expect(draftCa1.confirmedRecoveryTokens.length, 1);

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // --- Ca 2: A has valid draft -> open B -> "Insert into original" -> Back during save -> open A ---
        final img2 = writeTempFile('r7_img2.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('r7-note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img2.path, name: 'r7_img2.png'),
        ];

        await tester.tap(find.text('Other Note B'));
        await flushIo(tester);

        final hold2 = Completer<void>();
        final written2 = Completer<void>();
        repo.pendingSaveDraftAfterWrite = hold2;
        repo.onSaveDraftWritten = written2;

        await tester.tap(find.byKey(const Key('lost_media_original_button')));
        await waitForCompleter(tester, written2);

        // Press Back on Note B while saveDraft to A is still awaiting return!
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pump();

        hold2.complete();
        await flushIo(tester);

        // B closed cleanly, queue is empty, and A has 2 total images (1 from Ca1 + 1 from Ca2), NOT 3!
        expect(find.byType(QuillEditor), findsNothing);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);

        await tester.tap(find.text('Target Note A'));
        await flushIo(tester);
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));
        final aAfterCa2 = (await repo.getNoteById('r7-note-a'))!;
        final draftCa2 = NoteJsonCodec.tryDecodeDraft(aAfterCa2.draftJson)!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(
            draftCa2.bodyDeltaJson,
          ).length,
          2,
        );
        expect(draftCa2.confirmedRecoveryTokens.length, 2);

        // Promote A to official (clears draft_json!) via Back.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);
        final aOfficial = (await repo.getNoteById('r7-note-a'))!;
        expect(aOfficial.draftJson, isNull);

        // --- Ca 3: Official note WITHOUT draft_json interrupted after saveNote -> no duplicate on retry ---
        final img3 = writeTempFile('r7_img3.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('r7-note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img3.path, name: 'r7_img3.png'),
        ];

        await tester.tap(find.text('Other Note B'));
        await flushIo(tester);

        final hold3 = Completer<void>();
        final written3 = Completer<void>();
        repo.pendingSaveNoteAfterWrite = hold3;
        repo.onSaveNoteWritten = written3;

        await tester.tap(find.byKey(const Key('lost_media_original_button')));
        await waitForCompleter(tester, written3);

        // Abruptly unmount before saveNote returns / queue updates.
        // Keep hold3 pending so the queue still has 1 batch when app rebuilds.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);

        // Rebuild on same DB -> open A -> receipt in recovery_receipts prevents duplicate!
        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Target Note A'));
        await flushIo(tester);
        hold3.complete();
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(3));

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // --- Ca 4: Intentional re-insert of the SAME file in a NEW batch still works ---
        await fakePicker.savePendingPickerOwner('r7-note-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img3.path, name: 'r7_img3.png'),
        ];
        await tester.tap(find.text('Target Note A'));
        await flushIo(tester);

        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(4));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-75: pressing AppBar Back, system Back, or switching to Note B while retrieveLostCameraImages is in flight never loses the recovery batch',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug75-a',
            title: 'BUG-75 Note A',
            bodyDeltaJson: '[{"insert":"Note A\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-75 note a note a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'bug75-b',
            title: 'BUG-75 Note B',
            bodyDeltaJson: '[{"insert":"Note B\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-75 note b note b',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        // --- Case 1: AppBar Back while retrieveLostCameraImages is suspended ---
        final img1 = writeTempFile('bug75_1.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug75-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img1.path, name: 'bug75_1.png'),
        ];
        final gate1 = Completer<void>();
        final started1 = Completer<void>();
        fakePicker.pendingRetrieveGate = gate1;
        fakePicker.onRetrieveStarted = started1;

        await tester.tap(find.text('BUG-75 Note A'));
        await waitForCompleter(tester, started1);
        await tester.pumpAndSettle();

        // Tap AppBar Back BEFORE picker resolves.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);
        expect(find.byType(QuillEditor), findsNothing);

        // Now picker resolves after A closed -> batch must be queued!
        gate1.complete();
        await flushIo(tester);
        expect((await fakePicker.readPendingLostMediaQueue()).length, 1);

        // Reopen A -> auto-inserts exactly 1 image and clears queue.
        await tester.tap(find.text('BUG-75 Note A'));
        await flushIo(tester);
        expect(find.byKey(const Key('image_embed_view')), findsOneWidget);
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // --- Case 2: System Back while retrieveLostCameraImages is suspended, then open B immediately ---
        final img2 = writeTempFile('bug75_2.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug75-a');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: img2.path, name: 'bug75_2.png'),
        ];
        final gate2 = Completer<void>();
        final started2 = Completer<void>();
        fakePicker.pendingRetrieveGate = gate2;
        fakePicker.onRetrieveStarted = started2;

        await tester.tap(find.text('BUG-75 Note A'));
        await waitForCompleter(tester, started2);
        await tester.pumpAndSettle();

        // System Back closes A while retrieve is still suspended.
        await tester.binding.handlePopRoute();
        await flushIo(tester);
        expect(find.byType(QuillEditor), findsNothing);

        // Immediately open B BEFORE gate2 completes -> B awaits the same
        // serialized sync and shows the recovery dialog once gate2 resolves.
        await tester.tap(find.text('BUG-75 Note B'));
        await tester.pumpAndSettle();

        gate2.complete();
        await flushIo(tester);

        expect(find.byKey(const Key('lost_media_later_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('lost_media_later_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // Reopen A -> receives the 2nd image (total 2), queue empty.
        await tester.tap(find.text('BUG-75 Note A'));
        await flushIo(tester);
        expect(find.byKey(const Key('image_embed_view')), findsNWidgets(2));
        expect(await fakePicker.readPendingLostMediaQueue(), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );

    testWidgets(
      'BUG-76: in-flight old recovery never steals or clears a newer gallery/camera picker owner claim',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 10));
        });

        final now = DateTime(2026, 12, 30);
        await repo.saveNote(
          Note(
            id: 'bug76-a',
            title: 'BUG-76 Note A',
            bodyDeltaJson: '[{"insert":"Note A\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-76 note a note a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await repo.saveNote(
          Note(
            id: 'bug76-b',
            title: 'BUG-76 Note B',
            bodyDeltaJson: '[{"insert":"Note B\\n"}]',
            strokes: const [],
            pageWidth: kDefaultPageWidth,
            plainFolded: 'bug-76 note b note b',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await tester.pumpWidget(buildApp());
        await tester.pumpAndSettle();

        // --- Row 2: Unknown-owner lost image + new gallery picker open on A ---
        final orphanImg = writeTempFile('bug76_orphan.png', _kPngBytes);
        await fakePicker.clearPendingPickerOwner();
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: orphanImg.path, name: 'bug76_orphan.png'),
        ];
        final gate1 = Completer<void>();
        final started1 = Completer<void>();
        fakePicker.pendingRetrieveGate = gate1;
        fakePicker.onRetrieveStarted = started1;

        await tester.tap(find.text('BUG-76 Note A'));
        await waitForCompleter(tester, started1);
        await tester.pumpAndSettle();

        // Open gallery picker while old retrieve is still suspended.
        final galleryPick = Completer<List<PickedMediaFile>>();
        fakePicker.pendingPickImages = galleryPick;
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_image_action')));
        await tester.pumpAndSettle();

        final claimDuringGallery = await fakePicker.readPendingPickerClaim();
        expect(claimDuringGallery?.noteId, 'bug76-a');

        // Old retrieve resolves while gallery is STILL open!
        gate1.complete();
        await flushIo(tester);

        // Must show dialog (NOT auto-insert into A!), and gallery's claim MUST stay intact!
        expect(find.byKey(const Key('lost_media_later_button')), findsOneWidget);
        expect(find.byKey(const Key('image_embed_view')), findsNothing);
        expect(
          (await fakePicker.readPendingPickerClaim())?.requestId,
          claimDuringGallery!.requestId,
        );

        // Cancel gallery -> clears ONLY gallery's claim; dismiss dialog with Later & Back.
        galleryPick.complete(const <PickedMediaFile>[]);
        await flushIo(tester);
        expect(await fakePicker.readPendingPickerClaim(), isNull);

        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        final aAfterRow2 = (await repo.getNoteById('bug76-a'))!;
        expect(
          Note.extractAttachmentPathsFromDeltaJson(aAfterRow2.bodyDeltaJson),
          isEmpty,
        );

        // --- Row 3 & Row 4: Old batch owned by B (and empty batch) + new camera open on A ---
        final otherImg = writeTempFile('bug76_b.png', _kPngBytes);
        await fakePicker.savePendingPickerOwner('bug76-b');
        fakePicker.lostCameraImages = <PickedMediaFile>[
          PickedMediaFile(path: otherImg.path, name: 'bug76_b.png'),
        ];
        final gate2 = Completer<void>();
        final started2 = Completer<void>();
        fakePicker.pendingRetrieveGate = gate2;
        fakePicker.onRetrieveStarted = started2;

        await tester.tap(find.text('BUG-76 Note A'));
        await waitForCompleter(tester, started2);
        await tester.pumpAndSettle();

        final cameraCapture = Completer<PickedMediaFile?>();
        fakePicker.pendingCaptureCamera = cameraCapture;
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_camera_action')));
        await tester.pumpAndSettle();

        final claimDuringCamera = await fakePicker.readPendingPickerClaim();
        expect(claimDuringCamera?.noteId, 'bug76-a');

        // Old retrieve (owned by B) resolves while camera is STILL open!
        gate2.complete();
        await flushIo(tester);

        // Dialog shows with original=B, and camera's claim on A is STILL intact!
        expect(
          find.byKey(const Key('lost_media_original_button')),
          findsOneWidget,
        );
        expect(
          (await fakePicker.readPendingPickerClaim())?.requestId,
          claimDuringCamera!.requestId,
        );

        cameraCapture.complete(null);
        await flushIo(tester);
        expect(await fakePicker.readPendingPickerClaim(), isNull);

        await tester.tap(find.byKey(const Key('lost_media_discard_button')));
        await flushIo(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await flushIo(tester);

        // --- Row 4 (empty lost data) + same-owner requestId isolation ---
        final reqOldA = await fakePicker.savePendingPickerOwner('bug76-a');
        fakePicker.lostCameraImages = const <PickedMediaFile>[];
        final gate3 = Completer<void>();
        final started3 = Completer<void>();
        fakePicker.pendingRetrieveGate = gate3;
        fakePicker.onRetrieveStarted = started3;

        await tester.tap(find.text('BUG-76 Note A'));
        await waitForCompleter(tester, started3);
        await tester.pumpAndSettle();

        final galleryPick2 = Completer<List<PickedMediaFile>>();
        fakePicker.pendingPickImages = galleryPick2;
        await tester.tap(find.byKey(const Key('editor_insert_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insert_image_action')));
        await tester.pumpAndSettle();

        final claimNewA = await fakePicker.readPendingPickerClaim();
        expect(claimNewA?.noteId, 'bug76-a');
        expect(claimNewA?.requestId, isNot(reqOldA));

        // Empty old sync finishes -> MUST NOT clear claimNewA!
        gate3.complete();
        await flushIo(tester);
        expect(
          (await fakePicker.readPendingPickerClaim())?.requestId,
          claimNewA!.requestId,
        );

        galleryPick2.complete(const <PickedMediaFile>[]);
        await flushIo(tester);
        expect(await fakePicker.readPendingPickerClaim(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
      },
    );
  });
}
