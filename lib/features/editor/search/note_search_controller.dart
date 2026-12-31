// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/quill_delta.dart';

import '../../../domain/embeds.dart';
import '../../../domain/search_fold.dart';

/// Describes a table embed's position and data for in-note search (BUG-53).
class TableSearchSource {
  const TableSearchSource({required this.embedOffset, required this.table});

  final int embedOffset;
  final TableEmbedData table;
}

/// Describes a PDF embed's position and user-entered page text annotations for
/// in-note search (BUG-99). Distinct from native PDF content text.
class PdfTextSearchSource {
  const PdfTextSearchSource({required this.embedOffset, required this.pdf});

  final int embedOffset;
  final PdfEmbedData pdf;
}

/// A single search hit inside a note.
///
/// Supports pure title hits (`titleRange != null`), pure body hits
/// (`bodyRange != null`), cross-boundary hits spanning the end of the title
/// into the start of the body (`titleRange != null && bodyRange != null`),
/// table-cell hits (`isTableCell == true`), and PDF page-text annotation hits
/// (`isPdfText == true`) so in-note search matches the unified DB index 100%
/// (R10, BUG-24, BUG-53, BUG-99).
class NoteSearchHit {
  const NoteSearchHit({
    this.titleRange,
    this.bodyRange,
    this.tableEmbedOffset,
    this.tableRow,
    this.tableCol,
    this.cellRange,
    this.pdfEmbedOffset,
    this.pdfPage,
    this.pdfTextIndex,
    this.pdfTextRange,
  });

  final TextRange? titleRange;
  final TextRange? bodyRange;
  final int? tableEmbedOffset;
  final int? tableRow;
  final int? tableCol;
  final TextRange? cellRange;
  final int? pdfEmbedOffset;
  final int? pdfPage;
  final int? pdfTextIndex;
  final TextRange? pdfTextRange;

  bool get hasTitle => titleRange != null && !titleRange!.isCollapsed;
  bool get hasBody => bodyRange != null && !bodyRange!.isCollapsed;
  bool get isTableCell =>
      tableEmbedOffset != null &&
      tableRow != null &&
      tableCol != null &&
      cellRange != null &&
      !cellRange!.isCollapsed;
  bool get isPdfText =>
      pdfEmbedOffset != null &&
      pdfPage != null &&
      pdfTextIndex != null &&
      pdfTextRange != null &&
      !pdfTextRange!.isCollapsed;

  int combinedStart(int titleLength) {
    if (titleRange != null) return titleRange!.start;
    if (isTableCell) return titleLength + 1 + tableEmbedOffset!;
    if (isPdfText) return titleLength + 1 + pdfEmbedOffset!;
    return titleLength + 1 + (bodyRange?.start ?? 0);
  }

  int combinedEnd(int titleLength) {
    if (bodyRange != null) return titleLength + 1 + bodyRange!.end;
    if (isTableCell) return titleLength + 1 + tableEmbedOffset! + 1;
    if (isPdfText) return titleLength + 1 + pdfEmbedOffset! + 1;
    return titleRange?.end ?? 0;
  }

  @override
  bool operator ==(Object other) =>
      other is NoteSearchHit &&
      other.titleRange == titleRange &&
      other.bodyRange == bodyRange &&
      other.tableEmbedOffset == tableEmbedOffset &&
      other.tableRow == tableRow &&
      other.tableCol == tableCol &&
      other.cellRange == cellRange &&
      other.pdfEmbedOffset == pdfEmbedOffset &&
      other.pdfPage == pdfPage &&
      other.pdfTextIndex == pdfTextIndex &&
      other.pdfTextRange == pdfTextRange;

  @override
  int get hashCode => Object.hash(
    titleRange,
    bodyRange,
    tableEmbedOffset,
    tableRow,
    tableCol,
    cellRange,
    pdfEmbedOffset,
    pdfPage,
    pdfTextIndex,
    pdfTextRange,
  );

  @override
  String toString() =>
      'NoteSearchHit(title: $titleRange, body: $bodyRange, table: $tableEmbedOffset@$tableRow:$tableCol $cellRange, pdf: $pdfEmbedOffset@p$pdfPage#$pdfTextIndex $pdfTextRange)';
}

class _FoldAndSearchInput {
  const _FoldAndSearchInput({
    required this.title,
    required this.body,
    required this.query,
    required this.crossLines,
  });

  final String title;
  final String body;
  final String query;
  final bool crossLines;
}

class _FoldAndSearchOutput {
  const _FoldAndSearchOutput({
    required this.foldedText,
    required this.hits,
  });

  final FoldedText foldedText;
  final List<NoteSearchHit> hits;
}

List<NoteSearchHit> _mapMatchesToHits({
  required int titleLength,
  required int bodyLength,
  required List<SearchMatch> matches,
}) {
  if (matches.isEmpty) return const <NoteSearchHit>[];
  final bodyStartInCombined = titleLength + 1; // after '\n' separator
  final hits = <NoteSearchHit>[];

  for (final m in matches) {
    TextRange? titleRange;
    TextRange? bodyRange;

    if (m.start < titleLength) {
      final tEnd = math.min(m.end, titleLength);
      if (tEnd > m.start) {
        titleRange = TextRange(start: m.start, end: tEnd);
      }
    }

    if (m.end > bodyStartInCombined) {
      final bStart = math.max(0, m.start - bodyStartInCombined);
      final bEnd = math.min(bodyLength, m.end - bodyStartInCombined);
      if (bEnd > bStart) {
        bodyRange = TextRange(start: bStart, end: bEnd);
      }
    }

    if (titleRange != null || bodyRange != null) {
      hits.add(NoteSearchHit(titleRange: titleRange, bodyRange: bodyRange));
    }
  }
  return hits;
}

_FoldAndSearchOutput _foldAndSearchTask(_FoldAndSearchInput input) {
  final combined = SearchFold.combineTitleAndBody(input.title, input.body);
  final folded = SearchFold.fold(combined, crossLines: input.crossLines);
  final matches = SearchFold.findPhraseInFolded(
    folded,
    input.query,
    crossLines: input.crossLines,
  );
  final hits = _mapMatchesToHits(
    titleLength: input.title.length,
    bodyLength: input.body.length,
    matches: matches,
  );
  return _FoldAndSearchOutput(foldedText: folded, hits: hits);
}

/// Manages in-note phrase search state (rules R7, R8, R9, R10):
/// - Caches the folded `(title + "\n" + body)` representation per document
///   snapshot so subsequent keystrokes only fold the query (PERF-5)
/// - Offloads initial folding of medium/large documents (>= 4,000 UTF-16 units)
///   to a background isolate with at most one in-flight isolate job (PERF-5)
/// - Immediately clears stale hits & disables navigation when the query changes
///   so Enter never jumps to an old query's hit (BUG-27)
/// - Transforms the active hit's `[start, end)` anchor across every document
///   edit (exact Quill [Delta] or string diff, including chained edits during
///   debounce) so insertions/deletions/Undo/Redo before the active match keep
///   the exact same occurrence selected (BUG-32)
/// - Never mutates the document, undo history, or auto-save dirty state (R9)
class NoteSearchController extends ChangeNotifier {
  NoteSearchController({
    required this.readSnapshot,
    this.readTables,
    this.readPdfTexts,
    this.debounceDuration = const Duration(milliseconds: 150),
    this.crossLines = true,
    this.isolateThresholdChars = defaultIsolateThresholdChars,
  });

  /// Returns the current `(title, bodyPlain)` snapshot without mutating state.
  final (String, String) Function() readSnapshot;

  /// Optional callback returning all table embeds and their document offsets
  /// so in-note search finds matches inside table cells in document order
  /// (BUG-53).
  final List<TableSearchSource> Function()? readTables;

  /// Optional callback returning all PDF embeds and their document offsets so
  /// in-note search finds matches inside user-entered PDF page-text overlays
  /// (BUG-99).
  final List<PdfTextSearchSource> Function()? readPdfTexts;
  final Duration debounceDuration;
  final bool crossLines;
  final int isolateThresholdChars;

  static const int defaultIsolateThresholdChars = 4000;

  Timer? _debounceTimer;
  int _generation = 0;
  int _hitsVersion = 0;
  int _navigationEpoch = 0;
  bool _disposed = false;
  bool _inFlightIsolate = false;
  bool _pendingAfterIsolate = false;
  bool _pendingPreserveIndex = false;

  // Last observed text snapshot used to compute edit diffs when no explicit
  // Quill Delta is supplied (e.g. title edits or unit tests).
  String _lastKnownTitle = '';
  String _lastKnownBody = '';

  // Transformed combined-space anchor `[anchorStart, anchorEnd)` across edits
  // while a debounced re-search is pending (BUG-32).
  bool _hasPreservedAnchor = false;
  int _anchorStart = 0;
  int _anchorEnd = 0;
  bool _anchorDeleted = false;

  // BUG-105: Every hit inside one table or PDF shares the embed's single
  // character, so the combined range alone cannot tell them apart. Keep the
  // active hit itself to restore the same cell or annotation after an edit.
  NoteSearchHit? _anchorEmbedHit;

  // Cached FoldedText for the last folded document snapshot (PERF-5).
  String? _cachedTitle;
  String? _cachedBody;
  FoldedText? _cachedFolded;

  bool _isOpen = false;
  bool _isSearching = false;
  String _query = '';
  List<NoteSearchHit> _hits = const <NoteSearchHit>[];
  int _currentIndex = -1;

  bool get isOpen => _isOpen;
  bool get isSearching => _isSearching;
  String get query => _query;
  List<NoteSearchHit> get hits => _hits;
  int get currentIndex => _currentIndex;
  int get hitsVersion => _hitsVersion;

  /// Increments only on explicit search/query/next/previous actions — NOT on
  /// background re-searches triggered by document edits (BUG-32).
  int get navigationEpoch => _navigationEpoch;
  bool get hasHits => !_isSearching && _hits.isNotEmpty;

  NoteSearchHit? get activeHit {
    if (_isSearching || _currentIndex < 0 || _currentIndex >= _hits.length) {
      return null;
    }
    return _hits[_currentIndex];
  }

  String get counterLabel {
    if (_query.trim().isEmpty || _isSearching) return '';
    if (_hits.isEmpty) return '0/0';
    return '${_currentIndex + 1}/${_hits.length}';
  }

  void _clearPreservedAnchor() {
    _hasPreservedAnchor = false;
    _anchorStart = 0;
    _anchorEnd = 0;
    _anchorDeleted = false;
    _anchorEmbedHit = null;
  }

  void _syncKnownSnapshot() {
    final (t, b) = readSnapshot();
    _lastKnownTitle = t;
    _lastKnownBody = b;
  }

  void open({String? initialQuery}) {
    _isOpen = true;
    _clearPreservedAnchor();
    _syncKnownSnapshot();
    if (initialQuery != null && initialQuery.trim().isNotEmpty) {
      _query = initialQuery;
      _hits = const <NoteSearchHit>[];
      _currentIndex = -1;
      _hitsVersion++;
      _isSearching = true;
      notifyListeners();
      _executeSearch(immediate: true);
    } else {
      notifyListeners();
    }
  }

  void close() {
    _debounceTimer?.cancel();
    _generation++;
    _pendingAfterIsolate = false;
    _clearPreservedAnchor();
    _cachedTitle = null;
    _cachedBody = null;
    _cachedFolded = null;
    if (!_isOpen && _query.isEmpty && _hits.isEmpty && !_isSearching) return;
    _isOpen = false;
    _isSearching = false;
    _query = '';
    _hits = const <NoteSearchHit>[];
    _currentIndex = -1;
    _hitsVersion++;
    notifyListeners();
  }

  void setQuery(String value, {bool immediate = false}) {
    final queryChanged = _query != value;
    if (!queryChanged && !immediate) return;
    _query = value;

    if (_query.trim().isEmpty) {
      _debounceTimer?.cancel();
      _generation++;
      _pendingAfterIsolate = false;
      _clearPreservedAnchor();
      _isSearching = false;
      if (_hits.isNotEmpty || _currentIndex != -1) {
        _hits = const <NoteSearchHit>[];
        _currentIndex = -1;
        _hitsVersion++;
      }
      notifyListeners();
      return;
    }

    if (queryChanged) {
      _clearPreservedAnchor();
      if (_hits.isNotEmpty || _currentIndex != -1) {
        _hits = const <NoteSearchHit>[];
        _currentIndex = -1;
        _hitsVersion++;
      }
      _isSearching = true;
      notifyListeners();
    }

    _executeSearch(immediate: immediate);
  }

  void _captureAnchorIfNeeded(int prevTitleLen) {
    if (_hasPreservedAnchor) return;
    if (!_isSearching && _currentIndex >= 0 && _currentIndex < _hits.length) {
      final hit = _hits[_currentIndex];
      _anchorStart = hit.combinedStart(prevTitleLen);
      _anchorEnd = hit.combinedEnd(prevTitleLen);
      _anchorDeleted = _anchorEnd <= _anchorStart;
      _anchorEmbedHit = (hit.isTableCell || hit.isPdfText) ? hit : null;
      _hasPreservedAnchor = true;
    }
  }

  /// Transforms the preserved combined-space anchor `[ _anchorStart, _anchorEnd )`
  /// across a single edit at [pos] deleting [delLen] and inserting [insLen].
  void _applyEditToAnchor({
    required int pos,
    required int delLen,
    required int insLen,
  }) {
    if (!_hasPreservedAnchor) return;
    if (delLen == 0 && insLen == 0) return;

    // 1. Apply deletion of [pos, pos + delLen).
    if (delLen > 0) {
      final delEnd = pos + delLen;
      if (_anchorDeleted) {
        if (delEnd <= _anchorStart) {
          _anchorStart -= delLen;
        } else if (pos < _anchorStart) {
          _anchorStart = pos;
        }
        _anchorEnd = _anchorStart;
      } else {
        if (delEnd <= _anchorStart) {
          _anchorStart -= delLen;
          _anchorEnd -= delLen;
        } else if (pos >= _anchorEnd) {
          // Deletion strictly after anchor: unchanged.
        } else {
          // Deletion overlaps the active match.
          final newS = pos < _anchorStart ? pos : _anchorStart;
          final newE = delEnd >= _anchorEnd ? pos : (_anchorEnd - delLen);
          if (newE <= newS) {
            _anchorStart = newS;
            _anchorEnd = newS;
            _anchorDeleted = true;
          } else {
            _anchorStart = newS;
            _anchorEnd = newE;
          }
        }
      }
    }

    // 2. Apply insertion of insLen at pos.
    if (insLen > 0) {
      if (_anchorDeleted) {
        if (pos <= _anchorStart) {
          _anchorStart += insLen;
          _anchorEnd = _anchorStart;
        }
      } else {
        if (pos <= _anchorStart) {
          _anchorStart += insLen;
          _anchorEnd += insLen;
        } else if (pos < _anchorEnd) {
          _anchorEnd += insLen;
        }
      }
    }
  }

  /// Applies a single string diff `(oldStr -> newStr)` anchored at [baseOffset]
  /// in combined space, using optional [oldSelection] and [newSelection] to
  /// disambiguate repetitive edits (such as pasting `" hit"` at the end vs
  /// `"hit "` at the start of `"hit hit"`, BUG-32).
  void _applyStringDiffToAnchor({
    required int baseOffset,
    required String oldStr,
    required String newStr,
    TextSelection? oldSelection,
    TextSelection? newSelection,
  }) {
    if (oldStr == newStr) return;
    final oldLen = oldStr.length;
    final newLen = newStr.length;

    // 1. Exact non-collapsed selection replacement check.
    if (oldSelection != null &&
        oldSelection.isValid &&
        !oldSelection.isCollapsed) {
      final selStart = oldSelection.start.clamp(0, oldLen);
      final selEnd = oldSelection.end.clamp(selStart, oldLen);
      final delLen = selEnd - selStart;
      final insLen = newLen - (oldLen - delLen);
      if (insLen >= 0 &&
          selStart + insLen <= newLen &&
          oldStr.substring(0, selStart) == newStr.substring(0, selStart) &&
          oldStr.substring(selEnd) == newStr.substring(selStart + insLen)) {
        _applyEditToAnchor(
          pos: baseOffset + selStart,
          delLen: delLen,
          insLen: insLen,
        );
        return;
      }
    }

    final minLen = math.min(oldLen, newLen);

    var maxPrefix = 0;
    while (maxPrefix < minLen &&
        oldStr.codeUnitAt(maxPrefix) == newStr.codeUnitAt(maxPrefix)) {
      maxPrefix++;
    }

    var maxSuffix = 0;
    while (maxSuffix < minLen &&
        oldStr.codeUnitAt(oldLen - 1 - maxSuffix) ==
            newStr.codeUnitAt(newLen - 1 - maxSuffix)) {
      maxSuffix++;
    }

    final int prefix;
    final int suffix;
    if (maxPrefix + maxSuffix <= minLen) {
      // Unambiguous single edit region.
      prefix = maxPrefix;
      suffix = maxSuffix;
    } else {
      // Repetitive text overlap: every p in [minPrefix, maxPrefix] yields the
      // same newStr. Resolve p from the post-edit (or pre-edit) caret.
      final minPrefix = minLen - maxSuffix;
      final insIfPure = math.max(0, newLen - oldLen);
      if (newSelection != null &&
          newSelection.isValid &&
          newSelection.isCollapsed) {
        final candidate = newSelection.extentOffset - insIfPure;
        prefix = candidate.clamp(minPrefix, maxPrefix);
      } else if (oldSelection != null && oldSelection.isValid) {
        prefix = oldSelection.start.clamp(minPrefix, maxPrefix);
      } else {
        // Fallback when no selection metadata is available (e.g. unit tests):
        // prefer suffix match so prepending before a repeated prefix shifts it.
        prefix = minPrefix;
      }
      suffix = minLen - prefix;
    }

    final delLen = oldLen - prefix - suffix;
    final insLen = newLen - prefix - suffix;
    _applyEditToAnchor(
      pos: baseOffset + prefix,
      delLen: delLen,
      insLen: insLen,
    );
  }

  /// Notifies the search controller of a title [TextEditingValue] transition,
  /// preserving selection metadata so repetitive pastes at the start, middle,
  /// or end of the title shift the active hit accurately (BUG-32).
  void onTitleValueChanged(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (oldValue.text == newValue.text) return;
    final prevTitle = _lastKnownTitle;
    final (_, curBody) = readSnapshot();

    _cachedTitle = null;
    _cachedBody = null;
    _cachedFolded = null;

    if (!_isOpen || _query.trim().isEmpty) {
      _lastKnownTitle = newValue.text;
      _lastKnownBody = curBody;
      return;
    }

    _captureAnchorIfNeeded(prevTitle.length);
    _applyStringDiffToAnchor(
      baseOffset: 0,
      oldStr: prevTitle,
      newStr: newValue.text,
      oldSelection: prevTitle == oldValue.text ? oldValue.selection : null,
      newSelection: newValue.selection,
    );

    _lastKnownTitle = newValue.text;
    _lastKnownBody = curBody;
    _beginPendingDocReSearch();
  }

  /// Notifies the search controller of an exact Quill [Delta] body change.
  ///
  /// Returns `true` if plain text actually mutated (requiring a re-search), or
  /// `false` if the Delta was purely formatting attributes (`retain` only).
  bool onBodyDelta(Delta change) {
    var hasTextChange = false;
    for (final op in change.toList()) {
      if (op.isInsert || op.isDelete) {
        hasTextChange = true;
        break;
      }
    }
    if (!hasTextChange) {
      return false;
    }

    final prevTitleLen = _lastKnownTitle.length;
    final (curTitle, curBody) = readSnapshot();
    _cachedTitle = null;
    _cachedBody = null;
    _cachedFolded = null;

    if (!_isOpen || _query.trim().isEmpty) {
      _lastKnownTitle = curTitle;
      _lastKnownBody = curBody;
      return true;
    }

    _captureAnchorIfNeeded(prevTitleLen);

    if (curTitle != _lastKnownTitle) {
      _applyStringDiffToAnchor(
        baseOffset: 0,
        oldStr: _lastKnownTitle,
        newStr: curTitle,
      );
    }

    final bodyBase = curTitle.length + 1;
    var cursor = bodyBase;
    for (final op in change.toList()) {
      if (op.isRetain) {
        cursor += op.length ?? 0;
      } else if (op.isInsert) {
        final data = op.data;
        final insLen = data is String ? data.length : 1;
        _applyEditToAnchor(pos: cursor, delLen: 0, insLen: insLen);
        cursor += insLen;
      } else if (op.isDelete) {
        final delLen = op.length ?? 0;
        _applyEditToAnchor(pos: cursor, delLen: delLen, insLen: 0);
      }
    }

    _lastKnownTitle = curTitle;
    _lastKnownBody = curBody;

    _beginPendingDocReSearch();
    return true;
  }

  /// Called when the note's title or body changes without an explicit [Delta]
  /// (e.g. title `TextField` edits or unit tests).
  void onDocumentChanged() {
    final prevTitle = _lastKnownTitle;
    final prevBody = _lastKnownBody;
    final (curTitle, curBody) = readSnapshot();

    _cachedTitle = null;
    _cachedBody = null;
    _cachedFolded = null;

    if (!_isOpen || _query.trim().isEmpty) {
      _lastKnownTitle = curTitle;
      _lastKnownBody = curBody;
      return;
    }

    _captureAnchorIfNeeded(prevTitle.length);

    if (curTitle != prevTitle) {
      _applyStringDiffToAnchor(
        baseOffset: 0,
        oldStr: prevTitle,
        newStr: curTitle,
      );
    }
    if (curBody != prevBody) {
      _applyStringDiffToAnchor(
        baseOffset: curTitle.length + 1,
        oldStr: prevBody,
        newStr: curBody,
      );
    }

    _lastKnownTitle = curTitle;
    _lastKnownBody = curBody;

    _beginPendingDocReSearch();
  }

  void _beginPendingDocReSearch() {
    _isSearching = true;
    if (_hits.isNotEmpty || _currentIndex != -1) {
      _hits = const <NoteSearchHit>[];
      _currentIndex = -1;
      _hitsVersion++;
    }
    notifyListeners();
    _executeSearch(immediate: false, preserveIndex: true);
  }

  void next() {
    if (_isSearching || _hits.isEmpty) return;
    _currentIndex = (_currentIndex + 1) % _hits.length;
    _navigationEpoch++;
    notifyListeners();
  }

  void previous() {
    if (_isSearching || _hits.isEmpty) return;
    _currentIndex = (_currentIndex - 1 + _hits.length) % _hits.length;
    _navigationEpoch++;
    notifyListeners();
  }

  void _executeSearch({
    required bool immediate,
    bool preserveIndex = false,
  }) {
    _debounceTimer?.cancel();
    final gen = ++_generation;

    Future<void> run() async {
      if (_disposed || gen != _generation || !_isOpen) return;
      final q = _query;
      if (q.trim().isEmpty) return;

      final (titleSnapshot, bodySnapshot) = readSnapshot();

      if (_cachedFolded != null &&
          _cachedTitle == titleSnapshot &&
          _cachedBody == bodySnapshot) {
        final matches = SearchFold.findPhraseInFolded(
          _cachedFolded!,
          q,
          crossLines: crossLines,
        );
        final hits = _mergeTableHits(
          titleLength: titleSnapshot.length,
          baseHits: _mapMatchesToHits(
            titleLength: titleSnapshot.length,
            bodyLength: bodySnapshot.length,
            matches: matches,
          ),
          query: q,
        );
        _applyResults(
          gen: gen,
          titleSnapshot: titleSnapshot,
          bodySnapshot: bodySnapshot,
          hits: hits,
          preserveIndex: preserveIndex,
        );
        return;
      }

      final totalLen = titleSnapshot.length + bodySnapshot.length + 1;
      if (totalLen >= isolateThresholdChars) {
        if (_inFlightIsolate) {
          _pendingAfterIsolate = true;
          _pendingPreserveIndex = preserveIndex;
          return;
        }
        _inFlightIsolate = true;
        try {
          final output = await compute(
            _foldAndSearchTask,
            _FoldAndSearchInput(
              title: titleSnapshot,
              body: bodySnapshot,
              query: q,
              crossLines: crossLines,
            ),
          );
          if (_disposed) return;

          final (latestTitle, latestBody) = readSnapshot();
          if (latestTitle == titleSnapshot && latestBody == bodySnapshot) {
            _cachedTitle = titleSnapshot;
            _cachedBody = bodySnapshot;
            _cachedFolded = output.foldedText;
          }

          if (gen == _generation && _isOpen) {
            _applyResults(
              gen: gen,
              titleSnapshot: titleSnapshot,
              bodySnapshot: bodySnapshot,
              hits: _mergeTableHits(
                titleLength: titleSnapshot.length,
                baseHits: output.hits,
                query: q,
              ),
              preserveIndex: preserveIndex,
            );
          }
        } finally {
          _inFlightIsolate = false;
          if (!_disposed && _pendingAfterIsolate && _isOpen) {
            final preserve = _pendingPreserveIndex;
            _pendingAfterIsolate = false;
            _pendingPreserveIndex = false;
            if (_query.trim().isNotEmpty) {
              _executeSearch(immediate: true, preserveIndex: preserve);
            }
          }
        }
        return;
      }

      final output = _foldAndSearchTask(
        _FoldAndSearchInput(
          title: titleSnapshot,
          body: bodySnapshot,
          query: q,
          crossLines: crossLines,
        ),
      );
      _cachedTitle = titleSnapshot;
      _cachedBody = bodySnapshot;
      _cachedFolded = output.foldedText;
      _applyResults(
        gen: gen,
        titleSnapshot: titleSnapshot,
        bodySnapshot: bodySnapshot,
        hits: _mergeTableHits(
          titleLength: titleSnapshot.length,
          baseHits: output.hits,
          query: q,
        ),
        preserveIndex: preserveIndex,
      );
    }

    if (immediate || debounceDuration == Duration.zero) {
      unawaited(run());
    } else {
      _debounceTimer = Timer(debounceDuration, () => unawaited(run()));
    }
  }

  /// Searches all table cells and user-entered PDF page text annotations,
  /// merging embed hits with title/body hits in exact document reading order
  /// without shifting body coordinates (BUG-53, BUG-99).
  List<NoteSearchHit> _mergeTableHits({
    required int titleLength,
    required List<NoteSearchHit> baseHits,
    required String query,
  }) {
    final embedHits = <NoteSearchHit>[];

    final tableReader = readTables;
    if (tableReader != null) {
      final tables = tableReader();
      for (final src in tables) {
        final table = src.table;
        for (var r = 0; r < table.rows; r++) {
          for (var c = 0; c < table.cols; c++) {
            final cellText = table.cellAt(r, c).effectiveText;
            if (cellText.isEmpty) continue;
            final matches = SearchFold.findPhrase(
              cellText,
              query,
              crossLines: crossLines,
            );
            for (final m in matches) {
              embedHits.add(
                NoteSearchHit(
                  tableEmbedOffset: src.embedOffset,
                  tableRow: r,
                  tableCol: c,
                  cellRange: TextRange(start: m.start, end: m.end),
                ),
              );
            }
          }
        }
      }
    }

    final pdfReader = readPdfTexts;
    if (pdfReader != null) {
      final pdfs = pdfReader();
      for (final src in pdfs) {
        final texts = src.pdf.texts;
        if (texts.isEmpty) continue;
        // Order hits by page, then y, then x, then original index for natural
        // top-to-bottom reading order while preserving each annotation's index.
        final indexed = List<(int, PdfPageText)>.generate(
          texts.length,
          (i) => (i, texts[i]),
          growable: false,
        )..sort((a, b) {
            final pageCmp = a.$2.page.compareTo(b.$2.page);
            if (pageCmp != 0) return pageCmp;
            final yCmp = a.$2.y.compareTo(b.$2.y);
            if (yCmp != 0) return yCmp;
            final xCmp = a.$2.x.compareTo(b.$2.x);
            if (xCmp != 0) return xCmp;
            return a.$1.compareTo(b.$1);
          });
        for (final (textIdx, t) in indexed) {
          if (t.text.isEmpty) continue;
          final matches = SearchFold.findPhrase(
            t.text,
            query,
            crossLines: crossLines,
          );
          for (final m in matches) {
            embedHits.add(
              NoteSearchHit(
                pdfEmbedOffset: src.embedOffset,
                pdfPage: t.page,
                pdfTextIndex: textIdx,
                pdfTextRange: TextRange(start: m.start, end: m.end),
              ),
            );
          }
        }
      }
    }

    if (embedHits.isEmpty) return baseHits;
    // BUG-104: Order embed hits by document offset and keep the insertion
    // order within one embed. Every hit of the same table or PDF shares one
    // offset, and List.sort is not stable, so the original index is the
    // tie-breaker that preserves table cell order and PDF page/y/x order.
    final orderedEmbedHits =
        List<(int, NoteSearchHit)>.generate(
          embedHits.length,
          (i) => (i, embedHits[i]),
          growable: false,
        )..sort((a, b) {
          final posCmp = a.$2
              .combinedStart(titleLength)
              .compareTo(b.$2.combinedStart(titleLength));
          if (posCmp != 0) return posCmp;
          return a.$1.compareTo(b.$1);
        });
    embedHits
      ..clear()
      ..addAll(orderedEmbedHits.map((e) => e.$2));
    if (baseHits.isEmpty) return embedHits;

    final merged = <NoteSearchHit>[];
    var bi = 0;
    var ei = 0;
    while (bi < baseHits.length && ei < embedHits.length) {
      final bPos = baseHits[bi].combinedStart(titleLength);
      final ePos = embedHits[ei].combinedStart(titleLength);
      if (bPos <= ePos) {
        merged.add(baseHits[bi++]);
      } else {
        merged.add(embedHits[ei++]);
      }
    }
    while (bi < baseHits.length) {
      merged.add(baseHits[bi++]);
    }
    while (ei < embedHits.length) {
      merged.add(embedHits[ei++]);
    }
    return merged;
  }

  void _applyResults({
    required int gen,
    required String titleSnapshot,
    required String bodySnapshot,
    required List<NoteSearchHit> hits,
    required bool preserveIndex,
  }) {
    if (_disposed || gen != _generation || !_isOpen) return;

    final (latestTitle, latestBody) = readSnapshot();
    if (latestTitle != titleSnapshot || latestBody != bodySnapshot) {
      _cachedTitle = null;
      _cachedBody = null;
      _cachedFolded = null;
      _executeSearch(immediate: false, preserveIndex: preserveIndex);
      return;
    }

    _lastKnownTitle = titleSnapshot;
    _lastKnownBody = bodySnapshot;
    _isSearching = false;
    _hits = hits;
    _hitsVersion++;

    if (_hits.isEmpty) {
      _currentIndex = -1;
      _clearPreservedAnchor();
    } else if (preserveIndex && _hasPreservedAnchor) {
      _currentIndex = _resolvePreservedIndex(
        newHits: _hits,
        newTitleLength: titleSnapshot.length,
      );
      _clearPreservedAnchor();
    } else {
      _currentIndex = 0;
      _clearPreservedAnchor();
      _navigationEpoch++;
    }
    notifyListeners();
  }

  int _resolvePreservedIndex({
    required List<NoteSearchHit> newHits,
    required int newTitleLength,
  }) {
    // 1. If the active match survived the edit, find the hit matching the
    // Delta-shifted [ _anchorStart, _anchorEnd ) range (BUG-32).
    if (!_anchorDeleted) {
      final sameRange = <int>[];
      for (var i = 0; i < newHits.length; i++) {
        final s = newHits[i].combinedStart(newTitleLength);
        final e = newHits[i].combinedEnd(newTitleLength);
        if (s == _anchorStart && e == _anchorEnd) {
          sameRange.add(i);
        }
      }
      if (sameRange.isNotEmpty) {
        return _pickWithinEmbed(newHits, sameRange);
      }
      // Also check maximal overlap (e.g. internal whitespace inserted/deleted
      // inside a multi-word match).
      var bestOverlapIdx = -1;
      var bestOverlap = 0;
      for (var i = 0; i < newHits.length; i++) {
        final s = newHits[i].combinedStart(newTitleLength);
        final e = newHits[i].combinedEnd(newTitleLength);
        final overlap =
            math.min<int>(e, _anchorEnd) - math.max<int>(s, _anchorStart);
        if (overlap > bestOverlap) {
          bestOverlap = overlap;
          bestOverlapIdx = i;
        }
      }
      if (bestOverlapIdx >= 0) {
        return bestOverlapIdx;
      }
    }

    // 2. Active match was deleted or broken: select the nearest surviving hit.
    var bestIndex = 0;
    var bestDist = 1 << 30;
    for (var i = 0; i < newHits.length; i++) {
      final s = newHits[i].combinedStart(newTitleLength);
      final e = newHits[i].combinedEnd(newTitleLength);
      final int dist;
      if (_anchorStart < s) {
        dist = s - _anchorStart;
      } else if (_anchorStart > e) {
        dist = _anchorStart - e;
      } else {
        dist = 0;
      }
      if (dist < bestDist) {
        bestDist = dist;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  /// BUG-105: Among hits that share the embed's combined range, returns the
  /// same table cell or PDF annotation match as before the edit. If that
  /// exact match is gone, picks the closest one inside the same embed by
  /// reading order (row/column, or page/annotation), then by position.
  int _pickWithinEmbed(List<NoteSearchHit> hits, List<int> candidates) {
    final anchor = _anchorEmbedHit;
    if (anchor == null || candidates.length == 1) return candidates.first;
    for (final i in candidates) {
      if (hits[i] == anchor) return i;
    }
    (int, int, int) key(NoteSearchHit h) {
      if (h.isPdfText) {
        return (h.pdfPage!, h.pdfTextIndex!, h.pdfTextRange!.start);
      }
      if (h.isTableCell) {
        return (h.tableRow!, h.tableCol!, h.cellRange!.start);
      }
      return (0, 0, 0);
    }

    final target = key(anchor);
    var best = candidates.first;
    var bestDistance = (1 << 30, 1 << 30, 1 << 30);
    for (final i in candidates) {
      final k = key(hits[i]);
      final distance = (
        (k.$1 - target.$1).abs(),
        (k.$2 - target.$2).abs(),
        (k.$3 - target.$3).abs(),
      );
      final closer =
          distance.$1 < bestDistance.$1 ||
          (distance.$1 == bestDistance.$1 &&
              (distance.$2 < bestDistance.$2 ||
                  (distance.$2 == bestDistance.$2 &&
                      distance.$3 < bestDistance.$3)));
      if (closer) {
        best = i;
        bestDistance = distance;
      }
    }
    return best;
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    super.dispose();
  }
}
