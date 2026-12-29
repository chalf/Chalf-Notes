// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

/// Paragraph presets matching Samsung Notes 4.4 measured values
/// (see `docs/KE_HOACH_FLUTTER.md` §P2 & `BAO_CAO_GIAI_QUYET_DIEM_CHUA_RO.md`).
enum ParagraphPreset {
  h1(
    fontSize: 21,
    isBold: true,
    lineHeight: 1.40,
    spaceBefore: 20,
    spaceAfter: 4,
    headerLevel: 1,
  ),
  h2(
    fontSize: 19,
    isBold: true,
    lineHeight: 1.45,
    spaceBefore: 20,
    spaceAfter: 2,
    headerLevel: 2,
  ),
  h3(
    fontSize: 15,
    isBold: true,
    lineHeight: 1.50,
    spaceBefore: 20,
    spaceAfter: 1,
    headerLevel: 3,
  ),
  body1(
    fontSize: 15,
    isBold: false,
    lineHeight: 1.60,
    spaceBefore: 4,
    spaceAfter: 4,
    headerLevel: null,
  ),
  body2(
    fontSize: 17,
    isBold: false,
    lineHeight: 1.35,
    spaceBefore: 4,
    spaceAfter: 4,
    headerLevel: 4,
  );

  const ParagraphPreset({
    required this.fontSize,
    required this.isBold,
    required this.lineHeight,
    required this.spaceBefore,
    required this.spaceAfter,
    required this.headerLevel,
  });

  final int fontSize;
  final bool isBold;
  final double lineHeight;
  final double spaceBefore;
  final double spaceAfter;

  /// Mapped to Quill `header` attribute: 1=H1, 2=H2, 3=H3, null=Body1, 4=Body2.
  final int? headerLevel;

  static ParagraphPreset fromHeaderValue(Object? value) {
    return switch (value) {
      1 => ParagraphPreset.h1,
      2 => ParagraphPreset.h2,
      3 => ParagraphPreset.h3,
      4 => ParagraphPreset.body2,
      _ => ParagraphPreset.body1,
    };
  }
}

/// Samsung Notes font size lists (from `arrays.xml`).
class SamsungFontSizes {
  const SamsungFontSizes._();

  static const List<int> phone = <int>[
    6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
    22, 24, 26, 28, 30, 32, 36, 40, 44, 48, 52, 56, 60, 64,
  ];

  static const List<int> tablet = <int>[
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
    22, 24, 26, 28, 30, 32, 36, 40, 44, 48, 52, 56, 60, 64,
  ];

  static const int defaultSize = 15;
}

/// Curated text & highlight color palettes (8 columns, clean in Light & Dark).
class EditorColorPalettes {
  const EditorColorPalettes._();

  static const List<String> textColors = <String>[
    // Everyday inks
    '#151515',
    '#DC2626',
    '#2563EB',
    '#16803C',
    '#E86100',
    '#8134CE',
    '#008B91',
    '#A87200',

    // Bright accents
    '#DB2777',
    '#009AD6',
    '#85532E',
    '#A0CB00',
    '#533DFF',
    '#FF8970',
    '#800E23',
    '#FFFFFF',

    // Muted inks and neutrals
    '#626262',
    '#873D69',
    '#426C94',
    '#B49B7D',
    '#585F14',
    '#C596CB',
    '#14505A',
    '#C1C8D0',

    // Luminous inks for dark paper
    '#FFDC38',
    '#39E8DA',
    '#FF65B2',
    '#83FF61',
    '#BAA6FF',
    '#FFAC32',
    '#7DC2FF',
    '#16C770',
  ];

  static const List<String> highlightColors = <String>[
    // Classic highlighters
    '#FEF08A',
    '#82E9CB',
    '#FFA3BE',
    '#93C5FD',
    '#FFBA70',
    '#C2A3FF',
    '#C0F078',
    '#FFA08A',

    // Fluorescent accents
    '#FFEB00',
    '#19DEFF',
    '#FF5ABD',
    '#63F62D',
    '#FF8825',
    '#9563FF',
    '#00E69B',
    '#FF5959',

    // Soft and muted markers
    '#FADDC6',
    '#A1B5AB',
    '#EAD5FF',
    '#D1C275',
    '#B6F4FF',
    '#D98895',
    '#888590',
    '#80A4D5',

    // Deep highlights for light lettering
    '#70400E',
    '#064993',
    '#9A205B',
    '#23612E',
    '#642F92',
    '#A3331C',
    '#006469',
    '#30313C',
  ];
}

/// Builds [DefaultStyles] for [QuillEditor] matching the Samsung 4.4 "Aa" table
/// and adapting text/placeholder colors to Light & Dark themes.
///
/// Note (BUG-6): Block heading styles intentionally use `FontWeight.w400` so
/// bold is controlled explicitly via inline `Attribute.bold` (applied when
/// choosing H1/H2/H3) and can be cleanly toggled off with the B button without
/// losing heading size, spacing, or color.
DefaultStyles buildChalfEditorStyles(ThemeData theme) {
  final textColor = theme.colorScheme.onSurface;
  final mutedColor = theme.colorScheme.outline;

  DefaultTextBlockStyle blockFor(ParagraphPreset preset) {
    return DefaultTextBlockStyle(
      TextStyle(
        fontSize: preset.fontSize.toDouble(),
        fontWeight: FontWeight.w400,
        height: preset.lineHeight,
        color: textColor,
      ),
      HorizontalSpacing.zero,
      VerticalSpacing(preset.spaceBefore, preset.spaceAfter),
      VerticalSpacing.zero,
      null,
    );
  }

  return DefaultStyles(
    h1: blockFor(ParagraphPreset.h1),
    h2: blockFor(ParagraphPreset.h2),
    h3: blockFor(ParagraphPreset.h3),
    h4: blockFor(ParagraphPreset.body2),
    paragraph: blockFor(ParagraphPreset.body1),
    placeHolder: DefaultTextBlockStyle(
      TextStyle(
        fontSize: ParagraphPreset.body1.fontSize.toDouble(),
        height: ParagraphPreset.body1.lineHeight,
        color: mutedColor,
      ),
      HorizontalSpacing.zero,
      VerticalSpacing(
        ParagraphPreset.body1.spaceBefore,
        ParagraphPreset.body1.spaceAfter,
      ),
      VerticalSpacing.zero,
      null,
    ),
    lists: DefaultListBlockStyle(
      TextStyle(
        fontSize: ParagraphPreset.body1.fontSize.toDouble(),
        height: ParagraphPreset.body1.lineHeight,
        color: textColor,
      ),
      HorizontalSpacing.zero,
      const VerticalSpacing(4, 4),
      const VerticalSpacing(2, 2),
      null,
      null,
    ),
  );
}
