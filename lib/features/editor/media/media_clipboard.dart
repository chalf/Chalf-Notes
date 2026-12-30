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
/// even after deleting the source note, without retaining audio bytes in RAM.
class MediaClipboard {
  ({File file, ImageEmbedData? image, AudioEmbedData? audio})? _entry;
  bool get available => _entry != null;
  bool _disposed = false;

  Future<void> _discard(File file) async {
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
    if (entry != null) unawaited(_discard(entry.file));
  }

  Future<void> copy(AttachmentStorage storage, BlockEmbed embed) async {
    final image = embed.type == NoteEmbedTypes.image
        ? ImageEmbedData.tryFromPayload(embed.data)
        : null;
    final audio = embed.type == NoteEmbedTypes.audio
        ? AudioEmbedData.tryFromPayload(embed.data)
        : null;
    final source = await storage.resolveFile(image?.path ?? audio!.path);
    if (source == null) throw const FileSystemException('Missing attachment');
    final file = await source.copy(
      p.join(
        Directory.systemTemp.path,
        'chalf-${const Uuid().v4()}${p.extension(source.path)}',
      ),
    );
    if (_disposed) {
      await _discard(file);
      return;
    }
    final previous = _entry;
    _entry = (file: file, image: image, audio: audio);
    if (previous != null) unawaited(_discard(previous.file));
  }

  Future<BlockEmbed> paste(AttachmentStorage storage, String noteId) async {
    final entry = _entry!;
    final image = entry.image;
    final stored = await storage.importFile(
      noteId: noteId,
      sourcePath: entry.file.path,
      kind: image != null ? AttachmentKind.image : AttachmentKind.audio,
      originalFileName: image?.name ?? entry.audio!.name,
    );
    if (image != null) {
      return image.edited(newPath: stored.relativePath).toBlockEmbed();
    }
    return AudioEmbedData(
      path: stored.relativePath,
      name: stored.fileName,
      sizeBytes: stored.sizeBytes,
      durationMs: entry.audio!.durationMs,
    ).toBlockEmbed();
  }
}
