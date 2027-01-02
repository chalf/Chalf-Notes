// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../domain/pen.dart';

/// What a touch on the note page does.
enum InkTool { text, pen, highlighter, eraser }

/// Size level and color remembered for one pen.
class PenPreset {
  const PenPreset({required this.level, required this.color});

  final int level;

  /// Opaque ARGB; translucent pens apply their own alpha when drawing.
  final int color;

  PenPreset copyWith({int? level, int? color}) =>
      PenPreset(level: level ?? this.level, color: color ?? this.color);
}

class InkSettings {
  const InkSettings({
    this.pen = PenKind.fountain,
    this.presets = const <PenKind, PenPreset>{},
    this.quickColors = defaultQuickColors,
    this.eraseHighlighterOnly = false,
    this.stylusOnly = false,
    this.stylusOnlyChosen = false,
  });

  static const List<int> defaultQuickColors = <int>[
    0xFF151515,
    0xFFDC2626,
    0xFF2563EB,
  ];

  static const int defaultPenColor = 0xFF151515;
  static const int defaultHighlighterColor = 0xFFFFEB00;

  /// Writing pen used by the pen button.
  final PenKind pen;
  final Map<PenKind, PenPreset> presets;
  final List<int> quickColors;

  /// Eraser only removes highlighter strokes.
  final bool eraseHighlighterOnly;

  /// Only a stylus draws; a finger scrolls and taps as in text mode.
  final bool stylusOnly;

  /// The user set [stylusOnly] themselves, so it is never changed for them.
  final bool stylusOnlyChosen;

  PenPreset presetFor(PenKind kind) =>
      presets[kind] ??
      PenPreset(
        level: kind.defaultLevel,
        color: kind.isHighlighter ? defaultHighlighterColor : defaultPenColor,
      );

  InkSettings copyWith({
    PenKind? pen,
    Map<PenKind, PenPreset>? presets,
    bool? eraseHighlighterOnly,
    bool? stylusOnly,
    bool? stylusOnlyChosen,
  }) {
    return InkSettings(
      pen: pen ?? this.pen,
      presets: presets ?? this.presets,
      quickColors: quickColors,
      eraseHighlighterOnly: eraseHighlighterOnly ?? this.eraseHighlighterOnly,
      stylusOnly: stylusOnly ?? this.stylusOnly,
      stylusOnlyChosen: stylusOnlyChosen ?? this.stylusOnlyChosen,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'pen': pen.id,
    'presets': <String, dynamic>{
      for (final e in presets.entries)
        e.key.id: <String, int>{'level': e.value.level, 'color': e.value.color},
    },
    'eraseHighlighterOnly': eraseHighlighterOnly,
    'stylusOnly': stylusOnly,
    'stylusOnlyChosen': stylusOnlyChosen,
  };

  static InkSettings fromJson(Object? json) {
    if (json is! Map) return const InkSettings();
    final presets = <PenKind, PenPreset>{};
    final raw = json['presets'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = e.value;
        if (e.key is! String || v is! Map) continue;
        final level = v['level'];
        final color = v['color'];
        if (level is! int || color is! int) continue;
        presets[PenKind.fromId(e.key as String)] = PenPreset(
          level: level.clamp(0, 100),
          color: color | 0xFF000000,
        );
      }
    }
    final pen = PenKind.fromId(json['pen'] is String ? json['pen'] : '');
    return InkSettings(
      pen: pen.isHighlighter ? PenKind.fountain : pen,
      presets: presets,
      eraseHighlighterOnly: json['eraseHighlighterOnly'] == true,
      stylusOnly: json['stylusOnly'] == true,
      stylusOnlyChosen: json['stylusOnlyChosen'] == true,
    );
  }
}

class InkSettingsNotifier extends Notifier<InkSettings> {
  static const _key = 'ink_settings_v1';

  @override
  InkSettings build() {
    _load();
    return const InkSettings();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return;
      state = InkSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      // Storage unavailable (e.g. unit tests): keep defaults.
    }
  }

  void _update(InkSettings next) {
    state = next;
    () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_key, jsonEncode(next.toJson()));
      } catch (_) {}
    }();
  }

  void selectPen(PenKind kind) {
    if (kind.isHighlighter) return;
    _update(state.copyWith(pen: kind));
  }

  void setLevel(PenKind kind, int level) {
    final presets = Map<PenKind, PenPreset>.of(state.presets);
    presets[kind] = state.presetFor(kind).copyWith(level: level.clamp(0, 100));
    _update(state.copyWith(presets: presets));
  }

  void setColor(PenKind kind, int color) {
    final presets = Map<PenKind, PenPreset>.of(state.presets);
    presets[kind] = state.presetFor(kind).copyWith(color: color | 0xFF000000);
    _update(state.copyWith(presets: presets));
  }

  void setEraseHighlighterOnly(bool value) =>
      _update(state.copyWith(eraseHighlighterOnly: value));

  void setStylusOnly(bool value) =>
      _update(state.copyWith(stylusOnly: value, stylusOnlyChosen: true));

  /// A stylus was used for the first time. Returns whether finger drawing
  /// was just turned off because of it.
  bool onStylusSeen() {
    if (state.stylusOnly || state.stylusOnlyChosen) return false;
    _update(state.copyWith(stylusOnly: true));
    return true;
  }
}

final inkSettingsProvider = NotifierProvider<InkSettingsNotifier, InkSettings>(
  InkSettingsNotifier.new,
);
