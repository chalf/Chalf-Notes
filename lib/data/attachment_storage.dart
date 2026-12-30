// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/embeds.dart';

enum AttachmentKind { image, audio }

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

  /// 20 MB per image attachment.
  static const int maxImageBytes = 20 * 1024 * 1024;

  /// 50 MB per audio attachment.
  static const int maxAudioBytes = 50 * 1024 * 1024;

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

    final src = File(sourcePath);
    if (!src.existsSync()) {
      throw AttachmentValidationException(
        AttachmentErrorCode.fileNotFound,
        'Attachment source not found: $sourcePath',
      );
    }

    final stat = src.statSync();
    if (stat.size <= 0) {
      throw const AttachmentValidationException(
        AttachmentErrorCode.emptyFile,
        'Attachment file is empty.',
      );
    }

    final maxBytes =
        kind == AttachmentKind.image ? maxImageBytes : maxAudioBytes;
    if (stat.size > maxBytes) {
      throw AttachmentValidationException(
        AttachmentErrorCode.fileTooLarge,
        'Attachment exceeds limit (${stat.size} > $maxBytes bytes).',
      );
    }

    final rawName = (originalFileName != null && originalFileName.trim().isNotEmpty)
        ? originalFileName.trim()
        : p.basename(sourcePath);
    final ext = _extractExtension(rawName) ?? _extractExtension(sourcePath);
    final allowed = kind == AttachmentKind.image
        ? allowedImageExtensions
        : allowedAudioExtensions;
    if (ext == null || !allowed.contains(ext)) {
      throw AttachmentValidationException(
        AttachmentErrorCode.unsupportedFormat,
        'Unsupported ${kind.name} format: ${ext ?? "(none)"}',
      );
    }

    final root = await _rootDir();
    final noteDir = Directory(p.join(root.path, 'attachments', safeNoteId));
    if (!noteDir.existsSync()) {
      noteDir.createSync(recursive: true);
    }

    final fileNameOnDisk = '${_uuid.v4()}.$ext';
    final destPath = p.join(noteDir.path, fileNameOnDisk);
    try {
      await src.copy(destPath);
    } catch (e) {
      throw AttachmentValidationException(
        AttachmentErrorCode.ioError,
        'Failed to copy attachment: $e',
      );
    }

    final relativePath = 'attachments/$safeNoteId/$fileNameOnDisk';
    return StoredAttachment(
      relativePath: relativePath,
      absolutePath: destPath,
      fileName: rawName,
      sizeBytes: stat.size,
    );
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
}
