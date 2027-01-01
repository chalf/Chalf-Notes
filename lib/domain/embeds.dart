// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:flutter_quill/flutter_quill.dart';

/// Maximum dimensions enforced for table embeds to keep rendering & memory
/// predictable across mobile and tablet devices.
const int kMinTableRows = 1;
const int kMaxTableRows = 50;
const int kMinTableCols = 1;
const int kMaxTableCols = 20;

/// Custom BlockEmbed keys registered in `NoteJsonCodec.supportedEmbedTypes`.
class NoteEmbedTypes {
  const NoteEmbedTypes._();

  static const String image = 'image';
  static const String audio = 'audio';
  static const String table = 'table';
  static const String pdf = 'pdf';
  static const String gap = 'gap';

  static const Set<String> all = <String>{image, audio, table, pdf, gap};
}

/// Invisible vertical blank space in the note body (BUG-108).
///
/// Tapping far below the last line (for example on page 10 of a PDF) would
/// otherwise need hundreds or thousands of blank lines, which makes every
/// later keystroke slow. One gap stands for that blank space, and the caret
/// goes to a real line right after it.
class GapEmbedData {
  const GapEmbedData(this.height);

  /// Height in logical pixels of the note body.
  final double height;

  static const double maxHeight = 1000000;

  String toJsonString() => jsonEncode(<String, dynamic>{'h': height});

  BlockEmbed toBlockEmbed() => BlockEmbed(NoteEmbedTypes.gap, toJsonString());

  static GapEmbedData? tryFromPayload(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final h = decoded['h'];
      if (h is! num || !h.isFinite || h <= 0 || h > maxHeight) return null;
      return GapEmbedData(h.toDouble());
    } catch (_) {
      return null;
    }
  }
}

/// Validates that an attachment [path] stored inside Delta JSON is a safe
/// relative path under `attachments/` (no path traversal, no absolute paths).
bool isSafeAttachmentRelativePath(String path) {
  if (path.isEmpty || path.length > 512) return false;
  if (path.startsWith('/') || path.startsWith('\\')) return false;
  if (path.contains('\\')) return false;
  if (!path.startsWith('attachments/')) return false;
  final segments = path.split('/');
  if (segments.length < 3) return false;
  for (final seg in segments) {
    if (seg.isEmpty || seg == '.' || seg == '..') return false;
  }
  return true;
}

bool _isValidHexColor(String value) {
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

/// Payload for an inline image `BlockEmbed` (`image`).
class ImageEmbedData {
  const ImageEmbedData({
    required this.path,
    this.name = '',
    this.sizeBytes = 0,
    this.widthFraction,
    this.crop = const Rect.fromLTRB(0, 0, 1, 1),
  });

  // Page-relative width and source-relative crop survive rotation and Undo.
  final double? widthFraction;
  final Rect crop;
  ImageEmbedData edited({double? width, Rect? region, String? newPath}) =>
      ImageEmbedData(
        path: newPath ?? path,
        name: name,
        sizeBytes: sizeBytes,
        widthFraction: width ?? widthFraction,
        crop: region ?? crop,
      );

  final String path;
  final String name;
  final int sizeBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    if (widthFraction != null) 'width': widthFraction,
    if (crop != const Rect.fromLTRB(0, 0, 1, 1))
      'crop': [crop.left, crop.top, crop.right, crop.bottom],
    if (name.isNotEmpty) 'name': name,
    if (sizeBytes > 0) 'sizeBytes': sizeBytes,
  };

  String toJsonString() => jsonEncode(toJson());

  BlockEmbed toBlockEmbed() => BlockEmbed(NoteEmbedTypes.image, toJsonString());

  static ImageEmbedData? tryFromPayload(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final path = decoded['path'];
      if (path is! String || !isSafeAttachmentRelativePath(path)) return null;
      final name = decoded['name'];
      if (name != null && name is! String) return null;
      final sizeBytes = decoded['sizeBytes'];
      if (sizeBytes != null &&
          (sizeBytes is! num ||
              sizeBytes != sizeBytes.toInt() ||
              sizeBytes < 0)) {
        return null;
      }
      final width = decoded['width'];
      if (width != null && (width is! num || width <= 0 || width > 1)) {
        return null;
      }
      final region = decoded['crop'];
      var crop = const Rect.fromLTRB(0, 0, 1, 1);
      if (region != null) {
        if (region is! List ||
            region.length != 4 ||
            region.any((n) => n is! num || n < 0 || n > 1)) {
          return null;
        }
        final v = region.cast<num>().map((n) => n.toDouble()).toList();
        crop = Rect.fromLTRB(v[0], v[1], v[2], v[3]);
        if (crop.width < 0.01 || crop.height < 0.01) return null;
      }
      return ImageEmbedData(
        crop: crop,
        widthFraction: (width as num?)?.toDouble(),
        path: path,
        name: (name as String?) ?? '',
        sizeBytes: (sizeBytes as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Payload for an inline audio attachment `BlockEmbed` (`audio`).
class AudioEmbedData {
  const AudioEmbedData({
    required this.path,
    required this.name,
    this.durationMs = 0,
    this.sizeBytes = 0,
  });

  final String path;
  final String name;
  final int durationMs;
  final int sizeBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'name': name,
    if (durationMs > 0) 'durationMs': durationMs,
    if (sizeBytes > 0) 'sizeBytes': sizeBytes,
  };

  String toJsonString() => jsonEncode(toJson());

  BlockEmbed toBlockEmbed() => BlockEmbed(NoteEmbedTypes.audio, toJsonString());

  static AudioEmbedData? tryFromPayload(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final path = decoded['path'];
      if (path is! String || !isSafeAttachmentRelativePath(path)) return null;
      final name = decoded['name'];
      if (name is! String || name.isEmpty) return null;
      final durationMs = decoded['durationMs'];
      if (durationMs != null &&
          (durationMs is! num ||
              durationMs != durationMs.toInt() ||
              durationMs < 0)) {
        return null;
      }
      final sizeBytes = decoded['sizeBytes'];
      if (sizeBytes != null &&
          (sizeBytes is! num ||
              sizeBytes != sizeBytes.toInt() ||
              sizeBytes < 0)) {
        return null;
      }
      return AudioEmbedData(
        path: path,
        name: name,
        durationMs: (durationMs as num?)?.toInt() ?? 0,
        sizeBytes: (sizeBytes as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Editable text relative to the displayed (rotated) source page.
/// Coordinates and type size scale with the paper, independently of the device.
class PdfPageText {
  const PdfPageText({required this.page,required this.x,required this.y,required this.text,required this.font});
  final int page;
  final double x,y,font;
  final String text;

  Map<String,dynamic> toJson()=>{'page':page,'x':x,'y':y,'font':font,'text':text};

  static PdfPageText? parse(Object? value){
    if(value is! Map) return null;
    final page=value['page'], x=value['x'], y=value['y'], font=value['font'], text=value['text'];
    if (page is! int ||
        page < 1 ||
        x is! num ||
        !x.isFinite ||
        x < 0 ||
        x >= 1 ||
        y is! num ||
        !y.isFinite ||
        y < 0 ||
        y >= 1 ||
        font is! num ||
        !font.isFinite ||
        font <= 0 ||
        font > 1 ||
        text is! String ||
        text.isEmpty) {
      return null;
    }
    return PdfPageText(page:page,x:x.toDouble(),y:y.toDouble(),font:font.toDouble(),text:text);
  }
}

/// A continuous run of note pages sharing one local PDF background.
/// The existing wire key and optional thumbnail keep older notes readable.
class PdfEmbedData {
  const PdfEmbedData({
    required this.path,
    required this.name,
    this.pageCount = 0,
    this.sizeBytes = 0,
    this.lastPageIndex = 1,
    this.thumbnailPath,
    this.isPasswordProtected = false,
    this.texts = const [],
    this.top,
  });

  final String path;
  final String name;
  final int pageCount;
  final int sizeBytes;

  /// 1-based page number remembered from the user's last reading session.
  final int lastPageIndex;
  final String? thumbnailPath;
  final bool isPasswordProtected;
  final List<PdfPageText> texts;

  /// Fixed position of the first page, in logical pixels from the top of the
  /// note body. Pages are a background like paper: typing above them never
  /// moves them. Null for anchors written without a layout (for example a PDF
  /// added from the reader to a closed note); the editor places those once.
  final double? top;

  PdfEmbedData edited({
    String? newPath,
    String? newThumbnailPath,
    bool clearThumbnail = false,
    int? pageCount,
    int? lastPageIndex,
    bool? isPasswordProtected,
    List<PdfPageText>? texts,
    double? top,
  }) {
    return PdfEmbedData(
      top: top ?? this.top,
      path: newPath ?? path,
      texts: texts ?? this.texts,
      name: name,
      pageCount: pageCount ?? this.pageCount,
      sizeBytes: sizeBytes,
      lastPageIndex: lastPageIndex ?? this.lastPageIndex,
      thumbnailPath: clearThumbnail
          ? null
          : (newThumbnailPath ?? thumbnailPath),
      isPasswordProtected: isPasswordProtected ?? this.isPasswordProtected,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'name': name,
    if (pageCount > 0) 'pageCount': pageCount,
    if (sizeBytes > 0) 'sizeBytes': sizeBytes,
    if (lastPageIndex > 1) 'lastPageIndex': lastPageIndex,
    if (thumbnailPath != null) 'thumbnailPath': thumbnailPath,
    if (isPasswordProtected) 'isPasswordProtected': true,
    if(texts.isNotEmpty) 'pageTexts': texts.map((t)=>t.toJson()).toList(),
    if (top != null) 'top': top,
  };

  String toJsonString() => jsonEncode(toJson());

  BlockEmbed toBlockEmbed() => BlockEmbed(NoteEmbedTypes.pdf, toJsonString());

  static PdfEmbedData? tryFromPayload(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final path = decoded['path'];
      if (path is! String || !isSafeAttachmentRelativePath(path)) return null;
      final name = decoded['name'];
      if (name is! String || name.isEmpty) return null;

      final pageCount = decoded['pageCount'];
      if (pageCount != null &&
          (pageCount is! num ||
              pageCount != pageCount.toInt() ||
              pageCount < 0)) {
        return null;
      }
      final sizeBytes = decoded['sizeBytes'];
      if (sizeBytes != null &&
          (sizeBytes is! num ||
              sizeBytes != sizeBytes.toInt() ||
              sizeBytes < 0)) {
        return null;
      }
      final lastPageIndex = decoded['lastPageIndex'];
      if (lastPageIndex != null &&
          (lastPageIndex is! num ||
              lastPageIndex != lastPageIndex.toInt() ||
              lastPageIndex < 1)) {
        return null;
      }
      final thumb = decoded['thumbnailPath'];
      if (thumb != null &&
          (thumb is! String || !isSafeAttachmentRelativePath(thumb))) {
        return null;
      }
      final locked = decoded['isPasswordProtected'];
      if (locked != null && locked is! bool) return null;
      final top = decoded['top'];
      if (top != null && (top is! num || !top.isFinite || top < 0)) {
        return null;
      }

      final texts=<PdfPageText>[];
      final rawTexts=decoded['pageTexts'] ?? const [];
      if(rawTexts is! List) return null;
      for(final rawText in rawTexts){
        final text=PdfPageText.parse(rawText);
        if(text==null || (pageCount is num && pageCount>0 && text.page>pageCount)) return null;
        texts.add(text);
      }
      return PdfEmbedData(
        top: (top as num?)?.toDouble(),
        texts: List.unmodifiable(texts),
        path: path,
        name: name,
        pageCount: (pageCount as num?)?.toInt() ?? 0,
        sizeBytes: (sizeBytes as num?)?.toInt() ?? 0,
        lastPageIndex: (lastPageIndex as num?)?.toInt() ?? 1,
        thumbnailPath: thumb as String?,
        isPasswordProtected: (locked as bool?) ?? false,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Extracts plain text from a Quill Delta JSON string (dropping the single
/// trailing newline that Quill appends to every document).
String? tryExtractPlainTextFromDeltaJson(String deltaJson) {
  try {
    final decoded = jsonDecode(deltaJson);
    if (decoded is! List || decoded.isEmpty) return null;
    final buffer = StringBuffer();
    for (final op in decoded) {
      if (op is! Map || op['insert'] is! String) return null;
      buffer.write(op['insert'] as String);
    }
    final raw = buffer.toString();
    if (!raw.endsWith('\n')) return null;
    return raw.substring(0, raw.length - 1);
  } catch (_) {
    return null;
  }
}

/// Single cell inside a [TableEmbedData].
class TableCellData {
  const TableCellData({
    this.text = '',
    this.deltaJson,
    this.bg,
    this.align = 'left',
  });

  final String text;

  /// Optional Quill Delta JSON string storing inline/block rich formatting
  /// inside this cell (bold, italic, underline, strike, color, size, lists).
  final String? deltaJson;

  /// Optional `#RRGGBB` or `#AARRGGBB` background fill color.
  final String? bg;

  /// One of `'left'`, `'center'`, `'right'`.
  final String align;

  /// Canonical plain text matching what the cell displays (BUG-60):
  /// when a valid [deltaJson] is present, text is derived from the Delta using
  /// the same trailing-newline stripping rule as the editor.
  String get effectiveText {
    if (deltaJson != null) {
      final fromDelta = tryExtractPlainTextFromDeltaJson(deltaJson!);
      if (fromDelta != null) return fromDelta;
    }
    return text;
  }

  TableCellData copyWith({
    String? text,
    String? deltaJson,
    bool clearDeltaJson = false,
    String? bg,
    bool clearBg = false,
    String? align,
  }) {
    return TableCellData(
      text: text ?? this.text,
      deltaJson: clearDeltaJson ? null : (deltaJson ?? this.deltaJson),
      bg: clearBg ? null : (bg ?? this.bg),
      align: align ?? this.align,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'text': effectiveText,
    if (deltaJson != null) 'delta': deltaJson,
    if (bg != null) 'bg': bg,
    if (align != 'left') 'align': align,
  };

  static TableCellData? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = raw['text'];
    if (text is! String) return null;
    final delta = raw['delta'];
    String resolvedText = text;
    if (delta != null) {
      if (delta is! String || delta.isEmpty) return null;
      final fromDelta = tryExtractPlainTextFromDeltaJson(delta);
      if (fromDelta == null) return null;
      resolvedText = fromDelta;
    }
    final bg = raw['bg'];
    if (bg != null && (bg is! String || !_isValidHexColor(bg))) return null;
    final align = raw['align'];
    if (align != null &&
        align != 'left' &&
        align != 'center' &&
        align != 'right') {
      return null;
    }
    return TableCellData(
      text: resolvedText,
      deltaJson: delta as String?,
      bg: bg as String?,
      align: (align as String?) ?? 'left',
    );
  }
}

/// Structured table payload for an inline `BlockEmbed` (`table`).
class TableEmbedData {
  const TableEmbedData({
    required this.rows,
    required this.cols,
    required this.cells,
    this.headingRow = true,
    this.headingCol = false,
  });

  factory TableEmbedData.empty({
    int rows = 3,
    int cols = 3,
    bool headingRow = true,
    bool headingCol = false,
  }) {
    final safeRows = rows.clamp(kMinTableRows, kMaxTableRows);
    final safeCols = cols.clamp(kMinTableCols, kMaxTableCols);
    return TableEmbedData(
      rows: safeRows,
      cols: safeCols,
      headingRow: headingRow,
      headingCol: headingCol,
      cells: List<List<TableCellData>>.generate(
        safeRows,
        (_) => List<TableCellData>.generate(
          safeCols,
          (_) => const TableCellData(),
          growable: false,
        ),
        growable: false,
      ),
    );
  }

  final int rows;
  final int cols;
  final bool headingRow;
  final bool headingCol;
  final List<List<TableCellData>> cells;

  TableCellData cellAt(int row, int col) => cells[row][col];

  TableEmbedData updateCellText(int row, int col, String text) {
    if (row < 0 || row >= rows || col < 0 || col >= cols) return this;
    if (cells[row][col].text == text && cells[row][col].deltaJson == null) {
      return this;
    }
    final nextCells = _cloneCells();
    nextCells[row][col] = nextCells[row][col].copyWith(
      text: text,
      clearDeltaJson: true,
    );
    return _withCells(nextCells);
  }

  TableEmbedData updateCellContent(
    int row,
    int col, {
    required String text,
    String? deltaJson,
  }) {
    if (row < 0 || row >= rows || col < 0 || col >= cols) return this;
    final current = cells[row][col];
    if (current.text == text && current.deltaJson == deltaJson) return this;
    final nextCells = _cloneCells();
    nextCells[row][col] = deltaJson == null
        ? current.copyWith(text: text, clearDeltaJson: true)
        : current.copyWith(text: text, deltaJson: deltaJson);
    return _withCells(nextCells);
  }

  TableEmbedData updateCellBg(int row, int col, String? bgHex) {
    if (row < 0 || row >= rows || col < 0 || col >= cols) return this;
    if (bgHex != null && !_isValidHexColor(bgHex)) return this;
    final nextCells = _cloneCells();
    nextCells[row][col] = bgHex == null
        ? nextCells[row][col].copyWith(clearBg: true)
        : nextCells[row][col].copyWith(bg: bgHex);
    return _withCells(nextCells);
  }

  TableEmbedData updateCellAlign(int row, int col, String align) {
    if (row < 0 || row >= rows || col < 0 || col >= cols) return this;
    if (align != 'left' && align != 'center' && align != 'right') return this;
    final nextCells = _cloneCells();
    nextCells[row][col] = nextCells[row][col].copyWith(align: align);
    return _withCells(nextCells);
  }

  TableEmbedData insertRow(int atIndex) {
    if (rows >= kMaxTableRows) return this;
    final idx = atIndex.clamp(0, rows);
    final nextCells = _cloneCells();
    nextCells.insert(
      idx,
      List<TableCellData>.generate(cols, (_) => const TableCellData()),
    );
    return TableEmbedData(
      rows: rows + 1,
      cols: cols,
      headingRow: headingRow,
      headingCol: headingCol,
      cells: nextCells,
    );
  }

  TableEmbedData deleteRow(int index) {
    if (rows <= kMinTableRows || index < 0 || index >= rows) return this;
    final nextCells = _cloneCells()..removeAt(index);
    return TableEmbedData(
      rows: rows - 1,
      cols: cols,
      headingRow: headingRow,
      headingCol: headingCol,
      cells: nextCells,
    );
  }

  TableEmbedData insertColumn(int atIndex) {
    if (cols >= kMaxTableCols) return this;
    final idx = atIndex.clamp(0, cols);
    final nextCells = _cloneCells();
    for (final row in nextCells) {
      row.insert(idx, const TableCellData());
    }
    return TableEmbedData(
      rows: rows,
      cols: cols + 1,
      headingRow: headingRow,
      headingCol: headingCol,
      cells: nextCells,
    );
  }

  TableEmbedData deleteColumn(int index) {
    if (cols <= kMinTableCols || index < 0 || index >= cols) return this;
    final nextCells = _cloneCells();
    for (final row in nextCells) {
      row.removeAt(index);
    }
    return TableEmbedData(
      rows: rows,
      cols: cols - 1,
      headingRow: headingRow,
      headingCol: headingCol,
      cells: nextCells,
    );
  }

  TableEmbedData toggleHeadingRow() => TableEmbedData(
    rows: rows,
    cols: cols,
    headingRow: !headingRow,
    headingCol: headingCol,
    cells: cells,
  );

  TableEmbedData toggleHeadingCol() => TableEmbedData(
    rows: rows,
    cols: cols,
    headingRow: headingRow,
    headingCol: !headingCol,
    cells: cells,
  );

  /// Non-whitespace unit separator placed between table cells in search
  /// indexes so phrases cannot match across separate cells (BUG-53).
  static const String searchCellSeparator = '\u001F';

  /// Extracts cell text separated by [searchCellSeparator] for search indexing
  /// so repository search and in-note search enforce identical cell boundaries
  /// (BUG-53, BUG-60).
  String extractSearchText() {
    final buffer = StringBuffer();
    for (var r = 0; r < cells.length; r++) {
      final row = cells[r];
      for (var c = 0; c < row.length; c++) {
        final t = row[c].effectiveText.trim();
        if (t.isEmpty) continue;
        if (buffer.isNotEmpty) {
          buffer.write(searchCellSeparator);
        }
        buffer.write(t);
      }
    }
    return buffer.toString();
  }

  /// Extracts cell text separated by spaces/newlines for human-readable
  /// previews and note titles (always using canonical
  /// [TableCellData.effectiveText], BUG-60).
  String extractPlainText() {
    final buffer = StringBuffer();
    for (var r = 0; r < cells.length; r++) {
      final row = cells[r];
      var wroteInRow = false;
      for (var c = 0; c < row.length; c++) {
        final t = row[c].effectiveText.trim();
        if (t.isEmpty) continue;
        if (wroteInRow) {
          buffer.write(' ');
        } else if (buffer.isNotEmpty) {
          buffer.write('\n');
        }
        buffer.write(t);
        wroteInRow = true;
      }
    }
    return buffer.toString();
  }

  List<List<TableCellData>> _cloneCells() =>
      cells.map((r) => List<TableCellData>.of(r)).toList();

  TableEmbedData _withCells(List<List<TableCellData>> nextCells) =>
      TableEmbedData(
        rows: rows,
        cols: cols,
        headingRow: headingRow,
        headingCol: headingCol,
        cells: nextCells,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rows': rows,
    'cols': cols,
    'headingRow': headingRow,
    'headingCol': headingCol,
    'cells': cells.map((r) => r.map((c) => c.toJson()).toList()).toList(),
  };

  String toJsonString() => jsonEncode(toJson());

  BlockEmbed toBlockEmbed() => BlockEmbed(NoteEmbedTypes.table, toJsonString());

  static TableEmbedData? tryFromPayload(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final rowsNum = decoded['rows'];
      final colsNum = decoded['cols'];
      if (rowsNum is! num || rowsNum != rowsNum.toInt()) return null;
      if (colsNum is! num || colsNum != colsNum.toInt()) return null;
      final rows = rowsNum.toInt();
      final cols = colsNum.toInt();
      if (rows < kMinTableRows ||
          rows > kMaxTableRows ||
          cols < kMinTableCols ||
          cols > kMaxTableCols) {
        return null;
      }
      final headingRow = decoded['headingRow'];
      final headingCol = decoded['headingCol'];
      if (headingRow != null && headingRow is! bool) return null;
      if (headingCol != null && headingCol is! bool) return null;

      final rawCells = decoded['cells'];
      if (rawCells is! List || rawCells.length != rows) return null;
      final parsedCells = <List<TableCellData>>[];
      for (final rawRow in rawCells) {
        if (rawRow is! List || rawRow.length != cols) return null;
        final parsedRow = <TableCellData>[];
        for (final rawCell in rawRow) {
          final cell = TableCellData.tryFromJson(rawCell);
          if (cell == null) return null;
          parsedRow.add(cell);
        }
        parsedCells.add(parsedRow);
      }

      return TableEmbedData(
        rows: rows,
        cols: cols,
        headingRow: (headingRow as bool?) ?? true,
        headingCol: (headingCol as bool?) ?? false,
        cells: parsedCells,
      );
    } catch (_) {
      return null;
    }
  }
}
