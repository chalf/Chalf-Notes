// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Responsive & Large Font Accessibility (zero RenderFlex overflow)', () {
    final profiles = <(String, Size, double)>[
      ('narrow phone 320x568 @ 2.0x', const Size(320, 568), 2.0),
      ('phone 360x640 @ 2.5x', const Size(360, 640), 2.5),
      ('tablet grid 680x960 @ 2.0x', const Size(680, 960), 2.0),
      ('compact landscape 640x360 @ 1.5x', const Size(640, 360), 1.5),
    ];

    for (final (label, size, scale) in profiles) {
      testWidgets('NoteList + Settings + Editor + Popovers: $label', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.reset();
        });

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
        expect(tester.takeException(), isNull, reason: 'Empty list ($label)');

        // Open Settings sheet and switch theme/language
        await tester.tap(find.byTooltip('Cài đặt'));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Settings sheet ($label)',
        );
        Navigator.of(tester.element(find.text('Cài đặt'))).pop();
        await tester.pumpAndSettle();

        // Seed notes (including one with a pending draft badge & long Vietnamese text)
        final now = DateTime(2026, 12, 29, 14, 0);
        final note = Note(
          id: 'n1',
          title: 'Ghi chú dài cho người lớn tuổi kiểm tra chữ phóng to',
          bodyDeltaJson: jsonEncode([
            {
              'insert':
                  'Nội dung dài nhiều dòng để kiểm tra xem thẻ danh sách và trình soạn thảo có bị tràn khung không.\n',
            },
          ]),
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: 'ghi chu dai',
          createdAt: now,
          updatedAt: now,
        );
        await repo.saveNote(note);
        await repo.saveDraft(
          baseNote: note,
          draft: NoteDraft(
            title: note.title,
            bodyDeltaJson: note.bodyDeltaJson,
            strokes: const <Stroke>[],
            pageWidth: kDefaultPageWidth,
            savedAt: now,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Populated note list ($label)',
        );

        // Open editor (triggers "Đã khôi phục nháp" status pill in AppBar!)
        await tester.tap(find.text(note.title));
        await tester.pumpAndSettle();
        expect(find.byType(QuillEditor), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Editor screen ($label)',
        );

        // Open Aa, Font Size, and Text Color popovers
        await tester.tap(find.text('Aa'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Aa popover ($label)');

        await tester.tap(find.byTooltip('Cỡ chữ'));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Font size popover ($label)',
        );

        await tester.tap(find.byTooltip('Màu chữ'));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Color popover ($label)',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        await tester.runAsync(() => db.close());
      });
    }
  });
}
