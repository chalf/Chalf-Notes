// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/features/editor/history/unified_history.dart';
import 'package:chalf_notes/features/editor/text/presets.dart';
import 'package:chalf_notes/features/editor/text/rich_text_controller.dart';
import 'package:chalf_notes/features/editor/text/tap_to_type.dart';
import 'package:chalf_notes/features/editor/toolbar_bottom/bottom_format_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show BoxParentData;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('P3 — TapToTypeHelper unit tests', () {
    test('computeLineCount follows floor((tapY - lastBottom) / lineH) + 1', () {
      expect(
        TapToTypeHelper.computeLineCount(
          tapY: 100,
          lastBottom: 100,
          lineHeight: 24,
        ),
        0,
      );
      expect(
        TapToTypeHelper.computeLineCount(
          tapY: 80,
          lastBottom: 100,
          lineHeight: 24,
        ),
        0,
      );
      expect(
        TapToTypeHelper.computeLineCount(
          tapY: 101,
          lastBottom: 100,
          lineHeight: 24,
        ),
        1,
      );
      expect(
        TapToTypeHelper.computeLineCount(
          tapY: 100 + 24 * 3.5,
          lastBottom: 100,
          lineHeight: 24,
        ),
        4,
      );
      expect(
        TapToTypeHelper.computeLineCount(
          tapY: 99999,
          lastBottom: 100,
          lineHeight: 24,
        ),
        TapToTypeHelper.maxLinesPerTap,
      );
    });

    test('insertBlankLines inserts N newlines as 1 undo step', () {
      final q = QuillController.basic();
      q.document.insert(0, 'Hello');
      final h = UnifiedHistory(quillController: q);

      TapToTypeHelper.insertBlankLines(controller: q, history: h, lineCount: 5);

      expect(q.document.toPlainText(), 'Hello\n\n\n\n\n\n');
      expect(q.selection, const TextSelection.collapsed(offset: 10));
      expect(h.undoLength, 1);

      // Single Undo removes all 5 newlines
      h.undo();
      expect(q.document.toPlainText(), 'Hello\n');
      expect(h.canUndo, isFalse);

      // Single Redo restores all 5 newlines
      h.redo();
      expect(q.document.toPlainText(), 'Hello\n\n\n\n\n\n');

      h.dispose();
      q.dispose();
    });

    test(
      'insertBlankLines strips list/indent/align on new lines while preserving previous line',
      () {
        for (final listType in [
          EditorListType.bullet,
          EditorListType.ordered,
          EditorListType.checklist,
        ]) {
          final q = QuillController.basic();
          q.document.insert(0, 'Item 1');
          final h = UnifiedHistory(quillController: q);
          final r = RichTextController(quillController: q, history: h);

          q.updateSelection(
            const TextSelection.collapsed(offset: 0),
            ChangeSource.local,
          );
          r.toggleList(listType);
          r.indent();
          r.setAlignment(EditorAlignOption.center);

          final undoBefore = h.undoLength;
          TapToTypeHelper.insertBlankLines(
            controller: q,
            history: h,
            lineCount: 3,
          );

          // Exactly 1 undo step added
          expect(h.undoLength, undoBefore + 1);
          expect(q.document.toPlainText(), 'Item 1\n\n\n\n');
          expect(q.selection, const TextSelection.collapsed(offset: 9));

          // New line at caret is clean at left margin (no list, no indent, left align)
          expect(r.formatState.listType, EditorListType.none);
          expect(r.formatState.indentLevel, 0);
          expect(r.formatState.alignment, EditorAlignOption.left);

          // Original line "Item 1" keeps its list, indent, and alignment!
          q.updateSelection(
            const TextSelection.collapsed(offset: 0),
            ChangeSource.local,
          );
          expect(r.formatState.listType, listType);
          expect(r.formatState.indentLevel, 1);
          expect(r.formatState.alignment, EditorAlignOption.center);

          // Single Undo restores original 1-line formatted list
          h.undo();
          expect(q.document.toPlainText(), 'Item 1\n');
          q.updateSelection(
            const TextSelection.collapsed(offset: 0),
            ChangeSource.local,
          );
          expect(r.formatState.listType, listType);
          expect(r.formatState.indentLevel, 1);
          expect(r.formatState.alignment, EditorAlignOption.center);

          r.dispose();
          h.dispose();
          q.dispose();
        }
      },
    );
  });

  group('P3 UI — Tap-to-type inside EditorScreen', () {
    testWidgets(
      'tapping empty space below inserts newlines (1 undo step), tapping inside text does not',
      (tester) async {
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

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        editor.controller.replaceText(
          0,
          0,
          'First line',
          const TextSelection.collapsed(offset: 10),
        );
        await tester.pumpAndSettle();

        // Tap well below the first line inside the empty editor area
        final editorRect = tester.getRect(find.byType(QuillEditor));
        await tester.tapAt(Offset(editorRect.left + 120, editorRect.top + 320));
        await tester.pumpAndSettle();

        final afterTap = editor.controller.document.toPlainText();
        final insertedCount = afterTap.length - 'First line\n'.length;
        expect(insertedCount, greaterThan(0));
        expect(afterTap, 'First line\n${'\n' * insertedCount}');
        expect(editor.focusNode.hasFocus, isTrue);

        // Single tap on AppBar Undo removes ALL inserted blank lines
        await tester.tap(find.byTooltip('Hoàn tác'));
        await tester.pumpAndSettle();
        expect(editor.controller.document.toPlainText(), 'First line\n');

        // Tapping inside existing text bounds does NOT insert newlines
        final freshRect = tester.getRect(find.byType(QuillEditor));
        await tester.tapAt(Offset(freshRect.left + 20, freshRect.top + 10));
        await tester.pumpAndSettle();
        expect(editor.controller.document.toPlainText(), 'First line\n');

        // Opening Aa popover and tapping empty space ONLY closes popover
        await tester.tap(find.text('Aa'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('format-popup')), findsOneWidget);
        await tester.tapAt(Offset(editorRect.left + 120, editorRect.top + 320));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('format-popup')), findsNothing);
        expect(editor.controller.document.toPlainText(), 'First line\n');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );

    testWidgets(
      'BUG-19: caret lands on the tapped line at y=90, 180, 260 (empty, text, H1, bullet)',
      (tester) async {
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

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final editorKey = editor.config.editorKey!;

        Future<void> verifyTapY(double localY) async {
          final renderEditor = editorKey.currentState!.renderEditor;
          final globalPos = renderEditor.localToGlobal(Offset(130, localY));
          await tester.tapAt(globalPos);
          await tester.pumpAndSettle();

          final lastOffset = editor.controller.document.length - 1;
          expect(
            editor.controller.selection,
            TextSelection.collapsed(offset: lastOffset),
          );
          final caretRect = editorKey.currentState!.renderEditor
              .getLocalRectForCaret(TextPosition(offset: lastOffset));
          // Body 1 paragraph box spans [caretRect.top - 4, caretRect.bottom + 4]
          expect(
            localY,
            inInclusiveRange(caretRect.top - 4.5, caretRect.bottom + 4.5),
            reason:
                'Tap at localY=$localY should land inside caret box '
                '[${caretRect.top - 4}, ${caretRect.bottom + 4}]',
          );
        }

        // Empty note at y = 90, 180, 260
        for (final y in [90.0, 180.0, 260.0]) {
          await verifyTapY(y);
          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          expect(editor.controller.document.toPlainText(), '\n');
        }

        // Plain text 'abc' at y = 130 and y = 155
        editor.controller.replaceText(
          0,
          0,
          'abc',
          const TextSelection.collapsed(offset: 3),
        );
        await tester.pumpAndSettle();
        for (final y in [130.0, 155.0]) {
          await verifyTapY(y);
          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          expect(editor.controller.document.toPlainText(), 'abc\n');
        }

        // H1 heading at y = 200
        final rich = tester
            .widget<BottomFormatBar>(find.byType(BottomFormatBar))
            .controller;
        rich.applyPreset(ParagraphPreset.h1);
        await tester.pumpAndSettle();
        await verifyTapY(200.0);
        await tester.tap(find.byTooltip('Hoàn tác'));
        await tester.pumpAndSettle();

        // Bullet list at y = 200
        rich.toggleList(EditorListType.bullet);
        await tester.pumpAndSettle();
        await verifyTapY(200.0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );

    testWidgets(
      'BUG-20: Redo after tap-to-type restores caret at end so typing does not overwrite text',
      (tester) async {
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

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final editorKey = editor.config.editorKey!;

        editor.controller.replaceText(
          0,
          0,
          'abc',
          const TextSelection.collapsed(offset: 3),
        );
        await tester.pumpAndSettle();

        final preTapSelections = <TextSelection>[
          const TextSelection.collapsed(offset: 0),
          const TextSelection.collapsed(offset: 1),
          const TextSelection(baseOffset: 0, extentOffset: 3),
          const TextSelection(baseOffset: 3, extentOffset: 0),
        ];

        for (final sel in preTapSelections) {
          editor.controller.updateSelection(sel, ChangeSource.local);
          await tester.pump();

          final renderEditor = editorKey.currentState!.renderEditor;
          await tester.tapAt(renderEditor.localToGlobal(const Offset(130, 155)));
          await tester.pumpAndSettle();

          final textAfterTap = editor.controller.document.toPlainText();
          final endOffset = editor.controller.document.length - 1;
          expect(
            editor.controller.selection,
            TextSelection.collapsed(offset: endOffset),
          );

          // Repeat Undo -> Redo twice
          for (var round = 0; round < 2; round++) {
            await tester.tap(find.byTooltip('Hoàn tác'));
            await tester.pumpAndSettle();
            expect(editor.controller.document.toPlainText(), 'abc\n');
            expect(editor.controller.selection, sel);

            await tester.tap(find.byTooltip('Làm lại'));
            await tester.pumpAndSettle();
            expect(editor.controller.document.toPlainText(), textAfterTap);
            expect(
              editor.controller.selection,
              TextSelection.collapsed(offset: endOffset),
            );
          }

          // Typing 'X' at the restored selection appends at the end, never overwriting 'abc'
          final curSel = editor.controller.selection;
          editor.controller.replaceText(
            curSel.start,
            curSel.end - curSel.start,
            'X',
            TextSelection.collapsed(offset: curSel.start + 1),
          );
          await tester.pump();
          expect(editor.controller.document.toPlainText(), startsWith('abc\n'));
          expect(editor.controller.document.toPlainText(), endsWith('X\n'));

          // Undo 'X' and undo tap-to-type to reset for next selection case
          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          expect(editor.controller.document.toPlainText(), 'abc\n');
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );

    testWidgets(
      'BUG-21: tapping inside 64pt text line does not insert newlines; tapping below does',
      (tester) async {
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

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final editorKey = editor.config.editorKey!;
        final rich = tester
            .widget<BottomFormatBar>(find.byType(BottomFormatBar))
            .controller;

        editor.controller.replaceText(
          0,
          0,
          'abc',
          const TextSelection(baseOffset: 0, extentOffset: 3),
        );
        rich.setFontSize(64);
        editor.controller.updateSelection(
          const TextSelection.collapsed(offset: 1),
          ChangeSource.local,
        );
        await tester.pumpAndSettle();

        final undoBefore = rich.history.undoLength;
        final renderEditor = editorKey.currentState!.renderEditor;
        final lastChild = renderEditor.lastChild!;
        final lastBottom =
            (lastChild.parentData as BoxParentData).offset.dy +
            lastChild.size.height;

        // Tap at y=95 (inside the 64pt line box, even though caret bottom is ~86)
        await tester.tapAt(renderEditor.localToGlobal(const Offset(120, 95)));
        await tester.pumpAndSettle();

        expect(editor.controller.document.toPlainText(), 'abc\n');
        expect(rich.history.undoLength, undoBefore);

        // Wait past double-tap timeout, then tap just below the 64pt line box
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tapAt(
          renderEditor.localToGlobal(Offset(120, lastBottom + 10)),
        );
        await tester.pumpAndSettle();
        expect(editor.controller.document.toPlainText(), 'abc\n\n');
        expect(rich.history.undoLength, undoBefore + 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );

    testWidgets(
      'BUG-22: wrapped placeholder on empty doc matches 1-char doc at textScale 2.0 & narrow width',
      (tester) async {
        // Test 1: 800x1200 viewport at textScale 2.0 (placeholder wraps to 2 lines)
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(800, 1200);
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.reset();
        });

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

        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        final editorKey = editor.config.editorKey!;

        // Confirm placeholder actually wrapped (> single-line pitch of 56)
        final emptyLastChild = editorKey.currentState!.renderEditor.lastChild!;
        expect(emptyLastChild.size.height, greaterThan(56.0));

        // Tap y = 90, 155, 260 on empty doc and record inserted line counts
        final emptyCounts = <double, int>{};
        for (final y in [90.0, 155.0, 260.0]) {
          final renderEditor = editorKey.currentState!.renderEditor;
          await tester.tapAt(renderEditor.localToGlobal(Offset(120, y)));
          await tester.pumpAndSettle();

          final inserted = editor.controller.document.length - 1;
          emptyCounts[y] = inserted;
          final caretRect = editorKey.currentState!.renderEditor
              .getLocalRectForCaret(TextPosition(offset: inserted));
          expect(
            y,
            inInclusiveRange(caretRect.top - 4.5, caretRect.bottom + 4.5),
            reason: 'Empty doc at scale 2.0, tap y=$y',
          );

          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 500));
        }

        // Compare against a 1-char 'a' doc at the exact same scale & y values
        editor.controller.replaceText(
          0,
          0,
          'a',
          const TextSelection.collapsed(offset: 1),
        );
        await tester.pumpAndSettle();
        for (final y in [90.0, 155.0, 260.0]) {
          final renderEditor = editorKey.currentState!.renderEditor;
          await tester.tapAt(renderEditor.localToGlobal(Offset(120, y)));
          await tester.pumpAndSettle();

          final inserted = editor.controller.document.length - 2;
          expect(inserted, emptyCounts[y]);

          await tester.tap(find.byTooltip('Hoàn tác'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 500));
        }

        // Control: real blank lines ("\n\n\n") are NOT treated as empty doc
        editor.controller.replaceText(
          0,
          1,
          '\n\n',
          const TextSelection.collapsed(offset: 2),
        );
        await tester.pumpAndSettle();
        final renderEditor = editorKey.currentState!.renderEditor;
        // y=90 is inside the 2nd real blank line (56..112) -> must insert 0
        await tester.tapAt(renderEditor.localToGlobal(const Offset(120, 90)));
        await tester.pumpAndSettle();
        expect(editor.controller.document.toPlainText(), '\n\n\n');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      },
    );
  });
}
