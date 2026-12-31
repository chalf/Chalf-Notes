// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/embeds.dart';

enum AttachmentKind { image, audio, pdf }

enum AttachmentErrorCode {
  fileNotFound,
  emptyFile,
  unsupportedFormat,
  fileTooLarge,
  invalidPath,
  ioError,
}

class AttachmentValidationException implements Exception {
  const AttachmentValidationException(this.code, this.message);

  final AttachmentErrorCode code;
  final String message;

  @override
  String toString() => 'AttachmentValidationException($code): $message';
}

class StoredAttachment {
  const StoredAttachment({
    required this.relativePath,
    required this.absolutePath,
    required this.fileName,
    required this.sizeBytes,
  });

  final String relativePath;
  final String absolutePath;
  final String fileName;
  final int sizeBytes;
}

/// Manages local note attachment files under
/// `<appDocuments>/attachments/<noteId>/<uuid>.<ext>`.
///
/// Storing relative paths inside Delta JSON keeps notes portable across iOS
/// sandbox container UUID changes and simplifies `.chalfnote` backup/export.
class AttachmentStorage {
  AttachmentStorage({
    Future<Directory> Function()? rootDirProvider,
    Directory? initialRootDir,
    Uuid? uuid,
  }) : _rootDirProvider = rootDirProvider ?? getApplicationDocumentsDirectory,
       _cachedRoot = initialRootDir,
       _uuid = uuid ?? const Uuid();

  static const Set<String> allowedImageExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'heic',
    'heif',
  };

  static const Set<String> allowedAudioExtensions = <String>{
    'mp3',
    'm4a',
    'wav',
    'ogg',
    'aac',
    'flac',
    'opus',
  };

  static const Set<String> allowedPdfExtensions = <String>{'pdf'};

  /// 20 MB per image attachment.
  static const int maxImageBytes = 20 * 1024 * 1024;

  /// 50 MB per audio attachment.
  static const int maxAudioBytes = 50 * 1024 * 1024;

  /// 100 MB per PDF document attachment.
  static const int maxPdfBytes = 100 * 1024 * 1024;

  /// Upper bounds for decoded image dimensions to guard against decompression
  /// bombs (BUG-69).
  static const int maxImageDimensionPx = 16384;
  static const int maxImagePixels = 64 * 1024 * 1024;

  final Future<Directory> Function() _rootDirProvider;
  final Uuid _uuid;
  Directory? _cachedRoot;

  Future<Directory> _rootDir() async {
    return _cachedRoot ??= await _rootDirProvider();
  }

  /// Validates and copies [sourcePath] into the app's local attachment folder
  /// for [noteId]. Throws [AttachmentValidationException] on invalid format,
  /// missing/empty file, or size limit exceeded.
  Future<StoredAttachment> importFile({
    required String noteId,
    required String sourcePath,
    required AttachmentKind kind,
    String? originalFileName,
  }) async {
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null) {
      throw const AttachmentValidationException(
        AttachmentErrorCode.invalidPath,
        'Invalid note ID for attachment storage.',
      );
    }

    final rawName =
        (originalFileName != null && originalFileName.trim().isNotEmpty)
        ? originalFileName.trim()
        : p.basename(sourcePath);
    final ext = _extractExtension(rawName) ?? _extractExtension(sourcePath);
    final allowed = switch (kind) {
      AttachmentKind.image => allowedImageExtensions,
      AttachmentKind.audio => allowedAudioExtensions,
      AttachmentKind.pdf => allowedPdfExtensions,
    };
    final maxBytes = switch (kind) {
      AttachmentKind.image => maxImageBytes,
      AttachmentKind.audio => maxAudioBytes,
      AttachmentKind.pdf => maxPdfBytes,
    };
    final isAllowedExt = ext != null && allowed.contains(ext);
    final root = await _rootDir();
    final destDirPath = p.join(root.path, 'attachments', safeNoteId);
    final fileNameOnDisk = '${_uuid.v4()}.${ext ?? 'bin'}';
    final destPath = p.join(destDirPath, fileNameOnDisk);

    // Run stat, header validation, mkdir, and copy in a single background
    // Isolate.run so the UI isolate never blocks on filesystem I/O (PERF-9).
    final result = await Isolate.run(
      () => _importFileInIsolate(
        sourcePath: sourcePath,
        destDirPath: destDirPath,
        destPath: destPath,
        maxBytes: maxBytes,
        isAllowedExt: isAllowedExt,
        kindName: kind.name,
        extLabel: ext ?? '(none)',
        checkPdfHeader: kind == AttachmentKind.pdf,
      ),
    );
    if (result.errorCode != null) {
      throw AttachmentValidationException(
        result.errorCode!,
        result.errorMessage ?? 'Attachment import failed.',
      );
    }

    final relativePath = 'attachments/$safeNoteId/$fileNameOnDisk';
    return StoredAttachment(
      relativePath: relativePath,
      absolutePath: destPath,
      fileName: rawName,
      sizeBytes: result.sizeBytes,
    );
  }

  /// Validates and writes raw [bytes] (e.g. from the system clipboard or IME
  /// content insertion) directly into `attachments/<noteId>/<uuid>.<ext>`.
  ///
  /// For [AttachmentKind.image], validates image magic bytes so corrupted or
  /// non-image payloads are rejected cleanly instead of saving broken files.
  Future<StoredAttachment> importBytes({
    required String noteId,
    required Uint8List bytes,
    required AttachmentKind kind,
    String? originalFileName,
    String? mimeType,
  }) async {
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null) {
      throw const AttachmentValidationException(
        AttachmentErrorCode.invalidPath,
        'Invalid note ID for attachment storage.',
      );
    }

    if (bytes.isEmpty) {
      throw const AttachmentValidationException(
        AttachmentErrorCode.emptyFile,
        'Attachment payload is empty.',
      );
    }

    final maxBytes = switch (kind) {
      AttachmentKind.image => maxImageBytes,
      AttachmentKind.audio => maxAudioBytes,
      AttachmentKind.pdf => maxPdfBytes,
    };
    if (bytes.length > maxBytes) {
      throw AttachmentValidationException(
        AttachmentErrorCode.fileTooLarge,
        'Attachment exceeds limit (${bytes.length} > $maxBytes bytes).',
      );
    }

    final allowed = switch (kind) {
      AttachmentKind.image => allowedImageExtensions,
      AttachmentKind.audio => allowedAudioExtensions,
      AttachmentKind.pdf => allowedPdfExtensions,
    };

    final String? ext;
    if (kind == AttachmentKind.image) {
      ext = _sniffImageExtension(bytes);
      if (ext == null || !allowed.contains(ext)) {
        throw const AttachmentValidationException(
          AttachmentErrorCode.unsupportedFormat,
          'Unsupported or invalid image payload.',
        );
      }
      // BUG-69: Verify the image actually decodes (rejects truncated headers/
      // bodies and decompression bombs) BEFORE writing anything to disk.
      final decodable = await _canDecodeImageBytes(bytes);
      if (!decodable) {
        throw const AttachmentValidationException(
          AttachmentErrorCode.unsupportedFormat,
          'Image payload could not be decoded.',
        );
      }
    } else {
      final rawName = originalFileName?.trim() ?? '';
      ext = _extensionFromMime(mimeType) ?? _extractExtension(rawName);
      if (ext == null || !allowed.contains(ext)) {
        throw AttachmentValidationException(
          AttachmentErrorCode.unsupportedFormat,
          'Unsupported ${kind.name} format: ${ext ?? "(none)"}',
        );
      }
    }

    final root = await _rootDir();
    final destDirPath = p.join(root.path, 'attachments', safeNoteId);
    final fileNameOnDisk = '${_uuid.v4()}.$ext';
    final destPath = p.join(destDirPath, fileNameOnDisk);
    try {
      await Isolate.run(() {
        final dir = Directory(destDirPath);
        if (!dir.existsSync()) dir.createSync(recursive: true);
        File(destPath).writeAsBytesSync(bytes, flush: true);
      });
    } catch (e) {
      throw AttachmentValidationException(
        AttachmentErrorCode.ioError,
        'Failed to write attachment: $e',
      );
    }

    final cleanedOriginal = originalFileName?.trim();
    final displayName =
        (cleanedOriginal != null && cleanedOriginal.isNotEmpty)
            ? cleanedOriginal
            : 'clipboard.$ext';
    final relativePath = 'attachments/$safeNoteId/$fileNameOnDisk';
    return StoredAttachment(
      relativePath: relativePath,
      absolutePath: destPath,
      fileName: displayName,
      sizeBytes: bytes.length,
    );
  }

  /// Writes a cached static PNG thumbnail beside a stored PDF so scrolling the
  /// editor never opens PDFium (P5c).
  Future<String?> savePdfThumbnailBytes({
    required String noteId,
    required String pdfRelativePath,
    required Uint8List pngBytes,
  }) async {
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null ||
        pngBytes.isEmpty ||
        !isSafeAttachmentRelativePath(pdfRelativePath)) {
      return null;
    }
    final root = await _rootDir();
    final destDirPath = p.join(root.path, 'attachments', safeNoteId);
    final baseName = p.basenameWithoutExtension(pdfRelativePath);
    final thumbFileName = '${baseName}_thumb.png';
    final destPath = p.join(destDirPath, thumbFileName);
    try {
      await Isolate.run(() {
        final dir = Directory(destDirPath);
        if (!dir.existsSync()) dir.createSync(recursive: true);
        File(destPath).writeAsBytesSync(pngBytes, flush: true);
      });
      return 'attachments/$safeNoteId/$thumbFileName';
    } catch (_) {
      return null;
    }
  }

  /// Synchronously resolves a stored relative path when the root directory has
  /// already been cached (O(1), avoids loading-spinner flicker while scrolling).
  File? resolveFileSync(String relativePath) {
    final root = _cachedRoot;
    if (root == null || !isSafeAttachmentRelativePath(relativePath)) {
      return null;
    }
    final segments = relativePath.split('/');
    return File(p.joinAll(<String>[root.path, ...segments]));
  }

  /// Resolves a stored relative path (`attachments/<noteId>/<file>`) to a local
  /// [File], or returns `null` if the path is unsafe.
  Future<File?> resolveFile(String relativePath) async {
    if (!isSafeAttachmentRelativePath(relativePath)) return null;
    final root = await _rootDir();
    final segments = relativePath.split('/');
    return File(p.joinAll(<String>[root.path, ...segments]));
  }

  /// Clones every unique `image` and `audio` attachment referenced by
  /// [bodyDeltaJson] into [targetNoteId]'s own attachment directory and returns
  /// the rewritten Delta JSON (BUG-54).
  ///
  /// Preserves image `widthFraction` / `crop` and audio metadata. If any copy
  /// fails, deletes the newly created [targetNoteId] attachment folder while
  /// leaving all source files intact.
  Future<String> cloneDeltaAttachments({
    required String targetNoteId,
    required String bodyDeltaJson,
  }) async {
    final decoded = jsonDecode(bodyDeltaJson);
    if (decoded is! List) return bodyDeltaJson;

    final clonedBySource = <String, StoredAttachment>{};
    final rewritten = <dynamic>[];
    var changed = false;

    try {
      for (final op in decoded) {
        if (op is! Map) {
          rewritten.add(op);
          continue;
        }
        final ins = op['insert'];
        if (ins is! Map || ins.length != 1) {
          rewritten.add(op);
          continue;
        }

        final imgRaw = ins[NoteEmbedTypes.image];
        if (imgRaw != null) {
          final img = ImageEmbedData.tryFromPayload(imgRaw);
          if (img != null) {
            var stored = clonedBySource[img.path];
            if (stored == null) {
              final src = await resolveFile(img.path);
              if (src == null || !await src.exists()) {
                throw AttachmentValidationException(
                  AttachmentErrorCode.fileNotFound,
                  'Source image missing for copy: ${img.path}',
                );
              }
              stored = await importFile(
                noteId: targetNoteId,
                sourcePath: src.path,
                kind: AttachmentKind.image,
                originalFileName: img.name.isNotEmpty ? img.name : null,
              );
              clonedBySource[img.path] = stored;
            }
            final updatedImg = img.edited(newPath: stored.relativePath);
            final nextOp = Map<String, dynamic>.from(op);
            nextOp['insert'] = <String, dynamic>{
              NoteEmbedTypes.image: updatedImg.toJsonString(),
            };
            rewritten.add(nextOp);
            changed = true;
            continue;
          }
        }

        final audRaw = ins[NoteEmbedTypes.audio];
        if (audRaw != null) {
          final aud = AudioEmbedData.tryFromPayload(audRaw);
          if (aud != null) {
            var stored = clonedBySource[aud.path];
            if (stored == null) {
              final src = await resolveFile(aud.path);
              if (src == null || !await src.exists()) {
                throw AttachmentValidationException(
                  AttachmentErrorCode.fileNotFound,
                  'Source audio missing for copy: ${aud.path}',
                );
              }
              stored = await importFile(
                noteId: targetNoteId,
                sourcePath: src.path,
                kind: AttachmentKind.audio,
                originalFileName: aud.name,
              );
              clonedBySource[aud.path] = stored;
            }
            final updatedAud = AudioEmbedData(
              path: stored.relativePath,
              name: aud.name,
              durationMs: aud.durationMs,
              sizeBytes: stored.sizeBytes,
            );
            final nextOp = Map<String, dynamic>.from(op);
            nextOp['insert'] = <String, dynamic>{
              NoteEmbedTypes.audio: updatedAud.toJsonString(),
            };
            rewritten.add(nextOp);
            changed = true;
            continue;
          }
        }

        final pdfRaw = ins[NoteEmbedTypes.pdf];
        if (pdfRaw != null) {
          final pdf = PdfEmbedData.tryFromPayload(pdfRaw);
          if (pdf != null) {
            var stored = clonedBySource[pdf.path];
            if (stored == null) {
              final src = await resolveFile(pdf.path);
              if (src == null || !await src.exists()) {
                throw AttachmentValidationException(
                  AttachmentErrorCode.fileNotFound,
                  'Source PDF missing for copy: ${pdf.path}',
                );
              }
              stored = await importFile(
                noteId: targetNoteId,
                sourcePath: src.path,
                kind: AttachmentKind.pdf,
                originalFileName: pdf.name,
              );
              clonedBySource[pdf.path] = stored;
            }
            String? clonedThumb;
            if (pdf.thumbnailPath != null) {
              final thumbSrc = await resolveFile(pdf.thumbnailPath!);
              if (thumbSrc != null && await thumbSrc.exists()) {
                clonedThumb = await savePdfThumbnailBytes(
                  noteId: targetNoteId,
                  pdfRelativePath: stored.relativePath,
                  pngBytes: await thumbSrc.readAsBytes(),
                );
              }
            }
            final updatedPdf = pdf.edited(
              newPath: stored.relativePath,
              newThumbnailPath: clonedThumb,
              clearThumbnail: clonedThumb == null,
            );
            final nextOp = Map<String, dynamic>.from(op);
            nextOp['insert'] = <String, dynamic>{
              NoteEmbedTypes.pdf: updatedPdf.toJsonString(),
            };
            rewritten.add(nextOp);
            changed = true;
            continue;
          }
        }

        rewritten.add(op);
      }
    } catch (_) {
      await deleteNoteAttachments(targetNoteId);
      rethrow;
    }

    return changed ? jsonEncode(rewritten) : bodyDeltaJson;
  }

  /// Removes any attachment files in `attachments/<noteId>/` that are no
  /// longer in [keepRelativePaths], and deletes the directory if empty (BUG-56).
  Future<int> pruneNoteAttachments(
    String noteId,
    Set<String> keepRelativePaths,
  ) async {
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null) return 0;
    final root = await _rootDir();
    final noteDirPath = p.join(root.path, 'attachments', safeNoteId);
    final keep = Set<String>.from(keepRelativePaths);
    return Isolate.run(() {
      final noteDir = Directory(noteDirPath);
      if (!noteDir.existsSync()) return 0;
      var removed = 0;
      for (final entity in noteDir.listSync()) {
        if (entity is! File) continue;
        final rel = 'attachments/$safeNoteId/${p.basename(entity.path)}';
        if (!keep.contains(rel)) {
          try {
            entity.deleteSync();
            removed++;
          } on FileSystemException {
            // Ignore already-deleted files.
          }
        }
      }
      if (noteDir.existsSync() && noteDir.listSync().isEmpty) {
        try {
          noteDir.deleteSync();
        } on FileSystemException {
          // Ignore concurrent deletion.
        }
      }
      return removed;
    });
  }

  /// Deletes specific [relativePaths] created by an aborted operation and
  /// removes `attachments/<noteId>` if no files remain (BUG-81).
  Future<void> deleteFilesAndPruneEmptyDir(
    String noteId,
    Iterable<String> relativePaths,
  ) async {
    for (final rel in relativePaths) {
      try {
        await deleteFile(rel);
      } catch (_) {}
    }
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null) return;
    final root = await _rootDir();
    final noteDir = Directory(p.join(root.path, 'attachments', safeNoteId));
    try {
      if (await noteDir.exists() && (await noteDir.list().toList()).isEmpty) {
        await noteDir.delete();
      }
    } on FileSystemException {
      // Ignore concurrent deletion.
    }
  }

  /// Deletes the entire attachment directory for [noteId] (if present).
  Future<void> deleteNoteAttachments(String noteId) async {
    final safeNoteId = _sanitizeNoteId(noteId);
    if (safeNoteId == null) return;
    final root = await _rootDir();
    final noteDir = Directory(p.join(root.path, 'attachments', safeNoteId));
    if (await noteDir.exists()) {
      await noteDir.delete(recursive: true);
    }
  }

  /// Deletes a single attachment file by relative path (if present).
  Future<void> deleteFile(String relativePath) async {
    final file = await resolveFile(relativePath);
    if (file != null && await file.exists()) {
      await file.delete();
    }
  }

  /// Copies an existing picker file into an app-managed staging directory
  /// (`attachments/_pending_recovery/<batchId>/`) so deferred recovery batches
  /// survive OS cache cleanup (BUG-68). Returns the staged path, or `null` if
  /// the source file does not exist or cannot be staged.
  Future<String?> stagePendingFile({
    required String batchId,
    required int index,
    required String sourcePath,
    String? originalFileName,
  }) async {
    final safeBatchId = _sanitizeNoteId(batchId);
    if (safeBatchId == null) return null;
    final src = File(sourcePath);
    if (!src.existsSync()) return null;

    final root = await _rootDir();
    final stageDir = Directory(
      p.join(root.path, 'attachments', '_pending_recovery', safeBatchId),
    );
    if (p.isWithin(stageDir.path, sourcePath)) {
      return sourcePath;
    }
    if (!stageDir.existsSync()) {
      stageDir.createSync(recursive: true);
    }

    final rawName =
        (originalFileName != null && originalFileName.trim().isNotEmpty)
            ? p.basename(originalFileName.trim())
            : p.basename(sourcePath);
    final safeName = rawName.isEmpty ? 'file_$index' : rawName;
    final destPath = p.join(stageDir.path, '${index}_$safeName');
    try {
      src.copySync(destPath);
      return destPath;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the staged files for a completed or discarded recovery batch
  /// (BUG-68).
  Future<void> deletePendingBatchStaging(String batchId) async {
    final safeBatchId = _sanitizeNoteId(batchId);
    if (safeBatchId == null) return;
    final root = await _rootDir();
    final stageDir = Directory(
      p.join(root.path, 'attachments', '_pending_recovery', safeBatchId),
    );
    if (stageDir.existsSync()) {
      try {
        stageDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Ignore concurrent deletion.
      }
    }
  }

  static String? _sanitizeNoteId(String noteId) {
    final trimmed = noteId.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('/') ||
        trimmed.contains('\\') ||
        trimmed.contains('..')) {
      return null;
    }
    return trimmed;
  }

  static String? _extractExtension(String filePath) {
    final ext = p.extension(filePath).toLowerCase();
    if (ext.length <= 1 || !ext.startsWith('.')) return null;
    return ext.substring(1);
  }

  static String? _extensionFromMime(String? mimeType) {
    final normalized = mimeType?.trim().toLowerCase();
    return switch (normalized) {
      'application/pdf' => 'pdf',
      'image/png' => 'png',
      'image/jpeg' || 'image/jpg' => 'jpg',
      'image/webp' => 'webp',
      'image/gif' => 'gif',
      'image/heic' => 'heic',
      'image/heif' => 'heif',
      'audio/mpeg' || 'audio/mp3' => 'mp3',
      'audio/mp4' || 'audio/m4a' || 'audio/x-m4a' => 'm4a',
      'audio/wav' || 'audio/x-wav' => 'wav',
      'audio/ogg' => 'ogg',
      'audio/aac' => 'aac',
      'audio/flac' => 'flac',
      'audio/opus' => 'opus',
      _ => null,
    };
  }

  /// Sniffs well-known raster image headers from [bytes].
  static String? _sniffImageExtension(Uint8List bytes) {
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'png';
    }
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    // GIF: GIF87a or GIF89a
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return 'gif';
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    // HEIC/HEIF ISO BMFF: ....ftyp(heic|heix|hevc|hevx|mif1|msf1)
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (brand == 'heic' || brand == 'heix' || brand == 'hevc' || brand == 'hevx') {
        return 'heic';
      }
      if (brand == 'mif1' || brand == 'msf1') {
        return 'heif';
      }
    }
    return null;
  }

  /// Decodes a 1x1 thumbnail frame via the engine codec to confirm [bytes] is
  /// a complete, decodable raster image without allocating full-resolution
  /// pixel memory (BUG-69). Always disposes native handles.
  static Future<bool> _canDecodeImageBytes(Uint8List bytes) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w <= 0 ||
          h <= 0 ||
          w > maxImageDimensionPx ||
          h > maxImageDimensionPx ||
          w * h > maxImagePixels) {
        return false;
      }
      codec = await descriptor.instantiateCodec(
        targetWidth: 1,
        targetHeight: 1,
      );
      frame = await codec.getNextFrame();
      return frame.image.width > 0 && frame.image.height > 0;
    } catch (_) {
      return false;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

class _ImportFileIsolateResult {
  const _ImportFileIsolateResult({
    this.sizeBytes = 0,
    this.errorCode,
    this.errorMessage,
  });

  final int sizeBytes;
  final AttachmentErrorCode? errorCode;
  final String? errorMessage;
}

_ImportFileIsolateResult _importFileInIsolate({
  required String sourcePath,
  required String destDirPath,
  required String destPath,
  required int maxBytes,
  required bool isAllowedExt,
  required String kindName,
  required String extLabel,
  required bool checkPdfHeader,
}) {
  final src = File(sourcePath);
  if (!src.existsSync()) {
    return _ImportFileIsolateResult(
      errorCode: AttachmentErrorCode.fileNotFound,
      errorMessage: 'Attachment source not found: $sourcePath',
    );
  }
  final stat = src.statSync();
  if (stat.size <= 0) {
    return const _ImportFileIsolateResult(
      errorCode: AttachmentErrorCode.emptyFile,
      errorMessage: 'Attachment file is empty.',
    );
  }
  if (stat.size > maxBytes) {
    return _ImportFileIsolateResult(
      errorCode: AttachmentErrorCode.fileTooLarge,
      errorMessage: 'Attachment exceeds limit (${stat.size} > $maxBytes bytes).',
    );
  }
  if (!isAllowedExt) {
    return _ImportFileIsolateResult(
      errorCode: AttachmentErrorCode.unsupportedFormat,
      errorMessage: 'Unsupported $kindName format: $extLabel',
    );
  }
  if (checkPdfHeader) {
    RandomAccessFile? raf;
    var hasHeader = false;
    try {
      raf = src.openSync(mode: FileMode.read);
      final header = raf.readSync(1024);
      if (header.length >= 5) {
        for (var i = 0; i <= header.length - 5; i++) {
          if (header[i] == 0x25 &&
              header[i + 1] == 0x50 &&
              header[i + 2] == 0x44 &&
              header[i + 3] == 0x46 &&
              header[i + 4] == 0x2D) {
            hasHeader = true;
            break;
          }
        }
      }
    } catch (_) {
      hasHeader = false;
    } finally {
      raf?.closeSync();
    }
    if (!hasHeader) {
      return const _ImportFileIsolateResult(
        errorCode: AttachmentErrorCode.unsupportedFormat,
        errorMessage: 'File does not have a valid %PDF- header.',
      );
    }
  }
  try {
    final dir = Directory(destDirPath);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    src.copySync(destPath);
    return _ImportFileIsolateResult(sizeBytes: stat.size);
  } catch (e) {
    return _ImportFileIsolateResult(
      errorCode: AttachmentErrorCode.ioError,
      errorMessage: 'Failed to copy attachment: $e',
    );
  }
}
