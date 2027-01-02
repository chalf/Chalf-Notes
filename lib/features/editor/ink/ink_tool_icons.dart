// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../domain/pen.dart';
import '../../../domain/stroke.dart';
import 'stroke_geometry.dart';

/// Which drawn tool glyph an [InkToolGlyph] shows.
enum InkGlyph { pen, highlighter, eraser }

/// A drawn tool icon. Material has no highlighter or eraser icon, and its
/// pencil looks like "edit", so the ink tools draw their own: a pen whose tip
/// has the ink color, a broad chisel marker, and a rubber eraser.
class InkToolGlyph extends StatelessWidget {
  const InkToolGlyph(
    this.glyph, {
    super.key,
    required this.color,
    this.ink,
    this.size = 24,
  });

  final InkGlyph glyph;

  /// Outline color.
  final Color color;

  /// Color of the tip (pen and highlighter).
  final Color? ink;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _GlyphPainter(glyph, color, ink),
  );
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.glyph, this.color, this.ink);

  final InkGlyph glyph;
  final Color color;
  final Color? ink;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.scale(s);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final fill = Paint()..style = PaintingStyle.fill;

    // Every tool is drawn upright with its working end down, then turned so
    // that end points to the lower left, as the hand holds it.
    canvas
      ..translate(12, 12)
      ..rotate(math.pi / 4)
      ..translate(-12, -12);

    switch (glyph) {
      case InkGlyph.pen:
        final body = RRect.fromLTRBR(9.2, 1.5, 14.8, 14.5, const Radius.circular(1.6));
        final tip = Path()
          ..moveTo(9.2, 14.5)
          ..lineTo(14.8, 14.5)
          ..lineTo(12, 21.5)
          ..close();
        canvas
          ..drawPath(tip, fill..color = ink ?? color)
          ..drawPath(tip, line)
          ..drawRRect(body, line)
          ..drawLine(const Offset(9.2, 5), const Offset(14.8, 5), line);
      case InkGlyph.highlighter:
        final body = RRect.fromLTRBR(8, 1.5, 16, 13.5, const Radius.circular(2));
        // A chisel tip: cut at a slant, broad enough to read as a marker.
        final tip = Path()
          ..moveTo(9, 13.5)
          ..lineTo(15, 13.5)
          ..lineTo(15, 18.5)
          ..lineTo(9, 21.5)
          ..close();
        canvas
          ..drawPath(tip, fill..color = ink ?? color)
          ..drawPath(tip, line)
          ..drawRRect(body, line);
      case InkGlyph.eraser:
        final body = RRect.fromLTRBR(7, 3, 17, 21, const Radius.circular(2.2));
        final rubber = Path()
          ..addRRect(
            RRect.fromLTRBAndCorners(
              7,
              14,
              17,
              21,
              bottomLeft: const Radius.circular(2.2),
              bottomRight: const Radius.circular(2.2),
            ),
          );
        canvas
          ..drawPath(rubber, fill..color = color.withValues(alpha: 0.35))
          ..drawRRect(body, line)
          ..drawLine(const Offset(7, 14), const Offset(17, 14), line);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color || old.ink != ink;
}

/// A short sample of what [kind] draws, used to tell the pens apart: the
/// same curve, drawn faster toward the end so a speed pen thins out.
class PenSampleIcon extends StatelessWidget {
  const PenSampleIcon(
    this.kind, {
    super.key,
    required this.color,
    this.width = 34,
    this.height = 18,
  });

  final PenKind kind;
  final Color color;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(width, height),
    painter: _SamplePainter(kind, color),
  );
}

class _SamplePainter extends CustomPainter {
  _SamplePainter(this.kind, this.color);

  final PenKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 16;
    var t = 0;
    final points = <StrokePoint>[
      for (var i = 0; i <= n; i++)
        StrokePoint(
          x: 3 + (size.width - 6) * i / n,
          y: size.height / 2 - math.sin(i / n * math.pi * 2) * size.height * 0.2,
          pressure: 0,
          timestampMs: t += (40 - i * 2),
        ),
    ];
    // A small page, so each pen's width and shape show at icon size.
    StrokeGeometry.of(
      Stroke(
        id: 'sample',
        tool: kind.id,
        colorArgb: color.toARGB32(),
        sizeLevel: 70,
        points: points,
      ),
      320,
    ).paintOn(canvas);
  }

  @override
  bool shouldRepaint(_SamplePainter old) =>
      old.kind != kind || old.color != color;
}
