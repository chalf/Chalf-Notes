import 'dart:convert';

import '../domain/note.dart';
import '../domain/stroke.dart';

/// Versioned JSON encoder/decoder for [Note], [NoteDraft], and stroke lists.
/// Always includes a `version` field for forward-compatible schema migrations
/// and `.chalfnote` backup/restore in later phases.
class NoteJsonCodec {
  const NoteJsonCodec._();

  static const int currentVersion = 1;

  static String encodeNote(Note note) {
    final map = <String, dynamic>{
      'version': currentVersion,
      'id': note.id,
      'title': note.title,
      'bodyDelta': jsonDecode(note.bodyDeltaJson),
      'strokes': note.strokes.map((s) => s.toJson()).toList(),
      'pageWidth': note.pageWidth,
      'createdAt': note.createdAt.toUtc().toIso8601String(),
      'updatedAt': note.updatedAt.toUtc().toIso8601String(),
    };
    return jsonEncode(map);
  }

  static Note decodeNote(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final version = (decoded['version'] as num?)?.toInt() ?? 1;
    if (version > currentVersion) {
      throw FormatException(
        'Unsupported note JSON version $version (max $currentVersion)',
      );
    }

    final title = decoded['title'] as String? ?? '';
    final rawDelta = decoded['bodyDelta'];
    final bodyDeltaJson = rawDelta is List
        ? jsonEncode(rawDelta)
        : (decoded['bodyDeltaJson'] as String? ?? kEmptyDeltaJson);

    final strokes = decodeStrokesFromList(
      decoded['strokes'] as List<dynamic>? ?? const <dynamic>[],
    );
    final pageWidth =
        (decoded['pageWidth'] as num?)?.toDouble() ?? kDefaultPageWidth;
    final now = DateTime.now();
    final createdAt = _parseDateTime(decoded['createdAt']) ?? now;
    final updatedAt = _parseDateTime(decoded['updatedAt']) ?? createdAt;
    final plain = Note.extractPlainTextFromDeltaJson(bodyDeltaJson);

    return Note(
      id: decoded['id'] as String? ?? '',
      title: title,
      bodyDeltaJson: bodyDeltaJson,
      strokes: strokes,
      pageWidth: pageWidth,
      plainFolded: foldPlainText(title, plain),
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  static String encodeDraft(NoteDraft draft) {
    final map = <String, dynamic>{
      'version': currentVersion,
      'title': draft.title,
      'bodyDelta': jsonDecode(draft.bodyDeltaJson),
      'strokes': draft.strokes.map((s) => s.toJson()).toList(),
      'pageWidth': draft.pageWidth,
      'savedAt': draft.savedAt.toUtc().toIso8601String(),
    };
    return jsonEncode(map);
  }

  static NoteDraft? tryDecodeDraft(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      final version = (decoded['version'] as num?)?.toInt() ?? 1;
      if (version > currentVersion) return null;

      final rawDelta = decoded['bodyDelta'];
      final bodyDeltaJson = rawDelta is List
          ? jsonEncode(rawDelta)
          : (decoded['bodyDeltaJson'] as String? ?? kEmptyDeltaJson);

      return NoteDraft(
        title: decoded['title'] as String? ?? '',
        bodyDeltaJson: bodyDeltaJson,
        strokes: decodeStrokesFromList(
          decoded['strokes'] as List<dynamic>? ?? const <dynamic>[],
        ),
        pageWidth:
            (decoded['pageWidth'] as num?)?.toDouble() ?? kDefaultPageWidth,
        savedAt: _parseDateTime(decoded['savedAt']) ?? DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  static String encodeStrokes(List<Stroke> strokes) {
    return jsonEncode(strokes.map((s) => s.toJson()).toList());
  }

  static List<Stroke> decodeStrokes(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const <Stroke>[];
      return decodeStrokesFromList(decoded);
    } catch (_) {
      return const <Stroke>[];
    }
  }

  static List<Stroke> decodeStrokesFromList(List<dynamic> list) {
    return list
        .whereType<Map<String, dynamic>>()
        .map(Stroke.fromJson)
        .toList();
  }

  /// Basic case-folding + whitespace collapsing for P1 search column.
  /// P4 will upgrade this with full Unicode NFC folding via `unorm_dart`.
  static String foldPlainText(String title, String bodyPlain) {
    final combined = '$title\n$bodyPlain'.toLowerCase();
    return combined.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static DateTime? _parseDateTime(Object? raw) {
    if (raw is String) return DateTime.tryParse(raw)?.toLocal();
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }
}
