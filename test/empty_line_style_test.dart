// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:chalf_notes/features/editor/history/unified_history.dart';
import 'package:chalf_notes/features/editor/pdf/note_quill_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';

/// An empty line types plain text unless the user picked a format for it
/// (or Enter carried the format of the text right before it). Quill would
/// otherwise borrow the format of the nearest text above, across any number
/// of empty lines.
void main() {
  const styled = {'italic': true, 'color': '#1E88E5'};

  // \n\n\n\n Abc(styled) \n\n\n\n Abc(styled) \n
  NoteQuillController build(int caret) {
    final c = NoteQuillController(
      document: Document.fromJson([
        {'insert': '\n\n\n\n'},
        {'insert': 'Abc', 'attributes': styled},
        {'insert': '\n\n\n\n'},
        {'insert': 'Abc', 'attributes': styled},
        {'insert': '\n'},
      ]),
      selection: TextSelection.collapsed(offset: caret),
    );
    addTearDown(c.dispose);
    return c;
  }

  void type(QuillController c, String s) {
    final at = c.selection.start;
    c.replaceText(at, 0, s, TextSelection.collapsed(offset: at + s.length));
  }

  Map<String, dynamic>? attrsOf(QuillController c, String text) => c.document
      .toDelta()
      .toList()
      .firstWhere((op) => op.data == text)
      .attributes;

  Map<String, Attribute> styleAt(QuillController c, int offset) =>
      c.document.collectStyle(offset, 1).attributes;

  test('empty lines above and below formatted text type plain', () {
    for (final caret in [0, 3, 8, 10]) {
      final c = build(caret);
      expect(c.getSelectionStyle().attributes, isEmpty, reason: '$caret');
      type(c, 'Q');
      expect(styleAt(c, caret), isEmpty, reason: '$caret');
      // The next letters follow the first one.
      type(c, 'R');
      expect(c.document.toPlainText().substring(caret, caret + 2), 'QR');
      expect(styleAt(c, caret + 1), isEmpty, reason: '$caret');
    }
  });

  test('a format picked on an empty line is used, without the borrowed '
      'one', () {
    final c = build(10)..formatSelection(Attribute.bold);
    expect(c.getSelectionStyle().attributes.keys, ['bold']);
    type(c, 'Q');
    expect(attrsOf(c, 'Q'), {'bold': true});
  });

  test('Enter right after formatted text keeps its format, across '
      'further Enters on the new empty lines', () {
    final c = build(7);
    c.replaceText(7, 0, '\n', const TextSelection.collapsed(offset: 8));
    expect(c.getSelectionStyle().attributes.keys.toSet(), {'italic', 'color'});
    c.replaceText(8, 0, '\n', const TextSelection.collapsed(offset: 9));
    expect(c.getSelectionStyle().attributes.keys.toSet(), {'italic', 'color'});
    type(c, 'W');
    expect(attrsOf(c, 'W'), styled);
  });

  test('Enter on an empty line far below does not pick up the format', () {
    final c = build(10);
    c.replaceText(10, 0, '\n', const TextSelection.collapsed(offset: 11));
    expect(c.getSelectionStyle().attributes, isEmpty);
    type(c, 'Q');
    expect(styleAt(c, 11), isEmpty);
  });

  for (final notify in [true, false]) {
    test('Enter on an empty line respects shouldNotifyListeners=$notify', () {
      final c = build(10)..formatSelection(Attribute.bold);
      var notifications = 0;
      c.addListener(() {
        notifications++;
        expect(c.ignoreFocusOnTextChange, isTrue);
        expect(c.getSelectionStyle().attributes.keys, ['bold']);
      });
      c.replaceText(
        10,
        0,
        '\n',
        const TextSelection.collapsed(offset: 11),
        ignoreFocus: true,
        // ignore: experimental_member_use
        shouldNotifyListeners: notify,
      );
      expect(notifications, notify ? 1 : 0);
      expect(c.ignoreFocusOnTextChange, isFalse);
      expect(c.selection.extentOffset, 11);
      expect(c.getSelectionStyle().attributes.keys, ['bold']);
    });
  }

  test('typing on an empty line is one undo step and keeps heading/list', () {
    final c = NoteQuillController(
      document: Document.fromJson([
        {'insert': 'Abc', 'attributes': styled},
        {'insert': '\n'},
        {
          'insert': '\n',
          'attributes': {'list': 'bullet'},
        },
      ]),
      selection: const TextSelection.collapsed(offset: 4),
    );
    addTearDown(c.dispose);
    final history = UnifiedHistory(quillController: c);
    addTearDown(history.dispose);
    final before = c.document.toDelta().toJson();
    type(c, 'Q');
    expect(c.document.toDelta().toJson(), [
      {'insert': 'Abc', 'attributes': styled},
      {'insert': '\nQ'},
      {
        'insert': '\n',
        'attributes': {'list': 'bullet'},
      },
    ]);
    expect(c.selection, const TextSelection.collapsed(offset: 5));
    expect(history.undoLength, 1);
    history.undo();
    expect(c.document.toDelta().toJson(), before);
  });

  test('typing inside or at the end of formatted text is unchanged', () {
    final c = build(7);
    type(c, 'd');
    expect(c.document.toPlainText(), startsWith('\n\n\n\nAbcd\n'));
    expect(attrsOf(c, 'Abcd'), styled);
  });

  group('keyboard clipboard suggestion', () {
    NoteQuillController copyAbc() {
      final source = build(4)
        ..updateSelection(
          const TextSelection(baseOffset: 4, extentOffset: 7),
          ChangeSource.local,
        );
      // ignore: experimental_member_use
      expect(source.clipboardSelection(true), isTrue);
      return source;
    }

    testWidgets('inserting exactly the copied text keeps its format',
        (tester) async {
      copyAbc();
      final c = build(10);
      c.replaceText(10, 0, 'Abc', const TextSelection.collapsed(offset: 13));
      expect(styleAt(c, 10).map((k, a) => MapEntry(k, a.value)), styled);
      expect(styleAt(c, 12).map((k, a) => MapEntry(k, a.value)), styled);
      expect(c.selection, const TextSelection.collapsed(offset: 13));
    });

    testWidgets('ordinary typing stays plain', (tester) async {
      copyAbc();
      final c = build(10);
      c.replaceText(10, 0, 'Ab', const TextSelection.collapsed(offset: 12));
      expect(styleAt(c, 10).isEmpty, isTrue);
      expect(styleAt(c, 11).isEmpty, isTrue);
    });
  });
}
