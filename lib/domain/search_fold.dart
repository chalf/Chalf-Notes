// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/widgets.dart' show CharacterRange;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// A single non-overlapping match in the original UTF-16 string `[start, end)`.
class SearchMatch {
  const SearchMatch({required this.start, required this.end});

  final int start;
  final int end;

  int get length => end - start;

  @override
  bool operator ==(Object other) =>
      other is SearchMatch && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'SearchMatch($start..$end)';
}

/// A folded string (NFC + Unicode lowercase + collapsed whitespace) together
/// with parallel UTF-16 offset maps back to the original string.
class FoldedText {
  const FoldedText({
    required this.text,
    required this.origStarts,
    required this.origEnds,
  });

  final String text;
  final List<int> origStarts;
  final List<int> origEnds;

  int origStart(int foldedIndex) => origStarts[foldedIndex];

  int origEnd(int foldedIndex) => origEnds[foldedIndex];

  /// Returns true when [k] lies on a grapheme/cluster boundary so a match
  /// never splits a base character from its combining marks or multi-part
  /// canonical sequences.
  bool isBoundary(int k) {
    if (k <= 0 || k >= text.length) return true;
    return origStarts[k] != origStarts[k - 1];
  }
}

/// Phrase search and Unicode folding engine implementing rules R1–R10:
/// - R1: Exact phrase order (no token splitting / OR / AND)
/// - R2: Full Unicode case-insensitive (`TRƯỜNG HỌC` == `trường học`)
/// - R3: Diacritic-sensitive (`viet` != `việt`, `d` != `đ`, `o` != `ơ`)
/// - R4: Unicode NFC normalization over full UAX #29 extended grapheme clusters
///   (Vietnamese NFD, Hangul Jamo, Indic two-part vowels such as Bengali
///   `U+09C7 U+09BE` == `U+09CB`, etc.)
/// - R5: Trimmed query; internal whitespace runs match any 1+ whitespace run
///   (and line breaks when `crossLines` is true)
/// - R6: Substring matching enabled by default
/// - R7: Non-overlapping left-to-right matches
/// - R10: Single shared engine for both note-list DB index and in-note search
class SearchFold {
  const SearchFold._();

  static bool _isHorizontalSpace(int codeUnit) {
    return codeUnit == 0x0020 || // space
        codeUnit == 0x0009 || // tab
        codeUnit == 0x00A0 || // NBSP
        codeUnit == 0x2007 || // figure space
        codeUnit == 0x202F || // narrow NBSP
        codeUnit == 0x3000; // ideographic space
  }

  static bool _isLineBreak(int codeUnit) {
    return codeUnit == 0x000A || codeUnit == 0x000D;
  }

  static bool _isWhitespace(int codeUnit, {required bool crossLines}) {
    return _isHorizontalSpace(codeUnit) ||
        (crossLines && _isLineBreak(codeUnit));
  }

  /// Folds [src] into NFC + Unicode lowercase + collapsed whitespace using full
  /// UAX #29 grapheme segmentation (BUG-29, BUG-34), keeping exact UTF-16
  /// origin ranges for every emitted code unit.
  static FoldedText fold(String src, {bool crossLines = true}) {
    if (src.isEmpty) {
      return const FoldedText(
        text: '',
        origStarts: <int>[],
        origEnds: <int>[],
      );
    }

    final len = src.length;
    final sb = StringBuffer();
    final starts = <int>[];
    final ends = <int>[];
    var i = 0;

    while (i < len) {
      final s = i;
      final cu = src.codeUnitAt(i);

      if (_isWhitespace(cu, crossLines: crossLines)) {
        while (i < len &&
            _isWhitespace(src.codeUnitAt(i), crossLines: crossLines)) {
          i++;
        }
        sb.writeCharCode(0x20);
        starts.add(s);
        ends.add(i);
        continue;
      }

      // Fast path for printable ASCII not followed by any combining/extending
      // code unit (all UAX #29 Extend / SpacingMark / ZWJ live at >= 0x0300).
      if (cu >= 0x20 && cu < 0x7F) {
        final next = i + 1;
        if (next >= len || src.codeUnitAt(next) < 0x0300) {
          final lower = (cu >= 0x41 && cu <= 0x5A) ? cu + 32 : cu;
          sb.writeCharCode(lower);
          starts.add(s);
          ends.add(next);
          i = next;
          continue;
        }
      }

      // Full UAX #29 extended grapheme cluster step (covers Vietnamese NFD,
      // Hangul Jamo L/V/T, Bengali/Indic split vowels, emoji sequences, etc.).
      final range = CharacterRange.at(src, i);
      final String rawCluster;
      if (range.moveNext() && range.current.isNotEmpty) {
        rawCluster = range.current;
        i += rawCluster.length;
      } else {
        rawCluster = src.substring(i, i + 1);
        i++;
      }

      final normalized = unorm.nfc(rawCluster).toLowerCase();
      for (var k = 0; k < normalized.length; k++) {
        sb.writeCharCode(normalized.codeUnitAt(k));
        starts.add(s);
        ends.add(i);
      }
    }

    return FoldedText(
      text: sb.toString(),
      origStarts: starts,
      origEnds: ends,
    );
  }

  /// Folds a user search query (trims leading/trailing whitespace per R5).
  /// Returns empty string when [query] is empty or whitespace-only.
  static String foldQuery(String query, {bool crossLines = true}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return '';
    return fold(trimmed, crossLines: crossLines).text;
  }

  /// Builds the combined searchable text string for a note (`title + "\n" + body`).
  static String combineTitleAndBody(String title, String bodyPlain) {
    return '$title\n$bodyPlain';
  }

  /// Builds the folded index string stored in `notes.plain_folded` (R10).
  static String foldForIndex(String title, String bodyPlain) {
    return fold(combineTitleAndBody(title, bodyPlain), crossLines: true)
        .text
        .trim();
  }

  /// Finds all non-overlapping occurrences of [query] inside an already-folded
  /// [foldedText], returning UTF-16 ranges in the original text (PERF-5).
  static List<SearchMatch> findPhraseInFolded(
    FoldedText foldedText,
    String query, {
    bool crossLines = true,
  }) {
    final foldedQuery = foldQuery(query, crossLines: crossLines);
    if (foldedQuery.isEmpty || foldedText.text.length < foldedQuery.length) {
      return const <SearchMatch>[];
    }

    final matches = <SearchMatch>[];
    var from = 0;
    final limit = foldedText.text.length - foldedQuery.length;
    while (from <= limit) {
      final k = foldedText.text.indexOf(foldedQuery, from);
      if (k < 0) break;
      final e = k + foldedQuery.length;
      if (foldedText.isBoundary(k) && foldedText.isBoundary(e)) {
        matches.add(
          SearchMatch(
            start: foldedText.origStart(k),
            end: foldedText.origEnd(e - 1),
          ),
        );
        from = e;
      } else {
        from = k + 1;
      }
    }
    return matches;
  }

  /// Finds all non-overlapping occurrences of [query] in [text], returning
  /// UTF-16 ranges in the original [text].
  static List<SearchMatch> findPhrase(
    String text,
    String query, {
    bool crossLines = true,
  }) {
    final foldedQuery = foldQuery(query, crossLines: crossLines);
    if (foldedQuery.isEmpty || text.isEmpty) return const <SearchMatch>[];
    final foldedText = fold(text, crossLines: crossLines);
    return findPhraseInFolded(foldedText, query, crossLines: crossLines);
  }

  static bool _isGraphemeBoundaryInFolded(String folded, int index) {
    if (index <= 0 || index >= folded.length) return true;
    // In a folded string (no CR/LF), any code unit < 0x0300 or immediately
    // following a collapsed space cannot continue a preceding cluster.
    if (folded.codeUnitAt(index) < 0x0300 ||
        folded.codeUnitAt(index - 1) == 0x20) {
      return true;
    }
    return CharacterRange.at(folded, index).isEmpty;
  }

  /// O(1)-boundary check directly on a stored `plain_folded` column value
  /// without decoding JSON deltas or re-folding the note body (PERF-6, BUG-24b).
  static bool hasClusterMatchInFoldedIndex(
    String plainFolded,
    String foldedQuery,
  ) {
    if (foldedQuery.isEmpty) return true;
    if (plainFolded.length < foldedQuery.length) return false;

    var from = 0;
    final limit = plainFolded.length - foldedQuery.length;
    while (from <= limit) {
      final k = plainFolded.indexOf(foldedQuery, from);
      if (k < 0) return false;
      final e = k + foldedQuery.length;
      if (_isGraphemeBoundaryInFolded(plainFolded, k) &&
          _isGraphemeBoundaryInFolded(plainFolded, e)) {
        return true;
      }
      from = k + 1;
    }
    return false;
  }

  /// Exact R10 boundary-checked match predicate from raw title & body (used as
  /// fallback when a row has a corrupted draftJson).
  static bool hasMatchInNote({
    required String title,
    required String bodyPlain,
    required String query,
    bool crossLines = true,
  }) {
    final foldedQuery = foldQuery(query, crossLines: crossLines);
    if (foldedQuery.isEmpty) return true;
    final combined = combineTitleAndBody(title, bodyPlain);
    final foldedText = fold(combined, crossLines: crossLines);
    if (foldedText.text.length < foldedQuery.length) return false;

    var from = 0;
    final limit = foldedText.text.length - foldedQuery.length;
    while (from <= limit) {
      final k = foldedText.text.indexOf(foldedQuery, from);
      if (k < 0) return false;
      final e = k + foldedQuery.length;
      if (foldedText.isBoundary(k) && foldedText.isBoundary(e)) {
        return true;
      }
      from = k + 1;
    }
    return false;
  }
}
