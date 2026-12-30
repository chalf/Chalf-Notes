// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../app/l10n.dart';
import '../../../data/note_json_codec.dart';
import '../../../domain/embeds.dart';
import '../text/presets.dart';
import 'media_actions.dart';

/// Table column-layout constants:
/// - Up to 5 columns split available page width evenly if each column stays
///   at or above [kMinTableColumnWidth].
/// - More than 5 columns (or narrow viewports where a column would drop below
///   [kMinTableColumnWidth]) enable horizontal scrolling inside the table.
const int kMaxTableColumnsWithoutScroll = 5;
const double kMinTableColumnWidth = 84.0;

const List<String> kTableCellBgSwatches = <String>[
  '#FFF9C4', // Soft Yellow
  '#E3F2FD', // Soft Blue
  '#E8F5E9', // Soft Green
  '#FCE4EC', // Soft Pink
  '#F3E5F5', // Soft Purple
  '#ECEFF1', // Soft Gray
];

class TableCellFocusNode extends FocusNode {}

typedef ActiveTableCellCallback =
    void Function(QuillController? controller, VoidCallback? onMutated);

/// Search match span inside a single table cell (BUG-53).
@immutable
class TableCellHighlight {
  const TableCellHighlight({
    required this.start,
    required this.end,
    required this.isActive,
  });

  final int start;
  final int end;
  final bool isActive;
}

/// Renders an interactive inline `table` `BlockEmbed` inside `QuillEditor`.
///
/// Performance (PERF-8):
/// - Inactive cells render as lightweight [RichText] widgets (0 editors).
/// - At most ONE [QuillController] + [QuillEditor] is mounted for the single
///   actively-edited cell, supporting full rich-text formatting via
///   `BottomFormatBar` while keeping 20×20 tables fast and memory-light.
class NoteTableEmbedBuilder extends EmbedBuilder {
  NoteTableEmbedBuilder({
    required this.onUpdateTable,
    required this.onDeleteEmbed,
    this.flushCallbacks,
    this.shouldAutoFocusOffset,
    this.onAutoFocusConsumed,
    this.onActiveCellChanged,
    this.onPendingEditsChanged,
    this.searchHighlightsForTable,
    this.activeSearchCellForTable,
    this.searchNavigationEpoch = 0,
  });

  final void Function(int documentOffset, TableEmbedData updated) onUpdateTable;
  final void Function(int documentOffset) onDeleteEmbed;

  /// Optional registry where mounted tables register a synchronous flush
  /// callback so `EditorScreen` can commit any debounced cell edits before
  /// saving, Undo/Redo, deleting, or navigating away (BUG-57, BUG-58).
  final Set<VoidCallback>? flushCallbacks;

  /// Returns `true` when the newly created table at `documentOffset` should
  /// immediately focus cell `(0, 0)` on mount.
  final bool Function(int documentOffset)? shouldAutoFocusOffset;
  final VoidCallback? onAutoFocusConsumed;

  /// Notifies `EditorScreen` whenever a table cell gains or loses focus so
  /// `RichTextController` / `BottomFormatBar` targets that cell.
  final ActiveTableCellCallback? onActiveCellChanged;

  /// Notifies `EditorScreen` when any cell has uncommitted debounced text so
  /// AppBar Undo enables immediately (BUG-57).
  final ValueChanged<bool>? onPendingEditsChanged;

  /// Optional search highlights per `(row, col)` for this table (BUG-53).
  final Map<(int, int), List<TableCellHighlight>> Function(int documentOffset)?
  searchHighlightsForTable;

  /// Optional active search hit cell `(row, col)` to scroll into view (BUG-53).
  final (int, int)? Function(int documentOffset)? activeSearchCellForTable;

  /// Increments whenever the user navigates search hits so the table scrolls
  /// the active cell into view cleanly.
  final int searchNavigationEpoch;

  @override
  String get key => NoteEmbedTypes.table;

  @override
  bool get expanded => true;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = TableEmbedData.tryFromPayload(embedContext.node.value.data);
    if (data == null) {
      return const SizedBox.shrink();
    }
    final offset = embedContext.node.documentOffset;
    final autoFocus =
        !embedContext.readOnly &&
        (shouldAutoFocusOffset?.call(offset) ?? false);
    final highlights =
        searchHighlightsForTable?.call(offset) ??
        const <(int, int), List<TableCellHighlight>>{};
    final activeSearchCell = activeSearchCellForTable?.call(offset);

    // A cell is an independent text input. Isolate its hit path from Quill's
    // outer text gesture recognizers so 1 tap focuses the cell immediately,
    // and keep its focus branch parallel to Quill so only one cursor shows.
    return EmbedHitBoundary(
      child: Focus(
        parentNode: FocusScope.of(context, createDependency: false),
        canRequestFocus: false,
        child: _TableEmbedView(
          // Key by document offset so editing cell text in-place preserves focus
          // and active cell controller across embed updates.
          key: ValueKey('table-embed-$offset'),
          data: data,
          readOnly: embedContext.readOnly,
          autoFocusFirstCell: autoFocus,
          onAutoFocusConsumed: onAutoFocusConsumed,
          onActiveCellChanged: onActiveCellChanged,
          onPendingEditsChanged: onPendingEditsChanged,
          flushCallbacks: flushCallbacks,
          searchHighlights: highlights,
          activeSearchCell: activeSearchCell,
          searchNavigationEpoch: searchNavigationEpoch,
          onUpdate: (updated) => onUpdateTable(offset, updated),
          onDelete: () => onDeleteEmbed(offset),
        ),
      ),
    );
  }
}

class _TableEmbedView extends StatefulWidget {
  const _TableEmbedView({
    super.key,
    required this.data,
    required this.readOnly,
    this.autoFocusFirstCell = false,
    this.onAutoFocusConsumed,
    this.onActiveCellChanged,
    this.onPendingEditsChanged,
    this.flushCallbacks,
    this.searchHighlights = const <(int, int), List<TableCellHighlight>>{},
    this.activeSearchCell,
    this.searchNavigationEpoch = 0,
    required this.onUpdate,
    required this.onDelete,
  });

  final TableEmbedData data;
  final bool readOnly;
  final bool autoFocusFirstCell;
  final VoidCallback? onAutoFocusConsumed;
  final ActiveTableCellCallback? onActiveCellChanged;
  final ValueChanged<bool>? onPendingEditsChanged;
  final Set<VoidCallback>? flushCallbacks;
  final Map<(int, int), List<TableCellHighlight>> searchHighlights;
  final (int, int)? activeSearchCell;
  final int searchNavigationEpoch;
  final ValueChanged<TableEmbedData> onUpdate;
  final VoidCallback onDelete;

  @override
  State<_TableEmbedView> createState() => _TableEmbedViewState();
}

class _TableEmbedViewState extends State<_TableEmbedView> {
  static const Duration _commitDebounce = Duration(milliseconds: 150);

  // Single active editor resources (PERF-8).
  (int, int)? _editingCell;
  QuillController? _activeController;
  StreamSubscription<DocChange>? _activeDocSub;
  TableCellFocusNode? _activeFocusNode;
  ScrollController? _activeScrollController;
  String? _lastActiveCellSnapshot;

  // Keys used only when scrolling a specific cell into view during search.
  final Map<(int, int), GlobalKey> _cellBoxKeys = <(int, int), GlobalKey>{};

  int _activeRow = 0;
  int _activeCol = 0;
  Timer? _commitTimer;
  TableEmbedData? _draftTable;
  late TableEmbedData _lastCommittedTable;
  bool _isSyncingCell = false;
  int _lastScrolledSearchEpoch = -1;

  @override
  void initState() {
    super.initState();
    _lastCommittedTable = widget.data;
    widget.flushCallbacks?.add(_flushPendingEdits);
    if (widget.autoFocusFirstCell && !widget.readOnly) {
      _mountActiveCellEditor(0, 0);
      _scheduleAutoFocusFirstCell();
    }
    _maybeScrollActiveSearchCell();
  }

  @override
  void didUpdateWidget(covariant _TableEmbedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.flushCallbacks != widget.flushCallbacks) {
      oldWidget.flushCallbacks?.remove(_flushPendingEdits);
      widget.flushCallbacks?.add(_flushPendingEdits);
    }

    _activeRow = _activeRow.clamp(0, widget.data.rows - 1);
    _activeCol = _activeCol.clamp(0, widget.data.cols - 1);

    if (_draftTable == null) {
      _lastCommittedTable = widget.data;
    }

    if (widget.readOnly && _editingCell != null) {
      _disposeActiveCellEditor(notifyParent: true);
    } else if (_editingCell != null) {
      final (er, ec) = _editingCell!;
      if (er >= widget.data.rows || ec >= widget.data.cols) {
        _disposeActiveCellEditor(notifyParent: true);
      } else if (_draftTable == null) {
        final cell = widget.data.cellAt(er, ec);
        final snapshot = _snapshotKeyForCell(cell);
        if (_lastActiveCellSnapshot != snapshot && _activeController != null) {
          // External update (e.g. Undo/Redo or row/col shift): sync the active
          // cell document without recreating the FocusNode.
          _isSyncingCell = true;
          try {
            final nextDoc = _buildCellDocument(cell);
            final end = math.max(0, nextDoc.length - 1);
            _activeController!.document = nextDoc;
            _activeController!.updateSelection(
              TextSelection.collapsed(offset: end),
              ChangeSource.local,
            );
            _lastActiveCellSnapshot = snapshot;
            _attachActiveDocListener(er, ec, _activeController!);
          } finally {
            _isSyncingCell = false;
          }
        }
      }
    }

    if (widget.autoFocusFirstCell &&
        !oldWidget.autoFocusFirstCell &&
        !widget.readOnly) {
      _mountActiveCellEditor(0, 0);
      _scheduleAutoFocusFirstCell();
    }

    _maybeScrollActiveSearchCell();
  }

  void _maybeScrollActiveSearchCell() {
    final target = widget.activeSearchCell;
    if (target == null ||
        widget.searchNavigationEpoch == _lastScrolledSearchEpoch) {
      return;
    }
    _lastScrolledSearchEpoch = widget.searchNavigationEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _cellBoxKeys[target]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _scheduleAutoFocusFirstCell() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.readOnly) return;
      widget.onAutoFocusConsumed?.call();
      _focusCell(0, 0);
    });
  }

  void _mountActiveCellEditor(int r, int c) {
    if (_editingCell == (r, c) && _activeController != null) return;
    _flushPendingEdits();
    _disposeActiveCellEditor(notifyParent: false);

    final source = _draftTable ?? _lastCommittedTable;
    final cell = source.cellAt(r, c);
    final doc = _buildCellDocument(cell);
    final ctrl = QuillController(
      document: doc,
      selection: TextSelection.collapsed(offset: math.max(0, doc.length - 1)),
      readOnly: widget.readOnly,
    );
    final focus = TableCellFocusNode();
    final scroll = ScrollController();

    focus.addListener(() {
      if (focus.hasFocus) {
        widget.onActiveCellChanged?.call(ctrl, _commitActiveCellImmediately);
      } else {
        _flushPendingEdits();
      }
    });

    _editingCell = (r, c);
    _activeRow = r;
    _activeCol = c;
    _activeController = ctrl;
    _activeFocusNode = focus;
    _activeScrollController = scroll;
    _lastActiveCellSnapshot = _snapshotKeyForCell(cell);
    _attachActiveDocListener(r, c, ctrl);
  }

  void _disposeActiveCellEditor({required bool notifyParent}) {
    final hadFocus = _activeFocusNode?.hasFocus ?? false;
    _activeDocSub?.cancel();
    _activeDocSub = null;
    _activeController?.dispose();
    _activeController = null;
    _activeFocusNode?.dispose();
    _activeFocusNode = null;
    _activeScrollController?.dispose();
    _activeScrollController = null;
    _editingCell = null;
    _lastActiveCellSnapshot = null;
    if (notifyParent && hadFocus) {
      widget.onActiveCellChanged?.call(null, null);
    }
  }

  void _focusCell(int r, int c) {
    if (widget.readOnly) return;
    final switched = _editingCell != (r, c) || _activeController == null;
    if (switched) {
      setState(() {
        _mountActiveCellEditor(r, c);
      });
    } else if (_activeRow != r || _activeCol != c) {
      setState(() {
        _activeRow = r;
        _activeCol = c;
      });
    }

    final ctrl = _activeController;
    final node = _activeFocusNode;
    if (ctrl != null && !ctrl.selection.isValid) {
      final end = math.max(0, ctrl.document.length - 1);
      ctrl.updateSelection(
        TextSelection.collapsed(offset: end),
        ChangeSource.local,
      );
    }
    if (ctrl != null) {
      widget.onActiveCellChanged?.call(ctrl, _commitActiveCellImmediately);
    }
    if (switched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _editingCell != (r, c)) return;
        final activeNode = _activeFocusNode;
        if (activeNode != null && !activeNode.hasFocus) {
          activeNode.requestFocus();
        }
      });
    } else if (node != null && !node.hasFocus) {
      node.requestFocus();
    }
  }

  Document _buildCellDocument(TableCellData cell) {
    if (cell.deltaJson != null) {
      final parsed = NoteJsonCodec.tryParseDeltaJson(cell.deltaJson!);
      if (parsed != null) return parsed;
    }
    final doc = Document();
    final text = cell.effectiveText;
    if (text.isNotEmpty) {
      doc.insert(0, text);
    }
    return doc;
  }

  String _snapshotKeyForCell(TableCellData cell) =>
      cell.deltaJson ??
      jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{'insert': '${cell.effectiveText}\n'},
      ]);

  (String, String?) _extractCellContent(QuillController ctrl) {
    final rawPlain = ctrl.document.toPlainText();
    final text = rawPlain.endsWith('\n')
        ? rawPlain.substring(0, rawPlain.length - 1)
        : rawPlain;
    final deltaList = ctrl.document.toDelta().toJson();
    final isPlainOnly =
        deltaList.length == 1 &&
        deltaList.first.length == 1 &&
        deltaList.first['insert'] is String;
    final deltaJson = isPlainOnly ? null : jsonEncode(deltaList);
    return (text, deltaJson);
  }

  void _attachActiveDocListener(int r, int c, QuillController ctrl) {
    _activeDocSub?.cancel();
    _activeDocSub = ctrl.document.changes.listen((_) {
      if (_isSyncingCell || widget.readOnly || _editingCell != (r, c)) return;
      _scheduleActiveCellCommit(r, c, ctrl);
    });
  }

  void _setDraftTable(TableEmbedData? next) {
    final wasPending = _draftTable != null;
    _draftTable = next;
    final isPending = _draftTable != null;
    if (wasPending != isPending) {
      widget.onPendingEditsChanged?.call(isPending);
    }
  }

  void _scheduleActiveCellCommit(int r, int c, QuillController ctrl) {
    final (text, deltaJson) = _extractCellContent(ctrl);
    _lastActiveCellSnapshot =
        deltaJson ??
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'insert': '$text\n'},
        ]);
    // Always compare against _draftTable ?? _lastCommittedTable (never stale
    // widget.data) so an async Document.changes microtask after an immediate
    // format commit never queues a duplicate history entry (BUG-59).
    final base = _draftTable ?? _lastCommittedTable;
    final next = base.updateCellContent(r, c, text: text, deltaJson: deltaJson);
    if (identical(next, base)) return;
    _setDraftTable(next);
    _commitTimer?.cancel();
    _commitTimer = Timer(_commitDebounce, _flushPendingEdits);
  }

  void _commitActiveCellImmediately() {
    if (widget.readOnly || _editingCell == null || _activeController == null) {
      return;
    }
    final (r, c) = _editingCell!;
    final ctrl = _activeController!;
    final (text, deltaJson) = _extractCellContent(ctrl);
    _lastActiveCellSnapshot =
        deltaJson ??
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'insert': '$text\n'},
        ]);
    final base = _draftTable ?? _lastCommittedTable;
    final next = base.updateCellContent(r, c, text: text, deltaJson: deltaJson);
    if (identical(next, base)) return;
    _commitTimer?.cancel();
    _commitTimer = null;
    _setDraftTable(null);
    _lastCommittedTable = next;
    widget.onUpdate(next);
  }

  void _flushPendingEdits() {
    _commitTimer?.cancel();
    _commitTimer = null;
    final pending = _draftTable;
    if (pending == null) return;
    _setDraftTable(null);
    _lastCommittedTable = pending;
    widget.onUpdate(pending);
  }

  void _applyImmediateMutation(
    TableEmbedData Function(TableEmbedData current) mutate,
  ) {
    final base = _draftTable ?? _lastCommittedTable;
    _commitTimer?.cancel();
    _commitTimer = null;
    _setDraftTable(null);
    final next = mutate(base);
    _lastCommittedTable = next;
    widget.onUpdate(next);
  }

  void _handleDeleteTable() {
    // BUG-58: Commit any pending debounced cell text as its own history step
    // BEFORE deleting the table so Undo restores the table with typed text.
    _flushPendingEdits();
    widget.onDelete();
  }

  @override
  void dispose() {
    _commitTimer?.cancel();
    widget.flushCallbacks?.remove(_flushPendingEdits);
    if (_draftTable != null) {
      _draftTable = null;
      final notifyPending = widget.onPendingEditsChanged;
      if (notifyPending != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => notifyPending(false));
      }
    }
    final hadFocus = _activeFocusNode?.hasFocus ?? false;
    _disposeActiveCellEditor(notifyParent: false);
    if (hadFocus) {
      final notifyActive = widget.onActiveCellChanged;
      if (notifyActive != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => notifyActive(null, null),
        );
      }
    }
    super.dispose();
  }

  Color? _parseHex(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    final clean = hex.startsWith('#') ? hex.substring(1) : hex;
    final full = clean.length == 6 ? 'FF$clean' : clean;
    final value = int.tryParse(full, radix: 16);
    return value == null ? null : Color(value);
  }

  DefaultStyles _buildCellStyles(
    ThemeData theme, {
    required bool isHeader,
    required bool hasLightCustomBg,
  }) {
    final base = buildChalfEditorStyles(theme);
    final baseParagraph = base.paragraph!;
    final textColor = hasLightCustomBg
        ? Colors.black87
        : theme.colorScheme.onSurface;
    return base.merge(
      DefaultStyles(
        paragraph: DefaultTextBlockStyle(
          baseParagraph.style.copyWith(
            fontSize: 14,
            height: 1.4,
            fontWeight: isHeader ? FontWeight.w600 : FontWeight.w400,
            color: textColor,
          ),
          HorizontalSpacing.zero,
          VerticalSpacing.zero,
          VerticalSpacing.zero,
          null,
        ),
      ),
    );
  }

  /// Renders an inactive cell as lightweight per-paragraph [RichText] widgets
  /// preserving inline formatting, per-paragraph alignment/lists/indent/header
  /// (BUG-64), and search hit highlights (PERF-8, BUG-53).
  Widget _buildStaticCellContent(
    BuildContext context, {
    required int row,
    required int col,
    required TableCellData cell,
    required bool isHeader,
    required bool hasLightCustomBg,
    required List<TableCellHighlight> highlights,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final baseStyle = TextStyle(
      fontSize: 14,
      height: 1.4,
      fontWeight: isHeader ? FontWeight.w600 : FontWeight.w400,
      color: hasLightCustomBg ? Colors.black87 : theme.colorScheme.onSurface,
    );

    final activeHitBg = isDark
        ? const Color(0xCCFF8F00)
        : const Color(0xCCFB8C00);
    final inactiveHitBg = isDark
        ? const Color(0x77FFD54F)
        : const Color(0x99FFE082);

    final defaultAlign = switch (cell.align) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.left,
    };

    // Parse Delta ops into per-paragraph structures so each paragraph keeps
    // its own block attributes (`align`, `list`, `indent`, `header`) (BUG-64).
    final paragraphs =
        <
          ({
            List<({String text, TextStyle style, int startOffset})> segments,
            TextAlign align,
            String? listType,
            int indent,
            int? header,
          })
        >[];

    if (cell.deltaJson != null) {
      try {
        final decoded = jsonDecode(cell.deltaJson!) as List<dynamic>;
        var currentSegs =
            <({String text, TextStyle style, int startOffset})>[];
        var offset = 0;

        for (final op in decoded) {
          if (op is! Map || op['insert'] is! String) continue;
          final raw = op['insert'] as String;
          final attrs = op['attributes'] as Map?;
          final parts = raw.split('\n');

          for (var i = 0; i < parts.length; i++) {
            final part = parts[i];
            if (part.isNotEmpty) {
              currentSegs.add((
                text: part,
                style: _styleFromAttrs(baseStyle, attrs),
                startOffset: offset,
              ));
              offset += part.length;
            }
            if (i < parts.length - 1) {
              final blockAlign = attrs != null && attrs['align'] is String
                  ? switch (attrs['align']) {
                      'center' => TextAlign.center,
                      'right' => TextAlign.right,
                      'justify' => TextAlign.justify,
                      _ => TextAlign.left,
                    }
                  : defaultAlign;
              final listType = attrs?['list'] is String
                  ? attrs!['list'] as String
                  : null;
              final indent = attrs?['indent'] is num
                  ? (attrs!['indent'] as num).toInt().clamp(0, 16)
                  : 0;
              final header = attrs?['header'] is num
                  ? (attrs!['header'] as num).toInt()
                  : null;
              paragraphs.add((
                segments: currentSegs,
                align: blockAlign,
                listType: listType,
                indent: indent,
                header: header,
              ));
              currentSegs =
                  <({String text, TextStyle style, int startOffset})>[];
              offset += 1; // '\n'
            }
          }
        }
        if (currentSegs.isNotEmpty) {
          paragraphs.add((
            segments: currentSegs,
            align: defaultAlign,
            listType: null,
            indent: 0,
            header: null,
          ));
        }
      } catch (_) {
        paragraphs.clear();
      }
    }

    if (paragraphs.isEmpty && cell.effectiveText.isNotEmpty) {
      final lines = cell.effectiveText.split('\n');
      var offset = 0;
      for (final line in lines) {
        paragraphs.add((
          segments: line.isEmpty
              ? const <({String text, TextStyle style, int startOffset})>[]
              : <({String text, TextStyle style, int startOffset})>[
                  (text: line, style: baseStyle, startOffset: offset),
                ],
          align: defaultAlign,
          listType: null,
          indent: 0,
          header: null,
        ));
        offset += line.length + 1;
      }
    }

    final hasAnyText = paragraphs.any((p) => p.segments.isNotEmpty);
    if (paragraphs.isEmpty || (!hasAnyText && paragraphs.length == 1)) {
      // Maintain single-line minimum height matching an empty editor.
      return Text(
        ' ',
        key: Key('table_cell_${row}_$col'),
        textAlign: paragraphs.isNotEmpty ? paragraphs.first.align : defaultAlign,
        style: baseStyle.copyWith(color: Colors.transparent),
      );
    }

    var orderedIndex = 0;
    Widget buildParagraphWidget(
      int index, {
      Key? widgetKey,
    }) {
      final para = paragraphs[index];
      if (para.listType == 'ordered') {
        orderedIndex++;
      } else {
        orderedIndex = 0;
      }

      final paraBaseStyle = switch (para.header) {
        1 => baseStyle.copyWith(fontSize: 21, fontWeight: FontWeight.w700),
        2 => baseStyle.copyWith(fontSize: 19, fontWeight: FontWeight.w700),
        3 => baseStyle.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        _ => baseStyle,
      };

      final spans = <InlineSpan>[];
      final prefix = switch (para.listType) {
        'bullet' => '• ',
        'ordered' => '$orderedIndex. ',
        'unchecked' => '☐ ',
        'checked' => '☑ ',
        _ => null,
      };
      if (prefix != null) {
        spans.add(TextSpan(text: prefix, style: paraBaseStyle));
      }

      if (para.segments.isEmpty) {
        spans.add(
          TextSpan(
            text: ' ',
            style: paraBaseStyle.copyWith(color: Colors.transparent),
          ),
        );
      } else if (highlights.isEmpty) {
        for (final seg in para.segments) {
          spans.add(
            TextSpan(
              text: seg.text,
              style: para.header != null
                  ? seg.style.copyWith(
                      fontSize: paraBaseStyle.fontSize,
                      fontWeight: paraBaseStyle.fontWeight,
                    )
                  : seg.style,
            ),
          );
        }
      } else {
        for (final seg in para.segments) {
          final segStart = seg.startOffset;
          final segEnd = segStart + seg.text.length;
          final effectiveSegStyle = para.header != null
              ? seg.style.copyWith(
                  fontSize: paraBaseStyle.fontSize,
                  fontWeight: paraBaseStyle.fontWeight,
                )
              : seg.style;

          final boundaries = <int>{segStart, segEnd};
          for (final h in highlights) {
            if (h.end > segStart && h.start < segEnd) {
              boundaries.add(h.start.clamp(segStart, segEnd));
              boundaries.add(h.end.clamp(segStart, segEnd));
            }
          }
          final sorted = boundaries.toList()..sort();
          for (var i = 0; i < sorted.length - 1; i++) {
            final a = sorted[i];
            final b = sorted[i + 1];
            if (b <= a) continue;
            TableCellHighlight? matched;
            for (final h in highlights) {
              if (h.start <= a && h.end >= b) {
                matched = h;
                if (h.isActive) break;
              }
            }
            final slice = seg.text.substring(a - segStart, b - segStart);
            spans.add(
              TextSpan(
                text: slice,
                style: matched == null
                    ? effectiveSegStyle
                    : effectiveSegStyle.copyWith(
                        backgroundColor: matched.isActive
                            ? activeHitBg
                            : inactiveHitBg,
                      ),
              ),
            );
          }
        }
      }

      Widget rich = RichText(
        key: para.indent > 0 ? null : widgetKey,
        textAlign: para.align,
        textScaler: MediaQuery.textScalerOf(context),
        text: TextSpan(style: paraBaseStyle, children: spans),
      );
      if (para.indent > 0) {
        rich = Padding(
          key: widgetKey,
          padding: EdgeInsets.only(left: para.indent * 14.0),
          child: rich,
        );
      }
      return rich;
    }

    if (paragraphs.length == 1) {
      return buildParagraphWidget(0, widgetKey: Key('table_cell_${row}_$col'));
    }

    return Column(
      key: Key('table_cell_${row}_$col'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: List<Widget>.generate(
        paragraphs.length,
        (i) => buildParagraphWidget(i),
      ),
    );
  }

  TextStyle _styleFromAttrs(TextStyle base, Map<dynamic, dynamic>? attrs) {
    if (attrs == null || attrs.isEmpty) return base;
    final decorations = <TextDecoration>[];
    if (attrs['underline'] == true) decorations.add(TextDecoration.underline);
    if (attrs['strike'] == true) decorations.add(TextDecoration.lineThrough);

    double? fontSize;
    final rawSize = attrs['size'];
    if (rawSize is num) {
      fontSize = rawSize.toDouble();
    } else if (rawSize is String) {
      fontSize = double.tryParse(rawSize);
    }

    return base.copyWith(
      fontWeight: attrs['bold'] == true ? FontWeight.w700 : null,
      fontStyle: attrs['italic'] == true ? FontStyle.italic : null,
      decoration: decorations.isEmpty
          ? null
          : TextDecoration.combine(decorations),
      color: attrs['color'] is String ? _parseHex(attrs['color'] as String) : null,
      backgroundColor: attrs['background'] is String
          ? _parseHex(attrs['background'] as String)
          : null,
      fontSize: fontSize,
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    final data = widget.data;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const Key('table_add_row_below_button'),
                tooltip: strings.tableAddRowBelow,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const _TableSvgIcon(
                  'assets/app_icons/row-insert-bottom.svg',
                ),
                onPressed: data.rows < kMaxTableRows
                    ? () => _applyImmediateMutation(
                        (d) => d.insertRow(_activeRow + 1),
                      )
                    : null,
              ),
              IconButton(
                key: const Key('table_delete_row_button'),
                tooltip: strings.tableDeleteRow,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const _TableSvgIcon('assets/app_icons/row-remove.svg'),
                onPressed: data.rows > kMinTableRows
                    ? () => _applyImmediateMutation(
                        (d) => d.deleteRow(_activeRow),
                      )
                    : null,
              ),
              IconButton(
                key: const Key('table_add_col_right_button'),
                tooltip: strings.tableAddColRight,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const _TableSvgIcon(
                  'assets/app_icons/column-insert-right.svg',
                ),
                onPressed: data.cols < kMaxTableCols
                    ? () => _applyImmediateMutation(
                        (d) => d.insertColumn(_activeCol + 1),
                      )
                    : null,
              ),
              IconButton(
                key: const Key('table_delete_col_button'),
                tooltip: strings.tableDeleteCol,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const _TableSvgIcon(
                  'assets/app_icons/column-remove.svg',
                ),
                onPressed: data.cols > kMinTableCols
                    ? () => _applyImmediateMutation(
                        (d) => d.deleteColumn(_activeCol),
                      )
                    : null,
              ),
              IconButton(
                key: const Key('table_toggle_header_button'),
                tooltip: strings.tableToggleHeader,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                isSelected: data.headingRow,
                icon: _TableSvgIcon(
                  'assets/app_icons/layout-navbar.svg',
                  color: data.headingRow ? theme.colorScheme.primary : null,
                ),
                onPressed: () =>
                    _applyImmediateMutation((d) => d.toggleHeadingRow()),
              ),
              PopupMenuButton<String>(
                key: const Key('table_cell_bg_button'),
                tooltip: strings.tableCellBg,
                iconSize: 18,
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.format_color_fill_rounded, size: 18),
                onSelected: (value) {
                  final bg = value == 'clear' ? null : value;
                  _applyImmediateMutation(
                    (d) => d.updateCellBg(_activeRow, _activeCol, bg),
                  );
                },
                itemBuilder: (_) => <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(
                    value: 'clear',
                    child: Row(
                      children: [
                        const Icon(Icons.format_color_reset_outlined, size: 18),
                        const SizedBox(width: 8),
                        Text(strings.fmtNoHighlight),
                      ],
                    ),
                  ),
                  ...kTableCellBgSwatches.map(
                    (hex) => PopupMenuItem<String>(
                      value: hex,
                      child: Row(
                        children: [
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: _parseHex(hex),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.colorScheme.outlineVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(hex),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              IconButton(
                key: const Key('table_delete_button'),
                tooltip: strings.tableDelete,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.colorScheme.error,
                ),
                onPressed: _handleDeleteTable,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _draftTable ?? widget.data;
    final borderColor = theme.colorScheme.outlineVariant;
    final headerBg = theme.colorScheme.primaryContainer.withValues(alpha: 0.45);
    final activeBorderColor = theme.colorScheme.primary;
    final searchHighlightBorder = theme.brightness == Brightness.dark
        ? const Color(0xFFFFA000)
        : const Color(0xFFFB8C00);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 320.0;
            final scrollColumnWidth = math.max(
              kMinTableColumnWidth,
              (availableWidth - 2) / kMaxTableColumnsWithoutScroll,
            );
            final needsHorizontalScroll =
                data.cols > kMaxTableColumnsWithoutScroll ||
                (availableWidth / data.cols) < kMinTableColumnWidth;
            final colWidth = needsHorizontalScroll
                ? scrollColumnWidth
                : (availableWidth - 2) / data.cols;

            final tableWidget = Table(
              defaultColumnWidth: FixedColumnWidth(colWidth),
              defaultVerticalAlignment:
                  TableCellVerticalAlignment.intrinsicHeight,
              border: TableBorder.symmetric(
                inside: BorderSide(color: borderColor, width: 1),
              ),
              children: List<TableRow>.generate(data.rows, (r) {
                final isHeaderRow = data.headingRow && r == 0;
                return TableRow(
                  children: List<Widget>.generate(data.cols, (c) {
                    final cell = data.cellAt(r, c);
                    final isHeaderCol = data.headingCol && c == 0;
                    final isHeader = isHeaderRow || isHeaderCol;
                    final isEditingThisCell =
                        !widget.readOnly &&
                        _editingCell == (r, c) &&
                        _activeController != null;
                    final isActive =
                        !widget.readOnly && r == _activeRow && c == _activeCol;
                    final cellHighlights =
                        widget.searchHighlights[(r, c)] ??
                        const <TableCellHighlight>[];
                    final isSearchActiveCell = widget.activeSearchCell == (r, c);
                    final customBg = _parseHex(cell.bg);
                    final cellBg = customBg ?? (isHeader ? headerBg : null);
                    final boxKey = isSearchActiveCell
                        ? _cellBoxKeys.putIfAbsent((r, c), GlobalKey.new)
                        : null;

                    return GestureDetector(
                      key: Key('table_cell_box_${r}_$c'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _focusCell(r, c),
                      child: Container(
                        key: boxKey,
                        decoration: BoxDecoration(
                          color: cellBg,
                          border: isSearchActiveCell
                              ? Border.all(
                                  color: searchHighlightBorder,
                                  width: 2.0,
                                )
                              : (isActive
                                    ? Border.all(
                                        color: activeBorderColor.withValues(
                                          alpha: 0.6,
                                        ),
                                        width: 1.5,
                                      )
                                    : null),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: isEditingThisCell
                            ? QuillEditor(
                                key: Key('table_cell_${r}_$c'),
                                controller: _activeController!,
                                focusNode: _activeFocusNode!,
                                scrollController: _activeScrollController!,
                                config: QuillEditorConfig(
                                  scrollable: false,
                                  padding: EdgeInsets.zero,
                                  customStyles: _buildCellStyles(
                                    theme,
                                    isHeader: isHeader,
                                    hasLightCustomBg: customBg != null,
                                  ),
                                ),
                              )
                            : _buildStaticCellContent(
                                context,
                                row: r,
                                col: c,
                                cell: cell,
                                isHeader: isHeader,
                                hasLightCustomBg: customBg != null,
                                highlights: cellHighlights,
                              ),
                      ),
                    );
                  }),
                );
              }),
            );

            return Container(
              key: const Key('table_embed_container'),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderColor),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!widget.readOnly) _buildToolbar(context),
                  if (needsHorizontalScroll)
                    SingleChildScrollView(
                      key: const Key('table_horizontal_scroll'),
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: colWidth * data.cols,
                        child: tableWidget,
                      ),
                    )
                  else
                    tableWidget,
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _TableSvgIcon extends StatelessWidget {
  const _TableSvgIcon(this.assetPath, {this.color});

  final String assetPath;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final size = iconTheme.size ?? 18;
    final resolvedColor =
        color ??
        iconTheme.color ??
        Theme.of(context).colorScheme.onSurfaceVariant;
    return SvgPicture.asset(
      assetPath,
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(resolvedColor, BlendMode.srcIn),
    );
  }
}
