// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';

import 'package:flutter_quill/flutter_quill.dart';

import '../domain/embeds.dart';
import '../domain/note.dart';
import '../domain/search_fold.dart';
import '../domain/stroke.dart';

/// Versioned JSON encoder/decoder and unified schema validator for [Note],
/// [NoteDraft], Quill [Document] deltas, and [Stroke] lists.
///
/// Always includes a `version` field for forward-compatible schema migrations
/// and uses one shared validation pipeline across saving, draft recovery, and
/// search indexing (BUG-37, BUG-38, BUG-39).
class NoteJsonCodec {
  const NoteJsonCodec._();

  static const int currentVersion = 1;

  /// Whitelist of Quill block/inline embed keys that have a registered
  /// `EmbedBuilder` and validated schema in the current app version (BUG-37, P5).
  static const Set<String> supportedEmbedTypes = NoteEmbedTypes.all;

  static bool _isValidEmbedPayload(String embedKey, Object? payload) {
    switch (embedKey) {
      case NoteEmbedTypes.image:
        return ImageEmbedData.tryFromPayload(payload) != null;
      case NoteEmbedTypes.audio:
        return AudioEmbedData.tryFromPayload(payload) != null;
      case NoteEmbedTypes.pdf:
        return PdfEmbedData.tryFromPayload(payload) != null;
      case NoteEmbedTypes.gap:
        return GapEmbedData.tryFromPayload(payload) != null;
      case NoteEmbedTypes.table:
        final table = TableEmbedData.tryFromPayload(payload);
        if (table == null) return false;
        for (final row in table.cells) {
          for (final cell in row) {
            if (cell.deltaJson != null &&
                tryParseDeltaJson(cell.deltaJson!) == null) {
              return false;
            }
          }
        }
        return true;
      default:
        return false;
    }
  }

  static const Set<String> _blockAttributeKeys = <String>{
    'header',
    'list',
    'align',
    'indent',
    'blockquote',
    'code-block',
    'direction',
    'line-height',
  };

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
    final String bodyDeltaJson;
    if (rawDelta is List) {
      if (_tryParseDeltaList(rawDelta) == null) {
        throw const FormatException('Invalid note bodyDelta');
      }
      bodyDeltaJson = jsonEncode(rawDelta);
    } else {
      final candidate = decoded['bodyDeltaJson'] as String? ?? kEmptyDeltaJson;
      if (tryParseDeltaJson(candidate) == null) {
        throw const FormatException('Invalid note bodyDeltaJson');
      }
      bodyDeltaJson = candidate;
    }

    final strokes = decodeStrokesFromList(
      decoded['strokes'] as List<dynamic>? ?? const <dynamic>[],
    );
    final pageWidth =
        (decoded['pageWidth'] as num?)?.toDouble() ?? kDefaultPageWidth;
    final now = DateTime.now();
    final createdAt = _parseDateTime(decoded['createdAt']) ?? now;
    final updatedAt = _parseDateTime(decoded['updatedAt']) ?? createdAt;
    final plain = Note.extractSearchTextFromDeltaJson(bodyDeltaJson);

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
      if (draft.confirmedRecoveryTokens.isNotEmpty)
        'confirmedRecoveryTokens': draft.confirmedRecoveryTokens.toList(),
    };
    return jsonEncode(map);
  }

  /// Validates [draft] using the exact v1 schema & Delta rules before returning
  /// its encoded JSON string, or `null` if [draft] is invalid (BUG-38).
  static String? tryEncodeValidatedDraft(NoteDraft draft) {
    if (!draft.pageWidth.isFinite || draft.pageWidth <= 0) return null;
    if (tryParseDeltaJson(draft.bodyDeltaJson) == null) return null;
    if (!areValidStrokes(draft.strokes)) return null;
    try {
      final encoded = encodeDraft(draft);
      return tryDecodeDraft(encoded) != null ? encoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Validates whether [note] carries a valid Quill document Delta, finite
  /// positive `pageWidth`, and valid [Stroke]s (BUG-38).
  static bool isValidNoteForSave(Note note) {
    if (!note.pageWidth.isFinite || note.pageWidth <= 0) return false;
    if (tryParseDeltaJson(note.bodyDeltaJson) == null) return false;
    if (!areValidStrokes(note.strokes)) return false;
    return true;
  }

  static bool areValidStrokes(List<Stroke> strokes) {
    for (final s in strokes) {
      if (s.id.isEmpty || s.tool.isEmpty) return false;
      if (s.sizeLevel < 0 || s.sizeLevel > 100) return false;
      for (final p in s.points) {
        if (!p.x.isFinite || !p.y.isFinite || !p.pressure.isFinite) {
          return false;
        }
      }
    }
    return true;
  }

  /// Strictly validates and parses a Quill Delta JSON array string into a
  /// [Document].
  ///
  /// Enforces identical rules across debug, profile, and release builds:
  /// - Every op must be an `insert`-only map (`{'insert', ?'attributes'}`)
  /// - Supported attributes must match the exact types & value domains expected
  ///   by `QuillRawEditor` (BUG-37)
  /// - The final op must end with `'\n'` (BUG-39, avoiding debug-only asserts)
  static Document? tryParseDeltaJson(String rawDeltaJson) {
    try {
      final decoded = jsonDecode(rawDeltaJson);
      return _tryParseDeltaList(decoded);
    } catch (_) {
      return null;
    }
  }

  static bool _isAllNewlines(String s) {
    if (s.isEmpty) return false;
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) != 0x0A) return false;
    }
    return true;
  }

  static bool _isValidColorHex(String value) {
    final clean = value.startsWith('#') ? value.substring(1) : value;
    if (clean.length != 6 && clean.length != 8) return false;
    for (var i = 0; i < clean.length; i++) {
      final cu = clean.codeUnitAt(i);
      final isDigit = cu >= 0x30 && cu <= 0x39;
      final isUpper = cu >= 0x41 && cu <= 0x46;
      final isLower = cu >= 0x61 && cu <= 0x66;
      if (!isDigit && !isUpper && !isLower) return false;
    }
    return true;
  }

  static bool _isValidSizeAttribute(Object? val) {
    if (val is num) {
      return val.isFinite && val >= 1 && val <= 200;
    }
    if (val is String) {
      if (val == 'small' || val == 'large' || val == 'huge') return true;
      final parsed = double.tryParse(val);
      return parsed != null && parsed.isFinite && parsed >= 1 && parsed <= 200;
    }
    return false;
  }

  static bool _isValidDeltaAttributes(Object? insertVal, Map<dynamic, dynamic> attrs) {
    final isNewlineOp = insertVal is String && _isAllNewlines(insertVal);
    for (final entry in attrs.entries) {
      final key = entry.key;
      final val = entry.value;
      if (key is! String || val == null) return false;

      if (_blockAttributeKeys.contains(key) && !isNewlineOp) {
        return false;
      }

      switch (key) {
        case 'bold':
        case 'italic':
        case 'underline':
        case 'strike':
        case 'small':
        case 'code':
        case 'blockquote':
        case 'code-block':
          if (val != true) return false;
        case 'line-height':
          if (val is! num || !val.isFinite || val <= 0 || val > 10) {
            return false;
          }
        case 'size':
          if (!_isValidSizeAttribute(val)) return false;
        case 'color':
        case 'background':
          if (val is! String || !_isValidColorHex(val)) return false;
        case 'header':
          if (val is! num || val != val.toInt()) return false;
          final h = val.toInt();
          if (h < 1 || h > 6) return false;
        case 'list':
          if (val != 'ordered' &&
              val != 'bullet' &&
              val != 'checked' &&
              val != 'unchecked') {
            return false;
          }
        case 'align':
          if (val != 'left' &&
              val != 'center' &&
              val != 'right' &&
              val != 'justify') {
            return false;
          }
        case 'indent':
          if (val is! num || val != val.toInt()) return false;
          final ind = val.toInt();
          if (ind < 1 || ind > 16) return false;
        case 'direction':
          if (val != 'rtl') return false;
        case 'script':
          if (val != 'sub' && val != 'super') return false;
        case 'link':
        case 'font':
          if (val is! String || val.isEmpty) return false;
        default:
          return false;
      }
    }
    return true;
  }

  static Document? _tryParseDeltaList(Object? rawDelta) {
    if (rawDelta is! List || rawDelta.isEmpty) return null;

    for (final item in rawDelta) {
      if (item is! Map) return null;
      if (!item.containsKey('insert')) return null;

      // BUG-37: Reject mixed/non-document ops (e.g. 'delete' or 'retain' keys).
      for (final k in item.keys) {
        if (k != 'insert' && k != 'attributes') return null;
      }

      final insertVal = item['insert'];
      if (insertVal is String) {
        if (insertVal.isEmpty) return null;
      } else if (insertVal is Map) {
        if (insertVal.length != 1) return null;
        final embedKey = insertVal.keys.first;
        // BUG-37: Reject embeds that have no registered EmbedBuilder in this
        // app version so QuillRawEditor never throws UnimplementedError.
        if (embedKey is! String || !supportedEmbedTypes.contains(embedKey)) {
          return null;
        }
        if (!_isValidEmbedPayload(embedKey, insertVal[embedKey])) {
          return null;
        }
      } else {
        return null;
      }

      final attrs = item['attributes'];
      if (attrs != null) {
        if (attrs is! Map || !_isValidDeltaAttributes(insertVal, attrs)) {
          return null;
        }
      }
    }

    // BUG-39: Enforce trailing newline explicitly at runtime so debug, profile,
    // and release builds behave identically instead of relying on Quill asserts.
    final lastInsert = (rawDelta.last as Map)['insert'];
    if (lastInsert is! String || !lastInsert.endsWith('\n')) {
      return null;
    }

    try {
      final normalized = rawDelta
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final doc = Document.fromJson(normalized);
      return doc.length >= 1 ? doc : null;
    } catch (_) {
      return null;
    }
  }

  static bool _isValidStrokesList(Object? rawStrokes) {
    if (rawStrokes is! List) return false;
    for (final item in rawStrokes) {
      if (item is! Map) return false;
      // BUG-37: Every v1 stroke object must carry id, tool, color, sizeLevel,
      // and a required points array (rejecting incomplete objects like `{}`).
      final id = item['id'];
      if (id is! String || id.isEmpty) return false;
      final tool = item['tool'];
      if (tool is! String || tool.isEmpty) return false;
      final color = item['color'];
      if (color is int) {
        // Valid ARGB integer.
      } else if (color is String) {
        if (!_isValidColorHex(color)) return false;
      } else {
        return false;
      }
      final sizeLevel = item['sizeLevel'];
      if (sizeLevel is! num ||
          sizeLevel != sizeLevel.toInt() ||
          sizeLevel < 0 ||
          sizeLevel > 100) {
        return false;
      }
      final pts = item['points'];
      if (pts is! List) return false;
      for (final pt in pts) {
        if (pt is! List || pt.length < 2 || pt.length > 4) return false;
        final x = pt[0];
        final y = pt[1];
        if (x is! num || !x.isFinite || y is! num || !y.isFinite) return false;
        if (pt.length > 2) {
          final pr = pt[2];
          if (pr is! num || !pr.isFinite) return false;
        }
        if (pt.length > 3) {
          final ts = pt[3];
          if (ts is! num || !ts.isFinite) return false;
        }
      }
    }
    return true;
  }

  /// Strictly decodes and validates a stored [NoteDraft] JSON payload (BUG-37).
  ///
  /// Returns `null` whenever any required schema field (`version`, `title`,
  /// `bodyDelta`, `strokes`, `pageWidth`, `savedAt`) is missing, has the wrong
  /// type, contains unsupported Delta ops/attributes, lacks a trailing `\n`, or
  /// contains malformed stroke records.
  static NoteDraft? tryDecodeDraft(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final decodedObj = jsonDecode(rawJson);
      if (decodedObj is! Map<String, dynamic>) return null;

      final rawVersion = decodedObj['version'];
      if (rawVersion is! num || rawVersion != rawVersion.toInt()) return null;
      final version = rawVersion.toInt();
      if (version < 1 || version > currentVersion) return null;

      final rawTitle = decodedObj['title'];
      if (rawTitle is! String) return null;

      Object? rawDeltaList = decodedObj['bodyDelta'];
      if (rawDeltaList == null && decodedObj['bodyDeltaJson'] is String) {
        rawDeltaList = jsonDecode(decodedObj['bodyDeltaJson'] as String);
      }
      if (_tryParseDeltaList(rawDeltaList) == null) return null;
      final bodyDeltaJson = jsonEncode(rawDeltaList);

      final rawStrokes = decodedObj['strokes'];
      if (!_isValidStrokesList(rawStrokes)) return null;

      final rawPageWidth = decodedObj['pageWidth'];
      if (rawPageWidth is! num ||
          !rawPageWidth.isFinite ||
          rawPageWidth <= 0) {
        return null;
      }

      final savedAt = _parseDateTime(decodedObj['savedAt']);
      if (savedAt == null) return null;

      final confirmedTokens = <String>{};
      final rawTokens = decodedObj['confirmedRecoveryTokens'];
      if (rawTokens is List) {
        for (final token in rawTokens) {
          if (token is String && token.isNotEmpty) {
            confirmedTokens.add(token);
          }
        }
      }

      return NoteDraft(
        title: rawTitle,
        bodyDeltaJson: bodyDeltaJson,
        strokes: decodeStrokesFromList(
          (rawStrokes as List<dynamic>)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        ),
        pageWidth: rawPageWidth.toDouble(),
        savedAt: savedAt,
        confirmedRecoveryTokens: confirmedTokens,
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

  /// Resolves the exact `(title, bodyPlain)` displayed by `EditorScreen` for a
  /// stored note row (R10, BUG-42, BUG-45):
  /// - If the official `bodyDeltaJson` cannot be safely parsed, the editor
  ///   displays the official title + best-effort extracted official body (never
  ///   auto-recovering a conflicting draft).
  /// - Otherwise, if `rawDraftJson` decodes to a valid draft, the editor
  ///   displays the draft.
  /// - Otherwise, the editor displays the official note.
  static (String, String) resolveDisplayedContent({
    required String officialTitle,
    required String officialBodyDeltaJson,
    required String? rawDraftJson,
  }) {
    final officialReadable = tryParseDeltaJson(officialBodyDeltaJson) != null;
    if (officialReadable && rawDraftJson != null) {
      final draft = tryDecodeDraft(rawDraftJson);
      if (draft != null) {
        return (
          draft.title,
          Note.extractSearchTextFromDeltaJson(draft.bodyDeltaJson),
        );
      }
    }
    return (
      officialTitle,
      Note.extractSearchTextFromDeltaJson(officialBodyDeltaJson),
    );
  }

  /// Extracts readable plain text on a best-effort basis from a raw or
  /// partially unsupported `body_delta_json` string so read-only protection
  /// mode can still display the user's text safely (BUG-40).
  static String extractBestEffortPlainText(String rawDeltaJson) {
    final extracted = Note.extractPlainTextFromDeltaJson(rawDeltaJson);
    if (extracted.isEmpty) return '\n';
    return extracted.endsWith('\n') ? extracted : '$extracted\n';
  }

  /// Unicode NFC + case-folding + whitespace collapsing for `plain_folded`
  /// search index column (rules R1–R5, R10).
  static String foldPlainText(String title, String bodyPlain) {
    return SearchFold.foldForIndex(title, bodyPlain);
  }

  static DateTime? _parseDateTime(Object? raw) {
    if (raw is String) return DateTime.tryParse(raw)?.toLocal();
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }
}
