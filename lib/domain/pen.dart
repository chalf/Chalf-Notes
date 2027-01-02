// SPDX-License-Identifier: GPL-3.0-or-later

/// How a pen varies its width along a stroke.
enum PenWidthModel {
  /// Same width everywhere.
  constant,

  /// Thinner when moving fast, thicker when slow.
  speed,

  /// Flat nib held at 45°: width depends on the direction of travel.
  nib,
}

/// The pens offered by the toolbar.
///
/// Widths are in units of a page [referencePageWidth] wide, so a stroke keeps
/// its proportions to the page on every screen. A size level 0..100 maps
/// linearly onto `[minWidth, maxWidth]`.
enum PenKind {
  fountain('fountain', 0.51, 17.71, 15, PenWidthModel.speed),
  calligraphy('calligraphy', 2.22, 18.53, 15, PenWidthModel.nib),
  pen('pen', 0.436, 14.145, 15, PenWidthModel.constant),
  pencil(
    'pencil',
    0.5067,
    6.978,
    30,
    PenWidthModel.constant,
    forcedAlpha: 0xA5,
  ),
  brush('brush', 6.99, 23.40, 15, PenWidthModel.speed, tapered: true),
  highlighter(
    'highlighter',
    2.67,
    28.68,
    50,
    PenWidthModel.constant,
    forcedAlpha: 0x73,
  );

  const PenKind(
    this.id,
    this.minWidth,
    this.maxWidth,
    this.defaultLevel,
    this.widthModel, {
    this.forcedAlpha,
    this.tapered = false,
  });

  /// Value stored in `Stroke.tool`.
  final String id;
  final double minWidth;
  final double maxWidth;
  final int defaultLevel;
  final PenWidthModel widthModel;

  /// Translucent pens always draw with this alpha, whatever color is picked.
  final int? forcedAlpha;

  /// Narrows the first and last few points, like a brush lifting off.
  final bool tapered;

  static const double referencePageWidth = 800;

  /// Pens shown in the pen settings (the highlighter has its own button).
  static const List<PenKind> writingPens = <PenKind>[
    fountain,
    calligraphy,
    pen,
    pencil,
    brush,
  ];

  bool get isHighlighter => this == highlighter;

  /// Stroke width in page units for [level] on a page [pageWidth] wide.
  double widthAt(int level, double pageWidth) {
    final l = level.clamp(0, 100) / 100.0;
    return (minWidth + l * (maxWidth - minWidth)) *
        pageWidth /
        referencePageWidth;
  }

  /// [argb] with this pen's alpha applied.
  int applyAlpha(int argb) {
    final alpha = forcedAlpha;
    if (alpha == null) return argb;
    return (alpha << 24) | (argb & 0x00FFFFFF);
  }

  static PenKind fromId(String id) {
    for (final kind in values) {
      if (kind.id == id) return kind;
    }
    return fountain;
  }
}
