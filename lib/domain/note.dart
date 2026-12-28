import 'dart:convert';

import 'stroke.dart';

const String kEmptyDeltaJson = '[{"insert":"\\n"}]';
const double kDefaultPageWidth = 1000.0;

enum NoteSortOrder {
  updatedDesc,
  updatedAsc,
  createdDesc,
  titleAsc,
}

class NoteDraft {
  const NoteDraft({
    required this.title,
    required this.bodyDeltaJson,
    required this.strokes,
    required this.pageWidth,
    required this.savedAt,
  });

  final String title;
  final String bodyDeltaJson;
  final List<Stroke> strokes;
  final double pageWidth;
  final DateTime savedAt;
}

class Note {
  const Note({
    required this.id,
    required this.title,
    required this.bodyDeltaJson,
    required this.strokes,
    required this.pageWidth,
    required this.plainFolded,
    required this.createdAt,
    required this.updatedAt,
    this.draftJson,
  });

  final String id;
  final String title;
  final String bodyDeltaJson;
  final List<Stroke> strokes;
  final double pageWidth;
  final String plainFolded;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? draftJson;

  String get bodyPlainText => extractPlainTextFromDeltaJson(bodyDeltaJson);

  bool get isContentEmpty =>
      title.trim().isEmpty &&
      bodyPlainText.trim().isEmpty &&
      strokes.isEmpty;

  String get displayTitle {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    final firstLine = bodyPlainText
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return firstLine.isNotEmpty ? firstLine : 'Ghi chú không có tiêu đề';
  }

  String get bodyPreview {
    final lines = bodyPlainText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return '';
    // If title is blank, displayTitle already uses the first line.
    if (title.trim().isEmpty && lines.length > 1) {
      return lines.skip(1).take(2).join(' ');
    }
    if (title.trim().isEmpty) return '';
    return lines.take(2).join(' ');
  }

  Note copyWith({
    String? id,
    String? title,
    String? bodyDeltaJson,
    List<Stroke>? strokes,
    double? pageWidth,
    String? plainFolded,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? draftJson,
    bool clearDraft = false,
  }) {
    return Note(
      id: id ?? this.id,
      title: title ?? this.title,
      bodyDeltaJson: bodyDeltaJson ?? this.bodyDeltaJson,
      strokes: strokes ?? this.strokes,
      pageWidth: pageWidth ?? this.pageWidth,
      plainFolded: plainFolded ?? this.plainFolded,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      draftJson: clearDraft ? null : (draftJson ?? this.draftJson),
    );
  }

  static String extractPlainTextFromDeltaJson(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) return '';
      final buffer = StringBuffer();
      for (final op in decoded) {
        if (op is Map && op['insert'] is String) {
          buffer.write(op['insert'] as String);
        }
      }
      return buffer.toString();
    } catch (_) {
      return '';
    }
  }
}
