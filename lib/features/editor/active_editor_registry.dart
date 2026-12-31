// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';

import '../../domain/embeds.dart';
import 'editor_screen.dart';

/// Callback registered by a live, mounted `EditorScreen` so external actions
/// (such as "Insert into existing note" from `PdfReaderScreen`) can append an
/// embed directly into the live document without losing unsaved edits.
typedef LiveEditorPdfInserter = bool Function(PdfEmbedData embed);

class LiveEditorSnapshot {
  const LiveEditorSnapshot({
    required this.title,
    required this.firstLine,
    required this.canAcceptExternalPdf,
    required this.hasDraftOrUnsaved,
  });

  final String title;
  final String firstLine;
  final bool canAcceptExternalPdf;
  final bool hasDraftOrUnsaved;
}

typedef LiveEditorSnapshotReader = LiveEditorSnapshot? Function();

class _ActiveEditorEntry {
  _ActiveEditorEntry({
    required this.token,
    required this.noteId,
    required this.inserter,
    required this.readSnapshot,
    this.route,
    this.sessionKey,
  });

  final Object token;
  final String noteId;
  final LiveEditorPdfInserter inserter;
  final LiveEditorSnapshotReader readSnapshot;
  Route<dynamic>? route;
  final GlobalKey? sessionKey;
}

/// Tracks currently mounted `EditorScreen` instances by unique registration
/// token so disposed editors are always released from memory and overlapping
/// instances with the same note ID never unregister each other (BUG-83), and
/// supports bringing an open editor to the front while preserving unsaved edits
/// (BUG-88).
class ActiveEditorRegistry {
  ActiveEditorRegistry._();

  static final Map<String, List<_ActiveEditorEntry>> _openEditors =
      <String, List<_ActiveEditorEntry>>{};
  static final Map<String, GlobalKey> _sessionKeys = <String, GlobalKey>{};

  static GlobalKey? obtainSessionKey(String? noteId) {
    if (noteId == null || noteId.isEmpty) return null;
    return _sessionKeys.putIfAbsent(noteId, GlobalKey.new);
  }

  /// Registers a mounted editor for [noteId] and returns an opaque token that
  /// MUST be passed to [unregister] in `State.dispose`.
  static Object register(
    String noteId, {
    required LiveEditorPdfInserter inserter,
    required LiveEditorSnapshotReader readSnapshot,
    Route<dynamic>? route,
    GlobalKey? sessionKey,
  }) {
    final token = Object();
    if (sessionKey != null) {
      // BUG-102: Bind the key the editor was actually mounted with, including
      // the private key of a brand-new note, so later lookups by ID reuse it.
      _sessionKeys.putIfAbsent(noteId, () => sessionKey);
    }
    _openEditors
        .putIfAbsent(noteId, () => <_ActiveEditorEntry>[])
        .add(
          _ActiveEditorEntry(
            token: token,
            noteId: noteId,
            inserter: inserter,
            readSnapshot: readSnapshot,
            route: route,
            sessionKey: sessionKey,
          ),
        );
    return token;
  }

  static void attachRoute(String noteId, Object token, Route<dynamic> route) {
    final list = _openEditors[noteId];
    if (list == null) return;
    for (final entry in list) {
      if (identical(entry.token, token)) {
        entry.route = route;
        return;
      }
    }
  }

  static void unregister(String noteId, Object token) {
    final list = _openEditors[noteId];
    if (list == null) return;
    list.removeWhere((entry) => identical(entry.token, token));
    if (list.isEmpty) {
      _openEditors.remove(noteId);
      _sessionKeys.remove(noteId);
    }
  }

  static bool isNoteOpen(String noteId) {
    final list = _openEditors[noteId];
    return list != null && list.isNotEmpty;
  }

  /// Returns live metadata from the most recently mounted editor for [noteId],
  /// or `null` if no editor is open for [noteId].
  static LiveEditorSnapshot? getLiveSnapshot(String noteId) {
    final list = _openEditors[noteId];
    if (list == null || list.isEmpty) return null;
    return list.last.readSnapshot();
  }

  /// Attempts to insert [embed] directly into the active `EditorScreen` for
  /// [noteId]. Returns `true` if inserted into the live editor, `false` if no
  /// editor is open or the open editor rejected the insertion (BUG-82).
  static bool tryInsertPdf(String noteId, PdfEmbedData embed) {
    final list = _openEditors[noteId];
    if (list == null || list.isEmpty) return false;
    return list.last.inserter(embed);
  }

  /// Brings an already-open `EditorScreen` for [noteId] to the front of
  /// [navigator] (keeping its live State + unsaved edits via its [GlobalKey],
  /// and keeping any intermediate routes such as another PDF reader intact
  /// underneath for Back navigation, BUG-88).
  ///
  /// When the editor route had to be removed and re-pushed on top, returns the
  /// newly pushed route's [Future] in `routeFuture` so the caller can attach
  /// `coordinateEditorRoute` and preserve delete-with-Undo / copy-open flows
  /// (BUG-98).
  static ({bool brought, Future<EditorCloseResult?>? routeFuture}) bringToFront(
    NavigatorState navigator,
    String noteId, {
    Route<dynamic>? removeTopRoute,
  }) {
    final list = _openEditors[noteId];
    if (list == null || list.isEmpty) {
      return (brought: false, routeFuture: null);
    }
    final entry = list.last;
    final editorRoute = entry.route;
    if (editorRoute == null || !editorRoute.isActive) {
      return (brought: false, routeFuture: null);
    }
    // BUG-102: Never fall back to a fresh key. A different key would mount a
    // new EditorScreen State and drop unsaved text and inserted PDFs. Check
    // before touching the navigator so callers can safely use their fallback.
    final key = entry.sessionKey;
    if (key == null && !editorRoute.isCurrent) {
      return (brought: false, routeFuture: null);
    }

    if (removeTopRoute != null && removeTopRoute.isActive) {
      navigator.removeRoute(removeTopRoute);
    }
    if (editorRoute.isCurrent) {
      return (brought: true, routeFuture: null);
    }

    navigator.removeRoute(editorRoute);
    final routeFuture = navigator.push<EditorCloseResult?>(
      MaterialPageRoute<EditorCloseResult?>(
        builder: (_) => EditorScreen(key: key, noteId: noteId),
      ),
    );
    return (brought: true, routeFuture: routeFuture);
  }

  @visibleForTesting
  static int get debugOpenEditorCount {
    var total = 0;
    for (final list in _openEditors.values) {
      total += list.length;
    }
    return total;
  }

  @visibleForTesting
  static void resetForTest() {
    _openEditors.clear();
    _sessionKeys.clear();
  }
}
