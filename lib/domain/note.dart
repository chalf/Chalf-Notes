import 'dart:convert';

import 'embeds.dart';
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
    this.confirmedRecoveryTokens = const <String>{},
  });

  final String title;
  final String bodyDeltaJson;
  final List<Stroke> strokes;
  final double pageWidth;
  final DateTime savedAt;

  /// Recovery batch+file tokens already persisted into this draft (BUG-73).
  final Set<String> confirmedRecoveryTokens;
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

  bool get hasEmbeds => hasEmbedsInDeltaJson(bodyDeltaJson);

  bool get isContentEmpty =>
      title.trim().isEmpty &&
      bodyPlainText.trim().isEmpty &&
      !hasEmbeds &&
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

  static bool hasEmbedsInDeltaJson(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) return false;
      for (final op in decoded) {
        if (op is Map && op['insert'] is Map && (op['insert'] as Map).isNotEmpty) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Extracts all relative attachment paths (`image` and `audio` embeds)
  /// referenced in [deltaJson] (BUG-54, BUG-56).
  static Set<String> extractAttachmentPathsFromDeltaJson(String deltaJson) {
    final paths = <String>{};
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) return paths;
      for (final op in decoded) {
        if (op is! Map) continue;
        final ins = op['insert'];
        if (ins is! Map) continue;
        final imgRaw = ins[NoteEmbedTypes.image];
        if (imgRaw != null) {
          final img = ImageEmbedData.tryFromPayload(imgRaw);
          if (img != null) paths.add(img.path);
        }
        final audRaw = ins[NoteEmbedTypes.audio];
        if (audRaw != null) {
          final aud = AudioEmbedData.tryFromPayload(audRaw);
          if (aud != null) paths.add(aud.path);
        }
        final pdfRaw = ins[NoteEmbedTypes.pdf];
        if (pdfRaw != null) {
          final pdf = PdfEmbedData.tryFromPayload(pdfRaw);
          if (pdf != null) {
            paths.add(pdf.path);
            if (pdf.thumbnailPath != null) {
              paths.add(pdf.thumbnailPath!);
            }
          }
        }
      }
    } catch (_) {}
    return paths;
  }

  /// Extracts text for search indexing, isolating each table cell with
  /// [TableEmbedData.searchCellSeparator] so repository search and in-note
  /// search agree on cell boundaries (BUG-53, BUG-60).
  static String extractSearchTextFromDeltaJson(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) return '';
      final buffer = StringBuffer();
      for (final op in decoded) {
        if (op is! Map) continue;
        final ins = op['insert'];
        if (ins is String) {
          buffer.write(ins);
        } else if (ins is Map) {
          final tableRaw = ins[NoteEmbedTypes.table];
          if (tableRaw != null) {
            final table = TableEmbedData.tryFromPayload(tableRaw);
            final tableText = table?.extractSearchText() ?? '';
            if (tableText.isNotEmpty) {
              buffer.write(TableEmbedData.searchCellSeparator);
              buffer.write(tableText);
              buffer.write(TableEmbedData.searchCellSeparator);
            }
          }
          final pdfRaw = ins[NoteEmbedTypes.pdf];
          if (pdfRaw != null) {
            final pdf = PdfEmbedData.tryFromPayload(pdfRaw);
            if (pdf != null && pdf.texts.isNotEmpty) {
              for (final t in pdf.texts) {
                buffer.write(TableEmbedData.searchCellSeparator);
                buffer.write(t.text);
              }
              buffer.write(TableEmbedData.searchCellSeparator);
            }
          }
        }
      }
      return buffer.toString();
    } catch (_) {
      return '';
    }
  }

  static String extractPlainTextFromDeltaJson(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) return '';
      final buffer = StringBuffer();
      for (final op in decoded) {
        if (op is! Map) continue;
        final ins = op['insert'];
        if (ins is String) {
          buffer.write(ins);
        } else if (ins is Map) {
          final tableRaw = ins[NoteEmbedTypes.table];
          if (tableRaw != null) {
            final table = TableEmbedData.tryFromPayload(tableRaw);
            final tableText = table?.extractPlainText() ?? '';
            if (tableText.isNotEmpty) {
              if (buffer.isNotEmpty && !buffer.toString().endsWith('\n')) {
                buffer.write('\n');
              }
              buffer.write(tableText);
              buffer.write('\n');
            }
          }
        }
      }
      return buffer.toString();
    } catch (_) {
      return '';
    }
  }
}
