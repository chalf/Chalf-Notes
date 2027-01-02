// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;
import 'dart:ui';

import 'package:chalf_notes/app/app.dart';
import 'package:chalf_notes/data/database/app_database.dart';
import 'package:chalf_notes/data/note_json_codec.dart';
import 'package:chalf_notes/data/note_repository.dart';
import 'package:chalf_notes/data/providers.dart';
import 'package:chalf_notes/domain/note.dart';
import 'package:chalf_notes/domain/pen.dart';
import 'package:chalf_notes/domain/stroke.dart';
import 'package:chalf_notes/features/editor/editor_auto_saver.dart';
import 'package:chalf_notes/features/editor/history/unified_history.dart';
import 'package:chalf_notes/features/editor/ink/ink_layer.dart';
import 'package:chalf_notes/features/editor/ink/ink_settings.dart';
import 'package:chalf_notes/features/editor/ink/stroke_geometry.dart';
import 'package:chalf_notes/features/editor/toolbar_bottom/bottom_format_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Stroke _line(
  String id, {
  PenKind kind = PenKind.pen,
  Offset from = const Offset(10, 10),
  Offset to = const Offset(110, 10),
  int steps = 20,
  int msPerStep = 8,
}) {
  return Stroke(
    id: id,
    tool: kind.id,
    colorArgb: 0xFF151515,
    sizeLevel: kind.defaultLevel,
    points: <StrokePoint>[
      for (var i = 0; i <= steps; i++)
        StrokePoint(
          x: from.dx + (to.dx - from.dx) * i / steps,
          y: from.dy + (to.dy - from.dy) * i / steps,
          pressure: 0,
          timestampMs: i * msPerStep,
        ),
    ],
  );
}

class _CountingRepository extends NoteRepository {
  _CountingRepository(super.db);

  int drafts = 0;

  @override
  Future<bool> saveDraft({
    required Note baseNote,
    required NoteDraft draft,
  }) async {
    drafts++;
    return true;
  }
}

void main() {
  group('P6 — pen model', () {
    test('size levels map onto each pen range on an 800-wide page', () {
      expect(PenKind.pencil.widthAt(30, 800), closeTo(2.448, 0.001));
      expect(PenKind.pen.widthAt(15, 800), closeTo(2.492, 0.001));
      expect(PenKind.fountain.widthAt(0, 800), closeTo(0.51, 1e-9));
      expect(PenKind.highlighter.widthAt(100, 800), closeTo(28.68, 1e-9));
      // Widths follow the page, so a narrower page draws thinner strokes.
      expect(
        PenKind.pen.widthAt(15, 400),
        closeTo(PenKind.pen.widthAt(15, 800) / 2, 1e-9),
      );
    });

    test('translucent pens force their alpha', () {
      expect(PenKind.pencil.applyAlpha(0xFF123456), 0xA5123456);
      expect(PenKind.highlighter.applyAlpha(0xFF123456), 0x73123456);
      expect(PenKind.fountain.applyAlpha(0xFF123456), 0xFF123456);
    });

    test('speed factor and width step follow the fountain pen curve', () {
      expect(penSpeedFactor(0), 1.0);
      expect(penSpeedFactor(4.2), closeTo(1.0, 1e-9));
      expect(penSpeedFactor(9.5), closeTo(0.6, 1e-9));
      expect(penSpeedFactor(35), 0.1);
      expect(penSpeedFactor(100), 0.1);
      // Moves at most maxStep toward the target.
      expect(
        penNextWidth(size: 10, previous: 10, factor: 0.5, maxStep: 1),
        9,
      );
      // Never thinner than a third of the size.
      expect(
        penNextWidth(size: 9, previous: 3.2, factor: 0.1, maxStep: 5),
        3,
      );
    });

    test('a fast fountain stroke is thinner than a slow one', () {
      List<double> widthsOf(Stroke s) {
        final centers = s.points.map((p) => p.offset).toList();
        final size = PenKind.fountain.widthAt(s.sizeLevel, 400);
        return StrokeGeometry.computeWidths(
          s,
          PenKind.fountain,
          size,
          400,
          centers,
        );
      }

      final size = PenKind.fountain.widthAt(15, 400);
      final slow = widthsOf(_line('s', kind: PenKind.fountain, msPerStep: 40));
      final fast = widthsOf(
        _line('f', kind: PenKind.fountain, steps: 12, msPerStep: 2),
      );
      expect(slow.last, closeTo(size, 1e-9));
      expect(fast.last, lessThan(size * 0.5));
      expect(fast.last, greaterThanOrEqualTo(size / 3 - 1e-9));
      // The width eases down instead of jumping.
      for (var i = 1; i < fast.length; i++) {
        expect((fast[i] - fast[i - 1]).abs(), lessThanOrEqualTo(size * 0.12 + 1e-9));
      }
    });

    test('hit testing finds strokes near the eraser only', () {
      final g = StrokeGeometry.of(_line('a'), 400);
      expect(g.hitsCircle(const Offset(60, 14), 5), isTrue);
      expect(g.hitsCircle(const Offset(60, 40), 5), isFalse);
      expect(g.hitsCircle(const Offset(300, 10), 5), isFalse);
    });

    test('stroke JSON keeps the input device and stays valid', () {
      final s = Stroke(
        id: 'x',
        tool: 'fountain',
        colorArgb: 0xFF000000,
        sizeLevel: 15,
        input: StrokeInput.stylus,
        points: const <StrokePoint>[StrokePoint(x: 1, y: 2, pressure: 0.4)],
      );
      final back = Stroke.fromJson(s.toJson());
      expect(back.input, StrokeInput.stylus);
      expect(NoteJsonCodec.areValidStrokes(<Stroke>[back]), isTrue);
      expect(
        Stroke.fromJson(<String, dynamic>{
          'id': 'old',
          'color': '#FF000000',
          'sizeLevel': 15,
          'points': <List<num>>[
            <num>[1, 2],
          ],
        }).input,
        StrokeInput.touch,
      );
    });

    test('ink settings survive a JSON round trip', () {
      final s = const InkSettings().copyWith(
        pen: PenKind.pencil,
        presets: <PenKind, PenPreset>{
          PenKind.pencil: const PenPreset(level: 42, color: 0xFFDC2626),
        },
        eraseHighlighterOnly: true,
        stylusOnly: true,
        stylusOnlyChosen: true,
      );
      final back = InkSettings.fromJson(s.toJson());
      expect(back.pen, PenKind.pencil);
      expect(back.presetFor(PenKind.pencil).level, 42);
      expect(back.presetFor(PenKind.pencil).color, 0xFFDC2626);
      expect(back.presetFor(PenKind.brush).level, PenKind.brush.defaultLevel);
      expect(back.eraseHighlighterOnly, isTrue);
      expect(back.stylusOnly, isTrue);
      expect(back.stylusOnlyChosen, isTrue);
    });
  });

  group('P6 — history and auto-save', () {
    test('an eraser gesture is one undo step', () {
      final quill = QuillController.basic();
      final history = UnifiedHistory(quillController: quill);
      history
        ..commitStroke(_line('a'))
        ..commitStroke(_line('b'))
        ..commitStroke(_line('c'));
      history.removeStrokes(<String>{'a', 'c'});
      expect(history.strokesView.map((s) => s.id), <String>['b']);
      history.undo();
      expect(history.strokesView.map((s) => s.id), <String>['a', 'b', 'c']);
      history.redo();
      expect(history.strokesView.map((s) => s.id), <String>['b']);
      // Nothing to erase: no step.
      final steps = history.undoLength;
      history.removeStrokes(<String>{'zzz'});
      expect(history.undoLength, steps);
      history.dispose();
      quill.dispose();
    });

    testWidgets('the draft timer waits while the pen is down', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _CountingRepository(db);
      final now = DateTime(2027);
      final saver = EditorAutoSaver(
        repository: repo,
        isNewNote: true,
        buildSnapshot: (t) => Note(
          id: 'n',
          title: 't',
          bodyDeltaJson: kEmptyDeltaJson,
          strokes: const <Stroke>[],
          pageWidth: 400,
          plainFolded: '',
          createdAt: now,
          updatedAt: t,
        ),
      );
      saver.lockDraftTimer();
      saver.markDirty();
      await tester.pump(const Duration(seconds: 30));
      expect(repo.drafts, 0);
      saver.unlockDraftTimer();
      await tester.pump(const Duration(seconds: 9));
      expect(repo.drafts, 0);
      await tester.pump(const Duration(seconds: 2));
      expect(repo.drafts, 1);
      saver.dispose();
      await tester.runAsync(() => db.close());
    });
  });

  group('P6 — drawing in the editor', () {
    late AppDatabase db;

    Future<void> openNewNote(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'app_locale_code': 'vi'});
      db = AppDatabase(NativeDatabase.memory());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const ChalfNotesApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
    }

    Future<void> closeApp(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.runAsync(() => db.close());
    }

    List<Stroke> strokesOnPage(WidgetTester tester) {
      final layers = tester.widgetList<InkStrokesLayer>(
        find.byType(InkStrokesLayer),
      );
      return layers.first.strokes.toList();
    }

    Future<void> drawOnPage(
      WidgetTester tester,
      Offset fromInLayer,
      Offset delta, {
      PointerDeviceKind kind = PointerDeviceKind.touch,
    }) async {
      final layer = find.byKey(const Key('ink_input_layer'));
      final origin = tester.getTopLeft(layer);
      final gesture = await tester.startGesture(
        origin + fromInLayer,
        kind: kind,
      );
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(origin + fromInLayer + delta * (i / 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets(
      'toolbar names each tool, fits a 360 dp phone, and its sheets open',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await openNewNote(tester);
        try {
          for (final label in ['Gõ chữ', 'Bút', 'Dạ quang', 'Tẩy']) {
            expect(find.text(label), findsOneWidget, reason: label);
          }
          // Every control is on screen without scrolling the toolbar.
          final size = tester.getBottomRight(
            find.byKey(const Key('ink_size_button')),
          );
          expect(size.dx, lessThanOrEqualTo(360));

          await tester.tap(find.byKey(const Key('ink_tool_pen')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('ink_tool_pen')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final kind in PenKind.writingPens) {
            expect(
              find.byKey(Key('ink_pen_kind_${kind.id}')),
              findsOneWidget,
            );
          }
          expect(find.byKey(const Key('ink_size_slider')), findsOneWidget);
          await tester.tap(find.byKey(const Key('ink_pen_kind_brush')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          Navigator.of(
            tester.element(find.byKey(const Key('ink_size_slider'))),
          ).pop();
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('ink_tool_eraser')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('ink_tool_eraser')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('ink_erase_all_button')), findsOneWidget);
        } finally {
          await closeApp(tester);
        }
      },
    );

    for (final tool in ['pen', 'eraser']) {
      for (final end in ['cancel first', 'up', 'cancel']) {
        testWidgets('P6R1 $tool switch to text, $end', (tester) async {
          await openNewNote(tester);
          try {
            Future<void> select(String id) async {
              await tester.tap(find.byKey(Key('ink_tool_$id')));
              await tester.pumpAndSettle();
            }

            await select('pen');
            await drawOnPage(
              tester,
              const Offset(40, 60),
              const Offset(150, 0),
            );
            if (tool == 'eraser') await select(tool);
            final origin = tester.getTopLeft(
              find.byKey(const Key('ink_input_layer')),
            );
            final hand = await tester.startGesture(
              origin + const Offset(80, 60),
              pointer: 71,
            );
            await tester.pump();
            if (end == 'cancel first') await hand.cancel();
            await select('text');
            if (end == 'up') await hand.up();
            if (end == 'cancel') await hand.cancel();
            await tester.pump();
            final error = tester.takeException();
            final hidden = tester
                .widgetList<InkStrokesLayer>(find.byType(InkStrokesLayer))
                .first
                .hidden
                .value
                .length;
            final c = tester
                .widget<QuillEditor>(find.byType(QuillEditor))
                .controller;
            c.replaceText(0, 0, 'X', const TextSelection.collapsed(offset: 1));
            await tester.pump(const Duration(seconds: 12));
            await tester.pumpAndSettle();
            final notes = await tester.runAsync(
              () => NoteRepository(db).getAllNotes(),
            );
            final draft = notes?.firstOrNull?.draftJson;
            debugPrint(
              'P6R1 $tool $end error=$error hidden=$hidden rows=${notes?.length} draft=${draft?.length}',
            );
            expect(error, isNull);
            expect(hidden, 0);
            expect(draft, contains('X'));
          } finally {
            await closeApp(tester);
          }
        });
      }
    }

    testWidgets('P6R1 first stylus, finger scroll and inverted stylus', (
      tester,
    ) async {
      await openNewNote(tester);
      try {
        await tester.tap(find.byKey(const Key('ink_tool_pen')));
        await tester.pumpAndSettle();
        await drawOnPage(
          tester,
          const Offset(40, 60),
          const Offset(160, 0),
          kind: PointerDeviceKind.stylus,
        );
        expect(strokesOnPage(tester).single.points.length, greaterThan(5));
        final scroll = tester
            .widget<SingleChildScrollView>(
              find.ancestor(
                of: find.byKey(const Key('ink_input_layer')),
                matching: find.byType(SingleChildScrollView),
              ),
            )
            .controller!;
        final initial = scroll.offset;
        expect(scroll.position.maxScrollExtent, greaterThan(initial));
        await drawOnPage(tester, const Offset(80, 240), const Offset(0, -150));
        expect(strokesOnPage(tester), hasLength(1));
        expect(scroll.offset, greaterThan(initial));
        scroll.jumpTo(initial);
        await tester.pumpAndSettle();
        await drawOnPage(
          tester,
          const Offset(100, 40),
          const Offset(0, 110),
          kind: PointerDeviceKind.invertedStylus,
        );
        expect(strokesOnPage(tester), isEmpty);
      } finally {
        await closeApp(tester);
      }
    });

    test('P6R1 eraser touches the corner of a highlighter dot', () {
      final stroke = Stroke(
        id: 'dot',
        tool: 'highlighter',
        colorArgb: 0xFFFFFF00,
        sizeLevel: 100,
        points: const [
          StrokePoint(x: 100, y: 100, pressure: 0, timestampMs: 0),
        ],
      );
      final shape = StrokeGeometry.of(stroke, 800);
      const inside = Offset(113, 113);
      const center = Offset(121, 121);
      expect(shape.path.contains(inside), isTrue);
      expect((inside - center).distance, lessThan(14));
      expect(shape.hitsCircle(center, 14), isTrue);
    });

    test('P6R1 eraser misses the thin part of a fountain stroke', () {
      final stroke = Stroke(
        id: 'thin',
        tool: 'fountain',
        colorArgb: 0xFF000000,
        sizeLevel: 100,
        points: [
          for (var i = 0; i <= 20; i++)
            StrokePoint(
              x: 100.0 + i * 20,
              y: 100,
              pressure: 0,
              timestampMs: i * 8,
            ),
        ],
      );
      final shape = StrokeGeometry.of(stroke, 800);
      const center = Offset(400, 120);
      final circle = Path()
        ..addOval(Rect.fromCircle(center: center, radius: 14));
      final overlap = Path.combine(PathOperation.intersect, shape.path, circle);
      expect(overlap.computeMetrics().isEmpty, isTrue);
      expect(shape.hitsCircle(center, 14), isFalse);
    });

    test('BUG-123 & BUG-124: the eraser hits exactly where ink is painted', () {
      // The painted ink as a filled area. Variable pens already are one;
      // a stroked pen's ink is its centre line widened by half the width.
      bool overlaps(StrokeGeometry shape, Offset c, double r) {
        final disk = Path()..addOval(Rect.fromCircle(center: c, radius: r));
        final paint = shape.paint;
        if (paint.style == PaintingStyle.fill) {
          return Path.combine(
            PathOperation.intersect,
            shape.path,
            disk,
          ).computeMetrics().isNotEmpty;
        }
        final half = paint.strokeWidth / 2;
        for (final metric in shape.path.computeMetrics()) {
          for (var d = 0.0; d <= metric.length; d += 0.25) {
            final at = metric.getTangentForOffset(d)!.position;
            if ((at - c).distance <= r + half) return true;
          }
          if (paint.strokeCap == StrokeCap.square) {
            // The square caps, as a filled box around each end.
            for (final end in [0.0, metric.length]) {
              final t = metric.getTangentForOffset(end)!;
              final u = t.vector;
              final v = Offset(-u.dy, u.dx);
              final box = Path()
                ..addPolygon([
                  t.position + (u + v) * half,
                  t.position + (u - v) * half,
                  t.position - (u + v) * half,
                  t.position - (u - v) * half,
                ], true);
              if (Path.combine(PathOperation.intersect, box, disk)
                  .computeMetrics()
                  .isNotEmpty) {
                return true;
              }
            }
          }
        }
        return false;
      }

      Stroke line(String tool, List<Offset> pts, {int msPerPoint = 8}) =>
          Stroke(
            id: tool,
            tool: tool,
            colorArgb: 0xFF000000,
            sizeLevel: 100,
            points: [
              for (var i = 0; i < pts.length; i++)
                StrokePoint(
                  x: pts[i].dx,
                  y: pts[i].dy,
                  pressure: 0,
                  timestampMs: i * msPerPoint,
                ),
            ],
          );

      final fast = [
        for (var i = 0; i <= 20; i++) Offset(100.0 + i * 20, 100),
      ];
      final curve = [
        for (var i = 0; i <= 24; i++)
          Offset(100.0 + i * 12, 100 + 40 * math.sin(i / 4)),
      ];
      final strokes = [
        line('fountain', fast),
        line('fountain', curve, msPerPoint: 30),
        line('calligraphy', curve),
        line('brush', fast),
        line('pen', curve),
        line('highlighter', [const Offset(100, 100)]),
        line('highlighter', const [Offset(100, 100), Offset(160, 130)]),
      ];
      for (final stroke in strokes) {
        final shape = StrokeGeometry.of(stroke, 800);
        final box = shape.bounds.inflate(20);
        for (var y = box.top; y <= box.bottom; y += 5) {
          for (var x = box.left; x <= box.right; x += 5) {
            final c = Offset(x, y);
            final hit = shape.hitsCircle(c, 14);
            // One unit of slack for the curve and arc approximations.
            if (hit) {
              expect(overlaps(shape, c, 15), isTrue,
                  reason: '${stroke.tool} hit at $c without ink');
            } else {
              expect(overlaps(shape, c, 13), isFalse,
                  reason: '${stroke.tool} missed ink at $c');
            }
          }
        }
      }

      // Both ends of the thinning stroke still erase it.
      final thin = StrokeGeometry.of(line('fountain', fast), 800);
      expect(thin.hitsCircle(const Offset(100, 120), 14), isTrue);
      expect(thin.hitsCircle(const Offset(500, 110), 14), isTrue);
      // Just off the highlighter dot's corner does not.
      final dot = StrokeGeometry.of(
        line('highlighter', [const Offset(100, 100)]),
        800,
      );
      expect(dot.hitsCircle(const Offset(126, 126), 14), isFalse);
    });

    test('BUG-123: erasing over 1000 strokes stays cheap', () {
      final cache = InkRenderCache();
      final strokes = [
        for (var s = 0; s < 1000; s++)
          Stroke(
            id: 's$s',
            tool: PenKind.writingPens[s % PenKind.writingPens.length].id,
            colorArgb: 0xFF000000,
            sizeLevel: 50,
            points: [
              for (var i = 0; i < 40; i++)
                StrokePoint(
                  x: 20.0 + (s % 10) * 70 + i * 1.5,
                  y: 20.0 + (s ~/ 10) * 30 + 8 * math.sin(i / 3),
                  pressure: 0,
                  timestampMs: i * 8,
                ),
            ],
          ),
      ];
      for (final s in strokes) {
        cache.shapeOf(s, 800);
      }
      final watch = Stopwatch()..start();
      var hits = 0;
      for (var step = 0; step < 200; step++) {
        final c = Offset(20.0 + step * 3.5, 20.0 + step * 15);
        for (final s in strokes) {
          if (cache.shapeOf(s, 800).hitsCircle(c, 14)) hits++;
        }
      }
      watch.stop();
      debugPrint('BUG-123 200 eraser moves x 1000 strokes: '
          '${watch.elapsedMicroseconds / 200} us per move, hits=$hits');
      expect(hits, greaterThan(0));
      expect(watch.elapsedMilliseconds / 200, lessThan(4));
    });

    for (final dot in [false, true]) {
      testWidgets('P6R1 eraser on paper, highlighter dot=$dot', (tester) async {
        await openNewNote(tester);
        try {
          final container = ProviderScope.containerOf(
            tester.element(find.byType(Scaffold).first),
          );
          final kind = dot ? PenKind.highlighter : PenKind.fountain;
          container.read(inkSettingsProvider.notifier).setLevel(kind, 100);
          await tester.tap(
            find.byKey(Key(dot ? 'ink_tool_highlighter' : 'ink_tool_pen')),
          );
          await tester.pumpAndSettle();
          final layer = find.byKey(const Key('ink_input_layer'));
          final origin = tester.getTopLeft(layer);
          final g = await tester.startGesture(origin + const Offset(100, 100));
          if (!dot) {
            for (var i = 1; i <= 20; i++) {
              await g.moveTo(
                origin + Offset(100.0 + 20 * i, 100),
                timeStamp: Duration(milliseconds: i * 8),
              );
            }
          }
          await g.up();
          await tester.pumpAndSettle();
          final stroke = strokesOnPage(tester).single;
          expect(stroke.sizeLevel, 100);
          expect(stroke.tool, kind.id);
          await tester.tap(find.byKey(const Key('ink_tool_eraser')));
          await tester.pumpAndSettle();
          final center = dot ? const Offset(121, 121) : const Offset(400, 120);
          final width = tester
              .widget<InkInputLayer>(find.byType(InkInputLayer))
              .pageWidth;
          final path = StrokeGeometry.of(stroke, width).path;
          final disk = Path()
            ..addOval(Rect.fromCircle(center: center, radius: 14));
          final overlap = Path.combine(PathOperation.intersect, path, disk);
          expect(overlap.computeMetrics().isNotEmpty, dot);
          await tester.tapAt(origin + center);
          await tester.pumpAndSettle();
          final count = strokesOnPage(tester).length;
          debugPrint('P6R1 dot=$dot width=$width remaining=$count');
          expect(count, dot ? 0 : 1);
        } finally {
          await closeApp(tester);
        }
      });
    }

    test(
      'P6R1 pressure affects only stylus widths and cache reuses shapes',
      () {
        final cache = InkRenderCache();
        double width(StrokeInput input, double pressure) {
          final s = Stroke(
            id: 'pressure',
            tool: 'fountain',
            colorArgb: 0xFF000000,
            sizeLevel: 100,
            input: input,
            points: [
              for (var i = 0; i <= 10; i++)
                StrokePoint(
                  x: 100.0 + i,
                  y: 100,
                  pressure: pressure,
                  timestampMs: i * 10,
                ),
            ],
          );
          final shape = cache.shapeOf(s, 800);
          expect(cache.shapeOf(s, 800), same(shape));
          return shape.maxHalfWidth;
        }

        expect(
          width(StrokeInput.stylus, 1),
          greaterThan(width(StrokeInput.stylus, 0.2)),
        );
        expect(width(StrokeInput.touch, 1), width(StrokeInput.touch, 0.2));
      },
    );

    testWidgets('P6R1 interleaved text and ink undo and redo', (tester) async {
      await openNewNote(tester);
      try {
        final c = tester
            .widget<QuillEditor>(find.byType(QuillEditor))
            .controller;
        c.replaceText(0, 0, 'A', const TextSelection.collapsed(offset: 1));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('ink_tool_pen')));
        await tester.pumpAndSettle();
        await drawOnPage(tester, const Offset(40, 60), const Offset(150, 0));
        await tester.tap(find.byKey(const Key('ink_tool_text')));
        await tester.pumpAndSettle();
        c.replaceText(1, 0, 'B', const TextSelection.collapsed(offset: 2));
        await tester.pumpAndSettle();
        Future<void> check(String action, String text, int strokes) async {
          await tester.tap(find.byTooltip(action));
          await tester.pumpAndSettle();
          expect(c.document.toPlainText().trim(), text);
          expect(strokesOnPage(tester), hasLength(strokes));
        }

        await check('Hoàn tác', 'A', 1);
        await check('Hoàn tác', 'A', 0);
        await check('Làm lại', 'A', 1);
        await check('Làm lại', 'AB', 1);
      } finally {
        await closeApp(tester);
      }
    });

    testWidgets('pen draws one stroke per touch, undo removes it, it saves', (
      tester,
    ) async {
      await openNewNote(tester);
      expect(find.byType(BottomFormatBar), findsOneWidget);

      await tester.tap(find.byKey(const Key('ink_tool_pen')));
      await tester.pumpAndSettle();
      // The format bar belongs to text mode.
      expect(find.byType(BottomFormatBar), findsNothing);
      expect(find.byKey(const Key('ink_input_layer')), findsOneWidget);

      final scroll = tester
          .widget<SingleChildScrollView>(
            find.ancestor(
              of: find.byKey(const Key('ink_input_layer')),
              matching: find.byType(SingleChildScrollView),
            ),
          )
          .controller!;
      final offsetBefore = scroll.offset;
      await drawOnPage(tester, const Offset(40, 60), const Offset(0, 200));
      // Drawing down the page must not scroll it.
      expect(scroll.offset, offsetBefore);

      var strokes = strokesOnPage(tester);
      expect(strokes, hasLength(1));
      expect(strokes.single.tool, PenKind.fountain.id);
      expect(strokes.single.points.length, greaterThan(5));
      expect(strokes.single.points.first.y, closeTo(60, 1));

      await drawOnPage(tester, const Offset(80, 60), const Offset(120, 0));
      expect(strokesOnPage(tester), hasLength(2));

      await tester.tap(find.byTooltip('Hoàn tác'));
      await tester.pumpAndSettle();
      expect(strokesOnPage(tester), hasLength(1));

      // Back saves the note with its stroke and a fixed page width.
      await tester.tap(find.byTooltip('Quay lại'));
      await tester.pumpAndSettle();
      final notes = await tester.runAsync(() => NoteRepository(db).getAllNotes());
      expect(notes, hasLength(1));
      expect(notes!.single.strokes, hasLength(1));
      expect(notes.single.pageWidth, isNot(kDefaultPageWidth));
      await closeApp(tester);
    });

    testWidgets('highlighter strokes are translucent and go under the text', (
      tester,
    ) async {
      await openNewNote(tester);
      await tester.tap(find.byKey(const Key('ink_tool_highlighter')));
      await tester.pumpAndSettle();
      await drawOnPage(tester, const Offset(40, 80), const Offset(150, 0));
      final stroke = strokesOnPage(tester).single;
      expect(stroke.tool, PenKind.highlighter.id);
      expect(stroke.colorArgb >>> 24, 0x73);
      await closeApp(tester);
    });

    testWidgets('eraser removes touched strokes as one undo step', (
      tester,
    ) async {
      await openNewNote(tester);
      await tester.tap(find.byKey(const Key('ink_tool_pen')));
      await tester.pumpAndSettle();
      await drawOnPage(tester, const Offset(40, 60), const Offset(150, 0));
      await drawOnPage(tester, const Offset(40, 140), const Offset(150, 0));
      await drawOnPage(tester, const Offset(40, 260), const Offset(150, 0));
      expect(strokesOnPage(tester), hasLength(3));

      await tester.tap(find.byKey(const Key('ink_tool_eraser')));
      await tester.pumpAndSettle();
      // One swipe down across the first two strokes only.
      await drawOnPage(tester, const Offset(100, 40), const Offset(0, 120));
      expect(strokesOnPage(tester), hasLength(1));
      expect(strokesOnPage(tester).single.points.first.y, closeTo(260, 1));

      await tester.tap(find.byTooltip('Hoàn tác'));
      await tester.pumpAndSettle();
      expect(strokesOnPage(tester), hasLength(3));
      await closeApp(tester);
    });

    testWidgets('a second finger cancels the stroke and scrolls instead', (
      tester,
    ) async {
      await openNewNote(tester);
      await tester.tap(find.byKey(const Key('ink_tool_pen')));
      await tester.pumpAndSettle();
      final layer = find.byKey(const Key('ink_input_layer'));
      final origin = tester.getTopLeft(layer);
      final a = await tester.startGesture(origin + const Offset(40, 100));
      await a.moveBy(const Offset(0, 20));
      await tester.pump();
      final b = await tester.startGesture(origin + const Offset(120, 100));
      for (var i = 0; i < 5; i++) {
        await a.moveBy(const Offset(0, -20));
        await b.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(strokesOnPage(tester), isEmpty);
      await closeApp(tester);
    });

    testWidgets('stylus-only: a finger does not draw, a stylus does', (
      tester,
    ) async {
      await openNewNote(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).first),
      );
      container.read(inkSettingsProvider.notifier).setStylusOnly(true);
      await tester.tap(find.byKey(const Key('ink_tool_pen')));
      await tester.pumpAndSettle();
      await drawOnPage(tester, const Offset(40, 60), const Offset(150, 0));
      expect(strokesOnPage(tester), isEmpty);
      await drawOnPage(
        tester,
        const Offset(40, 60),
        const Offset(150, 0),
        kind: PointerDeviceKind.stylus,
      );
      final strokes = strokesOnPage(tester);
      expect(strokes, hasLength(1));
      expect(strokes.single.input, StrokeInput.stylus);
      await closeApp(tester);
    });

    testWidgets('text mode returns the keyboard tools and keeps strokes', (
      tester,
    ) async {
      await openNewNote(tester);
      await tester.tap(find.byKey(const Key('ink_tool_pen')));
      await tester.pumpAndSettle();
      await drawOnPage(tester, const Offset(40, 60), const Offset(150, 30));
      await tester.tap(find.byKey(const Key('ink_tool_text')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ink_input_layer')), findsNothing);
      expect(find.byType(BottomFormatBar), findsOneWidget);
      expect(strokesOnPage(tester), hasLength(1));
      await closeApp(tester);
    });
  });
}
