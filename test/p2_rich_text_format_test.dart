// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:chalf_notes/features/editor/editor_auto_saver.dart';
import 'package:chalf_notes/features/editor/history/unified_history.dart';
import 'package:chalf_notes/features/editor/text/presets.dart';
import 'package:chalf_notes/features/editor/text/rich_text_controller.dart';
import 'package:chalf_notes/features/editor/toolbar_bottom/bottom_format_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('P2 — RichTextController (Samsung Notes formatting semantics)', () {
    late QuillController quill;
    late UnifiedHistory history;
    late RichTextController rich;

    setUp(() {
      quill = QuillController.basic();
      quill.document.insert(0, 'Hello Việt Nam');
      quill.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      history = UnifiedHistory(quillController: quill);
      rich = RichTextController(quillController: quill, history: history);
    });

    tearDown(() {
      rich.dispose();
      history.dispose();
      quill.dispose();
    });

    test('B / I / U / S each record as 1 undo step and sync cursor state', () {
      quill.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 5),
        ChangeSource.local,
      );

      rich.toggleBold();
      expect(rich.formatState.isBold, isTrue);
      expect(history.undoLength, 1);

      rich.toggleItalic();
      expect(rich.formatState.isItalic, isTrue);
      expect(history.undoLength, 2);

      rich.toggleUnderline();
      expect(rich.formatState.isUnderline, isTrue);
      expect(history.undoLength, 3);

      rich.toggleStrikeThrough();
      expect(rich.formatState.isStrikeThrough, isTrue);
      expect(history.undoLength, 4);

      // Moving cursor to plain text "Việt" resets toolbar state
      quill.updateSelection(
        const TextSelection.collapsed(offset: 8),
        ChangeSource.local,
      );
      expect(rich.formatState.isBold, isFalse);
      expect(rich.formatState.isItalic, isFalse);
      expect(rich.formatState.isUnderline, isFalse);
      expect(rich.formatState.isStrikeThrough, isFalse);

      // Undo reverts strikethrough cleanly
      history.undo();
      quill.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 5),
        ChangeSource.local,
      );
      expect(rich.formatState.isStrikeThrough, isFalse);
      expect(rich.formatState.isUnderline, isTrue);
    });

    test('collapsed selection sets pending typing style for Vietnamese text', () {
      final end = quill.document.length - 1;
      quill.updateSelection(
        TextSelection.collapsed(offset: end),
        ChangeSource.local,
      );

      rich.toggleBold();
      expect(rich.formatState.isBold, isTrue);
      expect(history.undoLength, 0);

      // Type Vietnamese word with diacritics at caret -> inherits pending Bold
      quill.replaceText(
        end,
        0,
        ' trường học',
        TextSelection.collapsed(offset: end + 11),
      );
      quill.updateSelection(
        TextSelection(baseOffset: end + 1, extentOffset: end + 11),
        ChangeSource.local,
      );
      expect(rich.formatState.isBold, isTrue);
    });

    test('BUG-6: toggling Bold off inside H1/H2/H3 works and undoes in 1 step', () {
      for (final preset in [
        ParagraphPreset.h1,
        ParagraphPreset.h2,
        ParagraphPreset.h3,
      ]) {
        quill.updateSelection(
          const TextSelection(baseOffset: 0, extentOffset: 5),
          ChangeSource.local,
        );
        rich.setTextColor('#DC2626');
        rich.applyPreset(preset);
        expect(rich.formatState.preset, preset);
        expect(rich.formatState.isBold, isTrue);
        expect(rich.formatState.fontSize, preset.fontSize);

        // Toggle Bold OFF on "Hello"
        final undoBefore = history.undoLength;
        rich.toggleBold();
        expect(history.undoLength, undoBefore + 1);
        expect(rich.formatState.isBold, isFalse);
        expect(rich.formatState.preset, preset);
        expect(rich.formatState.fontSize, preset.fontSize);
        expect(rich.formatState.textColorHex, '#DC2626');

        // Single undo restores Bold
        history.undo();
        expect(rich.formatState.isBold, isTrue);
      }
    });

    test('BUG-6: empty paragraph with heading preset sets pending bold', () {
      final emptyQuill = QuillController.basic();
      final emptyHistory = UnifiedHistory(quillController: emptyQuill);
      final emptyRich = RichTextController(
        quillController: emptyQuill,
        history: emptyHistory,
      );

      emptyRich.applyPreset(ParagraphPreset.h2);
      expect(emptyRich.formatState.preset, ParagraphPreset.h2);
      expect(emptyRich.formatState.isBold, isTrue);

      emptyQuill.replaceText(
        0,
        0,
        'Tiêu đề',
        const TextSelection.collapsed(offset: 7),
      );
      emptyQuill.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        ChangeSource.local,
      );
      expect(emptyRich.formatState.isBold, isTrue);

      emptyRich.dispose();
      emptyHistory.dispose();
      emptyQuill.dispose();
    });

    test('BUG-7: multi-paragraph indent/outdent preserves relative levels', () {
      final q = QuillController.basic();
      q.document.insert(0, 'A\nB');
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      // Put paragraph B (offset 2) at indent level 2; A stays at 0
      q.updateSelection(
        const TextSelection.collapsed(offset: 2),
        ChangeSource.local,
      );
      r.indent();
      r.indent();
      expect(r.formatState.indentLevel, 2);

      // Select across both A (0) and B (2)
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3),
        ChangeSource.local,
      );
      // Mixed indents (0 and 2): both indent and outdent must be enabled!
      expect(r.formatState.canIndent, isTrue);
      expect(r.formatState.canOutdent, isTrue);

      final undoBefore = h.undoLength;
      r.indent();
      expect(h.undoLength, undoBefore + 1);

      // Verify A is now 1 and B is now 3
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 1);
      q.updateSelection(
        const TextSelection.collapsed(offset: 2),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 3);

      // Single undo restores A=0 and B=2
      h.undo();
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 0);
      q.updateSelection(
        const TextSelection.collapsed(offset: 2),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 2);

      // Clamping at boundaries: A=0, B=16 -> indent only moves A to 1, B stays 16
      for (var i = 0; i < 14; i++) {
        r.indent();
      }
      expect(r.formatState.indentLevel, 16);
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3),
        ChangeSource.local,
      );
      expect(r.formatState.canIndent, isTrue);
      r.indent();
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 1);
      q.updateSelection(
        const TextSelection.collapsed(offset: 2),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 16);

      r.dispose();
      h.dispose();
      q.dispose();
    });

    test('BUG-10: setting font size on mixed-preset selection updates all', () {
      final q = QuillController.basic();
      q.document.insert(0, 'Heading\nBody');
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      // Line 1 = H2 (19), Line 2 = Body 1 (15)
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      r.applyPreset(ParagraphPreset.h2);

      // Select both lines and set font size to 15
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 12),
        ChangeSource.local,
      );
      final undoBefore = h.undoLength;
      r.setFontSize(15);
      expect(h.undoLength, undoBefore + 1);

      // Line 1 must now render at 15 (not fall back to 19!) while staying H2
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        ChangeSource.local,
      );
      expect(r.formatState.preset, ParagraphPreset.h2);
      expect(r.formatState.fontSize, 15);

      // Line 2 is also 15 and stays Body 1
      q.updateSelection(
        const TextSelection(baseOffset: 8, extentOffset: 12),
        ChangeSource.local,
      );
      expect(r.formatState.preset, ParagraphPreset.body1);
      expect(r.formatState.fontSize, 15);

      // Single undo restores H2 to 19
      h.undo();
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        ChangeSource.local,
      );
      expect(r.formatState.fontSize, 19);

      r.dispose();
      h.dispose();
      q.dispose();
    });

    test('selection ending at column 0 of next line excludes trailing line', () {
      final q = QuillController.basic();
      q.document.insert(0, 'Line1\nLine2');
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      // Selection [0..6) ends right after '\n' at start of Line2
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 6),
        ChangeSource.local,
      );
      r.indent();

      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 1);

      q.updateSelection(
        const TextSelection.collapsed(offset: 6),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 0);

      r.dispose();
      h.dispose();
      q.dispose();
    });

    test('lists and alignment work as expected', () {
      rich.toggleList(EditorListType.checklist);
      expect(rich.formatState.listType, EditorListType.checklist);
      rich.toggleList(EditorListType.ordered);
      expect(rich.formatState.listType, EditorListType.ordered);
      rich.toggleList(EditorListType.bullet);
      expect(rich.formatState.listType, EditorListType.bullet);
      rich.toggleList(EditorListType.bullet);
      expect(rich.formatState.listType, EditorListType.none);

      rich.setAlignment(EditorAlignOption.center);
      expect(rich.formatState.alignment, EditorAlignOption.center);
      rich.setAlignment(EditorAlignOption.right);
      expect(rich.formatState.alignment, EditorAlignOption.right);
      rich.setAlignment(EditorAlignOption.justify);
      expect(rich.formatState.alignment, EditorAlignOption.justify);
      rich.setAlignment(EditorAlignOption.left);
      expect(rich.formatState.alignment, EditorAlignOption.left);
    });
  });

  group('BUG-8, PERF-1, PERF-2 — UnifiedHistory correctness & efficiency', () {
    test('BUG-8: does not merge typing at different positions within 400ms', () {
      var now = DateTime(2026, 12, 29, 10, 0, 0);
      final q = QuillController.basic();
      q.document.insert(0, 'abc\ndef');
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      final h = UnifiedHistory(quillController: q, clock: () => now);

      // Type 'X' at start of line 1
      q.replaceText(0, 0, 'X', const TextSelection.collapsed(offset: 1));
      expect(q.document.toPlainText(), 'Xabc\ndef\n');
      expect(h.undoLength, 1);

      // Move caret to after 'd' on line 2 (offset 6) within 100ms
      now = now.add(const Duration(milliseconds: 100));
      q.updateSelection(
        const TextSelection.collapsed(offset: 6),
        ChangeSource.local,
      );
      // Type 'Y' after 'd'
      q.replaceText(6, 0, 'Y', const TextSelection.collapsed(offset: 7));
      expect(q.document.toPlainText(), 'Xabc\ndYef\n');
      expect(h.undoLength, 2);

      // Undo #1 removes only 'Y'
      h.undo();
      expect(q.document.toPlainText(), 'Xabc\ndef\n');

      // Undo #2 removes 'X'
      h.undo();
      expect(q.document.toPlainText(), 'abc\ndef\n');

      h.dispose();
      q.dispose();
    });

    test('continuous Vietnamese IME composing merges within 400ms', () {
      var now = DateTime(2026, 12, 29, 10, 0, 0);
      final q = QuillController.basic();
      final h = UnifiedHistory(quillController: q, clock: () => now);

      // Simulate Telex typing: t -> tr -> tru -> trư -> trươ -> trường
      q.replaceText(0, 0, 't', const TextSelection.collapsed(offset: 1));
      now = now.add(const Duration(milliseconds: 80));
      q.replaceText(1, 0, 'r', const TextSelection.collapsed(offset: 2));
      now = now.add(const Duration(milliseconds: 80));
      q.replaceText(2, 0, 'u', const TextSelection.collapsed(offset: 3));
      now = now.add(const Duration(milliseconds: 80));
      // IME replaces 'u' with 'ư'
      q.replaceText(2, 1, 'ư', const TextSelection.collapsed(offset: 3));
      now = now.add(const Duration(milliseconds: 80));
      q.replaceText(2, 1, 'ường', const TextSelection.collapsed(offset: 6));

      expect(q.document.toPlainText(), 'trường\n');
      expect(h.undoLength, 1);

      h.undo();
      expect(q.document.toPlainText(), '\n');

      h.dispose();
      q.dispose();
    });

    test('Undo -> Redo -> new edit clears old redo branch & interleaves ink', () {
      final q = QuillController.basic();
      final h = UnifiedHistory(quillController: q);

      q.replaceText(0, 0, 'Một', const TextSelection.collapsed(offset: 3));
      h.commitStroke(
        const Stroke(
          id: 's1',
          colorArgb: 0xFF2563EB,
          points: [StrokePoint(x: 1, y: 1), StrokePoint(x: 20, y: 20)],
        ),
      );
      q.replaceText(3, 0, ' Hai', const TextSelection.collapsed(offset: 7));
      expect(h.undoTags, ['T', 'I', 'T']);

      h.undo();
      h.undo();
      expect(q.document.toPlainText(), 'Một\n');
      expect(h.strokes, isEmpty);
      expect(h.redoTags, ['T', 'I']);

      h.redo();
      expect(h.strokes.length, 1);
      expect(h.redoTags, ['T']);

      // New edit discards remaining redo branch
      q.replaceText(3, 0, ' Ba', const TextSelection.collapsed(offset: 6));
      expect(h.canRedo, isFalse);
      expect(q.document.toPlainText(), 'Một Ba\n');

      h.dispose();
      q.dispose();
    });

    test('PERF-2: cursor moves on large doc do not fire onDocumentMutated', () {
      final q = QuillController.basic();
      final bigText = List.generate(200, (i) => 'Dòng $i: Chalf Notes Việt Nam').join('\n');
      q.document.insert(0, bigText);

      var mutationCount = 0;
      final h = UnifiedHistory(
        quillController: q,
        onDocumentMutated: () => mutationCount++,
      );

      final sw = Stopwatch()..start();
      for (var i = 0; i < 500; i++) {
        final offset = (i * 11) % (q.document.length - 1);
        q.updateSelection(
          TextSelection.collapsed(offset: offset),
          ChangeSource.local,
        );
      }
      sw.stop();

      expect(mutationCount, 0);
      expect(h.undoLength, 0);

      // Local edit + local undo on large doc
      q.replaceText(10, 0, 'Z', const TextSelection.collapsed(offset: 11));
      expect(mutationCount, 1);
      h.undo();
      expect(mutationCount, 2);
      expect(q.document.toPlainText().length, bigText.length + 1);

      h.dispose();
      q.dispose();
    });

    test('BUG-11: rapid insert+delete within 400ms drops empty undo step', () {
      var now = DateTime(2026, 12, 29, 11, 0, 0);
      final q = QuillController.basic();
      final h = UnifiedHistory(quillController: q, clock: () => now);

      // Empty doc: insert 'X' then delete 'X' within 400ms -> no empty step
      q.replaceText(0, 0, 'X', const TextSelection.collapsed(offset: 1));
      expect(h.undoLength, 1);
      now = now.add(const Duration(milliseconds: 100));
      q.replaceText(0, 1, '', const TextSelection.collapsed(offset: 0));
      expect(q.document.toPlainText(), '\n');
      expect(h.canUndo, isFalse);
      expect(h.undoLength, 0);

      // With a prior step: prior step remains intact and undoable
      now = now.add(const Duration(milliseconds: 600));
      q.replaceText(0, 0, 'Base', const TextSelection.collapsed(offset: 4));
      expect(h.undoLength, 1);

      now = now.add(const Duration(milliseconds: 600));
      q.replaceText(4, 0, 'X', const TextSelection.collapsed(offset: 5));
      expect(h.undoLength, 2);
      now = now.add(const Duration(milliseconds: 100));
      q.replaceText(4, 1, '', const TextSelection.collapsed(offset: 4));
      expect(q.document.toPlainText(), 'Base\n');
      expect(h.undoLength, 1);

      // Undo reverts 'Base' cleanly with no assertion error
      h.undo();
      expect(q.document.toPlainText(), '\n');
      expect(h.canUndo, isFalse);

      h.dispose();
      q.dispose();
    });

    test('BUG-12: Undo/Redo on empty heading preserves pending bold style', () {
      final q = QuillController.basic();
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      // Empty line -> H2 -> Undo -> Redo -> type 'X' must be bold & 19
      r.applyPreset(ParagraphPreset.h2);
      expect(r.formatState.preset, ParagraphPreset.h2);
      expect(r.formatState.fontSize, 19);
      expect(r.formatState.isBold, isTrue);

      h.undo();
      expect(r.formatState.preset, ParagraphPreset.body1);
      expect(r.formatState.isBold, isFalse);

      h.redo();
      expect(r.formatState.preset, ParagraphPreset.h2);
      expect(r.formatState.fontSize, 19);
      expect(r.formatState.isBold, isTrue);

      q.replaceText(0, 0, 'X', const TextSelection.collapsed(offset: 1));
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 1),
        ChangeSource.local,
      );
      expect(r.formatState.isBold, isTrue);

      // Related case: H1 -> type 'A' -> Undo 'A' -> type 'B' -> 'B' stays bold
      final q2 = QuillController.basic();
      final h2 = UnifiedHistory(quillController: q2);
      final r2 = RichTextController(quillController: q2, history: h2);
      r2.applyPreset(ParagraphPreset.h1);
      q2.replaceText(0, 0, 'A', const TextSelection.collapsed(offset: 1));
      h2.undo();
      expect(r2.formatState.isBold, isTrue);
      q2.replaceText(0, 0, 'B', const TextSelection.collapsed(offset: 1));
      q2.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 1),
        ChangeSource.local,
      );
      expect(r2.formatState.isBold, isTrue);

      r2.dispose();
      h2.dispose();
      q2.dispose();
      r.dispose();
      h.dispose();
      q.dispose();
    });

    test('BUG-13: mixed presets with same effective size display that size', () {
      final q = QuillController.basic();
      q.document.insert(0, 'abc\ndef');
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      // Line 1 = Body 2 (17), Line 2 = Body 1 (15)
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      r.applyPreset(ParagraphPreset.body2);

      // Select both -> mixed (17 vs 15) => fontSize == null
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        ChangeSource.local,
      );
      expect(r.formatState.fontSize, isNull);

      // Set size 17 across both -> Line 1 inherits 17, Line 2 gets inline 17
      // Toolbar must report 17 (NOT 15!)
      r.setFontSize(17);
      expect(r.formatState.fontSize, 17);

      // H2 (19) + Body 1 (15) -> set size 19 -> toolbar reports 19
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      r.applyPreset(ParagraphPreset.h2);
      q.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        ChangeSource.local,
      );
      r.setFontSize(19);
      expect(r.formatState.fontSize, 19);

      r.dispose();
      h.dispose();
      q.dispose();
    });

    test('PERF-3: 800-paragraph indent uses 1 Delta compose and 1 undo step', () {
      final q = QuillController.basic();
      final text = List.generate(800, (_) => 'abc').join('\n');
      q.document.insert(0, text);
      final h = UnifiedHistory(quillController: q);
      final r = RichTextController(quillController: q, history: h);

      q.updateSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
        ChangeSource.local,
      );

      final sw = Stopwatch()..start();
      r.indent();
      sw.stop();

      expect(h.undoLength, 1);
      expect(sw.elapsedMilliseconds, lessThan(500));

      // Verify first and last paragraphs both indented to 1
      q.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 1);
      q.updateSelection(
        TextSelection.collapsed(offset: text.length),
        ChangeSource.local,
      );
      expect(r.formatState.indentLevel, 1);

      r.dispose();
      h.dispose();
      q.dispose();
    });
  });

  group('P2 UI — BottomFormatBar, BUG-9 shortcuts, and save/reopen', () {
    testWidgets('BUG-9: Ctrl+Z, Ctrl+Y, Ctrl+B/I route through UnifiedHistory', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      final db = AppDatabase(NativeDatabase.memory());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      // Focus QuillEditor and insert text via its controller
      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      final quill = editor.controller;
      editor.focusNode.requestFocus();
      await tester.pumpAndSettle();

      quill.replaceText(0, 0, 'abc', const TextSelection.collapsed(offset: 3));
      await tester.pump();
      quill.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3),
        ChangeSource.local,
      );
      await tester.pump();

      // Ctrl+B then Ctrl+I via hardware keyboard
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.bold.key),
        isTrue,
      );
      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.italic.key),
        isTrue,
      );

      // Ctrl+Z undoes Italic (keeps Bold)
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.italic.key),
        isFalse,
      );
      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.bold.key),
        isTrue,
      );

      // Ctrl+Y redoes Italic
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.italic.key),
        isTrue,
      );

      // Interleave with AppBar Undo
      await tester.tap(find.byTooltip('Hoàn tác'));
      await tester.pump();
      expect(
        quill.getSelectionStyle().attributes.containsKey(Attribute.italic.key),
        isFalse,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.runAsync(() => db.close());
    });

    testWidgets('save and reopen preserves rich formatting', (tester) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      final db = AppDatabase(NativeDatabase.memory());
      final repo = NoteRepository(db);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      expect(find.byType(BottomFormatBar), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'Rich Note');
      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      editor.controller.replaceText(
        0,
        0,
        'Tiêu đề màu đỏ',
        const TextSelection(baseOffset: 0, extentOffset: 14),
      );
      await tester.pumpAndSettle();

      // Apply Tiêu đề 2 then change font size to 24
      await tester.tap(find.text('Aa'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tiêu đề 2'));
      await tester.pumpAndSettle();
      expect(find.text('19'), findsOneWidget);

      await tester.tap(find.text('19'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('24'));
      await tester.pumpAndSettle();
      expect(find.text('24'), findsOneWidget);

      // Go back to save officially
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();

      final savedNotes = await repo.getAllNotes();
      expect(savedNotes.length, 1);
      final delta = jsonDecode(savedNotes.first.bodyDeltaJson) as List;
      expect(NoteJsonCodec.encodeNote(savedNotes.first), contains('24'));
      expect(delta.toString(), contains('header: 2'));

      // Reopen note and verify persisted formatting is restored
      await tester.tap(find.text('Rich Note'));
      await tester.pumpAndSettle();
      final reopened = tester.widget<QuillEditor>(find.byType(QuillEditor));
      reopened.controller.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 14),
        ChangeSource.local,
      );
      await tester.pumpAndSettle();
      expect(find.text('24'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.runAsync(() => db.close());
    });

    testWidgets('BUG-14: tapping Delete or Back with popup open only closes popup', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      final db = AppDatabase(NativeDatabase.memory());
      final repo = NoteRepository(db);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Create & save a note
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Protected Note');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();
      expect(find.text('Protected Note'), findsOneWidget);

      // Reopen note & open Aa popover
      await tester.tap(find.text('Protected Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aa'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('format-popup')), findsOneWidget);

      // Tap Delete on AppBar while popup is open -> must ONLY close popup
      await tester.tap(find.byTooltip('Xóa ghi chú'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('format-popup')), findsNothing);
      expect(find.byType(QuillEditor), findsOneWidget);
      expect((await repo.getAllNotes()).length, 1);

      // Open Aa popover again & tap Back on AppBar -> must ONLY close popup
      await tester.tap(find.text('Aa'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('format-popup')), findsOneWidget);
      await tester.tap(find.byTooltip('Quay lại'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('format-popup')), findsNothing);
      expect(find.byType(QuillEditor), findsOneWidget);

      // Now intentionally tap Delete (no popup) -> pops & shows Undo snackbar
      await tester.tap(find.byTooltip('Xóa ghi chú'));
      await tester.pumpAndSettle();
      expect(find.byType(QuillEditor), findsNothing);
      expect(await repo.getAllNotes(), isEmpty);
      await tester.tap(find.text('Hoàn tác'));
      await tester.pumpAndSettle();
      expect((await repo.getAllNotes()).length, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.runAsync(() => db.close());
    });

    testWidgets(
      'BUG-15: undo after deleting from editor preserves unsaved title, body & bold',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
        final db = AppDatabase(NativeDatabase.memory());
        final repo = NoteRepository(db);

        final baseTime = DateTime(2026, 12, 29, 9, 0);
        Future<void> seed(String id) async {
          await repo.saveNote(
            Note(
              id: id,
              title: 'old',
              bodyDeltaJson: jsonEncode([
                {'insert': 'abc\n'},
              ]),
              strokes: const <Stroke>[],
              pageWidth: kDefaultPageWidth,
              plainFolded: 'old abc',
              createdAt: baseTime,
              updatedAt: baseTime,
            ),
          );
        }

        await seed('n-title');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const ChalfNotesApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Case A: Edit title immediately (no 10s wait), delete, Undo, reopen
        await tester.tap(find.text('old'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'latest');
        await tester.pump();
        await tester.tap(find.byTooltip('Xóa ghi chú'));
        await tester.pumpAndSettle();
        expect(await repo.getNoteById('n-title'), isNull);

        await tester.tap(find.text('Hoàn tác'));
        await tester.pumpAndSettle();
        final restoredA = await repo.getNoteById('n-title');
        expect(restoredA, isNotNull);
        expect(restoredA!.updatedAt, baseTime);
        expect(restoredA.title, 'old');
        expect(restoredA.draftJson, isNotNull);

        await tester.tap(find.text('old'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField).first).controller!.text,
          'latest',
        );

        // Case B: Save draft after 11s, edit further to 'after-draft', delete immediately, Undo
        await tester.pump(const Duration(seconds: 11));
        await tester.enterText(find.byType(TextField).first, 'after-draft');
        await tester.pump();
        await tester.tap(find.byTooltip('Xóa ghi chú'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Hoàn tác'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('old'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField).first).controller!.text,
          'after-draft',
        );

        // Case C: Edit body & apply Bold, delete immediately, Undo, reopen
        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.replaceText(
          0,
          3,
          'latest body',
          const TextSelection(baseOffset: 0, extentOffset: 11),
        );
        await tester.pump();
        await tester.tap(find.byTooltip('In đậm'));
        await tester.pump();
        await tester.tap(find.byTooltip('Xóa ghi chú'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Hoàn tác'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('old'));
        await tester.pumpAndSettle();
        final reopened = tester.widget<QuillEditor>(find.byType(QuillEditor));
        expect(reopened.controller.document.toPlainText(), 'latest body\n');
        reopened.controller.updateSelection(
          const TextSelection(baseOffset: 0, extentOffset: 11),
          ChangeSource.local,
        );
        expect(
          reopened.controller
              .getSelectionStyle()
              .attributes
              .containsKey(Attribute.bold.key),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );

    test(
      'BUG-16: in-flight saveDraft/saveOfficial cannot resurrect a deleted note',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        for (final blockOfficial in [false, true]) {
          final repo = _BlockingNoteRepository(
            db,
            blockDraft: !blockOfficial,
            blockOfficial: blockOfficial,
          );
          final id = blockOfficial ? 'bug16-official' : 'bug16-draft';
          final baseTime = DateTime(2026, 12, 29, 9, 0);
          await repo.saveNoteDirect(
            Note(
              id: id,
              title: 'Original',
              bodyDeltaJson: kEmptyDeltaJson,
              strokes: const <Stroke>[],
              pageWidth: kDefaultPageWidth,
              plainFolded: 'original',
              createdAt: baseTime,
              updatedAt: baseTime,
            ),
          );

          var currentTitle = 'Updated';
          final saver = EditorAutoSaver(
            repository: repo,
            isNewNote: false,
            buildSnapshot: (now) => Note(
              id: id,
              title: currentTitle,
              bodyDeltaJson: kEmptyDeltaJson,
              strokes: const <Stroke>[],
              pageWidth: kDefaultPageWidth,
              plainFolded: currentTitle.toLowerCase(),
              createdAt: baseTime,
              updatedAt: now,
            ),
          );

          saver.markDirty();
          final inFlightSave = blockOfficial
              ? saver.saveOfficial()
              : saver.saveDraft();
          await repo.entered.future;

          // Edit further and trigger delete while save is still blocked
          currentTitle = 'Latest before delete';
          saver.markDirty();
          final deleteFuture = saver.deleteNote(id);

          // Unblock the in-flight save; delete must finish AFTER it
          repo.release.complete();
          await inFlightSave;
          final undoNote = await deleteFuture;

          // Without Undo: DB must have 0 rows (never resurrected!)
          expect(await repo.getNoteById(id), isNull);
          expect(undoNote, isNotNull);

          // With Undo: restoring puts back 1 row with the latest content
          await repo.restoreNote(undoNote!);
          final restored = await repo.getNoteById(id);
          expect(restored, isNotNull);
          final restoredDraft = NoteJsonCodec.tryDecodeDraft(
            restored!.draftJson,
          );
          expect(restoredDraft?.title, 'Latest before delete');

          saver.dispose();
        }
      },
    );

    testWidgets(
      'BUG-17: failed delete (read or delete error) restores saving & retry',
      (tester) async {
        for (final failOnRead in [false, true]) {
          SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
          final db = AppDatabase(NativeDatabase.memory());
          final repo = _FailingDeleteRepository(db);
          final baseTime = DateTime(2026, 12, 29, 9, 0);
          final id = failOnRead ? 'bug17-read' : 'bug17-del';

          await repo.saveNote(
            Note(
              id: id,
              title: 'old',
              bodyDeltaJson: jsonEncode([
                {'insert': 'abc\n'},
              ]),
              strokes: const <Stroke>[],
              pageWidth: kDefaultPageWidth,
              plainFolded: 'old abc',
              createdAt: baseTime,
              updatedAt: baseTime,
            ),
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                noteRepositoryProvider.overrideWithValue(repo),
              ],
              child: const ChalfNotesApp(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('old'));
          await tester.pumpAndSettle();

          await tester.enterText(find.byType(TextField).first, 'before');
          await tester.pump();

          // Inject error on delete (either during pre-delete read or deleteNote)
          repo.failRead = failOnRead;
          repo.failDelete = !failOnRead;

          await tester.tap(find.byTooltip('Xóa ghi chú'));
          await tester.pumpAndSettle();

          // Editor remains open and shows error SnackBar
          expect(find.byType(QuillEditor), findsOneWidget);
          expect(
            find.text('Không thể xóa ghi chú. Vui lòng thử lại.'),
            findsOneWidget,
          );

          // Subsequent edits, 10s draft, and Back official save still work!
          repo.failRead = false;
          repo.failDelete = false;
          await tester.enterText(find.byType(TextField).first, 'after');
          await tester.pump(const Duration(seconds: 11));
          final drafted = await repo.getNoteById(id);
          expect(NoteJsonCodec.tryDecodeDraft(drafted?.draftJson)?.title, 'after');

          await tester.tap(find.byTooltip('Quay lại'));
          await tester.pumpAndSettle();
          final saved = await repo.getNoteById(id);
          expect(saved?.title, 'after');
          expect(saved?.draftJson, isNull);

          // Reopen and retry Delete -> succeeds cleanly
          await tester.tap(find.text('after'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Xóa ghi chú'));
          await tester.pumpAndSettle();
          expect(await repo.getNoteById(id), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(Duration.zero);
          await tester.runAsync(() => db.close());
        }
      },
    );

    testWidgets(
      'BUG-18: Back and input are blocked while delete waits for in-flight save',
      (tester) async {
        for (final useSystemBack in [false, true]) {
          SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
          final db = AppDatabase(NativeDatabase.memory());
          final repo = _BlockingNoteRepository(
            db,
            blockDraft: true,
            blockOfficial: false,
          );
          final baseTime = DateTime(2026, 12, 29, 9, 0);
          final id = useSystemBack ? 'bug18-sys' : 'bug18-appbar';

          await repo.saveNoteDirect(
            Note(
              id: id,
              title: 'old',
              bodyDeltaJson: kEmptyDeltaJson,
              strokes: const <Stroke>[],
              pageWidth: kDefaultPageWidth,
              plainFolded: 'old',
              createdAt: baseTime,
              updatedAt: baseTime,
            ),
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                noteRepositoryProvider.overrideWithValue(repo),
              ],
              child: const ChalfNotesApp(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('old'));
          await tester.pumpAndSettle();

          await tester.enterText(find.byType(TextField).first, 'pending');
          await tester.pump();

          // Trigger 10s draft save and wait until it blocks in repo.saveDraft
          await tester.pump(const Duration(seconds: 11));
          expect(repo.entered.isCompleted, isTrue);

          // Tap Delete while saveDraft is blocked
          await tester.tap(find.byTooltip('Xóa ghi chú'));
          await tester.pump();

          // Input is locked and editor stays open
          expect(
            tester.widget<TextField>(find.byType(TextField).first).enabled,
            isFalse,
          );
          expect(find.byType(QuillEditor), findsOneWidget);

          // Attempt Back (AppBar Back or system Back) while deleting -> must NOT pop
          if (useSystemBack) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.tap(
              find.byTooltip('Quay lại'),
              warnIfMissed: false,
            );
          }
          await tester.pump();
          expect(find.byType(QuillEditor), findsOneWidget);

          // Release the blocked saveDraft -> delete finishes & pops with Undo SnackBar
          repo.release.complete();
          await tester.pumpAndSettle();

          expect(find.byType(QuillEditor), findsNothing);
          expect(await repo.getNoteById(id), isNull);
          expect(find.text('Hoàn tác'), findsOneWidget);

          // Undo restores 1 row containing 'pending'
          await tester.tap(find.text('Hoàn tác'));
          await tester.pumpAndSettle();
          final restored = await repo.getNoteById(id);
          expect(restored, isNotNull);
          expect(
            NoteJsonCodec.tryDecodeDraft(restored!.draftJson)?.title,
            'pending',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(Duration.zero);
          await tester.runAsync(() => db.close());
        }
      },
    );
  });
}

class _FailingDeleteRepository extends NoteRepository {
  _FailingDeleteRepository(super.db);

  bool failRead = false;
  bool failDelete = false;

  @override
  Future<Note?> getNoteById(String id) async {
    if (failRead) {
      throw StateError('Simulated read failure before delete');
    }
    return super.getNoteById(id);
  }

  @override
  Future<int> deleteNote(String id) async {
    if (failDelete) {
      throw StateError('Simulated delete failure');
    }
    return super.deleteNote(id);
  }
}

class _BlockingNoteRepository extends NoteRepository {
  _BlockingNoteRepository(
    super.db, {
    required this.blockDraft,
    required this.blockOfficial,
  });

  final bool blockDraft;
  final bool blockOfficial;
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();

  Future<bool> saveNoteDirect(Note note) => super.saveNote(note);

  @override
  Future<bool> saveDraft({
    required Note baseNote,
    required NoteDraft draft,
  }) async {
    if (blockDraft && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.saveDraft(baseNote: baseNote, draft: draft);
  }

  @override
  Future<bool> saveNote(Note note) async {
    if (blockOfficial && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.saveNote(note);
  }
}
