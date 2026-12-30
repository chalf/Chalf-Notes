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

/// Renders an interactive inline `table` `BlockEmbed` inside `QuillEditor`.
///
/// Each cell hosts its own lightweight [QuillController] + [QuillEditor] so
/// the bottom formatting bar (bold, italic, underline, strikethrough, colors,
/// font size, presets, lists, alignment, indent) works seamlessly inside cells.
class NoteTableEmbedBuilder extends EmbedBuilder {
  NoteTableEmbedBuilder({
    required this.onUpdateTable,
    required this.onDeleteEmbed,
    this.flushCallbacks,
    this.shouldAutoFocusOffset,
    this.onAutoFocusConsumed,
    this.onActiveCellChanged,
  });

  final void Function(int documentOffset, TableEmbedData updated) onUpdateTable;
  final void Function(int documentOffset) onDeleteEmbed;

  /// Optional registry where mounted tables register a synchronous flush
  /// callback so `EditorScreen` can commit any debounced cell edits before
  /// saving or navigating away.
  final Set<VoidCallback>? flushCallbacks;

  /// Returns `true` when the newly created table at `documentOffset` should
  /// immediately focus cell `(0, 0)` on mount.
  final bool Function(int documentOffset)? shouldAutoFocusOffset;
  final VoidCallback? onAutoFocusConsumed;

  /// Notifies `EditorScreen` whenever a table cell gains focus so
  /// `RichTextController` / `BottomFormatBar` targets that cell.
  final ActiveTableCellCallback? onActiveCellChanged;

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
    // A cell is an independent text input. Isolate its hit path from Quill's
    // outer text gesture recognizers so 1 tap focuses the cell immediately,
    // and keep its focus branch parallel to Quill so only one cursor shows.
    return EmbedHitBoundary(
      child: Focus(
        parentNode: FocusScope.of(context, createDependency: false),
        canRequestFocus: false,
        child: _TableEmbedView(
          // Key by document offset so editing cell text in-place preserves focus
          // and cell controllers across embed updates.
          key: ValueKey('table-embed-$offset'),
          data: data,
          readOnly: embedContext.readOnly,
          autoFocusFirstCell: autoFocus,
          onAutoFocusConsumed: onAutoFocusConsumed,
          onActiveCellChanged: onActiveCellChanged,
          flushCallbacks: flushCallbacks,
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
    this.flushCallbacks,
    required this.onUpdate,
    required this.onDelete,
  });

  final TableEmbedData data;
  final bool readOnly;
  final bool autoFocusFirstCell;
  final VoidCallback? onAutoFocusConsumed;
  final ActiveTableCellCallback? onActiveCellChanged;
  final Set<VoidCallback>? flushCallbacks;
  final ValueChanged<TableEmbedData> onUpdate;
  final VoidCallback onDelete;

  @override
  State<_TableEmbedView> createState() => _TableEmbedViewState();
}

class _TableEmbedViewState extends State<_TableEmbedView> {
  static const Duration _commitDebounce = Duration(milliseconds: 150);

  final Map<String, QuillController> _controllers = <String, QuillController>{};
  final Map<String, StreamSubscription<DocChange>> _docSubs =
      <String, StreamSubscription<DocChange>>{};
  final Map<String, TableCellFocusNode> _focusNodes =
      <String, TableCellFocusNode>{};
  final Map<String, ScrollController> _scrollControllers =
      <String, ScrollController>{};
  final Map<String, String> _lastCellSnapshots = <String, String>{};

  int _activeRow = 0;
  int _activeCol = 0;
  Timer? _commitTimer;
  TableEmbedData? _draftTable;
  bool _isSyncingCell = false;

  @override
  void initState() {
    super.initState();
    widget.flushCallbacks?.add(_flushPendingEdits);
    _syncControllers();
    if (widget.autoFocusFirstCell && !widget.readOnly) {
      _scheduleAutoFocusFirstCell();
    }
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
    _syncControllers();
    if (widget.autoFocusFirstCell &&
        !oldWidget.autoFocusFirstCell &&
        !widget.readOnly) {
      _scheduleAutoFocusFirstCell();
    }
  }

  void _scheduleAutoFocusFirstCell() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.readOnly) return;
      widget.onAutoFocusConsumed?.call();
      _focusCell(0, 0);
    });
  }

  void _focusCell(int r, int c) {
    if (widget.readOnly) return;
    final keyStr = _cellKey(r, c);
    final node = _focusNodes[keyStr];
    final ctrl = _controllers[keyStr];
    if (_activeRow != r || _activeCol != c) {
      setState(() {
        _activeRow = r;
        _activeCol = c;
      });
    }
    if (ctrl != null && !ctrl.selection.isValid) {
      final end = math.max(0, ctrl.document.length - 1);
      ctrl.updateSelection(
        TextSelection.collapsed(offset: end),
        ChangeSource.local,
      );
    }
    if (node != null && !node.hasFocus) {
      node.requestFocus();
    }
    if (ctrl != null) {
      widget.onActiveCellChanged?.call(
        ctrl,
        () => _commitCellImmediately(r, c, ctrl),
      );
    }
  }

  String _cellKey(int r, int c) => '$r:$c';

  Document _buildCellDocument(TableCellData cell) {
    if (cell.deltaJson != null) {
      final parsed = NoteJsonCodec.tryParseDeltaJson(cell.deltaJson!);
      if (parsed != null) return parsed;
    }
    final doc = Document();
    if (cell.text.isNotEmpty) {
      doc.insert(0, cell.text);
    }
    return doc;
  }

  String _snapshotKeyForCell(TableCellData cell) =>
      cell.deltaJson ?? jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{'insert': '${cell.text}\n'},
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

  void _attachDocListener(String k, int r, int c, QuillController ctrl) {
    _docSubs[k]?.cancel();
    _docSubs[k] = ctrl.document.changes.listen((_) {
      if (_isSyncingCell || widget.readOnly) return;
      if (_activeRow != r || _activeCol != c) {
        _activeRow = r;
        _activeCol = c;
      }
      _scheduleCellContentCommit(r, c, ctrl);
    });
  }

  void _syncControllers() {
    final source = _draftTable ?? widget.data;
    final validKeys = <String>{};
    for (var r = 0; r < source.rows; r++) {
      for (var c = 0; c < source.cols; c++) {
        final k = _cellKey(r, c);
        validKeys.add(k);
        final cell = source.cellAt(r, c);
        final snapshot = _snapshotKeyForCell(cell);
        final existing = _controllers[k];
        if (existing == null) {
          final doc = _buildCellDocument(cell);
          final ctrl = QuillController(
            document: doc,
            selection: TextSelection.collapsed(
              offset: math.max(0, doc.length - 1),
            ),
            readOnly: widget.readOnly,
          );
          _controllers[k] = ctrl;
          _lastCellSnapshots[k] = snapshot;
          _attachDocListener(k, r, c, ctrl);
        } else {
          existing.readOnly = widget.readOnly;
          if (_draftTable == null && _lastCellSnapshots[k] != snapshot) {
            // External update (e.g. Undo/Redo or row/column shift): replace
            // document cleanly while keeping the controller instance alive.
            _isSyncingCell = true;
            try {
              final nextDoc = _buildCellDocument(cell);
              final end = math.max(0, nextDoc.length - 1);
              existing.document = nextDoc;
              existing.updateSelection(
                TextSelection.collapsed(offset: end),
                ChangeSource.local,
              );
              _lastCellSnapshots[k] = snapshot;
              _attachDocListener(k, r, c, existing);
            } finally {
              _isSyncingCell = false;
            }
          }
        }
        _scrollControllers.putIfAbsent(k, ScrollController.new);
        _focusNodes.putIfAbsent(k, () {
          final node = TableCellFocusNode();
          final row = r;
          final col = c;
          node.addListener(() {
            if (node.hasFocus) {
              if (mounted && (_activeRow != row || _activeCol != col)) {
                setState(() {
                  _activeRow = row;
                  _activeCol = col;
                });
              }
              final ctrl = _controllers[_cellKey(row, col)];
              if (ctrl != null) {
                widget.onActiveCellChanged?.call(
                  ctrl,
                  () => _commitCellImmediately(row, col, ctrl),
                );
              }
            } else {
              _flushPendingEdits();
            }
          });
          return node;
        });
      }
    }

    final staleKeys = _controllers.keys
        .where((k) => !validKeys.contains(k))
        .toList();
    for (final k in staleKeys) {
      _docSubs.remove(k)?.cancel();
      _controllers.remove(k)?.dispose();
      _focusNodes.remove(k)?.dispose();
      _scrollControllers.remove(k)?.dispose();
      _lastCellSnapshots.remove(k);
    }
  }

  void _scheduleCellContentCommit(int r, int c, QuillController ctrl) {
    final (text, deltaJson) = _extractCellContent(ctrl);
    final k = _cellKey(r, c);
    _lastCellSnapshots[k] =
        deltaJson ??
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'insert': '$text\n'},
        ]);
    final base = _draftTable ?? widget.data;
    final next = base.updateCellContent(r, c, text: text, deltaJson: deltaJson);
    if (identical(next, base)) return;
    _draftTable = next;
    _commitTimer?.cancel();
    _commitTimer = Timer(_commitDebounce, _flushPendingEdits);
  }

  void _commitCellImmediately(int r, int c, QuillController ctrl) {
    if (widget.readOnly) return;
    final (text, deltaJson) = _extractCellContent(ctrl);
    final k = _cellKey(r, c);
    _lastCellSnapshots[k] =
        deltaJson ??
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'insert': '$text\n'},
        ]);
    final base = _draftTable ?? widget.data;
    final next = base.updateCellContent(r, c, text: text, deltaJson: deltaJson);
    if (identical(next, base)) return;
    _commitTimer?.cancel();
    _commitTimer = null;
    _draftTable = null;
    widget.onUpdate(next);
  }

  void _flushPendingEdits() {
    _commitTimer?.cancel();
    _commitTimer = null;
    final pending = _draftTable;
    if (pending == null) return;
    _draftTable = null;
    widget.onUpdate(pending);
  }

  void _applyImmediateMutation(
    TableEmbedData Function(TableEmbedData current) mutate,
  ) {
    final base = _draftTable ?? widget.data;
    _commitTimer?.cancel();
    _commitTimer = null;
    _draftTable = null;
    widget.onUpdate(mutate(base));
  }

  @override
  void dispose() {
    _commitTimer?.cancel();
    widget.flushCallbacks?.remove(_flushPendingEdits);
    final hadFocusedCell = _focusNodes.values.any((n) => n.hasFocus);
    if (hadFocusedCell) {
      widget.onActiveCellChanged?.call(null, null);
    }
    for (final s in _docSubs.values) {
      s.cancel();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focusNodes.values) {
      f.dispose();
    }
    for (final sc in _scrollControllers.values) {
      sc.dispose();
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
                onPressed: widget.onDelete,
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
    final data = widget.data;
    final borderColor = theme.colorScheme.outlineVariant;
    final headerBg = theme.colorScheme.primaryContainer.withValues(alpha: 0.45);
    final activeBorderColor = theme.colorScheme.primary;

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
                    final isActive =
                        !widget.readOnly && r == _activeRow && c == _activeCol;
                    final customBg = _parseHex(cell.bg);
                    final cellBg = customBg ?? (isHeader ? headerBg : null);
                    final keyStr = _cellKey(r, c);
                    final ctrl = _controllers[keyStr]!;
                    final focus = _focusNodes[keyStr]!;
                    final scrollCtrl = _scrollControllers[keyStr]!;

                    return GestureDetector(
                      key: Key('table_cell_box_${r}_$c'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _focusCell(r, c),
                      child: Container(
                        decoration: BoxDecoration(
                          color: cellBg,
                          border: isActive
                              ? Border.all(
                                  color: activeBorderColor.withValues(
                                    alpha: 0.6,
                                  ),
                                  width: 1.5,
                                )
                              : null,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: QuillEditor(
                          key: Key('table_cell_${r}_$c'),
                          controller: ctrl,
                          focusNode: focus,
                          scrollController: scrollCtrl,
                          config: QuillEditorConfig(
                            scrollable: false,
                            padding: EdgeInsets.zero,
                            customStyles: _buildCellStyles(
                              theme,
                              isHeader: isHeader,
                              hasLightCustomBg: customBg != null,
                            ),
                          ),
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
