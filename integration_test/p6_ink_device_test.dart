// SPDX-License-Identifier: GPL-3.0-or-later
//
// P6 handwriting on a device: finger drawing, eraser, save/reopen, and frame
// timings while drawing and while scrolling a page with many strokes.
import 'dart:math' as math;
import 'dart:ui';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:chalf_notes/features/editor/ink/ink_layer.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Collects engine frame timings between [start] and [stop].
class _Frames {
  final List<FrameTiming> _timings = <FrameTiming>[];

  void _on(List<FrameTiming> t) => _timings.addAll(t);

  void start() {
    _timings.clear();
    SchedulerBinding.instance.addTimingsCallback(_on);
  }

  String stop(String label) {
    SchedulerBinding.instance.removeTimingsCallback(_on);
    if (_timings.isEmpty) return '$label: no frames';
    double ms(Duration d) => d.inMicroseconds / 1000;
    final build = _timings.map((t) => ms(t.buildDuration)).toList()..sort();
    final raster = _timings.map((t) => ms(t.rasterDuration)).toList()..sort();
    double p(List<double> v, double q) =>
        v[math.min(v.length - 1, (v.length * q).floor())];
    final over = _timings
        .where((t) => ms(t.totalSpan) > 16.7)
        .length;
    return '$label: ${_timings.length} frames, '
        'build p50 ${p(build, .5).toStringAsFixed(2)} '
        'p90 ${p(build, .9).toStringAsFixed(2)} '
        'max ${build.last.toStringAsFixed(2)} ms; '
        'raster p50 ${p(raster, .5).toStringAsFixed(2)} '
        'p90 ${p(raster, .9).toStringAsFixed(2)} '
        'max ${raster.last.toStringAsFixed(2)} ms; '
        '>16.7ms: $over';
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late NoteRepository repo;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = NoteRepository(db);
  });
  tearDown(() => db.close());

  Widget buildApp() => ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      noteRepositoryProvider.overrideWithValue(repo),
    ],
    child: const ChalfNotesApp(),
  );

  List<Stroke> strokesOnPage(WidgetTester tester) => tester
      .widgetList<InkStrokesLayer>(find.byType(InkStrokesLayer))
      .first
      .strokes
      .toList();

  Future<void> scribble(
    WidgetTester tester,
    Offset origin,
    Offset start, {
    double width = 180,
    int samples = 40,
    Duration frame = const Duration(milliseconds: 8),
  }) async {
    final g = await tester.startGesture(origin + start);
    for (var i = 1; i <= samples; i++) {
      final f = i / samples;
      await g.moveTo(
        origin +
            start +
            Offset(f * width, math.sin(f * math.pi * 3) * 18),
      );
      await tester.pump(frame);
    }
    await g.up();
    await tester.pump(const Duration(milliseconds: 16));
  }

  testWidgets('P6R1 switch to text during erase then draft', (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ink_tool_pen')));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byKey(const Key('ink_input_layer')));
    await scribble(tester, origin, const Offset(30, 60));
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester), hasLength(1));
    await tester.tap(find.byKey(const Key('ink_tool_eraser')));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(
      origin + const Offset(30, 60),
      pointer: 71,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ink_tool_text')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ink_input_layer')), findsNothing);
    await g.up();
    await tester.pump();
    final error = tester.takeException();
    final hidden = tester
        .widgetList<InkStrokesLayer>(find.byType(InkStrokesLayer))
        .first
        .hidden
        .value
        .length;
    await tester.enterText(find.byType(TextField).first, 'P6R1');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    final notes = await repo.getAllNotes();
    final draft = notes.firstOrNull?.draftJson;
    debugPrint(
      'P6R1 error=$error hidden=$hidden rows=${notes.length} draft=${draft?.length}',
    );
    expect(error, isNull);
    expect(hidden, 0);
    expect(draft, contains('P6R1'));
  });

  testWidgets('draw, erase, undo, save and reopen', (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Ink test');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('ink_tool_pen')));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byKey(const Key('ink_input_layer')));
    await scribble(tester, origin, const Offset(30, 60));
    await scribble(tester, origin, const Offset(30, 160));
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester), hasLength(2));

    await tester.tap(find.byKey(const Key('ink_tool_eraser')));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(origin + const Offset(60, 20));
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(origin + Offset(60, 20 + i * 8.0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester), hasLength(1));

    await tester.tap(find.byTooltip('Undo').evaluate().isNotEmpty
        ? find.byTooltip('Undo')
        : find.byTooltip('Hoàn tác'));
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester), hasLength(2));

    await tester.pageBack();
    await tester.pumpAndSettle();
    final saved = await repo.getAllNotes();
    expect(saved, hasLength(1));
    expect(saved.single.strokes, hasLength(2));
    expect(saved.single.pageWidth, isNot(kDefaultPageWidth));

    await tester.tap(find.text('Ink test'));
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester), hasLength(2));
  });

  testWidgets('frame timings: drawing 100 strokes on an empty note', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ink_tool_pen')));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byKey(const Key('ink_input_layer')));
    final frames = _Frames()..start();
    for (var s = 0; s < 100; s++) {
      await scribble(
        tester,
        origin,
        Offset(20, 40 + (s % 10) * 40.0),
        width: 200,
        samples: 30,
        // Frames back to back make raster time include the wait for the
        // next display buffer; space them so it measures drawing only.
        frame: const Duration(milliseconds: 33),
      );
    }
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('P6PERF ${frames.stop('draw 100 strokes on empty note')}');
    expect(strokesOnPage(tester).length, 100);
  });

  testWidgets('frame timings: scrolling 1000 strokes, drawing 100 over them', (
    tester,
  ) async {
    // A long note that already holds 1000 strokes.
    final now = DateTime(2027);
    final rnd = math.Random(7);
    final strokes = <Stroke>[
      for (var s = 0; s < 1000; s++)
        Stroke(
          id: 's$s',
          tool: const <String>['fountain', 'pen', 'pencil', 'brush',
              'calligraphy', 'highlighter'][s % 6],
          colorArgb: 0xFF151515,
          sizeLevel: 20,
          points: <StrokePoint>[
            for (var i = 0; i < 40; i++)
              StrokePoint(
                x: 20 + (s % 5) * 60 + i * 2.0,
                y: 30 + s * 6 + math.sin(i / 4) * 10 + rnd.nextDouble(),
                pressure: 0,
                timestampMs: i * 8,
              ),
          ],
        ),
    ];
    await repo.saveNote(
      Note(
        id: 'ink',
        title: 'Ink',
        bodyDeltaJson: kEmptyDeltaJson,
        strokes: strokes,
        pageWidth: 392,
        plainFolded: 'ink',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ink'));
    await tester.pumpAndSettle();
    expect(strokesOnPage(tester).length, 1000);

    final frames = _Frames()..start();
    final page = find.byType(SingleChildScrollView).last;
    for (var i = 0; i < 6; i++) {
      await tester.fling(page, const Offset(0, -600), 2500);
      await tester.pumpAndSettle();
    }
    for (var i = 0; i < 6; i++) {
      await tester.fling(page, const Offset(0, 600), 2500);
      await tester.pumpAndSettle();
    }
    // ignore: avoid_print
    print('P6PERF ${frames.stop('scroll 1000 strokes')}');

    await tester.tap(find.byKey(const Key('ink_tool_pen')));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byKey(const Key('ink_input_layer')));
    frames.start();
    for (var s = 0; s < 100; s++) {
      await scribble(
        tester,
        origin,
        Offset(20, 40 + (s % 10) * 40.0),
        width: 200,
        samples: 30,
        // Frames back to back make raster time include the wait for the
        // next display buffer; space them so it measures drawing only.
        frame: const Duration(milliseconds: 33),
      );
    }
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('P6PERF ${frames.stop('draw 100 strokes over 1000')}');
    expect(strokesOnPage(tester).length, 1100);
  });
}
