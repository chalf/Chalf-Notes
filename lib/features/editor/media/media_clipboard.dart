// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../data/attachment_storage.dart';
import '../../../domain/embeds.dart';

final mediaClipboardProvider = Provider((ref) {
  final clipboard = MediaClipboard();
  ref.onDispose(clipboard.dispose);
  return clipboard;
});

/// Private, session-scoped clipboard. A disk snapshot keeps cut media available
/// even after deleting the source note, without retaining large bytes in RAM.
class MediaClipboard {
  ({
    File file,
    File? thumbFile,
    ImageEmbedData? image,
    AudioEmbedData? audio,
    PdfEmbedData? pdf,
  })?
  _entry;

  bool get available => _entry != null;
  bool _disposed = false;

  Future<void> _discard(File? file) async {
    if (file == null) return;
    try {
      await file.delete();
    } on FileSystemException {
      // The OS may already have evicted the temporary file.
    }
  }

  void dispose() {
    _disposed = true;
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      unawaited(_discard(entry.file));
      unawaited(_discard(entry.thumbFile));
    }
  }

  Future<void> copy(AttachmentStorage storage, BlockEmbed embed) async {
    final image = embed.type == NoteEmbedTypes.image
        ? ImageEmbedData.tryFromPayload(embed.data)
        : null;
    final audio = embed.type == NoteEmbedTypes.audio
        ? AudioEmbedData.tryFromPayload(embed.data)
        : null;
    final pdf = embed.type == NoteEmbedTypes.pdf
        ? PdfEmbedData.tryFromPayload(embed.data)
        : null;
    final relPath = image?.path ?? audio?.path ?? pdf?.path;
    if (relPath == null) {
      throw const FileSystemException('Unsupported embed type');
    }
    final source = await storage.resolveFile(relPath);
    if (source == null) throw const FileSystemException('Missing attachment');
    final file = await source.copy(
      p.join(
        Directory.systemTemp.path,
        'chalf-${const Uuid().v4()}${p.extension(source.path)}',
      ),
    );
    File? thumbCopy;
    if (pdf?.thumbnailPath != null) {
      final thumbSrc = await storage.resolveFile(pdf!.thumbnailPath!);
      if (thumbSrc != null && thumbSrc.existsSync()) {
        try {
          thumbCopy = await thumbSrc.copy(
            p.join(
              Directory.systemTemp.path,
              'chalf-thumb-${const Uuid().v4()}.png',
            ),
          );
        } catch (_) {
          thumbCopy = null;
        }
      }
    }
    if (_disposed) {
      await _discard(file);
      await _discard(thumbCopy);
      return;
    }
    final previous = _entry;
    _entry = (
      file: file,
      thumbFile: thumbCopy,
      image: image,
      audio: audio,
      pdf: pdf,
    );
    if (previous != null) {
      unawaited(_discard(previous.file));
      unawaited(_discard(previous.thumbFile));
    }
  }

  Future<BlockEmbed> paste(AttachmentStorage storage, String noteId) async {
    final entry = _entry!;
    final image = entry.image;
    final audio = entry.audio;
    final pdf = entry.pdf;

    final kind = image != null
        ? AttachmentKind.image
        : (audio != null ? AttachmentKind.audio : AttachmentKind.pdf);
    final stored = await storage.importFile(
      noteId: noteId,
      sourcePath: entry.file.path,
      kind: kind,
      originalFileName: image?.name ?? audio?.name ?? pdf!.name,
    );
    if (image != null) {
      return image.edited(newPath: stored.relativePath).toBlockEmbed();
    }
    if (audio != null) {
      return AudioEmbedData(
        path: stored.relativePath,
        name: stored.fileName,
        sizeBytes: stored.sizeBytes,
        durationMs: audio.durationMs,
      ).toBlockEmbed();
    }
    String? pastedThumb;
    if (entry.thumbFile != null && entry.thumbFile!.existsSync()) {
      pastedThumb = await storage.savePdfThumbnailBytes(
        noteId: noteId,
        pdfRelativePath: stored.relativePath,
        pngBytes: await entry.thumbFile!.readAsBytes(),
      );
    }
    return pdf!
        .edited(
          newPath: stored.relativePath,
          newThumbnailPath: pastedThumb,
          clearThumbnail: pastedThumb == null,
        )
        .toBlockEmbed();
  }
}
