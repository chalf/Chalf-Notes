// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/l10n.dart';
import '../../data/attachment_storage.dart';
import '../../data/note_repository.dart';
import '../../domain/note.dart';
import 'active_editor_registry.dart';
import 'editor_screen.dart';

/// Shared navigation coordinator for opening [EditorScreen] from any entry
/// point (`NoteListScreen`, `PdfReaderScreen`, etc.) so both copy-open loops
/// (`EditorOpenCopyResult`) and delete-with-Undo (`EditorDeletedResult`) work
/// identically everywhere without leaking attachments (BUG-44, BUG-78).
Future<void> openEditorCoordinated({
  required NavigatorState navigator,
  required ScaffoldMessengerState? messenger,
  required NoteRepository repo,
  required AttachmentStorage storage,
  required AppStrings strings,
  String? noteId,
  String? initialSearchQuery,
  Route<dynamic>? replaceRoute,
}) async {
  String? targetNoteId = noteId;
  String? targetSearchQuery = initialSearchQuery;
  var shouldReplace = replaceRoute != null;

  while (navigator.mounted) {
    // BUG-102: A brand-new note has no ID until EditorScreen generates one, so
    // give it a private GlobalKey right away. The editor registers this same
    // key under its generated ID, letting bringToFront keep the live State.
    final sessionKey =
        ActiveEditorRegistry.obtainSessionKey(targetNoteId) ?? GlobalKey();
    final route = MaterialPageRoute<EditorCloseResult?>(
      builder: (_) => EditorScreen(
        key: sessionKey,
        noteId: targetNoteId,
        initialSearchQuery: targetSearchQuery,
      ),
    );
    final EditorCloseResult? result;
    if (shouldReplace) {
      shouldReplace = false;
      if (replaceRoute != null && !replaceRoute.isCurrent) {
        return;
      }
      result = await navigator.pushReplacement<EditorCloseResult?, dynamic>(
        route,
      );
    } else {
      result = await navigator.push<EditorCloseResult?>(route);
    }

    if (result is EditorOpenCopyResult) {
      targetNoteId = result.noteId;
      targetSearchQuery = null;
      continue;
    }

    if (result is EditorDeletedResult) {
      _handleEditorDeletedResult(
        deleted: result.deletedNote,
        messenger: messenger,
        repo: repo,
        storage: storage,
        strings: strings,
      );
    }
    return;
  }
}

/// Attaches the same delete-with-Undo and copy-open coordination to an
/// already-pushed [EditorScreen] route (such as one moved to front by
/// `ActiveEditorRegistry.bringToFront`, BUG-98).
Future<void> coordinateEditorRoute({
  required NavigatorState navigator,
  required ScaffoldMessengerState? messenger,
  required NoteRepository repo,
  required AttachmentStorage storage,
  required AppStrings strings,
  required Future<EditorCloseResult?> routeFuture,
}) async {
  final result = await routeFuture;
  if (result is EditorOpenCopyResult && navigator.mounted) {
    await openEditorCoordinated(
      navigator: navigator,
      messenger: messenger,
      repo: repo,
      storage: storage,
      strings: strings,
      noteId: result.noteId,
    );
    return;
  }
  if (result is EditorDeletedResult) {
    _handleEditorDeletedResult(
      deleted: result.deletedNote,
      messenger: messenger,
      repo: repo,
      storage: storage,
      strings: strings,
    );
  }
}

void _handleEditorDeletedResult({
  required Note deleted,
  required ScaffoldMessengerState? messenger,
  required NoteRepository repo,
  required AttachmentStorage storage,
  required AppStrings strings,
}) {
  final displayTitle = _localizedNoteTitle(deleted, strings);
  if (messenger == null || !messenger.mounted) {
    unawaited(storage.deleteNoteAttachments(deleted.id));
    return;
  }
  messenger.hideCurrentSnackBar();
  final controller = messenger.showSnackBar(
    SnackBar(
      persist: false,
      content: Text(strings.deletedNoteMessage(displayTitle)),
      action: SnackBarAction(
        label: strings.undo,
        onPressed: () {
          unawaited(repo.restoreNote(deleted));
        },
      ),
    ),
  );
  unawaited(
    controller.closed.then((reason) {
      if (reason != SnackBarClosedReason.action) {
        return storage.deleteNoteAttachments(deleted.id);
      }
      return null;
    }),
  );
}

String _localizedNoteTitle(Note note, AppStrings strings) {
  final trimmed = note.title.trim();
  return trimmed.isEmpty ? strings.untitledNote : trimmed;
}
