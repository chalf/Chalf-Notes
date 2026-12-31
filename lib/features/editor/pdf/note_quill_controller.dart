// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../../../domain/embeds.dart';

/// Quill controller for the note body.
///
/// PDF anchors are invisible (the pages are a fixed background), so text
/// edits must never delete them: Backspace, Cut, Select all + Delete or
/// typing over a selection that spans an anchor removes the text but keeps
/// the PDF, which is moved to the end of the document. Its position on the
/// page does not change because it is stored in the anchor itself. The whole
/// edit stays a single Undo step. Undo/Redo compose the document directly and
/// are therefore the only way to remove an inserted PDF, as in Samsung Notes.
///
/// Pasting a copied selection never duplicates an anchor either: Quill's
/// internal paste carries the copied Delta, and PDF anchors are dropped from
/// it.
class NoteQuillController extends QuillController {
  NoteQuillController({
    required super.document,
    required super.selection,
    super.config,
  });

  @override
  void replaceText(
    int index,
    int len,
    Object? data,
    TextSelection? textSelection, {
    bool ignoreFocus = false,
    // ignore: experimental_member_use
    bool shouldNotifyListeners = true,
  }) {
    if (data is Delta) {
      final stripped = withoutPdfAnchors(data);
      data = stripped.isEmpty ? '' : stripped;
    }
    final kept = len > 0
        ? pdfAnchorPayloadsIn(document, index, len)
        : const <String>[];
    if (kept.isEmpty) {
      super.replaceText(
        index,
        len,
        data,
        textSelection,
        ignoreFocus: ignoreFocus,
        // ignore: experimental_member_use
        shouldNotifyListeners: shouldNotifyListeners,
      );
      return;
    }
    super.replaceText(
      index,
      len,
      data,
      textSelection,
      ignoreFocus: ignoreFocus,
      // ignore: experimental_member_use
      shouldNotifyListeners: false,
    );
    for (final payload in kept) {
      _appendAnchor(payload);
    }
    if (shouldNotifyListeners) {
      ignoreFocusOnTextChange = ignoreFocus;
      notifyListeners();
      ignoreFocusOnTextChange = false;
    }
  }

  void _appendAnchor(String payload) {
    final last = document.length - 1;
    final text = document.toPlainText();
    var at = last;
    if (at > 0 && text[at - 1] != '\n') {
      document.replace(at, 0, '\n');
      at++;
    }
    document.replace(at, 0, BlockEmbed(NoteEmbedTypes.pdf, payload));
  }
}

/// [delta] without its `pdf` embed inserts.
Delta withoutPdfAnchors(Delta delta) {
  final ops = delta.toList();
  if (!ops.any(
    (op) => op.data is Map && (op.data! as Map).containsKey(NoteEmbedTypes.pdf),
  )) {
    return delta;
  }
  final result = Delta();
  for (final op in ops) {
    final data = op.data;
    if (data is Map && data.containsKey(NoteEmbedTypes.pdf)) continue;
    result.push(op);
  }
  return result;
}

/// Raw payloads of the `pdf` embeds inside `[index, index + len)`.
List<String> pdfAnchorPayloadsIn(Document document, int index, int len) {
  final result = <String>[];
  // Cheap check first: most deletions contain no embed at all.
  if (!document
      .getPlainText(index, len)
      .contains(Embed.kObjectReplacementCharacter)) {
    return result;
  }
  final end = index + len;
  var offset = 0;
  for (final op in document.toDelta().toList()) {
    if (offset >= end) break;
    final opLen = op.length ?? 0;
    final data = op.data;
    if (data is Map && offset >= index && offset < end) {
      final payload = data[NoteEmbedTypes.pdf];
      if (payload is String) result.add(payload);
    }
    offset += opLen;
  }
  return result;
}
