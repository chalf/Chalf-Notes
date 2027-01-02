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

  /// Pitch of one blank body line, supplied by the editor. Backspace on the
  /// line right after an invisible `gap` shrinks the gap by this much, like
  /// deleting one blank line, instead of joining the caret line to the gap
  /// (BUG-111).
  double Function()? gapLinePitch;

  /// Runs a content change plus the caret fix that follows it as a single
  /// history step (the editor passes `UnifiedHistory.runTextGroup`).
  void Function(void Function() edit)? runAsOneEdit;

  /// The caret never rests on the line of an invisible `gap`: that line is as
  /// tall as the gap, so a caret there would be thousands of pixels high
  /// (BUG-113). Arrow keys, Shift+arrows and taps that land on a gap line
  /// move on past it in the direction of travel. Only the selection changes,
  /// never the content.
  @override
  void updateSelection(TextSelection textSelection, ChangeSource source) {
    super.updateSelection(_skipGapLines(textSelection), source);
  }

  TextSelection _skipGapLines(TextSelection next) {
    if (!next.isValid) return next;
    final previous = selection;
    final extent = _offOfGapLine(
      next.extentOffset,
      movingUp: next.extentOffset < previous.extentOffset,
    );
    // Keep the incoming selection object whenever nothing has to move: at a
    // soft line wrap the same offset is two visual positions told apart only
    // by affinity (upstream = end of the upper line), so rebuilding the
    // selection would jump the caret to the next line (BUG-114).
    if (next.isCollapsed) {
      if (extent == next.extentOffset) return next;
      // The new spot is the start or end of a hard line next to an invisible
      // line, never a wrap point, so the default affinity is right.
      return TextSelection.collapsed(offset: extent);
    }
    final base = _offOfGapLine(
      next.baseOffset,
      movingUp: next.baseOffset < previous.baseOffset,
    );
    if (extent == next.extentOffset && base == next.baseOffset) return next;
    return next.copyWith(
      baseOffset: base,
      extentOffset: extent,
      affinity: extent == next.extentOffset
          ? next.affinity
          : TextAffinity.downstream,
    );
  }

  /// Start offset of the invisible line that [offset] sits on, or null. Such
  /// a line is `[gap or pdf anchor embed]\n`, so the caret positions on it
  /// are `g` and `g + 1`. A gap line is as tall as the gap; a PDF anchor line
  /// is 0 px tall, so a caret there would not be visible either.
  int? _gapLineAt(int offset) {
    for (final g in <int>[offset, offset - 1]) {
      if (g < 0 || g >= document.length - 1) continue;
      final leaf = document.querySegmentLeafNode(g).leaf;
      if (leaf is Embed &&
          (leaf.value.type == NoteEmbedTypes.gap ||
              leaf.value.type == NoteEmbedTypes.pdf) &&
          leaf.documentOffset == g) {
        return g;
      }
    }
    return null;
  }

  int _offOfGapLine(int offset, {required bool movingUp}) {
    var current = offset;
    var up = movingUp;
    var turned = false;
    final last = document.length - 1;
    // Consecutive invisible lines (BUG-110 gap chunks, one anchor per PDF
    // file) are skipped together, however many there are (BUG-121). The
    // loop ends: every step moves strictly in the current direction (g is
    // `current` or `current - 1`, so `g - 1 < current < g + 2`), the
    // direction turns at most once, and offsets are bounded by the document.
    while (true) {
      final g = _gapLineAt(current);
      if (g == null) return current;
      // Up: end of the line above. Down: start of the line below.
      var next = up ? g - 1 : g + 2;
      if (next < 0 || next > last) {
        // No visible line that way (invisible lines at the start or the end
        // of the document, BUG-121): turn back to the nearest visible line
        // on the other side. A document with only invisible lines has none,
        // so the caret stays where it was.
        if (turned) return offset;
        turned = true;
        up = !up;
        next = up ? g - 1 : g + 2;
        if (next < 0 || next > last) return offset;
      }
      current = next;
    }
  }

  // Keep the complete selection together across editor lifetimes. Quill
  // stores the final paragraph style on the (usually unselected) newline.
  static ({String text, Delta content, Map<String, dynamic> paragraph})?
      _copiedText;

  @override
  bool clipboardSelection(bool copy) {
    final range = selection;
    if (!range.isValid || range.isCollapsed || (!copy && readOnly)) {
      return false;
    }
    // Capture before a cut removes the source paragraph.
    final text = document.toPlainText();
    final end = text.indexOf('\n', range.end - 1);
    final attributes = end < 0
        ? null
        : document.toDelta().slice(end, end + 1).first.attributes;
    // ignore: experimental_member_use
    if (!super.clipboardSelection(copy)) return false;
    _copiedText = pasteDelta.toList().every((op) => op.data is String)
        ? (
            text: pastePlainText,
            content: pasteDelta,
            paragraph: attributes ?? const {},
          )
        : null;
    return true;
  }

  bool get hasCopiedText => _copiedText != null;

  /// An empty line has no text of its own, so its inline format is only what
  /// the user picked for it (the toggled style, which Quill also fills when
  /// Enter splits a formatted line). Quill instead borrows the inline format
  /// of the nearest text above, across any number of empty lines: after
  /// formatting one word, every empty line below it would type in that
  /// format while the lines above it type plain. Samsung Notes types plain
  /// there.
  @override
  Style getSelectionStyle() {
    final range = selection;
    if (!range.isValid ||
        !range.isCollapsed ||
        !_isEmptyLineAt(range.start)) {
      return super.getSelectionStyle();
    }
    final own = document.collectStyle(range.start, 0);
    return own
        .removeAll(own.values.where((a) => a.isInline).toSet())
        .mergeAll(toggledStyle);
  }

  /// Whether [index] is the only caret position of an empty text line.
  bool _isEmptyLineAt(int index) {
    if (index < 0 || index >= document.length) return false;
    final res = document.queryChild(index);
    final node = res.node;
    return node is Line && res.offset == 0 && node.length == 1;
  }

  /// Typing or Enter on an empty line, without Quill's borrowed format (see
  /// [getSelectionStyle]). One notification, so it stays one history step.
  void _typeOnEmptyLine(
    int index,
    String data,
    TextSelection? textSelection, {
    required bool ignoreFocus,
    required bool shouldNotifyListeners,
  }) {
    final picked = Style.attr({
      for (final a in toggledStyle.values)
        if (a.isInline) a.key: a,
    });
    super.replaceText(
      index,
      0,
      data,
      textSelection,
      ignoreFocus: ignoreFocus,
      // ignore: experimental_member_use
      shouldNotifyListeners: false,
    );
    if (data == '\n') {
      // Quill refills the toggled style from the text above the new line.
      // Restore silently so only the notification below observes the edit.
      toggledStyle = picked;
    } else {
      final got = document.collectStyle(index, data.length);
      final borrowed = <String, dynamic>{
        for (final a in got.values)
          if (a.isInline && !picked.containsKey(a.key)) a.key: null,
      };
      if (borrowed.isNotEmpty) {
        document.compose(
          Delta()
            ..retain(index)
            ..retain(data.length, borrowed),
          ChangeSource.local,
        );
      }
    }
    if (shouldNotifyListeners) {
      ignoreFocusOnTextChange = ignoreFocus;
      notifyListeners();
      ignoreFocusOnTextChange = false;
    }
  }

  /// Called for an explicit Paste and for a keyboard clipboard suggestion
  /// that inserts exactly the copied text (see [replaceText]).
  bool pasteCopiedText(String? clipboardText) {
    final clip = _copiedText;
    if (clip == null || readOnly || !selection.isValid) return false;
    if (clipboardText == null ||
        clipboardText.replaceAll('\r\n', '\n') != clip.text) {
      return false;
    }
    final copied = clip.content;
    final paragraph = clip.paragraph;
    final index = selection.start;
    final end = selection.end;
    final len = end - index;
    final text = document.toPlainText();
    // Keep the normal embed protection path for selections spanning attachments.
    if (len > 0 &&
        text
            .substring(index, end)
            .contains(Embed.kObjectReplacementCharacter)) {
      return false;
    }
    final change = (Delta()..retain(index)).concat(copied)..delete(len);
    final last = copied.last.data! as String;
    if (!last.endsWith('\n')) {
      final newline = text.indexOf('\n', end);
      if (newline < 0) return false;
      // A body fragment pasted into a heading should not demote existing
      // text. An explicit copied heading applies to the whole target line.
      final replacesLine =
          (index == 0 || text[index - 1] == '\n') && end == newline;
      if (paragraph.isNotEmpty || replacesLine || clip.text.contains('\n')) {
        final current = document.toDelta().slice(newline, newline + 1).first;
        final diff = Delta.diffAttributes(current.attributes, paragraph);
        if (diff != null) {
          change
            ..retain(newline - end)
            ..retain(1, diff);
        }
      }
    }
    // One edit also prevents pending inline styles at the destination from
    // overriding the first character of the pasted text.
    _composeWithCaret(change, index + clip.text.length);
    return true;
  }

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
    // A keyboard clipboard suggestion (e.g. Gboard's chip) commits the copied
    // text through the IME as a plain insertion over the selection. Treat it
    // like Paste. Single characters are left alone so normal typing never
    // matches a one-letter copy.
    if (data is String &&
        data.length >= 2 &&
        _copiedText != null &&
        selection.isValid &&
        index == selection.start &&
        len == selection.end - selection.start &&
        pasteCopiedText(data)) {
      return;
    }
    if (len == 0 &&
        data is String &&
        (data == '\n' || (data.isNotEmpty && !data.contains('\n'))) &&
        _isEmptyLineAt(index)) {
      _typeOnEmptyLine(
        index,
        data,
        textSelection,
        ignoreFocus: ignoreFocus,
        shouldNotifyListeners: shouldNotifyListeners,
      );
      return;
    }
    if (_deleteLineBreakAsSeen(index, len, data)) return;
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

  /// Backspace at the start of a line, or Delete at the end of one, removes
  /// one line break. Between two visible lines there may be invisible lines
  /// (PDF anchors, 0 px tall) and the visible neighbour may be a `gap`, many
  /// lines tall. Deleting the raw character would join text onto an anchor
  /// line (caret drawn in the wrong place, BUG-115) or drop a whole gap in
  /// one key press (BUG-116). Instead the key acts on what the user sees:
  /// - the neighbour is a gap: it loses one line pitch, or disappears with
  ///   its line when it is about one line tall (BUG-111);
  /// - the neighbour is text: the two visible lines are joined and the
  ///   anchor lines move below the joined line. Anchors carry their own
  ///   `top`, so where they sit in the Delta does not move the PDF;
  /// - there is no visible neighbour: nothing happens.
  /// Returns false when the plain edit is already right.
  bool _deleteLineBreakAsSeen(int index, int len, Object? data) {
    if (len != 1 || index < 0 || index >= document.length - 1) return false;
    if (data != null && !(data is String && data.isEmpty)) return false;
    final old = selection;
    if (!old.isCollapsed) return false;
    final text = document.toPlainText();
    if (old.baseOffset == index) {
      // The caret ends a visible line: a line break, or an anchor that an
      // older version left at the end of a text line, then the break.
      if (text[index] == '\n' || _isTrailingAnchor(text, index)) {
        return _forwardDeleteLineBreak(text, index);
      }
      return false;
    }
    if (old.baseOffset == index + 1 && text[index] == '\n') {
      return _backspaceLineBreak(text, index);
    }
    return false;
  }

  /// An anchor alone on its line: `\n[pdf]\n` (or at the very start).
  bool _isAnchorLine(String text, int at) =>
      _embedTypeAt(at) == NoteEmbedTypes.pdf &&
      at + 1 < text.length &&
      text[at + 1] == '\n' &&
      (at == 0 || text[at - 1] == '\n');

  /// An anchor after text on the same line, `Intro[pdf]\n`. Versions before
  /// the BUG-115 fix could save this shape; it is still valid and must not
  /// lose text (BUG-117).
  bool _isTrailingAnchor(String text, int at) =>
      _embedTypeAt(at) == NoteEmbedTypes.pdf &&
      at > 0 &&
      text[at - 1] != '\n' &&
      at + 1 < text.length &&
      text[at + 1] == '\n';

  /// Delete with the caret at [index], the visible end of a line.
  bool _forwardDeleteLineBreak(String text, int index) {
    var next = text[index] == '\n' ? index + 1 : index + 2;
    while (next < document.length - 1 && _isAnchorLine(text, next)) {
      next += 2;
    }
    if (next >= document.length - 1) {
      // Only anchor lines (or nothing) follow: nothing visible to delete.
      return next != index + 1;
    }
    if (_embedTypeAt(next) == NoteEmbedTypes.gap) {
      return _shrinkGap(next, keptCaret: index, removedCaret: index);
    }
    if (next == index + 1) return false;
    _joinAcrossAnchors(text, index, next);
    return true;
  }

  /// Backspace with the caret at [index] + 1, the start of a visible line.
  bool _backspaceLineBreak(String text, int index) {
    // [end] is where the visible line above ends: its line break, or the
    // anchor an older version left at the end of it.
    var end = index;
    while (end >= 1 && _isAnchorLine(text, end - 1)) {
      end -= 2;
    }
    if (end < 0) return true; // Only anchor lines above: nothing to delete.
    if (end >= 1 && _isTrailingAnchor(text, end - 1)) {
      end -= 1;
    } else if (end >= 1 && _embedTypeAt(end - 1) == NoteEmbedTypes.gap) {
      return _shrinkGap(
        end - 1,
        keptCaret: index + 1,
        removedCaret: index - 1,
      );
    }
    if (end == index) return false;
    _joinAcrossAnchors(text, end, index + 1);
    return true;
  }

  /// Type of the embed that starts at [offset], or null.
  String? _embedTypeAt(int offset) {
    if (offset < 0 || offset >= document.length - 1) return null;
    final leaf = document.querySegmentLeafNode(offset).leaf;
    if (leaf is Embed && leaf.documentOffset == offset) return leaf.value.type;
    return null;
  }

  /// The gap at [at] loses one line pitch, or goes away with its line break.
  bool _shrinkGap(
    int at, {
    required int keptCaret,
    required int removedCaret,
  }) {
    final leaf = document.querySegmentLeafNode(at).leaf;
    if (leaf is! Embed) return false;
    final gap = GapEmbedData.tryFromPayload(leaf.value.data);
    if (gap == null) return false;
    final pitch = gapLinePitch?.call() ?? 0;
    final remaining = gap.height - pitch;
    final shrink = pitch > 0 && remaining >= pitch / 2;
    final delta = Delta()..retain(at);
    if (shrink) {
      delta
        ..delete(1)
        ..insert(<String, dynamic>{
          NoteEmbedTypes.gap: GapEmbedData(remaining).toJsonString(),
        });
    } else {
      delta.delete(2);
    }
    _composeWithCaret(delta, shrink ? keptCaret : removedCaret);
    return true;
  }

  /// Joins the visible line ending at [end] with the one starting at
  /// [start]. Everything in between is line breaks and PDF anchors; the
  /// anchors move, each on its own line, below the joined line. No text is
  /// in that range, so none can be lost.
  void _joinAcrossAnchors(String text, int end, int start) {
    final full = document.toDelta();
    final anchors = <Object>[
      for (final op in full.slice(end, start).toList())
        if (op.data is Map) op.data!,
    ];
    final lineEnd = text.indexOf('\n', start);
    final lineFormat = full.slice(lineEnd, lineEnd + 1).first.attributes;
    final delta = Delta()
      ..retain(end)
      ..delete(start - end)
      ..retain(lineEnd - start);
    if (anchors.isEmpty) {
      _composeWithCaret(delta, end);
      return;
    }
    // The joined line may be the last one, and nothing can be inserted after
    // the document's final line break. So a new break with the joined
    // line's format ends the joined line, the anchor lines follow, and the
    // old break of that line now ends the last anchor line, unformatted.
    delta.insert('\n', lineFormat);
    for (var i = 0; i < anchors.length; i++) {
      delta.insert(anchors[i]);
      if (i < anchors.length - 1) delta.insert('\n');
    }
    delta.retain(
      1,
      lineFormat == null || lineFormat.isEmpty
          ? null
          : {for (final key in lineFormat.keys) key: null},
    );
    _composeWithCaret(delta, end);
  }

  /// `QuillController.compose` ignores the selection it is given and maps the
  /// old one through the change instead, which can leave the caret right
  /// after a moved anchor, on a 0 px line (BUG-118). Put it where it belongs.
  /// Both steps run as one history edit, so Undo/Redo record the final
  /// caret, not the one `compose` reported in between (BUG-120).
  void _composeWithCaret(Delta delta, int caret) {
    final target = TextSelection.collapsed(offset: caret);
    void edit() {
      compose(delta, target, ChangeSource.local);
      if (selection != target) {
        super.updateSelection(target, ChangeSource.local);
      }
    }

    final group = runAsOneEdit;
    if (group == null) {
      edit();
    } else {
      group(edit);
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

/// [document] with every `pdf` anchor alone on its own line.
///
/// Versions before the BUG-115 fix could save an anchor on the same line as
/// text (`Intro[pdf]\n`). There the caret position right after the text is
/// also the position right before the anchor, so caret and key handling that
/// treat anchor lines as invisible got it wrong (BUG-119). Such an anchor
/// moves to its own line just below; the text line keeps its format and the
/// anchor keeps its `top`, so nothing moves on screen. Returns [document]
/// itself when there is nothing to fix. The result is a fresh document with
/// no history, so opening a note this way is not an edit.
Document withPdfAnchorsOnOwnLines(Document document) {
  var delta = document.toDelta();
  final anchors = <int>[];
  var offset = 0;
  for (final op in delta.toList()) {
    final data = op.data;
    if (data is Map && data.containsKey(NoteEmbedTypes.pdf)) {
      anchors.add(offset);
    }
    offset += op.length ?? 0;
  }
  if (anchors.isEmpty) return document;
  var text = document.toPlainText();
  var changed = false;
  // From the last anchor back, so earlier offsets stay valid.
  for (final at in anchors.reversed) {
    final alone =
        (at == 0 || text[at - 1] == '\n') &&
        at + 1 < text.length &&
        text[at + 1] == '\n';
    if (alone) continue;
    final anchor = delta.slice(at, at + 1).first.data!;
    final lineEnd = text.indexOf('\n', at);
    final lineFormat = delta.slice(lineEnd, lineEnd + 1).first.attributes;
    // Nothing can be inserted after the final line break, so a new break
    // with the line's format ends the text line, and the old break now ends
    // the anchor line, unformatted.
    final change = Delta()
      ..retain(at)
      ..delete(1)
      ..retain(lineEnd - at - 1)
      ..insert('\n', lineFormat)
      ..insert(anchor)
      ..retain(
        1,
        lineFormat == null || lineFormat.isEmpty
            ? null
            : {for (final key in lineFormat.keys) key: null},
      );
    delta = delta.compose(change);
    text = Document.fromDelta(delta).toPlainText();
    changed = true;
  }
  return changed ? Document.fromDelta(delta) : document;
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
