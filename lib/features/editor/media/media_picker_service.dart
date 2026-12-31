// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../data/attachment_storage.dart';

/// Represents a user-selected local media file returned by platform pickers.
class PickedMediaFile {
  const PickedMediaFile({required this.path, this.name});

  final String path;
  final String? name;
}

/// One queued lost-picker recovery batch identified by [id] and its originating
/// [ownerNoteId] (BUG-68).
class PendingLostMediaBatch {
  const PendingLostMediaBatch({
    required this.id,
    required this.ownerNoteId,
    required this.files,
  });

  final String id;
  final String? ownerNoteId;
  final List<PickedMediaFile> files;
}

/// Identifies one pending external picker launch by its unique [requestId]
/// and owning [noteId] so concurrent recovery syncs never steal or clear a newer
/// picker request's ownership marker (BUG-76).
class PendingPickerClaim {
  const PendingPickerClaim({required this.requestId, required this.noteId});

  final String requestId;
  final String noteId;
}

/// Platform-injectable wrapper around `image_picker` and `file_picker` so
/// media insertion and Android `retrieveLostData()` can be tested reliably.
class MediaPickerService {
  MediaPickerService({ImagePicker? imagePicker, Uuid? uuid})
    : _imagePicker = imagePicker ?? ImagePicker(),
      _uuid = uuid ?? const Uuid();

  final ImagePicker _imagePicker;
  final Uuid _uuid;
  Future<void>? _inFlightLostMediaSync;

  static const double maxImageDimension = 2048;
  static const int jpegQuality = 85;
  static const String _pendingOwnerPrefsKey = 'chalf_pending_picker_owner_id';
  static const String _pendingLostMediaPrefsKey = 'chalf_pending_lost_media';
  static const String _pendingLostMediaQueuePrefsKey =
      'chalf_pending_lost_media_queue';

  /// Persists the owning [noteId] under a unique `requestId` before launching
  /// an external image/camera picker so Android process death cannot attach
  /// recovered images to an unrelated note (BUG-55) and an in-flight older
  /// recovery sync cannot steal or clear this request's owner marker (BUG-76).
  ///
  /// Returns the generated `requestId` to pass to [clearPendingPickerOwner].
  Future<String> savePendingPickerOwner(String noteId) async {
    final requestId = _uuid.v4();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _pendingOwnerPrefsKey,
      jsonEncode(<String, String>{
        'requestId': requestId,
        'noteId': noteId,
      }),
    );
    return requestId;
  }

  /// Reads the current persisted picker claim (both `requestId` and `noteId`),
  /// supporting legacy plain-string values transparently (BUG-76).
  Future<PendingPickerClaim?> readPendingPickerClaim() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pendingOwnerPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final noteId = decoded['noteId'];
        final requestId = decoded['requestId'];
        if (noteId is String &&
            noteId.isNotEmpty &&
            requestId is String &&
            requestId.isNotEmpty) {
          return PendingPickerClaim(requestId: requestId, noteId: noteId);
        }
      }
    } catch (_) {
      // Legacy plain noteId string.
    }
    return PendingPickerClaim(requestId: 'legacy:$raw', noteId: raw);
  }

  /// Reads the persisted owner `noteId` for any pending lost picker data.
  Future<String?> readPendingPickerOwner() async {
    return (await readPendingPickerClaim())?.noteId;
  }

  /// Clears the persisted picker owner marker. When [expectedRequestId] is
  /// provided, clears ONLY if the currently stored claim still matches that
  /// exact request (BUG-76).
  Future<void> clearPendingPickerOwner({String? expectedRequestId}) async {
    final prefs = await SharedPreferences.getInstance();
    if (expectedRequestId != null) {
      final current = await readPendingPickerClaim();
      if (current == null || current.requestId != expectedRequestId) {
        return;
      }
    }
    await prefs.remove(_pendingOwnerPrefsKey);
  }

  /// Retrieves any one-shot lost picker images, stages them into app-managed
  /// storage, and appends them to the persistent queue independently of any
  /// [EditorScreen] lifecycle (BUG-75, BUG-76).
  ///
  /// Serialized via [_inFlightLostMediaSync] so closing one editor and opening
  /// another while the platform picker is still responding never drops or races
  /// on the one-shot result. Always preserves the owner claim captured BEFORE
  /// awaiting `retrieveLostCameraImages()` (including `null`) and only clears
  /// that exact claim's `requestId` so a newer picker request is never touched.
  Future<void> syncLostCameraImagesToQueue({
    required AttachmentStorage storage,
  }) {
    final existing = _inFlightLostMediaSync;
    if (existing != null) return existing;

    final future = _doSyncLostCameraImagesToQueue(storage);
    _inFlightLostMediaSync = future;
    return future.whenComplete(() {
      if (identical(_inFlightLostMediaSync, future)) {
        _inFlightLostMediaSync = null;
      }
    });
  }

  Future<void> _doSyncLostCameraImagesToQueue(AttachmentStorage storage) async {
    final claimBefore = await readPendingPickerClaim();
    final fromPicker = await retrieveLostCameraImages();
    if (fromPicker.isEmpty) {
      if (claimBefore != null) {
        await clearPendingPickerOwner(expectedRequestId: claimBefore.requestId);
      }
      return;
    }
    await enqueuePendingLostMedia(
      ownerNoteId: claimBefore?.noteId,
      files: fromPicker,
      storage: storage,
      expectedOwnerRequestId: claimBefore?.requestId,
    );
  }

  /// Appends a new lost-picker batch to the persistent recovery queue without
  /// overwriting previously deferred batches (BUG-68).
  ///
  /// When [storage] is provided, any existing source file is copied into an
  /// app-managed staging folder so OS cache cleanup cannot purge deferred files.
  Future<PendingLostMediaBatch> enqueuePendingLostMedia({
    required String? ownerNoteId,
    required List<PickedMediaFile> files,
    AttachmentStorage? storage,
    String? expectedOwnerRequestId,
  }) async {
    final batchId = _uuid.v4();
    final stagedFiles = <PickedMediaFile>[];
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      String effectivePath = f.path;
      if (storage != null) {
        final staged = await storage.stagePendingFile(
          batchId: batchId,
          index: i,
          sourcePath: f.path,
          originalFileName: f.name,
        );
        if (staged != null) {
          effectivePath = staged;
        }
      }
      stagedFiles.add(PickedMediaFile(path: effectivePath, name: f.name));
    }

    final batch = PendingLostMediaBatch(
      id: batchId,
      ownerNoteId: ownerNoteId,
      files: stagedFiles,
    );
    final queue = await readPendingLostMediaQueue();
    queue.add(batch);
    await _writeQueue(queue);
    if (expectedOwnerRequestId != null) {
      await clearPendingPickerOwner(expectedRequestId: expectedOwnerRequestId);
    }
    return batch;
  }

  /// Updates ONLY the batch matching [batchId]. If [remainingFiles] is empty,
  /// removes that batch and cleans up its staging folder while leaving all
  /// other queued batches untouched (BUG-68).
  Future<void> updatePendingLostMediaBatch(
    String batchId,
    List<PickedMediaFile> remainingFiles, {
    AttachmentStorage? storage,
  }) async {
    final queue = await readPendingLostMediaQueue();
    final idx = queue.indexWhere((b) => b.id == batchId);
    if (idx < 0) return;

    if (remainingFiles.isEmpty) {
      queue.removeAt(idx);
      await _writeQueue(queue);
      await storage?.deletePendingBatchStaging(batchId);
    } else {
      final existing = queue[idx];
      queue[idx] = PendingLostMediaBatch(
        id: existing.id,
        ownerNoteId: existing.ownerNoteId,
        files: List<PickedMediaFile>.of(remainingFiles),
      );
      await _writeQueue(queue);
    }
  }

  /// Removes ONLY the batch matching [batchId] and cleans up its staging
  /// directory, leaving other queued batches intact (BUG-68).
  Future<void> removePendingLostMediaBatch(
    String batchId, {
    AttachmentStorage? storage,
  }) async {
    final queue = await readPendingLostMediaQueue();
    final before = queue.length;
    queue.removeWhere((b) => b.id == batchId);
    if (queue.length != before) {
      await _writeQueue(queue);
    }
    await storage?.deletePendingBatchStaging(batchId);
  }

  /// Reads all queued pending lost-media batches in FIFO order (BUG-68).
  /// Transparently migrates any legacy single-entry payload if present.
  Future<List<PendingLostMediaBatch>> readPendingLostMediaQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final batches = <PendingLostMediaBatch>[];

    final rawQueue = prefs.getString(_pendingLostMediaQueuePrefsKey);
    if (rawQueue != null && rawQueue.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawQueue);
        if (decoded is List) {
          for (final entry in decoded) {
            final parsed = _decodeBatch(entry);
            if (parsed != null) batches.add(parsed);
          }
        }
      } catch (_) {}
    }

    // Migrate legacy single-slot entry if present.
    final legacyRaw = prefs.getString(_pendingLostMediaPrefsKey);
    if (legacyRaw != null && legacyRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(legacyRaw);
        final parsed = _decodeBatch(decoded);
        if (parsed != null) {
          batches.add(parsed);
          await _writeQueue(batches);
        }
      } catch (_) {}
      await prefs.remove(_pendingLostMediaPrefsKey);
    }

    return batches;
  }

  /// Backward-compatible helper returning the first queued batch (or `null`).
  Future<({String? ownerNoteId, List<PickedMediaFile> files})?>
  readPendingLostMedia() async {
    final queue = await readPendingLostMediaQueue();
    if (queue.isEmpty) return null;
    final first = queue.first;
    return (ownerNoteId: first.ownerNoteId, files: first.files);
  }

  /// Backward-compatible helper that enqueues a batch (or clears the queue if
  /// [files] is empty).
  Future<void> savePendingLostMedia({
    required String? ownerNoteId,
    required List<PickedMediaFile> files,
  }) async {
    if (files.isEmpty) {
      await clearPendingLostMedia();
      return;
    }
    await enqueuePendingLostMedia(ownerNoteId: ownerNoteId, files: files);
  }

  /// Clears all pending lost-media batches and the picker owner marker.
  Future<void> clearPendingLostMedia() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_pendingOwnerPrefsKey);
    await prefs.remove(_pendingLostMediaPrefsKey);
    await prefs.remove(_pendingLostMediaQueuePrefsKey);
  }

  Future<void> _writeQueue(List<PendingLostMediaBatch> queue) async {
    final prefs = await SharedPreferences.getInstance();
    if (queue.isEmpty) {
      await prefs.remove(_pendingLostMediaQueuePrefsKey);
      return;
    }
    final payload = jsonEncode(
      queue
          .map(
            (b) => <String, dynamic>{
              'id': b.id,
              'ownerNoteId': b.ownerNoteId,
              'files': b.files
                  .map(
                    (f) => <String, dynamic>{
                      'path': f.path,
                      if (f.name != null) 'name': f.name,
                    },
                  )
                  .toList(),
            },
          )
          .toList(),
    );
    await prefs.setString(_pendingLostMediaQueuePrefsKey, payload);
  }

  PendingLostMediaBatch? _decodeBatch(dynamic entry) {
    if (entry is! Map) return null;
    final rawFiles = entry['files'];
    if (rawFiles is! List) return null;
    final files = <PickedMediaFile>[];
    for (final item in rawFiles) {
      if (item is Map && item['path'] is String) {
        final path = item['path'] as String;
        if (path.isNotEmpty) {
          files.add(PickedMediaFile(path: path, name: item['name'] as String?));
        }
      }
    }
    if (files.isEmpty) return null;
    final id = (entry['id'] is String && (entry['id'] as String).isNotEmpty)
        ? entry['id'] as String
        : _uuid.v4();
    final owner = entry['ownerNoteId'] as String?;
    return PendingLostMediaBatch(id: id, ownerNoteId: owner, files: files);
  }

  /// Picks one or more images from the device photo library.
  Future<List<PickedMediaFile>> pickMultipleImages() async {
    final files = await _imagePicker.pickMultiImage(
      maxWidth: maxImageDimension,
      maxHeight: maxImageDimension,
      imageQuality: jpegQuality,
    );
    return files
        .where((f) => f.path.isNotEmpty)
        .map((f) => PickedMediaFile(path: f.path, name: f.name))
        .toList();
  }

  /// Captures a single photo using the device camera.
  Future<PickedMediaFile?> captureCameraImage() async {
    final file = await _imagePicker.pickImage(
      source: ImageSource.camera,
      maxWidth: maxImageDimension,
      maxHeight: maxImageDimension,
      imageQuality: jpegQuality,
    );
    if (file == null || file.path.isEmpty) return null;
    return PickedMediaFile(path: file.path, name: file.name);
  }

  /// Recovers any pending camera/gallery capture lost when Android killed the
  /// host Activity while the external camera app was in the foreground.
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const <PickedMediaFile>[];
    }
    try {
      final response = await _imagePicker.retrieveLostData();
      if (response.isEmpty || response.type != RetrieveType.image) {
        return const <PickedMediaFile>[];
      }
      final files = response.files;
      if (files != null && files.isNotEmpty) {
        return files
            .where((f) => f.path.isNotEmpty)
            .map((f) => PickedMediaFile(path: f.path, name: f.name))
            .toList();
      }
      final single = response.file;
      if (single != null && single.path.isNotEmpty) {
        return <PickedMediaFile>[
          PickedMediaFile(path: single.path, name: single.name),
        ];
      }
      return const <PickedMediaFile>[];
    } catch (_) {
      return const <PickedMediaFile>[];
    }
  }

  /// Picks a single audio file using the system document / audio picker.
  Future<PickedMediaFile?> pickAudioFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return null;
    final picked = result.files.first;
    final path = picked.path;
    if (path == null || path.isEmpty) return null;
    return PickedMediaFile(path: path, name: picked.name);
  }

  /// Picks a single PDF document using the system document picker (P5c).
  Future<PickedMediaFile?> pickPdfFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['pdf'],
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return null;
    final picked = result.files.first;
    final path = picked.path;
    if (path == null || path.isEmpty) return null;
    return PickedMediaFile(path: path, name: picked.name);
  }
}

final mediaPickerServiceProvider = Provider<MediaPickerService>((ref) {
  return MediaPickerService();
});
