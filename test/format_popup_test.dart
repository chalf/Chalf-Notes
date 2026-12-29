// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/features/editor/text/rich_text_controller.dart';
import 'package:chalf_notes/features/editor/toolbar_bottom/bottom_format_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final popup = find.byKey(const ValueKey('format-popup'));
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<RichTextController> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const ChalfNotesApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byType(FloatingActionButton));
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    editor.focusNode.requestFocus();
    editor.controller.replaceText(
      0,
      0,
      'abc',
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
    await tester.pumpAndSettle();
    return tester
        .widget<BottomFormatBar>(find.byType(BottomFormatBar))
        .controller;
  }

  void checkAnchor(WidgetTester tester, Finder trigger) {
    expect(popup, findsOneWidget);
    final rect = tester.getRect(popup);
    final button = tester.getRect(trigger);
    expect(rect.bottom, lessThan(button.top));
    expect(rect.left, greaterThanOrEqualTo(8));
    expect(
      rect.right,
      lessThanOrEqualTo(
        tester.view.physicalSize.width / tester.view.devicePixelRatio - 8,
      ),
    );
    expect(button.center.dx, inInclusiveRange(rect.left, rect.right));
    expect(rect.top, greaterThanOrEqualTo(0));
  }

  testWidgets('landscape custom color supports cancel and HEX at the caret', (
    tester,
  ) async {
    final rich = await open(tester);
    final q = rich.quillController;
    q.updateSelection(
      const TextSelection.collapsed(offset: 3),
      ChangeSource.local,
    );
    await tester.pumpAndSettle();
    final history = rich.history.undoLength;
    final button = find.byTooltip('Màu chữ');
    final hex = find.byKey(const ValueKey('color-HEX'));
    await tap(tester, button);
    await tap(tester, find.byTooltip('Màu tùy chỉnh'));
    await tester.enterText(hex, 'ffffff');
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 80));
    await tester.pumpAndSettle();
    expect(popup, findsNothing);
    expect(rich.history.undoLength, history);
    expect(rich.formatState.textColorHex, isNull);
    await tap(tester, button);
    await tap(tester, find.byTooltip('Màu tùy chỉnh'));
    await tester.enterText(hex, '0a30fe');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 162);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    checkAnchor(tester, button);
    await tester.ensureVisible(find.text('Áp dụng'));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Áp dụng'));
    expect(rich.formatState.textColorHex, '#0A30FE');
    expect(rich.history.undoLength, history);
    q.replaceText(3, 0, 'z', const TextSelection.collapsed(offset: 4));
    await tester.pumpAndSettle();
    expect(q.document.toDelta().toJson().toString(), contains('#0A30FE'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  for (final target in ['Màu chữ', 'Màu nền chữ']) {
    testWidgets('HEX and RGB update $target and keep the selection', (
      tester,
    ) async {
      final rich = await open(tester);
      final history = rich.history.undoLength;
      await tap(tester, find.byTooltip(target));
      await tap(tester, find.byTooltip('Màu tùy chỉnh'));
      Finder field(String label) => find.byKey(ValueKey('color-$label'));
      String value(String label) =>
          tester.widget<TextField>(field(label)).controller!.text;
      final apply = find.text('Áp dụng');
      await tester.enterText(field('HEX'), '#12fg');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(
        field('HEX'),
        target == 'Màu chữ' ? '#00aAfF' : '00aAfF',
      );
      await tester.pump();
      expect(['R', 'G', 'B'].map(value), ['0', '170', '255']);
      await tester.enterText(field('R'), '256');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(field('R'), '255');
      await tester.enterText(field('G'), '0');
      await tester.enterText(field('B'), '16');
      await tester.pump();
      expect(value('HEX'), '#FF0010');
      expect(rich.history.undoLength, history);
      await tap(tester, apply);
      expect(popup, findsNothing);
      expect(
        target == 'Màu chữ'
            ? rich.formatState.textColorHex
            : rich.formatState.bgColorHex,
        '#FF0010',
      );
      expect(
        rich.quillController.selection,
        const TextSelection(baseOffset: 0, extentOffset: 3),
      );
      expect(rich.history.undoLength, history + 1);
      expect(
        tester.widget<QuillEditor>(find.byType(QuillEditor)).focusNode.hasFocus,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  }

  testWidgets(
    'color menus keep editor focus and selection while switching and paging',
    (tester) async {
      final rich = await open(tester);
      final button = find.byTooltip('Màu chữ');
      await tap(tester, button);
      checkAnchor(tester, button);
      await tester.drag(find.byType(PageView), const Offset(-300, 0));
      await tester.pumpAndSettle();
      await tap(tester, find.bySemanticsLabel('#DB2777'));
      expect(rich.formatState.textColorHex, '#DB2777');
      expect(popup, findsNothing);
      await tap(tester, button);
      await tap(tester, find.byTooltip('Màu nền chữ'));
      checkAnchor(tester, find.byTooltip('Màu nền chữ'));
      await tap(tester, find.byTooltip('Bộ màu'));
      await tap(tester, find.bySemanticsLabel('#FEF08A'));
      expect(rich.formatState.bgColorHex, '#FEF08A');
      expect(
        rich.quillController.selection,
        const TextSelection(baseOffset: 0, extentOffset: 3),
      );
      expect(
        tester.widget<QuillEditor>(find.byType(QuillEditor)).focusNode.hasFocus,
        isTrue,
      );
      await tap(tester, find.byTooltip('Màu nền chữ'));
      await tap(tester, find.text('Không có nền'));
      expect(rich.formatState.bgColorHex, isNull);
      await tap(tester, button);
      await tap(tester, find.byTooltip('Màu tùy chỉnh'));
      expect(find.byType(Slider), findsNWidgets(3));
      await tester.drag(find.byType(Slider).first, const Offset(-60, 0));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Áp dụng'));
      expect(rich.formatState.textColorHex, isNot('#DB2777'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets(
    'popup follows keyboard, closes on toggle, outside touch and Back',
    (tester) async {
      await open(tester);
      final aa = find.text('Aa');
      await tap(tester, aa);
      checkAnchor(tester, aa);
      final before = tester.getRect(popup);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      checkAnchor(tester, aa);
      expect(tester.getRect(popup).bottom, lessThan(before.bottom));
      await tap(tester, aa);
      expect(popup, findsNothing);
      await tap(tester, find.byTooltip('Cỡ chữ'));
      checkAnchor(tester, find.byTooltip('Cỡ chữ'));
      await tester.tapAt(const Offset(45, 110));
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      await tap(tester, aa);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(find.byType(QuillEditor), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets('alignment stays in bounds at the scrolled edge on a phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    final rich = await open(tester);
    final align = find.byTooltip('Căn lề');
    await tester.ensureVisible(align);
    await tester.pumpAndSettle();
    await tap(tester, align);
    checkAnchor(tester, align);
    await tap(tester, find.byTooltip('Căn giữa'));
    expect(rich.formatState.alignment, EditorAlignOption.center);
    expect(popup, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('compact landscape keyboard leaves presets scrollable', (
    tester,
  ) async {
    await open(tester);
    final aa = find.text('Aa');
    await tap(tester, aa);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 162);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    checkAnchor(tester, aa);
    final body = find.text('Nội dung 2');
    await tester.ensureVisible(body);
    await tester.pumpAndSettle();
    await tap(tester, body);
    expect(popup, findsNothing);
    expect(find.text('17'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('open editor in landscape and scroll to the last font size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 162);
    addTearDown(tester.view.reset);
    final rich = await open(tester);
    final size = find.byTooltip('Cỡ chữ');
    await tap(tester, size);
    checkAnchor(tester, size);
    await tester.fling(
      find.descendant(of: popup, matching: find.byType(ListView)),
      const Offset(0, -1100),
      2500,
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('64'));
    expect(rich.formatState.fontSize, 64);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });
}
