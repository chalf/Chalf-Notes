import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../app/l10n.dart';
import '../../data/attachment_storage.dart';
import '../../data/note_json_codec.dart';
import '../../data/note_repository.dart';
import '../../data/providers.dart';
import '../../domain/embeds.dart';
import '../../domain/note.dart';
import '../../domain/stroke.dart';
import 'editor_auto_saver.dart';
import 'embeds/audio_embed_builder.dart';
import 'embeds/gap_embed_builder.dart';
import 'embeds/image_embed_builder.dart';
import 'embeds/media_actions.dart';
import 'embeds/pdf_embed_builder.dart';
import 'pdf/note_quill_controller.dart';
import 'pdf/pdf_runs_controller.dart';
import 'embeds/table_embed_builder.dart';
import 'embeds/table_picker_dialog.dart';
import 'history/unified_history.dart';
import 'ink/ink_layer.dart';
import 'ink/ink_settings.dart';
import 'ink/ink_toolbar.dart';
import 'media/audio_player_adapter.dart';
import 'media/media_clipboard.dart';
import 'media/media_picker_service.dart';
import 'media/pdf_metadata_service.dart';
import 'media/system_clipboard_service.dart';
import 'active_editor_registry.dart';
import 'search/editor_search_bar.dart';
import 'search/note_search_controller.dart';
import 'search/search_highlight_layer.dart';
import 'text/presets.dart';
import 'text/rich_text_controller.dart';
import 'text/tap_to_type.dart';
import 'toolbar_bottom/bottom_format_bar.dart';

class _ToggleFormatIntent extends Intent {
  const _ToggleFormatIntent(this.attribute);

  final Attribute<bool?> attribute;
}

class _OpenSearchIntent extends Intent {
  const _OpenSearchIntent();
}

/// Result returned when [EditorScreen] closes back to its caller (BUG-44).
sealed class EditorCloseResult {
  const EditorCloseResult();
}

/// Returned when the user deleted the note inside [EditorScreen] so
/// [NoteListScreen] can show the Undo snackbar.
class EditorDeletedResult extends EditorCloseResult {
  const EditorDeletedResult(this.deletedNote);

  final Note deletedNote;
}

/// Returned when the user created an editable copy from a protected note so
/// [NoteListScreen] opens the copy on the same navigation loop and retains
/// Undo-on-delete handling for the new copy (BUG-44).
class EditorOpenCopyResult extends EditorCloseResult {
  const EditorOpenCopyResult({this.noteId});

  /// Null opens a brand-new blank editor.
  final String? noteId;
}

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({super.key, this.noteId, this.initialSearchQuery});

  /// Null means creating a brand-new note (not persisted until non-empty).
  final String? noteId;

  /// Optional search phrase carried over from the note-list search bar (R10).
  final String? initialSearchQuery;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen>
    with WidgetsBindingObserver {
  final TextEditingController _titleController = TextEditingController();
  late QuillController _quillController;
  final FocusNode _bodyFocusNode = FocusNode();
  final ScrollController _pageScrollController = ScrollController();
  final ScrollController _editorInternalScrollController = ScrollController();
  final GlobalKey<EditorState> _editorKey = GlobalKey<EditorState>();
  final _formatBarKey = GlobalKey<BottomFormatBarState>();
  final GlobalKey _viewportKey = GlobalKey();
  final GlobalKey _titleFieldKey = GlobalKey();
  final FocusNode _searchFocusNode = FocusNode();

  late String _noteId;
  late DateTime _createdAt;
  List<Stroke> _strokes = const <Stroke>[];
  double _pageWidth = kDefaultPageWidth;

  EditorAutoSaver? _autoSaver;
  UnifiedHistory? _history;
  RichTextController? _richTextController;
  late final NoteSearchController _searchController;
  StreamSubscription<DocChange>? _searchDocChangesSub;
  final Map<int, List<Rect>> _cachedTitleHitRects = <int, List<Rect>>{};
  final Map<int, List<Rect>> _cachedBodyHitRects = <int, List<Rect>>{};
  int _cachedHitsVersion = -1;
  int _highlightPaintVersion = 0;
  (double, double, double)? _lastHighlightLayoutKey;
  double? _lastViewportHeight;
  (double, double)? _visibleBodyLocalYRange;
  int _lastScrolledNavigationEpoch = -1;
  bool _forceScrollCheckOnLayout = false;
  bool _pendingHighlightLayout = false;
  bool _pendingHighlightScroll = false;
  SaveStatus _saveStatus = SaveStatus.idle;
  bool _isLoading = true;
  bool _isHydrating = false;
  bool _recoveredDraft = false;
  bool _hasUnreadableOfficialBody = false;
  bool _hasUnreadableDraft = false;
  bool _hasExtractablePlainText = false;
  String? _originalRawBodyDeltaJson;
  NoteDraft? _conflictingDraft;
  bool _isPopping = false;
  bool _isCreatingCopy = false;
  bool _isDeleting = false;
  bool _deletedSuccessfully = false;
  bool _isPastingClipboardImage = false;
  int _bodyMutationEpoch = 0;
  final Set<String> _confirmedRecoveryTokens = <String>{};
  Future<void>? _activeRecoveryCommit;
  double _lastKeyboardInset = 0;
  double _lastVisibleHeight = 0;
  bool _pendingScrollToCaret = false;
  bool _cellFocused = false;
  bool _hasPendingTableEdits = false;
  int? _pendingFocusTableOffset;

  void _trackCellFocus() {
    final active = FocusManager.instance.primaryFocus is TableCellFocusNode;
    if (!active) {
      _richTextController?.setActiveController(null);
    }
    if (mounted && active != _cellFocused) {
      setState(() => _cellFocused = active);
    }
  }

  void _onPendingTableEditsChanged(bool pending) {
    if (mounted && pending != _hasPendingTableEdits) {
      setState(() => _hasPendingTableEdits = pending);
    }
  }

  void _performUndo() {
    if (_isDeleting || _hasUnreadableOfficialBody) return;
    _flushPendingTableEdits();
    _history?.undo();
  }

  void _performRedo() {
    if (_isDeleting || _hasUnreadableOfficialBody) return;
    _flushPendingTableEdits();
    _history?.redo();
  }

  List<TableSearchSource> _readTableSearchSources() {
    final ops = _quillController.document.toDelta().toJson();
    final sources = <TableSearchSource>[];
    var offset = 0;
    for (final op in ops) {
      final ins = op['insert'];
      if (ins is String) {
        offset += ins.length;
      } else if (ins is Map) {
        final rawTable = ins[NoteEmbedTypes.table];
        if (rawTable != null) {
          final table = TableEmbedData.tryFromPayload(rawTable);
          if (table != null) {
            sources.add(TableSearchSource(embedOffset: offset, table: table));
          }
        }
        offset += 1;
      }
    }
    return sources;
  }

  Map<(int, int), List<TableCellHighlight>> _tableSearchHighlightsFor(
    int embedOffset,
  ) {
    if (!_searchController.isOpen || !_searchController.hasHits) {
      return const <(int, int), List<TableCellHighlight>>{};
    }
    final map = <(int, int), List<TableCellHighlight>>{};
    final hits = _searchController.hits;
    final activeIdx = _searchController.currentIndex;
    for (var i = 0; i < hits.length; i++) {
      final h = hits[i];
      if (!h.isTableCell || h.tableEmbedOffset != embedOffset) continue;
      final key = (h.tableRow!, h.tableCol!);
      map.putIfAbsent(key, () => <TableCellHighlight>[]).add(
        TableCellHighlight(
          start: h.cellRange!.start,
          end: h.cellRange!.end,
          isActive: i == activeIdx,
        ),
      );
    }
    return map;
  }

  (int, int)? _activeSearchCellFor(int embedOffset) {
    final active = _searchController.activeHit;
    if (active == null ||
        !active.isTableCell ||
        active.tableEmbedOffset != embedOffset) {
      return null;
    }
    return (active.tableRow!, active.tableCol!);
  }

  List<PdfTextSearchSource> _readPdfTextSearchSources() {
    final ops = _quillController.document.toDelta().toJson();
    final sources = <PdfTextSearchSource>[];
    var offset = 0;
    for (final op in ops) {
      final ins = op['insert'];
      if (ins is String) {
        offset += ins.length;
      } else if (ins is Map) {
        final rawPdf = ins[NoteEmbedTypes.pdf];
        if (rawPdf != null) {
          final pdf = PdfEmbedData.tryFromPayload(rawPdf);
          if (pdf != null && pdf.texts.isNotEmpty) {
            sources.add(PdfTextSearchSource(embedOffset: offset, pdf: pdf));
          }
        }
        offset += 1;
      }
    }
    return sources;
  }

  Map<int, List<PdfTextSearchHighlight>> _pdfSearchHighlightsFor(
    int embedOffset,
  ) {
    if (!_searchController.isOpen || !_searchController.hasHits) {
      return const <int, List<PdfTextSearchHighlight>>{};
    }
    final map = <int, List<PdfTextSearchHighlight>>{};
    final hits = _searchController.hits;
    final activeIdx = _searchController.currentIndex;
    for (var i = 0; i < hits.length; i++) {
      final h = hits[i];
      if (!h.isPdfText || h.pdfEmbedOffset != embedOffset) continue;
      map
          .putIfAbsent(h.pdfTextIndex!, () => <PdfTextSearchHighlight>[])
          .add(
            PdfTextSearchHighlight(
              start: h.pdfTextRange!.start,
              end: h.pdfTextRange!.end,
              isActive: i == activeIdx,
            ),
          );
    }
    return map;
  }

  int? _activePdfSearchTextFor(int embedOffset) {
    final active = _searchController.activeHit;
    if (active == null ||
        !active.isPdfText ||
        active.pdfEmbedOffset != embedOffset) {
      return null;
    }
    return active.pdfTextIndex;
  }

  final Set<VoidCallback> _tableFlushCallbacks = <VoidCallback>{};
  // PDF pages are a fixed background behind the note body at the `top`
  // stored in each anchor. Anchors without one are measured once and saved.
  final PdfRunsController _pdfRuns = PdfRunsController();
  final GlobalKey _bodyStackKey = GlobalKey();
  bool _pdfMeasureScheduled = false;

  // BUG-109: A note that contains a PDF is laid out at the fixed logical
  // width `_pageWidth` and the whole page (text and PDF) is scaled to the
  // screen, so text stays on its PDF page when the
  // device rotates or the note opens on another screen. Notes without a PDF
  // keep reflowing to the screen width. `kDefaultPageWidth` means "not
  // chosen yet": the width on screen is adopted the first time it is needed.
  bool _noteHasPdf = false;
  bool _pageWidthAdoptScheduled = false;
  double _lastBodyAvailableWidth = 0;
  double? _lastBodyScale;
  bool _rescaleScheduled = false;
  bool _recordBodyTopScheduled = false;
  double? _lastBodyTopInContent;
  ({double oldScale, double newScale, double oldOffset, double? oldBodyTop})?
  _pendingRescale;
  final GlobalKey _scaledBodyKey = GlobalKey();

  bool get _pageWidthChosen => _pageWidth != kDefaultPageWidth;

  // Handwriting. Strokes are stored in page units, so a note with strokes
  // is laid out at its fixed page width like a note with a PDF: the text
  // then wraps the same way on every screen and the ink stays on its words.
  InkTool _inkTool = InkTool.text;
  bool _noteHasInk = false;
  final InkRenderCache _inkCache = InkRenderCache();
  final ValueNotifier<Set<String>> _inkHidden = ValueNotifier<Set<String>>(
    const <String>{},
  );

  bool get _usesFixedPage => _noteHasPdf || _noteHasInk;
  bool get _inkMode => _inkTool != InkTool.text;

  /// Page width the strokes are measured against.
  double get _inkPageWidth => _usesFixedPage && _pageWidthChosen
      ? _pageWidth
      : _lastBodyAvailableWidth;

  List<Stroke> get _currentStrokes => _history?.strokes ?? _strokes;

  void _onHistoryChanged() {
    final history = _history;
    if (history == null) return;
    final hasInk = history.strokesView.isNotEmpty;
    if (_inkHidden.value.isNotEmpty) {
      _inkHidden.value = const <String>{};
    }
    if (hasInk != _noteHasInk && mounted) {
      setState(() => _noteHasInk = hasInk);
    }
  }

  void _setInkTool(InkTool tool) {
    if (tool == _inkTool) return;
    if (tool != InkTool.text) {
      _flushPendingTableEdits();
      // Drawing hides the keyboard, as in the reference app's pen mode.
      final focus = FocusManager.instance.primaryFocus;
      if (focus != null && focus != _searchFocusNode) focus.unfocus();
    }
    setState(() => _inkTool = tool);
  }

  void _commitStroke(Stroke stroke) {
    final history = _history;
    if (history == null || _hasUnreadableOfficialBody) return;
    if (!_usesFixedPage && _lastBodyAvailableWidth > 0) {
      // First stroke of a note without a PDF: fix the page at the width it
      // was drawn on, so nothing moves.
      _pageWidth = _lastBodyAvailableWidth.roundToDouble();
    }
    history.commitStroke(stroke);
  }

  void _eraseStrokes(Set<String> ids) {
    _history?.removeStrokes(ids);
    _inkHidden.value = const <String>{};
  }

  void _eraseAllStrokes() {
    final history = _history;
    if (history == null || history.strokesView.isEmpty) return;
    history.replaceAllStrokes(const <Stroke>[]);
  }

  void _onStylusSeen() {
    if (!ref.read(inkSettingsProvider.notifier).onStylusSeen()) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppStrings.of(context).inkStylusDetected)),
    );
  }

  void _refreshNoteHasPdf() {
    var hasPdf = !_pdfRuns.isEmpty;
    if (!hasPdf) {
      for (final op in _quillController.document.toDelta().toList()) {
        final data = op.data;
        if (data is Map && data.containsKey(NoteEmbedTypes.pdf)) {
          hasPdf = true;
          break;
        }
      }
    }
    if (hasPdf != _noteHasPdf && mounted) {
      setState(() => _noteHasPdf = hasPdf);
    }
  }

  void _onPdfRunsChanged() {
    _refreshNoteHasPdf();
    _schedulePdfRunsMeasure();
  }

  void _scheduleAdoptPageWidth(double width) {
    if (_pageWidthAdoptScheduled || width <= 0) return;
    _pageWidthAdoptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageWidthAdoptScheduled = false;
      if (!mounted || _pageWidthChosen || !_usesFixedPage) return;
      setState(() => _pageWidth = width.roundToDouble());
    });
  }

  /// Lays the note body out at the logical page width and scales it to the
  /// available width (scale 1 for notes without a PDF).
  Widget _buildScaledBody(Widget body) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        _lastBodyAvailableWidth = available;
        if (_usesFixedPage && !_pageWidthChosen) {
          _scheduleAdoptPageWidth(available);
        }
        final logical = _usesFixedPage && _pageWidthChosen
            ? _pageWidth
            : available;
        final scale = logical > 0 ? available / logical : 1.0;
        final previousScale = _lastBodyScale;
        _lastBodyScale = scale;
        if (previousScale != null &&
            (scale - previousScale).abs() > 0.001 &&
            _pageScrollController.hasClients) {
          _scheduleRescaleScroll(
            previousScale,
            scale,
            _pageScrollController.offset,
          );
        } else {
          _scheduleRecordBodyTop();
        }
        return SizedBox(
          key: _scaledBodyKey,
          width: available,
          child: FittedBox(
            key: const Key('note_page_scale'),
            fit: BoxFit.fitWidth,
            alignment: Alignment.topLeft,
            child: SizedBox(width: logical, child: body),
          ),
        );
      },
    );
  }

  /// BUG-112: when the page scale changes (rotation, split screen), keep the
  /// same spot of the paper at the top of the viewport, and if the user is
  /// typing, bring the caret back into view. Reading alone never jumps to the
  /// caret.
  void _scheduleRescaleScroll(
    double oldScale,
    double newScale,
    double oldOffset,
  ) {
    _pendingRescale = (
      oldScale: _pendingRescale?.oldScale ?? oldScale,
      newScale: newScale,
      oldOffset: _pendingRescale?.oldOffset ?? oldOffset,
      oldBodyTop: _pendingRescale?.oldBodyTop ?? _lastBodyTopInContent,
    );
    if (_rescaleScheduled) return;
    _rescaleScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rescaleScheduled = false;
      final pending = _pendingRescale;
      _pendingRescale = null;
      if (!mounted || pending == null || !_pageScrollController.hasClients) {
        return;
      }
      final bodyTop = _bodyTopInContent();
      if (bodyTop != null) {
        _lastBodyTopInContent = bodyTop;
        // The header above the body is not scaled and may change height
        // (padding, title wrapping), so measure the paper position against
        // where the body started before the change.
        final paperY = pending.oldOffset - (pending.oldBodyTop ?? bodyTop);
        if (paperY > 0) {
          final target =
              bodyTop + paperY * pending.newScale / pending.oldScale;
          _pageScrollController.jumpTo(
            target.clamp(0.0, _pageScrollController.position.maxScrollExtent),
          );
        }
      }
      if (_bodyFocusNode.hasPrimaryFocus) _ensureCaretVisible();
    });
  }

  /// Top of the scaled body in the page scroll view's content coordinates.
  double? _bodyTopInContent() {
    if (!_pageScrollController.hasClients) return null;
    final body = _scaledBodyKey.currentContext?.findRenderObject();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (body is! RenderBox ||
        viewport is! RenderBox ||
        !body.hasSize ||
        !viewport.hasSize) {
      return null;
    }
    return body.localToGlobal(Offset.zero).dy -
        viewport.localToGlobal(Offset.zero).dy +
        _pageScrollController.position.pixels;
  }

  void _scheduleRecordBodyTop() {
    if (_recordBodyTopScheduled) return;
    _recordBodyTopScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recordBodyTopScheduled = false;
      if (!mounted) return;
      _lastBodyTopInContent = _bodyTopInContent() ?? _lastBodyTopInContent;
    });
  }

  void _schedulePdfRunsMeasure() {
    if (_pdfMeasureScheduled) return;
    _pdfMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pdfMeasureScheduled = false;
      if (!mounted) return;
      if (!_pdfRuns.hasUnplacedRuns) return;
      final box = _bodyStackKey.currentContext?.findRenderObject();
      if (box is RenderBox) _pdfRuns.measure(box);
    });
  }
  String? _registeredActiveNoteId;
  Object? _activeEditorToken;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_trackCellFocus);
    _pdfRuns
      ..addListener(_onPdfRunsChanged)
      ..onPlaceRun = _savePdfRunTop;
    _quillController = QuillController.basic();
    _searchController = NoteSearchController(
      readSnapshot: () =>
          (_titleController.text, _quillController.document.toPlainText()),
      readTables: _readTableSearchSources,
      readPdfTexts: _readPdfTextSearchSources,
    );
    _searchController.addListener(_onSearchStateChanged);
    _searchFocusNode.addListener(_onSearchFocusChanged);
    _pageScrollController.addListener(_onPageScrolled);
    _loadInitialNote();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final id = _registeredActiveNoteId;
    final token = _activeEditorToken;
    final route = ModalRoute.of(context);
    if (id != null && token != null && route != null) {
      ActiveEditorRegistry.attachRoute(id, token, route);
    }
  }

  QuillController _createEditableQuillController(Document document) {
    return NoteQuillController(
      // BUG-119: notes saved by older versions can hold a PDF anchor on a
      // text line; open them with every anchor on its own line.
      document: withPdfAnchorsOnOwnLines(document),
      selection: const TextSelection.collapsed(offset: 0),
      config: QuillControllerConfig(
        // ignore: experimental_member_use
        clipboardConfig: QuillClipboardConfig(
          // ignore: experimental_member_use
          enableExternalRichPaste: false,
          // ignore: experimental_member_use
          onClipboardPaste: _handleSystemClipboardPaste,
        ),
      ),
    )..gapLinePitch = _gapLinePitch;
  }

  double _gapLinePitch() {
    final editorState = _editorKey.currentState;
    if (editorState == null) return 0;
    return TapToTypeHelper.bodyLinePitch(editorState);
  }

  Future<void> _loadInitialNote() async {
    final repo = ref.read(noteRepositoryProvider);
    final now = DateTime.now();

    Note? existing;
    if (widget.noteId != null) {
      existing = await repo.getNoteById(widget.noteId!);
      if (!mounted) return;
    }

    _isHydrating = true;
    final previousController = _quillController;
    try {
      if (existing != null) {
        _noteId = existing.id;
        _createdAt = existing.createdAt;
        _pageWidth = existing.pageWidth;

        final parsedOfficial = NoteJsonCodec.tryParseDeltaJson(
          existing.bodyDeltaJson,
        );
        final draft = NoteJsonCodec.tryDecodeDraft(existing.draftJson);
        final draftDoc = draft == null
            ? null
            : NoteJsonCodec.tryParseDeltaJson(draft.bodyDeltaJson);

        if (parsedOfficial == null) {
          // BUG-40, BUG-42, BUG-43: Always evaluate the official note's
          // readability BEFORE auto-recovering any draft. When the official
          // Delta cannot be safely parsed in this app version, stay in
          // read-only protection mode, preserve both official data and any
          // valid draft without auto-saving, and offer non-destructive copy
          // actions instead of overwriting the original row.
          _hasUnreadableOfficialBody = true;
          _originalRawBodyDeltaJson = existing.bodyDeltaJson;
          _conflictingDraft = (draft != null && draftDoc != null)
              ? draft
              : null;
          _recoveredDraft = false;

          final extracted = Note.extractPlainTextFromDeltaJson(
            existing.bodyDeltaJson,
          );
          _hasExtractablePlainText = extracted.trim().isNotEmpty;
          final fallbackPlain = _hasExtractablePlainText
              ? (extracted.endsWith('\n') ? extracted : '$extracted\n')
              : '\n';

          _titleController.text = existing.title;
          _strokes = existing.strokes;
          final fallbackDoc = Document.fromJson(<Map<String, dynamic>>[
            <String, dynamic>{'insert': fallbackPlain},
          ]);
          _quillController = QuillController(
            document: fallbackDoc,
            selection: const TextSelection.collapsed(offset: 0),
            readOnly: true,
          );
        } else if (draft != null && draftDoc != null) {
          _hasUnreadableOfficialBody = false;
          _hasUnreadableDraft = false;
          _hasExtractablePlainText = false;
          _originalRawBodyDeltaJson = null;
          _conflictingDraft = null;
          _recoveredDraft = true;
          _titleController.text = draft.title;
          _strokes = draft.strokes;
          _pageWidth = draft.pageWidth;
          _confirmedRecoveryTokens
            ..clear()
            ..addAll(draft.confirmedRecoveryTokens);
          _quillController = _createEditableQuillController(draftDoc);
        } else {
          // BUG-37: Malformed or schema-invalid draft_json must fall back to
          // the official note without marking _recoveredDraft, so Back/paused
          // will never overwrite the official note with blank defaults.
          final hasUnreadableDraft = existing.draftJson != null;
          if (hasUnreadableDraft) {
            unawaited(repo.repairCorruptedDraftIndex(existing.id));
          }
          _hasUnreadableOfficialBody = false;
          _hasUnreadableDraft = hasUnreadableDraft;
          _hasExtractablePlainText = false;
          _originalRawBodyDeltaJson = null;
          _conflictingDraft = null;
          _titleController.text = existing.title;
          _strokes = existing.strokes;
          _quillController = _createEditableQuillController(parsedOfficial);
        }
      } else {
        _noteId = widget.noteId ?? const Uuid().v4();
        _createdAt = now;
        _hasUnreadableOfficialBody = false;
        _hasUnreadableDraft = false;
        _hasExtractablePlainText = false;
        _originalRawBodyDeltaJson = null;
        _conflictingDraft = null;
        _titleController.text = '';
        _strokes = const <Stroke>[];
        _quillController = _createEditableQuillController(Document());
      }
      _lastTitleValue = _titleController.value;
    } finally {
      _isHydrating = false;
      previousController.dispose();
    }

    _history = UnifiedHistory(
      quillController: _quillController,
      initialStrokes: _strokes,
      onDocumentMutated: _onDocumentMutated,
    )..addListener(_onHistoryChanged);
    _noteHasInk = _strokes.isNotEmpty;
    final controller = _quillController;
    if (controller is NoteQuillController) {
      final history = _history!;
      controller.runAsOneEdit = (edit) => history.runTextGroup(edit);
    }
    _richTextController = RichTextController(
      quillController: _quillController,
      history: _history!,
    );
    _activeEditorToken = ActiveEditorRegistry.register(
      _noteId,
      inserter: _insertExternalPdfIntoLiveEditor,
      readSnapshot: _readLiveEditorSnapshot,
      sessionKey: widget.key is GlobalKey ? widget.key as GlobalKey : null,
    );
    _registeredActiveNoteId = _noteId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final id = _registeredActiveNoteId;
      final token = _activeEditorToken;
      final route = ModalRoute.of(context);
      if (id != null && token != null && route != null) {
        ActiveEditorRegistry.attachRoute(id, token, route);
      }
    });

    _autoSaver = EditorAutoSaver(
      repository: repo,
      isNewNote: existing == null,
      buildSnapshot: _buildNoteSnapshot,
      readConfirmedRecoveryTokens: () =>
          Set<String>.unmodifiable(_confirmedRecoveryTokens),
      onStatusChanged: (status) {
        if (mounted) {
          setState(() => _saveStatus = status);
        }
      },
    );

    if (_recoveredDraft) {
      _autoSaver!.markRecoveredDraft();
    }

    _titleController.addListener(_onTitleChanged);
    _quillController.addListener(_onBodyChanged);
    _searchDocChangesSub?.cancel();
    _searchDocChangesSub = _quillController.document.changes.listen(
      _onQuillDocChangeForSearch,
    );

    _refreshNoteHasPdf();
    if (mounted) {
      setState(() => _isLoading = false);
      final initialQuery = widget.initialSearchQuery?.trim();
      if (initialQuery != null && initialQuery.isNotEmpty) {
        _searchController.open(initialQuery: initialQuery);
      }
      if (!_hasUnreadableOfficialBody) {
        unawaited(_recoverLostCameraData());
      }
    }
  }

  void _flushPendingTableEdits() {
    for (final flush in List<VoidCallback>.of(_tableFlushCallbacks)) {
      flush();
    }
  }

  // Quill resets skipRequestKeyboard after each notification. Set it on each
  // mutation, including cut/delete, without suppressing the layout update.
  void _replaceEmbed(
    int offset,
    int length,
    Object value,
    TextSelection selection,
  ) {
    final previous = _quillController.skipRequestKeyboard;
    _quillController.skipRequestKeyboard = true;
    try {
      _quillController.replaceText(offset, length, value, selection);
    } finally {
      _quillController.skipRequestKeyboard = previous;
    }
  }

  /// Media occupies one inline character. Tables and PDF paper use separate lines.
  /// Returns the document offset of the first inserted embed, or `null`.
  int? _insertEmbeds(
    List<BlockEmbed> embeds, {
    bool replaceSelection = false,
    TextSelection? targetSelection,
    bool allowWhilePopping = false,
  }) {
    final history = _history;
    if (embeds.isEmpty ||
        history == null ||
        _hasUnreadableOfficialBody ||
        _isDeleting ||
        (_isPopping && !allowWhilePopping)) {
      return null;
    }
    _flushPendingTableEdits();
    int? firstEmbedOffset;
    history.breakTextMerge();
    history.runTextGroup(() {
      final doc = _quillController.document;
      final last = math.max(0, doc.length - 1);
      final selection = targetSelection ?? _quillController.selection;
      var offset = selection.isValid
          ? (replaceSelection ? selection.start : selection.extentOffset)
                .clamp(0, last)
          : last;
      if (replaceSelection && selection.isValid && !selection.isCollapsed) {
        final end = selection.end.clamp(offset, last);
        final replaceLen = end - offset;
        if (replaceLen > 0) {
          _replaceEmbed(
            offset,
            replaceLen,
            '',
            TextSelection.collapsed(offset: offset),
          );
        }
      }
      void insert(Object value) {
        _replaceEmbed(
          offset,
          0,
          value,
          TextSelection.collapsed(offset: offset + 1),
        );
        offset++;
      }

      for (final embed in embeds) {
        final standalone =
            embed.type == NoteEmbedTypes.table ||
            embed.type == NoteEmbedTypes.pdf;
        if (standalone && offset > 0 && doc.toPlainText()[offset - 1] != '\n') {
          insert('\n');
        }
        firstEmbedOffset ??= offset;
        insert(embed);
        if (standalone) insert('\n');
      }
    });
    history.breakTextMerge();
    return firstEmbedOffset;
  }

  void _showClipboardError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Checks whether the editor state captured before an async clipboard or IME
  /// paste is still valid and unchanged (BUG-70).
  bool _isPasteSnapshotStillValid({
    required String targetNoteId,
    required int targetDocEpoch,
    required TextSelection targetSelection,
  }) {
    if (!mounted ||
        _isDeleting ||
        _isPopping ||
        _hasUnreadableOfficialBody ||
        _cellFocused) {
      return false;
    }
    if (_noteId != targetNoteId ||
        _bodyMutationEpoch != targetDocEpoch ||
        _quillController.selection != targetSelection) {
      return false;
    }
    return true;
  }

  Future<bool> _handleSystemClipboardPaste() async {
    if (_isLoading ||
        _isDeleting ||
        _isPopping ||
        _hasUnreadableOfficialBody ||
        _cellFocused) {
      return false;
    }
    if (_isPastingClipboardImage) return true;
    // BUG-70: Capture note ID, document epoch, and selection BEFORE the first
    // await so user edits/selection changes/table focus switches during a slow
    // clipboard read can never be overwritten.
    final targetNoteId = _noteId;
    final targetDocEpoch = _bodyMutationEpoch;
    final targetSelection = _quillController.selection;

    _isPastingClipboardImage = true;
    try {
      final clipboard = ref.read(systemClipboardServiceProvider);
      final result = await clipboard.readClipboardImage();
      if (!mounted || _isDeleting || _isPopping) return true;

      switch (result.status) {
        case SystemClipboardImageStatus.none:
          final controller = _quillController;
          final hasCopy =
              controller is NoteQuillController && controller.hasCopiedText;
          final text = hasCopy
              ? (await Clipboard.getData(Clipboard.kTextPlain))?.text
              : null;
          if (!_isPasteSnapshotStillValid(
            targetNoteId: targetNoteId,
            targetDocEpoch: targetDocEpoch,
            targetSelection: targetSelection,
          )) {
            return true;
          }
          return hasCopy && controller.pasteCopiedText(text);
        case SystemClipboardImageStatus.tooLarge:
          _showClipboardError(AppStrings.of(context).attachmentTooLarge);
          return true;
        case SystemClipboardImageStatus.unsupported:
          _showClipboardError(AppStrings.of(context).attachmentUnsupported);
          return true;
        case SystemClipboardImageStatus.readFailed:
          _showClipboardError(AppStrings.of(context).attachmentImportFailed);
          return true;
        case SystemClipboardImageStatus.image:
          if (!_isPasteSnapshotStillValid(
            targetNoteId: targetNoteId,
            targetDocEpoch: targetDocEpoch,
            targetSelection: targetSelection,
          )) {
            return true;
          }
          await _importAndInsertClipboardImageBytes(
            result.bytes!,
            targetNoteId: targetNoteId,
            targetDocEpoch: targetDocEpoch,
            targetSelection: targetSelection,
            fileName: result.fileName,
            mimeType: result.mimeType,
          );
          return true;
      }
    } finally {
      _isPastingClipboardImage = false;
    }
  }

  Future<void> _handleKeyboardInsertedContent(
    KeyboardInsertedContent content,
  ) async {
    if (_isLoading ||
        _isDeleting ||
        _isPopping ||
        _hasUnreadableOfficialBody ||
        _cellFocused ||
        _isPastingClipboardImage) {
      return;
    }
    if (!content.hasData || content.data == null || content.data!.isEmpty) {
      if (mounted) {
        _showClipboardError(AppStrings.of(context).attachmentImportFailed);
      }
      return;
    }
    // BUG-70: Capture snapshot before awaiting image decode/write.
    final targetNoteId = _noteId;
    final targetDocEpoch = _bodyMutationEpoch;
    final targetSelection = _quillController.selection;

    _isPastingClipboardImage = true;
    try {
      final uriName = content.uri.isNotEmpty ? p.basename(content.uri) : null;
      await _importAndInsertClipboardImageBytes(
        content.data!,
        targetNoteId: targetNoteId,
        targetDocEpoch: targetDocEpoch,
        targetSelection: targetSelection,
        fileName: uriName,
        mimeType: content.mimeType,
      );
    } finally {
      _isPastingClipboardImage = false;
    }
  }

  Future<void> _importAndInsertClipboardImageBytes(
    Uint8List bytes, {
    required String targetNoteId,
    required int targetDocEpoch,
    required TextSelection targetSelection,
    String? fileName,
    String? mimeType,
  }) async {
    final storage = ref.read(attachmentStorageProvider);
    try {
      final stored = await storage.importBytes(
        noteId: targetNoteId,
        bytes: bytes,
        kind: AttachmentKind.image,
        originalFileName: fileName,
        mimeType: mimeType,
      );
      if (!_isPasteSnapshotStillValid(
        targetNoteId: targetNoteId,
        targetDocEpoch: targetDocEpoch,
        targetSelection: targetSelection,
      )) {
        try {
          await storage.deleteFile(stored.relativePath);
        } catch (_) {}
        return;
      }
      _insertEmbeds(
        <BlockEmbed>[
          ImageEmbedData(
            path: stored.relativePath,
            name: stored.fileName,
            sizeBytes: stored.sizeBytes,
          ).toBlockEmbed(),
        ],
        replaceSelection: true,
        targetSelection: targetSelection,
      );
    } on AttachmentValidationException catch (e) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      final msg = switch (e.code) {
        AttachmentErrorCode.unsupportedFormat => strings.attachmentUnsupported,
        AttachmentErrorCode.fileTooLarge => strings.attachmentTooLarge,
        _ => strings.attachmentImportFailed,
      };
      _showClipboardError(msg);
    } catch (_) {
      if (!mounted) return;
      _showClipboardError(AppStrings.of(context).attachmentImportFailed);
    }
  }

  /// Imports [picked] into the currently open note and inserts them as a
  /// single undoable batch. Returns the list of files that failed to import
  /// (empty when all succeeded) so recovery flows can retry only failed files
  /// without duplicating already-inserted images (BUG-63).
  Future<List<PickedMediaFile>> _importAndInsertImages(
    List<PickedMediaFile> picked,
  ) async {
    if (picked.isEmpty || !mounted || _hasUnreadableOfficialBody) {
      return picked;
    }
    final storage = ref.read(attachmentStorageProvider);
    final embeds = <BlockEmbed>[];
    final failedFiles = <PickedMediaFile>[];
    AttachmentErrorCode? lastErrorCode;

    for (final file in picked) {
      try {
        final stored = await storage.importFile(
          noteId: _noteId,
          sourcePath: file.path,
          kind: AttachmentKind.image,
          originalFileName: file.name,
        );
        embeds.add(
          ImageEmbedData(
            path: stored.relativePath,
            name: stored.fileName,
            sizeBytes: stored.sizeBytes,
          ).toBlockEmbed(),
        );
      } on AttachmentValidationException catch (e) {
        failedFiles.add(file);
        lastErrorCode = e.code;
      } catch (_) {
        failedFiles.add(file);
      }
    }

    if (!mounted) return failedFiles;
    if (embeds.isNotEmpty) {
      _insertEmbeds(embeds);
    }

    if (failedFiles.isNotEmpty) {
      final strings = AppStrings.of(context);
      final String message;
      if (embeds.isNotEmpty) {
        message = strings.attachmentPartialFailed(
          embeds.length,
          failedFiles.length,
        );
      } else if (lastErrorCode == AttachmentErrorCode.unsupportedFormat) {
        message = strings.attachmentUnsupported;
      } else if (lastErrorCode == AttachmentErrorCode.fileTooLarge) {
        message = strings.attachmentTooLarge;
      } else {
        message = strings.attachmentImportFailed;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
    return failedFiles;
  }

  Future<void> _copyMedia(int offset, BlockEmbed embed, bool cut) async {
    if (_isDeleting || _isPopping || _hasUnreadableOfficialBody) return;
    final document = _quillController.document;
    final node = document.querySegmentLeafNode(offset).leaf;
    final strings = AppStrings.of(context);
    try {
      await ref
          .read(mediaClipboardProvider)
          .copy(ref.read(attachmentStorageProvider), embed);
      if (!mounted || _isDeleting || _isPopping) return;
      if (cut &&
          node != null &&
          node.parent != null &&
          identical(
            document.querySegmentLeafNode(node.documentOffset).leaf,
            node,
          )) {
        _handleDeleteEmbedAt(node.documentOffset);
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(strings.mediaCopied),
            duration: const Duration(seconds: 2),
          ),
        );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(strings.attachmentImportFailed)));
      }
    }
  }

  Future<void> _pasteMedia() async {
    try {
      final embed = await ref
          .read(mediaClipboardProvider)
          .paste(ref.read(attachmentStorageProvider), _noteId);
      if (mounted) _insertEmbeds([embed]);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.of(context).attachmentImportFailed),
          ),
        );
      }
    }
  }

  Widget _insertButton(AppStrings strings) {
    final clip = ref.read(mediaClipboardProvider);
    return PopupMenuButton<VoidCallback>(
      key: const Key('editor_insert_button'),
      tooltip: strings.insertTooltip,
      enabled: !_isDeleting && !_isPopping,
      position: PopupMenuPosition.under,
      icon: const Icon(Icons.add_circle_outline_rounded),
      onSelected: (run) => run(),
      itemBuilder: (_) {
        PopupMenuItem<VoidCallback> item(
          String key,
          IconData icon,
          String label,
          VoidCallback run,
        ) => PopupMenuItem(
          key: Key(key),
          value: run,
          child: Row(
            children: [
              Icon(icon, size: 21),
              const SizedBox(width: 12),
              Expanded(child: Text(label)),
            ],
          ),
        );
        return [
          item(
            'insert_image_action',
            Icons.photo_library_outlined,
            strings.insertImage,
            _handleInsertImages,
          ),
          item(
            'insert_camera_action',
            Icons.photo_camera_outlined,
            strings.insertCamera,
            _handleCaptureCamera,
          ),
          item(
            'insert_audio_action',
            Icons.audiotrack_outlined,
            strings.insertAudio,
            _handleInsertAudio,
          ),
          item(
            'insert_pdf_action',
            Icons.picture_as_pdf_outlined,
            strings.insertPdf,
            _handleInsertPdf,
          ),
          item(
            'insert_table_action',
            Icons.table_chart_outlined,
            strings.insertTable,
            _handleInsertTable,
          ),
          if (clip.available)
            item(
              'paste_media_action',
              Icons.content_paste,
              strings.mediaPaste,
              _pasteMedia,
            ),
        ];
      },
    );
  }

  Future<void> _handleInsertImages() async {
    if (_isLoading || _isDeleting || _hasUnreadableOfficialBody) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final picker = ref.read(mediaPickerServiceProvider);
    String? requestId;
    try {
      requestId = await picker.savePendingPickerOwner(_noteId);
      final picked = await picker.pickMultipleImages();
      await _importAndInsertImages(picked);
    } catch (_) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.attachmentImportFailed)));
    } finally {
      if (requestId != null) {
        await picker.clearPendingPickerOwner(expectedRequestId: requestId);
      }
    }
  }

  Future<void> _handleCaptureCamera() async {
    if (_isLoading || _isDeleting || _hasUnreadableOfficialBody) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final picker = ref.read(mediaPickerServiceProvider);
    String? requestId;
    try {
      requestId = await picker.savePendingPickerOwner(_noteId);
      final picked = await picker.captureCameraImage();
      if (picked != null) {
        await _importAndInsertImages(<PickedMediaFile>[picked]);
      }
    } catch (_) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.attachmentImportFailed)));
    } finally {
      if (requestId != null) {
        await picker.clearPendingPickerOwner(expectedRequestId: requestId);
      }
    }
  }

  bool get _canInsertLostMediaIntoCurrentNote =>
      !_hasUnreadableOfficialBody && !_hasUnreadableDraft;

  bool _isExistingNoteSafeForLostMedia(Note? note) {
    if (note == null) return false;
    if (NoteJsonCodec.tryParseDeltaJson(note.bodyDeltaJson) == null) {
      return false;
    }
    if (note.draftJson != null &&
        NoteJsonCodec.tryDecodeDraft(note.draftJson) == null) {
      return false;
    }
    return true;
  }

  static String _recoveryToken(String batchId, PickedMediaFile file) =>
      '$batchId::${file.path}';

  /// Runs a recovery commit block while registering [_activeRecoveryCommit] so
  /// [_handleBackNavigation] waits for the SQLite + editor + queue commit to
  /// finish cleanly before saving the official note and popping (BUG-72).
  Future<T> _runRecoveryCommit<T>(Future<T> Function() action) async {
    final completer = Completer<void>();
    _activeRecoveryCommit = completer.future;
    try {
      return await action();
    } finally {
      completer.complete();
      if (_activeRecoveryCommit == completer.future) {
        _activeRecoveryCommit = null;
      }
    }
  }

  /// Persists recovered [files] into SQLite draft BEFORE committing them into
  /// the live editor (BUG-67, BUG-71, BUG-72, BUG-73).
  ///
  /// - Skips any file whose `(batchId, file)` token is already in
  ///   [_confirmedRecoveryTokens] (persisted atomically with `draft_json`) so a
  ///   crash between SQLite write and SharedPreferences cleanup never duplicates
  ///   an image (BUG-73).
  /// - If `saveDraft` fails (returns `false` or throws), deletes newly copied
  ///   files and leaves the live editor, Undo/Redo stack, and dirty state
  ///   completely untouched (BUG-71).
  Future<List<PickedMediaFile>> _insertAndPersistRecoveredImagesInCurrentNote({
    required String batchId,
    required List<PickedMediaFile> files,
  }) async {
    final autoSaver = _autoSaver;
    if (files.isEmpty ||
        !mounted ||
        !_canInsertLostMediaIntoCurrentNote ||
        _isDeleting ||
        _isPopping ||
        autoSaver == null) {
      return files;
    }

    // BUG-73: Filter out files already persisted in SQLite for this exact
    // recovery batch (via either draft tokens or recovery_receipts).
    final repo = ref.read(noteRepositoryProvider);
    final batchTokens = files.map((f) => _recoveryToken(batchId, f)).toSet();
    final dbConfirmed = await repo.getConfirmedRecoveryTokens(batchTokens);
    if (!mounted) return files;
    _confirmedRecoveryTokens.addAll(dbConfirmed);
    final unconfirmedFiles = <PickedMediaFile>[];
    for (final file in files) {
      if (!_confirmedRecoveryTokens.contains(_recoveryToken(batchId, file))) {
        unconfirmedFiles.add(file);
      }
    }
    if (unconfirmedFiles.isEmpty) {
      return const <PickedMediaFile>[];
    }

    final storage = ref.read(attachmentStorageProvider);
    final newlyImported = <({PickedMediaFile file, StoredAttachment stored})>[];
    final failedImports = <PickedMediaFile>[];
    AttachmentErrorCode? lastErrorCode;

    for (final file in unconfirmedFiles) {
      try {
        final stored = await storage.importFile(
          noteId: _noteId,
          sourcePath: file.path,
          kind: AttachmentKind.image,
          originalFileName: file.name,
        );
        newlyImported.add((file: file, stored: stored));
      } on AttachmentValidationException catch (e) {
        failedImports.add(file);
        lastErrorCode = e.code;
      } catch (_) {
        failedImports.add(file);
      }
    }

    if (!mounted) {
      for (final item in newlyImported) {
        try {
          await storage.deleteFile(item.stored.relativePath);
        } catch (_) {}
      }
      return unconfirmedFiles;
    }

    if (newlyImported.isEmpty) {
      if (failedImports.isNotEmpty) {
        final strings = AppStrings.of(context);
        final msg = switch (lastErrorCode) {
          AttachmentErrorCode.unsupportedFormat => strings.attachmentUnsupported,
          AttachmentErrorCode.fileTooLarge => strings.attachmentTooLarge,
          _ => strings.attachmentImportFailed,
        };
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
      return failedImports;
    }

    final embeds = newlyImported
        .map(
          (item) => ImageEmbedData(
            path: item.stored.relativePath,
            name: item.stored.fileName,
            sizeBytes: item.stored.sizeBytes,
          ).toBlockEmbed(),
        )
        .toList();
    final newlyConfirmedTokens = newlyImported
        .map((item) => _recoveryToken(batchId, item.file))
        .toSet();
    final candidateConfirmedTokens = <String>{
      ..._confirmedRecoveryTokens,
      ...newlyConfirmedTokens,
    };

    // Build candidate draft snapshot purely in memory without touching
    // _quillController or UnifiedHistory yet (BUG-71).
    _flushPendingTableEdits();
    final epochBeforeSave = _bodyMutationEpoch;
    final candidateDoc = Document.fromDelta(_quillController.document.toDelta());
    final last = math.max(0, candidateDoc.length - 1);
    final selection = _quillController.selection;
    var insertOffset = selection.isValid
        ? selection.extentOffset.clamp(0, last)
        : last;
    for (final embed in embeds) {
      candidateDoc.insert(insertOffset, embed);
      insertOffset++;
    }
    final now = DateTime.now();
    final candidateDeltaJson = jsonEncode(candidateDoc.toDelta().toJson());
    final candidateSnapshot = Note(
      id: _noteId,
      title: _titleController.text,
      bodyDeltaJson: candidateDeltaJson,
      strokes: _currentStrokes,
      pageWidth: _pageWidth,
      plainFolded: NoteJsonCodec.foldPlainText(
        _titleController.text,
        Note.extractSearchTextFromDeltaJson(candidateDeltaJson),
      ),
      createdAt: _createdAt,
      updatedAt: now,
    );

    final persisted = await autoSaver.flushDraftSnapshotNow(
      candidateSnapshot,
      confirmedRecoveryTokens: candidateConfirmedTokens,
    );
    if (!mounted) {
      if (!persisted) {
        for (final item in newlyImported) {
          try {
            await storage.deleteFile(item.stored.relativePath);
          } catch (_) {}
        }
      }
      return unconfirmedFiles;
    }

    if (!persisted) {
      // Clean up unconfirmed copies on disk; live editor was never modified!
      for (final item in newlyImported) {
        try {
          await storage.deleteFile(item.stored.relativePath);
        } catch (_) {}
      }
      if (!mounted) return unconfirmedFiles;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.of(context).saveFailed)),
        );
      return unconfirmedFiles;
    }

    // Draft is confirmed in SQLite: record tokens and commit embeds into live
    // editor even if _isPopping became true during the await so official save
    // on Back includes the recovered images (BUG-72).
    _confirmedRecoveryTokens.addAll(newlyConfirmedTokens);
    final editedConcurrently = _bodyMutationEpoch != epochBeforeSave;
    final insertedOffset = _insertEmbeds(embeds, allowWhilePopping: true);
    if (insertedOffset == null) {
      return failedImports;
    }
    if (editedConcurrently && !_isPopping) {
      // Concurrent edit happened during save; keep draft in sync immediately.
      unawaited(autoSaver.flushDraftNow());
    }

    if (failedImports.isNotEmpty && !_isPopping) {
      final strings = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              strings.attachmentPartialFailed(
                newlyImported.length,
                failedImports.length,
              ),
            ),
          ),
        );
    }

    return failedImports;
  }

  bool get _canPresentRecoveryDialog =>
      mounted &&
      !_isPopping &&
      !_isDeleting &&
      (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _recoverLostCameraData() async {
    if (!mounted || _hasUnreadableOfficialBody || _isPopping || _isDeleting) {
      return;
    }
    final picker = ref.read(mediaPickerServiceProvider);
    final storage = ref.read(attachmentStorageProvider);

    // BUG-75: Sync one-shot platform lost-picker data into the persistent
    // queue independently of this editor's lifecycle, so pressing Back before
    // retrieveLostData() returns never loses the recovered batch.
    await picker.syncLostCameraImagesToQueue(storage: storage);
    if (!mounted || _isPopping || _isDeleting) return;

    final queue = await picker.readPendingLostMediaQueue();
    if (!mounted || _isPopping || _isDeleting) return;
    if (queue.isEmpty) {
      return;
    }

    final repo = ref.read(noteRepositoryProvider);
    for (final batch in queue) {
      if (!mounted || _isDeleting || _isPopping) return;
      final ownerId = batch.ownerNoteId;
      var remaining = List<PickedMediaFile>.of(batch.files);

      // BUG-55, BUG-65, BUG-67, BUG-72, BUG-73: Auto-attach ONLY when the
      // persisted owner matches this exact note AND this note has no unreadable
      // official body or draft, confirming ONLY after the draft is flushed to
      // SQLite and holding _activeRecoveryCommit so Back waits cleanly.
      if (ownerId == _noteId && _canInsertLostMediaIntoCurrentNote) {
        remaining = await _runRecoveryCommit(() async {
          final failed = await _insertAndPersistRecoveredImagesInCurrentNote(
            batchId: batch.id,
            files: remaining,
          );
          await picker.updatePendingLostMediaBatch(
            batch.id,
            failed,
            storage: storage,
          );
          return failed;
        });
        if (!mounted || _isPopping || _isDeleting) return;
        if (remaining.isEmpty) {
          continue;
        }
      }

      while (_canPresentRecoveryDialog && remaining.isNotEmpty) {
        final originalNote = (ownerId != null && ownerId != _noteId)
            ? await repo.getNoteById(ownerId)
            : null;
        final canInsertIntoOriginal = _isExistingNoteSafeForLostMedia(
          originalNote,
        );
        final canInsertHere = _canInsertLostMediaIntoCurrentNote;
        if (!mounted || !_canPresentRecoveryDialog) return;

        final strings = AppStrings.of(context);
        final choice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: Text(strings.lostMediaDialogTitle),
            content: Text(strings.lostMediaDialogBody(remaining.length)),
            actions: [
              TextButton(
                key: const Key('lost_media_discard_button'),
                onPressed: () => Navigator.of(ctx).pop('discard'),
                child: Text(strings.lostMediaDiscard),
              ),
              TextButton(
                key: const Key('lost_media_later_button'),
                onPressed: () => Navigator.of(ctx).pop('later'),
                child: Text(strings.lostMediaLater),
              ),
              if (canInsertIntoOriginal)
                TextButton(
                  key: const Key('lost_media_original_button'),
                  onPressed: () => Navigator.of(ctx).pop('original'),
                  child: Text(strings.lostMediaInsertOriginal),
                ),
              if (!canInsertHere)
                FilledButton(
                  key: const Key('lost_media_new_note_button'),
                  onPressed: () => Navigator.of(ctx).pop('new_note'),
                  child: Text(strings.lostMediaInsertNewNote),
                )
              else
                FilledButton(
                  key: const Key('lost_media_here_button'),
                  onPressed: () => Navigator.of(ctx).pop('here'),
                  child: Text(strings.lostMediaInsertHere),
                ),
            ],
          ),
        );
        if (!mounted || _isPopping || _isDeleting) return;

        // BUG-63 & BUG-68: System Back (choice == null) or "Later" preserves
        // this batch and all remaining queued batches untouched.
        if (choice == null || choice == 'later') {
          await picker.updatePendingLostMediaBatch(
            batch.id,
            remaining,
            storage: storage,
          );
          return;
        }

        if (choice == 'discard') {
          await picker.removePendingLostMediaBatch(
            batch.id,
            storage: storage,
          );
          break;
        }

        List<PickedMediaFile> failed = remaining;
        if (choice == 'here' && canInsertHere) {
          failed = await _runRecoveryCommit(() async {
            final res = await _insertAndPersistRecoveredImagesInCurrentNote(
              batchId: batch.id,
              files: remaining,
            );
            await picker.updatePendingLostMediaBatch(
              batch.id,
              res,
              storage: storage,
            );
            return res;
          });
        } else if (choice == 'original' && ownerId != null) {
          failed = await _runRecoveryCommit(() async {
            final res = await _importImagesIntoExistingNote(
              ownerId,
              batch.id,
              remaining,
            );
            await picker.updatePendingLostMediaBatch(
              batch.id,
              res,
              storage: storage,
            );
            return res;
          });
        } else if (choice == 'new_note') {
          failed = await _runRecoveryCommit(() async {
            final res = await _importImagesIntoNewNote(batch.id, remaining);
            await picker.updatePendingLostMediaBatch(
              batch.id,
              res,
              storage: storage,
            );
            return res;
          });
        }

        if (!mounted || _isPopping || _isDeleting) return;
        remaining = failed;
      }
    }
  }

  /// Appends recovered images into another existing note while preserving any
  /// active valid draft (BUG-61), skipping files already confirmed for
  /// [batchId] (BUG-73), and returning ONLY files that failed so the caller
  /// can retry failed files without duplicating saved ones (BUG-63).
  Future<List<PickedMediaFile>> _importImagesIntoExistingNote(
    String targetNoteId,
    String batchId,
    List<PickedMediaFile> picked,
  ) async {
    final repo = ref.read(noteRepositoryProvider);
    final storage = ref.read(attachmentStorageProvider);
    final target = await repo.getNoteById(targetNoteId);
    if (!_isExistingNoteSafeForLostMedia(target)) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).saveFailed)),
          );
      }
      return picked;
    }

    final safeTarget = target!;
    final validDraft = NoteJsonCodec.tryDecodeDraft(safeTarget.draftJson);

    // BUG-73: Check both SQLite recovery_receipts and target draft tokens so
    // files already persisted in an earlier interrupted session are skipped.
    final batchTokens = picked.map((f) => _recoveryToken(batchId, f)).toSet();
    final confirmedTokens = <String>{
      ...?validDraft?.confirmedRecoveryTokens,
      ...await repo.getConfirmedRecoveryTokens(batchTokens),
    };
    final unconfirmed = <PickedMediaFile>[];
    for (final file in picked) {
      if (!confirmedTokens.contains(_recoveryToken(batchId, file))) {
        unconfirmed.add(file);
      }
    }
    if (unconfirmed.isEmpty) {
      return const <PickedMediaFile>[];
    }

    final newEmbeds = <Map<String, dynamic>>[];
    final importedPaths = <String>[];
    final newlyConfirmedTokens = <String>{};
    final failedFiles = <PickedMediaFile>[];
    for (final file in unconfirmed) {
      try {
        final stored = await storage.importFile(
          noteId: targetNoteId,
          sourcePath: file.path,
          kind: AttachmentKind.image,
          originalFileName: file.name,
        );
        importedPaths.add(stored.relativePath);
        newlyConfirmedTokens.add(_recoveryToken(batchId, file));
        newEmbeds.add(<String, dynamic>{
          'insert': <String, dynamic>{
            NoteEmbedTypes.image: ImageEmbedData(
              path: stored.relativePath,
              name: stored.fileName,
              sizeBytes: stored.sizeBytes,
            ).toJsonString(),
          },
        });
      } catch (_) {
        failedFiles.add(file);
      }
    }

    if (newEmbeds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(AppStrings.of(context).attachmentImportFailed),
            ),
          );
      }
      return failedFiles;
    }

    final baseDeltaJson = validDraft?.bodyDeltaJson ?? safeTarget.bodyDeltaJson;
    final ops = List<dynamic>.from(jsonDecode(baseDeltaJson) as List);
    ops.addAll(newEmbeds);
    ops.add(<String, dynamic>{'insert': '\n'});
    final nextDeltaJson = jsonEncode(ops);
    final now = DateTime.now();
    final mergedTokens = <String>{
      ...confirmedTokens,
      ...newlyConfirmedTokens,
    };

    bool saved;
    try {
      if (validDraft != null) {
        // BUG-61 & BUG-73: Preserve active draft (title, edits, strokes,
        // pageWidth, existing draft attachments, and prior recovery tokens)
        // while atomically recording the new recovery tokens.
        saved = await repo.saveDraft(
          baseNote: safeTarget,
          draft: NoteDraft(
            title: validDraft.title,
            bodyDeltaJson: nextDeltaJson,
            strokes: validDraft.strokes,
            pageWidth: validDraft.pageWidth,
            savedAt: now,
            confirmedRecoveryTokens: mergedTokens,
          ),
        );
      } else {
        saved = await repo.saveNoteWithRecoveryReceipts(
          safeTarget.copyWith(
            bodyDeltaJson: nextDeltaJson,
            plainFolded: NoteJsonCodec.foldPlainText(
              safeTarget.title,
              Note.extractSearchTextFromDeltaJson(nextDeltaJson),
            ),
            updatedAt: now,
            clearDraft: true,
          ),
          newlyConfirmedTokens,
        );
      }
    } catch (_) {
      saved = false;
    }

    if (!saved) {
      for (final path in importedPaths) {
        try {
          await storage.deleteFile(path);
        } catch (_) {}
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).saveFailed)),
          );
      }
      return unconfirmed;
    }

    if (failedFiles.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              AppStrings.of(
                context,
              ).attachmentPartialFailed(newEmbeds.length, failedFiles.length),
            ),
          ),
        );
    }
    return failedFiles;
  }

  /// Creates a brand-new note for recovered photos when the target note has an
  /// unreadable draft (BUG-65), skipping already-confirmed files for [batchId]
  /// (BUG-73) and leaving the protected note untouched.
  Future<List<PickedMediaFile>> _importImagesIntoNewNote(
    String batchId,
    List<PickedMediaFile> picked,
  ) async {
    final repo = ref.read(noteRepositoryProvider);
    final storage = ref.read(attachmentStorageProvider);

    final batchTokens = picked.map((f) => _recoveryToken(batchId, f)).toSet();
    final confirmedTokens = await repo.getConfirmedRecoveryTokens(batchTokens);
    final unconfirmed = <PickedMediaFile>[];
    for (final file in picked) {
      if (!confirmedTokens.contains(_recoveryToken(batchId, file))) {
        unconfirmed.add(file);
      }
    }
    if (unconfirmed.isEmpty) {
      return const <PickedMediaFile>[];
    }

    final newNoteId = const Uuid().v4();
    final newEmbeds = <Map<String, dynamic>>[];
    final newlyConfirmedTokens = <String>{};
    final failedFiles = <PickedMediaFile>[];
    for (final file in unconfirmed) {
      try {
        final stored = await storage.importFile(
          noteId: newNoteId,
          sourcePath: file.path,
          kind: AttachmentKind.image,
          originalFileName: file.name,
        );
        newlyConfirmedTokens.add(_recoveryToken(batchId, file));
        newEmbeds.add(<String, dynamic>{
          'insert': <String, dynamic>{
            NoteEmbedTypes.image: ImageEmbedData(
              path: stored.relativePath,
              name: stored.fileName,
              sizeBytes: stored.sizeBytes,
            ).toJsonString(),
          },
        });
      } catch (_) {
        failedFiles.add(file);
      }
    }

    if (newEmbeds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(AppStrings.of(context).attachmentImportFailed),
            ),
          );
      }
      return failedFiles;
    }

    final ops = <dynamic>[
      ...newEmbeds,
      <String, dynamic>{'insert': '\n'},
    ];
    final nextDeltaJson = jsonEncode(ops);
    final now = DateTime.now();
    bool saved;
    try {
      saved = await repo.saveNoteWithRecoveryReceipts(
        Note(
          id: newNoteId,
          title: '',
          bodyDeltaJson: nextDeltaJson,
          strokes: const <Stroke>[],
          pageWidth: _pageWidth,
          plainFolded: '',
          createdAt: now,
          updatedAt: now,
        ),
        newlyConfirmedTokens,
      );
    } catch (_) {
      saved = false;
    }

    if (!saved) {
      try {
        await storage.deleteNoteAttachments(newNoteId);
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).saveFailed)),
          );
      }
      return unconfirmed;
    }

    if (failedFiles.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              AppStrings.of(
                context,
              ).attachmentPartialFailed(newEmbeds.length, failedFiles.length),
            ),
          ),
        );
    }
    return failedFiles;
  }

  Future<void> _handleInsertAudio() async {
    if (_isLoading || _isDeleting || _hasUnreadableOfficialBody) return;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final picker = ref.read(mediaPickerServiceProvider);
      final picked = await picker.pickAudioFile();
      if (picked == null || !mounted) return;

      final storage = ref.read(attachmentStorageProvider);
      final stored = await storage.importFile(
        noteId: _noteId,
        sourcePath: picked.path,
        kind: AttachmentKind.audio,
        originalFileName: picked.name,
      );
      if (!mounted) return;
      _insertEmbeds(<BlockEmbed>[
        AudioEmbedData(
          path: stored.relativePath,
          name: stored.fileName,
          sizeBytes: stored.sizeBytes,
        ).toBlockEmbed(),
      ]);
    } on AttachmentValidationException catch (e) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      final msg = switch (e.code) {
        AttachmentErrorCode.unsupportedFormat => strings.attachmentUnsupported,
        AttachmentErrorCode.fileTooLarge => strings.attachmentTooLarge,
        _ => strings.attachmentImportFailed,
      };
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    } catch (_) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.attachmentImportFailed)));
    }
  }

  LiveEditorSnapshot? _readLiveEditorSnapshot() {
    if (!mounted || _isLoading || _isDeleting || _isPopping) return null;
    final plain = _quillController.document.toPlainText();
    final firstLine = plain
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    return LiveEditorSnapshot(
      title: _titleController.text.trim(),
      firstLine: firstLine,
      canAcceptExternalPdf:
          !_hasUnreadableOfficialBody && !_hasUnreadableDraft,
      hasDraftOrUnsaved:
          _recoveredDraft ||
          _saveStatus == SaveStatus.dirty ||
          _saveStatus == SaveStatus.draftSaved,
    );
  }

  bool _insertExternalPdfIntoLiveEditor(PdfEmbedData embed) {
    // BUG-82: Never insert into an editor with unreadable official body or an
    // unreadable draft.
    if (!mounted ||
        _isLoading ||
        _isDeleting ||
        _isPopping ||
        _hasUnreadableOfficialBody ||
        _hasUnreadableDraft) {
      return false;
    }
    return _insertPdfAnchor(embed) != null;
  }

  /// Gap between existing content and a newly inserted PDF.
  static const double _pdfInsertGap = 16;

  /// Where a newly inserted PDF starts in the body: at the top of an empty
  /// note, otherwise just below the last text, image, table or PDF.
  /// The PDF then stays there as a background; text typed above
  /// it later does not push it down.
  double _nextPdfTop() {
    var top = 0.0;
    final stackBox = _bodyStackKey.currentContext?.findRenderObject();
    final editorState = _editorKey.currentState;
    final contentOffset = _lastVisibleContentOffset();
    if (contentOffset != null &&
        stackBox is RenderBox &&
        stackBox.attached &&
        editorState != null) {
      final renderEditor = editorState.renderEditor;
      final child = renderEditor.childAtPosition(
        TextPosition(offset: contentOffset),
      );
      if (child.attached && child.hasSize) {
        final bottom = child.localToGlobal(
          Offset(0, child.size.height),
          ancestor: stackBox,
        );
        top = bottom.dy + _pdfInsertGap;
      }
    }
    if (_pdfRuns.contentBottom > 0) {
      top = math.max(top, _pdfRuns.contentBottom + _pdfInsertGap);
    }
    return math.max(0.0, top).roundToDouble();
  }

  /// Offset of the last character that is visible in the body (text that is
  /// not whitespace, or any embed except an invisible PDF anchor).
  int? _lastVisibleContentOffset() {
    int? last;
    var offset = 0;
    for (final op in _quillController.document.toDelta().toList()) {
      final data = op.data;
      if (data is String) {
        for (var i = data.length - 1; i >= 0; i--) {
          if (data[i].trim().isNotEmpty) {
            last = offset + i;
            break;
          }
        }
      } else if (data is Map &&
          !data.containsKey(NoteEmbedTypes.pdf) &&
          !data.containsKey(NoteEmbedTypes.gap)) {
        last = offset;
      }
      offset += op.length ?? 0;
    }
    return last;
  }

  /// Inserts [pdf] as an invisible anchor at the end of the document with a
  /// fixed page position, as one Undo step. The caret does not move.
  int? _insertPdfAnchor(PdfEmbedData pdf) {
    final history = _history;
    if (history == null ||
        _hasUnreadableOfficialBody ||
        _isDeleting ||
        _isPopping) {
      return null;
    }
    _flushPendingTableEdits();
    // BUG-109: The first PDF fixes the note's logical page width at the width
    // the body has right now, so nothing moves or rescales on insertion.
    if (!_usesFixedPage || !_pageWidthChosen) {
      final stackBox = _bodyStackKey.currentContext?.findRenderObject();
      final width = stackBox is RenderBox && stackBox.hasSize
          ? stackBox.size.width
          : _lastBodyAvailableWidth;
      setState(() {
        if (width > 0) _pageWidth = width.roundToDouble();
        _noteHasPdf = true;
      });
    }
    final anchor = pdf.edited(top: _nextPdfTop());
    final selection = _quillController.selection;
    int? inserted;
    history.breakTextMerge();
    history.runTextGroup(() {
      final doc = _quillController.document;
      var at = math.max(0, doc.length - 1);
      final previous = _quillController.skipRequestKeyboard;
      _quillController.skipRequestKeyboard = true;
      try {
        if (at > 0 && doc.toPlainText()[at - 1] != '\n') {
          _quillController.replaceText(at, 0, '\n', null, ignoreFocus: true);
          at++;
        }
        _quillController.replaceText(
          at,
          0,
          anchor.toBlockEmbed(),
          null,
          ignoreFocus: true,
        );
        inserted = at;
        if (selection.isValid) {
          _quillController.updateSelection(selection, ChangeSource.local);
        }
      } finally {
        _quillController.skipRequestKeyboard = previous;
      }
    });
    history.breakTextMerge();
    return inserted;
  }

  /// Saves the measured position of a PDF that arrived without one (for
  /// example inserted from the PDF reader while the note was closed). Not an
  /// Undo step and not a user edit: the PDF simply stays where it first
  /// appeared from now on.
  void _savePdfRunTop(PdfRun run, double top) {
    final history = _history;
    if (!mounted || history == null || run.data.top != null) return;
    var offset = 0;
    for (final op in _quillController.document.toDelta().toList()) {
      final data = op.data;
      if (data is Map) {
        final pdf = PdfEmbedData.tryFromPayload(data[NoteEmbedTypes.pdf]);
        if (pdf != null && pdf.path == run.data.path && pdf.top == null) {
          history.composeUnrecorded(
            Delta()
              ..retain(offset)
              ..delete(1)
              ..insert(<String, dynamic>{
                NoteEmbedTypes.pdf: pdf.edited(top: top).toJsonString(),
              }),
          );
          return;
        }
      }
      offset += op.length ?? 0;
    }
  }

  Future<void> _handleInsertPdf() async {
    if (_isLoading || _isDeleting || _isPopping || _hasUnreadableOfficialBody) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    // BUG-81: Capture target note, document mutation epoch, and selection
    // before the first await and verify after every async step so Back,
    // Delete, typing, or selection changes never leave orphan files behind.
    final targetNoteId = _noteId;
    final targetDocEpoch = _bodyMutationEpoch;
    final targetSelection = _quillController.selection;
    final storage = ref.read(attachmentStorageProvider);
    final metadata = ref.read(pdfMetadataServiceProvider);
    final createdRelativePaths = <String>[];
    var committed = false;

    bool isTargetStillValid() => _isPasteSnapshotStillValid(
      targetNoteId: targetNoteId,
      targetDocEpoch: targetDocEpoch,
      targetSelection: targetSelection,
    );

    try {
      final picker = ref.read(mediaPickerServiceProvider);
      final picked = await picker.pickPdfFile();
      if (picked == null || !isTargetStillValid()) return;

      final stored = await storage.importFile(
        noteId: targetNoteId,
        sourcePath: picked.path,
        kind: AttachmentKind.pdf,
        originalFileName: picked.name,
      );
      createdRelativePaths.add(stored.relativePath);
      if (!isTargetStillValid()) return;

      final inspection = await metadata.inspectAndRenderThumbnail(
        stored.absolutePath,
      );
      if (!mounted || !isTargetStillValid()) return;
      if (inspection == null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).attachmentUnsupported)),
          );
        return;
      }

      String? thumbRel;
      if (inspection.thumbnailPngBytes != null) {
        thumbRel = await storage.savePdfThumbnailBytes(
          noteId: targetNoteId,
          pdfRelativePath: stored.relativePath,
          pngBytes: inspection.thumbnailPngBytes!,
        );
        if (thumbRel != null) {
          createdRelativePaths.add(thumbRel);
        }
      }

      if (!isTargetStillValid()) return;
      // BUG-94: The PDF starts below the existing content (or at the top of
      // an empty note) so it never covers earlier text, and then stays there
      // as a fixed background.
      final insertedOffset = _insertPdfAnchor(
        PdfEmbedData(
          path: stored.relativePath,
          name: stored.fileName,
          pageCount: inspection.pageCount,
          sizeBytes: stored.sizeBytes,
          thumbnailPath: thumbRel,
          isPasswordProtected: inspection.isPasswordProtected,
        ),
      );
      committed = insertedOffset != null;
    } on AttachmentValidationException catch (e) {
      if (!mounted) return;
      final strings = AppStrings.of(context);
      final msg = switch (e.code) {
        AttachmentErrorCode.unsupportedFormat => strings.attachmentUnsupported,
        AttachmentErrorCode.fileTooLarge => strings.attachmentTooLarge,
        _ => strings.attachmentImportFailed,
      };
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.of(context).attachmentImportFailed)),
        );
    } finally {
      if (!committed && createdRelativePaths.isNotEmpty) {
        await storage.deleteFilesAndPruneEmptyDir(
          targetNoteId,
          createdRelativePaths,
        );
      }
    }
  }

  Future<void> _handleInsertTable() async {
    if (_isLoading || _isDeleting || _hasUnreadableOfficialBody) return;
    final tableData = await showInsertTableDialog(context);
    if (!mounted || tableData == null) return;
    final insertedOffset = _insertEmbeds(<BlockEmbed>[
      tableData.toBlockEmbed(),
    ]);
    if (insertedOffset != null && mounted) {
      setState(() => _pendingFocusTableOffset = insertedOffset);
    }
  }

  void _updateEmbed(int documentOffset, BlockEmbed updated) {
    final history = _history;
    if (history == null ||
        _hasUnreadableOfficialBody ||
        _isDeleting ||
        _isPopping) {
      return;
    }
    final docLen = _quillController.document.length;
    if (documentOffset < 0 || documentOffset >= docLen) return;
    // BUG-59: Never push a duplicate no-op history step when payload is unchanged.
    final leaf = _quillController.document
        .querySegmentLeafNode(documentOffset)
        .leaf;
    if (leaf is Embed &&
        leaf.value.type == updated.type &&
        leaf.value.data == updated.data) {
      return;
    }
    history.runTextGroup(() {
      _replaceEmbed(documentOffset, 1, updated, _quillController.selection);
    });
  }

  void _handleDeleteEmbedAt(int documentOffset) {
    final history = _history;
    if (history == null ||
        _hasUnreadableOfficialBody ||
        _isDeleting ||
        _isPopping) {
      return;
    }
    // BUG-58: Commit any pending cell edits before deleting the embed as its
    // own separate history step.
    _flushPendingTableEdits();
    final docLen = _quillController.document.length;
    if (documentOffset < 0 || documentOffset >= docLen) return;
    history.breakTextMerge();
    history.runTextGroup(() {
      _replaceEmbed(
        documentOffset,
        1,
        '',
        TextSelection.collapsed(
          offset: documentOffset.clamp(0, math.max(0, docLen - 2)),
        ),
      );
    });
  }

  /// Shared non-destructive copy flow for both plain-text recovery and
  /// conflicting-draft copy (BUG-44, BUG-46, BUG-47):
  /// - Guards against concurrent / double taps before the first await
  /// - Catches both `false` returns and thrown exceptions from `saveNote`
  /// - Delegates opening the new copy to `NoteListScreen` (via
  ///   [EditorOpenCopyResult]) so deleting the copy keeps Undo SnackBar support
  Future<void> _saveAndOpenCopy({
    required String title,
    required String bodyDeltaJson,
    required List<Stroke> strokes,
    required double pageWidth,
  }) async {
    if (!_hasUnreadableOfficialBody ||
        _isCreatingCopy ||
        _isDeleting ||
        _isPopping) {
      return;
    }

    final route = ModalRoute.of(context);
    final wasStandalone = !Navigator.of(context).canPop();
    setState(() => _isCreatingCopy = true);

    final repo = ref.read(noteRepositoryProvider);
    final storage = ref.read(attachmentStorageProvider);
    final copyId = const Uuid().v4();
    final now = DateTime.now();

    // BUG-54: Clone every unique image/audio attachment into the copy's own
    // UUID folder and rewrite Delta paths before saving so deleting the
    // original note never breaks the copy's media.
    final hasSourceAttachments = Note.extractAttachmentPathsFromDeltaJson(
      bodyDeltaJson,
    ).isNotEmpty;
    String rewrittenDeltaJson = bodyDeltaJson;
    if (hasSourceAttachments) {
      try {
        rewrittenDeltaJson = await storage.cloneDeltaAttachments(
          targetNoteId: copyId,
          bodyDeltaJson: bodyDeltaJson,
        );
      } catch (_) {
        if (!mounted) return;
        setState(() => _isCreatingCopy = false);
        final strings = AppStrings.of(context);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        return;
      }
    }

    final plain = Note.extractSearchTextFromDeltaJson(rewrittenDeltaJson);
    final copyNote = Note(
      id: copyId,
      title: title,
      bodyDeltaJson: rewrittenDeltaJson,
      strokes: strokes,
      pageWidth: pageWidth,
      plainFolded: NoteJsonCodec.foldPlainText(title, plain),
      createdAt: now,
      updatedAt: now,
    );

    if (copyNote.isContentEmpty) {
      if (hasSourceAttachments) {
        try {
          await storage.deleteNoteAttachments(copyId);
        } catch (_) {}
      }
      if (!mounted || route == null || !route.isCurrent) return;
      _isPopping = true;
      await _openCopyRoute(
        noteId: null,
        route: route,
        wasStandalone: wasStandalone,
      );
      return;
    }

    bool saved;
    try {
      saved = await repo.saveNote(copyNote);
    } catch (_) {
      saved = false;
    }

    if (!saved && hasSourceAttachments) {
      try {
        await storage.deleteNoteAttachments(copyId);
      } catch (_) {}
    }

    if (!mounted) return;
    if (!saved) {
      setState(() => _isCreatingCopy = false);
      final strings = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
      return;
    }

    if (route == null || !route.isCurrent) return;
    _isPopping = true;
    await _openCopyRoute(
      noteId: copyNote.id,
      route: route,
      wasStandalone: wasStandalone,
    );
  }

  Future<void> _openCopyRoute({
    required String? noteId,
    required ModalRoute<dynamic>? route,
    required bool wasStandalone,
  }) async {
    if (!mounted || route == null || !route.isCurrent) return;
    final navigator = Navigator.of(context);
    if (!wasStandalone) {
      navigator.pop<EditorCloseResult?>(EditorOpenCopyResult(noteId: noteId));
    } else {
      await navigator.pushReplacement<EditorCloseResult?, EditorCloseResult?>(
        MaterialPageRoute<EditorCloseResult?>(
          builder: (_) => EditorScreen(noteId: noteId),
        ),
      );
    }
  }

  /// Non-destructively creates a brand-new editable plain-text copy from the
  /// extracted text of an unreadable note, leaving the original DB row intact
  /// (BUG-43). Disabled when no text could be extracted.
  Future<void> _createPlainTextCopy() async {
    if (!_hasExtractablePlainText) return;
    final plain = _quillController.document.toPlainText();
    final normalizedPlain = plain.endsWith('\n') ? plain : '$plain\n';
    final copyDeltaJson = jsonEncode(<Map<String, dynamic>>[
      <String, dynamic>{'insert': normalizedPlain},
    ]);
    await _saveAndOpenCopy(
      title: _titleController.text,
      bodyDeltaJson: copyDeltaJson,
      strokes: const <Stroke>[],
      pageWidth: _pageWidth,
    );
  }

  /// Non-destructively opens a conflicting valid draft as a brand-new editable
  /// note copy, preserving the original unreadable note and its draft row
  /// untouched in SQLite (BUG-42).
  Future<void> _openConflictingDraftAsCopy() async {
    final draft = _conflictingDraft;
    if (draft == null) return;
    await _saveAndOpenCopy(
      title: draft.title,
      bodyDeltaJson: draft.bodyDeltaJson,
      strokes: draft.strokes,
      pageWidth: draft.pageWidth,
    );
  }

  Note _buildNoteSnapshot(DateTime now) {
    _flushPendingTableEdits();
    final deltaJson =
        (_hasUnreadableOfficialBody && _originalRawBodyDeltaJson != null)
        ? _originalRawBodyDeltaJson!
        : jsonEncode(_quillController.document.toDelta().toJson());
    final plain = Note.extractSearchTextFromDeltaJson(deltaJson);
    return Note(
      id: _noteId,
      title: _titleController.text,
      bodyDeltaJson: deltaJson,
      strokes: _currentStrokes,
      pageWidth: _pageWidth,
      plainFolded: NoteJsonCodec.foldPlainText(_titleController.text, plain),
      createdAt: _createdAt,
      updatedAt: now,
    );
  }

  TextEditingValue _lastTitleValue = TextEditingValue.empty;
  void _onTitleChanged() {
    if (_isHydrating) return;
    final current = _titleController.value;
    if (_lastTitleValue.text == current.text) {
      // Selection-only move: track latest selection for BUG-32 disambiguation
      // without marking the note dirty.
      _lastTitleValue = current;
      return;
    }
    final previous = _lastTitleValue;
    _lastTitleValue = current;
    if (!_hasUnreadableOfficialBody) {
      _autoSaver?.markDirty();
    }
    _searchController.onTitleValueChanged(previous, current);
  }

  void _onDocumentMutated() {
    if (_isHydrating || _hasUnreadableOfficialBody) return;
    _autoSaver?.markDirty();
  }

  void _onQuillDocChangeForSearch(DocChange docChange) {
    if (_isHydrating) return;
    _bodyMutationEpoch++;
    final textChanged = _searchController.onBodyDelta(docChange.change);
    if (!textChanged && _searchController.isOpen && _searchController.hasHits) {
      // Pure style/heading/list change: text hits are unchanged, but visual
      // layout coordinates may shift, so invalidate highlight geometry cache.
      _invalidateHighlightCache();
      _cachedHitsVersion = _searchController.hitsVersion;
      _scheduleRecomputeHighlights(scrollToActive: false);
    }
  }

  void _openSearchBar() {
    if (_isLoading || _isDeleting) return;
    _formatBarKey.currentState?.closePopup();
    if (!_searchController.isOpen) {
      _searchController.open();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _onSearchFocusChanged() {
    if (mounted && _searchController.isOpen) {
      setState(() {});
    }
  }

  void _onPageScrolled() {
    if (!mounted || !_searchController.isOpen || !_searchController.hasHits) {
      return;
    }
    // Incrementally measure newly visible hits and update visible paint cull
    // window when scrolling large notes (PERF-4).
    _scheduleRecomputeHighlights(scrollToActive: false);
  }

  void _invalidateHighlightCache() {
    _cachedTitleHitRects.clear();
    _cachedBodyHitRects.clear();
    _cachedHitsVersion = -1;
    _visibleBodyLocalYRange = null;
    _highlightPaintVersion++;
  }

  void _onSearchStateChanged() {
    if (!mounted) return;
    if (!_searchController.isOpen || !_searchController.hasHits) {
      if (_cachedTitleHitRects.isNotEmpty || _cachedBodyHitRects.isNotEmpty) {
        _invalidateHighlightCache();
      }
      setState(() {});
      return;
    }

    // Invalidate geometry cache ONLY when the hits list itself changed (PERF-4).
    if (_cachedHitsVersion != _searchController.hitsVersion) {
      _invalidateHighlightCache();
      _cachedHitsVersion = _searchController.hitsVersion;
    }
    final navChanged =
        _lastScrolledNavigationEpoch != _searchController.navigationEpoch;
    setState(() {});
    _scheduleRecomputeHighlights(scrollToActive: navChanged);
  }

  void _scheduleRecomputeHighlights({required bool scrollToActive}) {
    if (scrollToActive) {
      _pendingHighlightScroll = true;
    }
    if (_pendingHighlightLayout) return;
    _pendingHighlightLayout = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingHighlightLayout = false;
      final shouldScroll = _pendingHighlightScroll;
      _pendingHighlightScroll = false;
      if (!mounted || !_searchController.isOpen || !_searchController.hasHits) {
        return;
      }
      _recomputeHighlights(scrollToActive: shouldScroll);
    });
  }

  void _recomputeHighlights({required bool scrollToActive}) {
    if (!mounted) return;
    final hits = _searchController.hits;
    final activeIdx = _searchController.currentIndex;
    final activeHit = _searchController.activeHit;
    if (hits.isEmpty) return;

    var mutated = false;

    // 1. Title highlight rects (cached per hitsVersion + layoutKey)
    Rect? activeTitleRect;
    final titleRender =
        _titleFieldKey.currentContext?.findRenderObject() as RenderBox?;
    if (titleRender != null && titleRender.hasSize) {
      if (_cachedTitleHitRects.isEmpty && hits.any((h) => h.hasTitle)) {
        final theme = Theme.of(context);
        final titleStyle =
            theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: theme.colorScheme.onSurface,
            ) ??
            const TextStyle(fontSize: 24, fontWeight: FontWeight.w700);
        final (rectsMap, activeRect) = computeTitleHighlightRects(
          title: _titleController.text,
          style: titleStyle,
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          maxWidth: titleRender.size.width,
          topPadding: 8.0,
          allHits: hits,
          activeIndex: activeIdx,
        );
        if (rectsMap.isNotEmpty) {
          _cachedTitleHitRects.addAll(rectsMap);
          mutated = true;
        }
        activeTitleRect = activeRect;
      } else {
        final cached = _cachedTitleHitRects[activeIdx];
        if (cached != null && cached.isNotEmpty) {
          activeTitleRect = cached.first;
        }
      }
    }

    // 2. Body highlight rects (viewport-prioritized + cached per hit, PERF-4, BUG-31)
    Rect? activeBodyRect;
    var hasMoreHighlightWork = false;
    final editorState = _editorKey.currentState;
    if (editorState != null) {
      Rect? viewportGlobal;
      final viewportBox =
          _viewportKey.currentContext?.findRenderObject() as RenderBox?;
      if (viewportBox != null && viewportBox.hasSize) {
        viewportGlobal =
            viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
        final editorOriginY = editorState.renderEditor
            .localToGlobal(Offset.zero)
            .dy;
        final newYRange = (
          viewportGlobal.top - editorOriginY - 64.0,
          viewportGlobal.bottom - editorOriginY + 64.0,
        );
        if (_visibleBodyLocalYRange != newYRange) {
          _visibleBodyLocalYRange = newYRange;
          mutated = true;
        }
      }

      final result = measureVisibleBodyHits(
        renderEditor: editorState.renderEditor,
        bodyPlain: _quillController.document.toPlainText(),
        allHits: hits,
        activeIndex: activeIdx,
        cache: _cachedBodyHitRects,
        viewportGlobalRect: viewportGlobal,
      );
      if (result.mutated) mutated = true;
      activeBodyRect = result.activeRect;
      hasMoreHighlightWork = result.hasMoreWork;
    }

    if (mutated) {
      _highlightPaintVersion++;
      setState(() {});
    }

    // BUG-31: Continue measuring on the next frame if more visible/buffer hits
    // remain unmeasured so stationary views always paint 100% of visible hits.
    if (hasMoreHighlightWork) {
      _scheduleRecomputeHighlights(scrollToActive: false);
    }

    final navChanged =
        _lastScrolledNavigationEpoch != _searchController.navigationEpoch;
    final forceLayoutCheck = _forceScrollCheckOnLayout;
    _forceScrollCheckOnLayout = false;

    if ((scrollToActive && navChanged) || forceLayoutCheck) {
      _lastScrolledNavigationEpoch = _searchController.navigationEpoch;
      if (activeHit != null) {
        if (activeHit.hasTitle &&
            activeTitleRect != null &&
            titleRender != null) {
          _scrollRectIntoView(titleRender, activeTitleRect);
        } else if (activeHit.hasBody &&
            activeBodyRect != null &&
            editorState != null) {
          _scrollRectIntoView(editorState.renderEditor, activeBodyRect);
        }
      }
    }
  }

  void _scrollRectIntoView(RenderBox targetBox, Rect localRect) {
    if (!mounted || !_pageScrollController.hasClients) return;
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) return;

    final globalTop = targetBox.localToGlobal(localRect.topLeft).dy;
    final globalBottom = targetBox.localToGlobal(localRect.bottomLeft).dy;
    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewportBox.size.height;
    final viewportHeight = viewportBottom - viewportTop;
    // Scale margin down gracefully in ultra-compact landscape viewports (BUG-30).
    final margin = math.min(
      48.0,
      math.max(4.0, (viewportHeight - localRect.height) * 0.25),
    );

    final currentScroll = _pageScrollController.offset;
    final maxScroll = _pageScrollController.position.maxScrollExtent;

    double? targetScroll;
    if (globalBottom + margin > viewportBottom) {
      final delta = (globalBottom + margin) - viewportBottom;
      targetScroll = (currentScroll + delta).clamp(0.0, maxScroll);
    } else if (globalTop - margin < viewportTop) {
      final delta = (globalTop - margin) - viewportTop;
      targetScroll = (currentScroll + delta).clamp(0.0, maxScroll);
    }

    if (targetScroll != null && (targetScroll - currentScroll).abs() > 1.0) {
      _pageScrollController.animateTo(
        targetScroll,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    }
  }

  void _onBodyChanged() {
    if (_isHydrating) return;
    if (_bodyFocusNode.hasPrimaryFocus) {
      _scheduleEnsureCaretVisible();
    }
  }

  bool _handleTapToType(Offset globalPosition) {
    if (_inkMode ||
        _isDeleting ||
        _deletedSuccessfully ||
        _hasUnreadableOfficialBody ||
        _history == null) {
      return false;
    }
    final result = TapToTypeHelper.handleTap(
      globalTapPosition: globalPosition,
      editorKey: _editorKey,
      controller: _quillController,
      history: _history!,
      focusNode: _bodyFocusNode,
    );
    if (result.insertedLines > 0) {
      _scheduleEnsureCaretVisible();
      return true;
    }
    return false;
  }

  void _scheduleEnsureCaretVisible() {
    if (_pendingScrollToCaret) return;
    _pendingScrollToCaret = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingScrollToCaret = false;
      _ensureCaretVisible();
    });
  }

  void _ensureCaretVisible() {
    if (!mounted || !_pageScrollController.hasClients) return;
    final editorState = _editorKey.currentState;
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (editorState == null || viewportBox == null || !viewportBox.hasSize) {
      return;
    }

    final renderEditor = editorState.renderEditor;
    final maxOffset = math.max(0, _quillController.document.length - 1);
    final offset = _quillController.selection.extentOffset.clamp(0, maxOffset);
    final caretLocal = renderEditor.getLocalRectForCaret(
      TextPosition(offset: offset),
    );
    final caretGlobalTop = renderEditor.localToGlobal(caretLocal.topLeft).dy;
    final caretGlobalBottom = renderEditor
        .localToGlobal(caretLocal.bottomLeft)
        .dy;

    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewportBox.size.height;
    const margin = 24.0;

    final currentScroll = _pageScrollController.offset;
    final maxScroll = _pageScrollController.position.maxScrollExtent;

    double? targetScroll;
    if (caretGlobalBottom + margin > viewportBottom) {
      final delta = (caretGlobalBottom + margin) - viewportBottom;
      targetScroll = (currentScroll + delta).clamp(0.0, maxScroll);
    } else if (caretGlobalTop - margin < viewportTop) {
      final delta = (caretGlobalTop - margin) - viewportTop;
      targetScroll = (currentScroll + delta).clamp(0.0, maxScroll);
    }

    if (targetScroll != null && (targetScroll - currentScroll).abs() > 1.0) {
      _pageScrollController.jumpTo(targetScroll);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused &&
        !_isDeleting &&
        !_deletedSuccessfully &&
        !_hasUnreadableOfficialBody) {
      _flushPendingTableEdits();
      _autoSaver?.saveOfficial();
    }
  }

  Future<void> _handleBackNavigation() async {
    // Block AppBar Back and system Back while a copy save is in flight so the
    // editor route cannot pop before copy navigation completes (BUG-48).
    if (_isCreatingCopy) return;
    if (_formatBarKey.currentState?.closePopup() ?? false) return;
    if (_searchController.isOpen) {
      _searchController.close();
      return;
    }
    // Block both AppBar Back and system Back while deletion is in flight so
    // the editor stays alive until delete finishes and returns the Undo Note
    // (BUG-18).
    if (_isDeleting || _deletedSuccessfully || _isPopping) return;
    final route = ModalRoute.of(context);
    _flushPendingTableEdits();
    _isPopping = true;

    // BUG-72: Wait for any in-flight recovery commit (SQLite draft write +
    // editor embed insertion + queue update) so official save includes the
    // recovered image and no recovery dialog can open over the popping route.
    final pendingRecovery = _activeRecoveryCommit;
    if (pendingRecovery != null) {
      await pendingRecovery;
    }

    final saver = _autoSaver;
    var saveFailed = false;
    if (saver != null && !_hasUnreadableOfficialBody) {
      while (mounted) {
        final outcome = await saver.saveOfficialWithOutcome();
        if (outcome == OfficialSaveOutcome.failed) {
          saveFailed = true;
          break;
        }
        if (!saver.isDirty) break;
      }
    }

    // BUG-41: If persisting failed, keep the editor and unsaved content open,
    // reset _isPopping so the user can retry/copy/edit, and show an error.
    if (saveFailed) {
      _isPopping = false;
      if (mounted) {
        final strings = AppStrings.of(context);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
      }
      return;
    }

    // BUG-56: Once official save (or empty-note discard) succeeds and we are
    // leaving the editor (ending this Undo session), prune any attachment files
    // in this note's folder that are no longer referenced by official/draft DB.
    if (!_isLoading && !_hasUnreadableOfficialBody) {
      final repo = ref.read(noteRepositoryProvider);
      final storage = ref.read(attachmentStorageProvider);
      final noteId = _noteId;
      unawaited(_pruneOrphanedAttachments(repo, storage, noteId));
    }

    if (mounted) {
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
      } else {
        // Never leave _isPopping stuck true if route was not popped (BUG-72).
        _isPopping = false;
      }
    }
  }

  Future<void> _pruneOrphanedAttachments(
    NoteRepository repo,
    AttachmentStorage storage,
    String noteId,
  ) async {
    try {
      final stored = await repo.getNoteById(noteId);
      final keepPaths = <String>{};
      if (stored != null) {
        // BUG-62: If either the official Delta or a stored draft cannot be
        // decoded completely (e.g. future schema version or partial corruption),
        // skip pruning so referenced attachments are never deleted by mistake.
        if (NoteJsonCodec.tryParseDeltaJson(stored.bodyDeltaJson) == null) {
          return;
        }
        keepPaths.addAll(
          Note.extractAttachmentPathsFromDeltaJson(stored.bodyDeltaJson),
        );
        if (stored.draftJson != null) {
          final draft = NoteJsonCodec.tryDecodeDraft(stored.draftJson);
          if (draft == null) {
            return;
          }
          keepPaths.addAll(
            Note.extractAttachmentPathsFromDeltaJson(draft.bodyDeltaJson),
          );
        }
      }
      await storage.pruneNoteAttachments(noteId, keepPaths);
    } catch (_) {
      // Ignore storage/platform errors during background orphan cleanup.
    }
  }

  Future<void> _deleteCurrentNote() async {
    if (_isCreatingCopy) return;
    if (_formatBarKey.currentState?.closePopup() ?? false) return;
    if (_isDeleting || _deletedSuccessfully || _isPopping) return;

    _flushPendingTableEdits();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _isDeleting = true);

    try {
      final saver = _autoSaver;
      Note? deleted;
      if (saver != null) {
        deleted = await saver.deleteNote(_noteId);
      } else {
        final repo = ref.read(noteRepositoryProvider);
        deleted = await repo.getNoteById(_noteId);
        await repo.deleteNote(_noteId);
      }
      _deletedSuccessfully = true;
      _isPopping = true;
      if (mounted) {
        Navigator.of(context).pop<EditorCloseResult?>(
          deleted != null ? EditorDeletedResult(deleted) : null,
        );
      }
    } catch (_) {
      // BUG-17: Restore editor interaction on delete failure and inform user.
      if (mounted) {
        setState(() => _isDeleting = false);
        final strings = AppStrings.of(context);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.deleteFailed)));
      }
    }
  }

  @override
  void dispose() {
    final registeredId = _registeredActiveNoteId;
    final token = _activeEditorToken;
    if (registeredId != null && token != null) {
      ActiveEditorRegistry.unregister(registeredId, token);
      _registeredActiveNoteId = null;
      _activeEditorToken = null;
    }
    FocusManager.instance.removeListener(_trackCellFocus);
    WidgetsBinding.instance.removeObserver(this);
    _searchDocChangesSub?.cancel();
    _searchController.removeListener(_onSearchStateChanged);
    _searchController.dispose();
    _searchFocusNode.removeListener(_onSearchFocusChanged);
    _searchFocusNode.dispose();
    _pageScrollController.removeListener(_onPageScrolled);
    _titleController.removeListener(_onTitleChanged);
    _quillController.removeListener(_onBodyChanged);
    _autoSaver?.dispose();
    _richTextController?.dispose();
    _history
      ?..removeListener(_onHistoryChanged)
      ..dispose();
    _inkCache.dispose();
    _inkHidden.dispose();
    _titleController.dispose();
    _quillController.dispose();
    _bodyFocusNode.dispose();
    _pageScrollController.dispose();
    _pdfRuns
      ..removeListener(_onPdfRunsChanged)
      ..dispose();
    _editorInternalScrollController.dispose();
    super.dispose();
  }

  String _statusLabel(AppStrings strings) {
    switch (_saveStatus) {
      case SaveStatus.idle:
        return '';
      case SaveStatus.dirty:
        return strings.statusDirty;
      case SaveStatus.draftSaved:
        return _recoveredDraft
            ? strings.statusDraftRecovered
            : strings.statusDraftSaved;
      case SaveStatus.saved:
        return strings.statusSaved;
    }
  }

  Widget _buildStatusPill(BuildContext context, AppStrings strings) {
    final label = _statusLabel(strings);
    if (label.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final isSaved = _saveStatus == SaveStatus.saved;
    final accent = isSaved
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    final icon = switch (_saveStatus) {
      SaveStatus.saved => Icons.check_circle_outline_rounded,
      SaveStatus.draftSaved => Icons.cloud_done_outlined,
      SaveStatus.dirty => Icons.edit_outlined,
      SaveStatus.idle => Icons.circle_outlined,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: accent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Height the page body must reach: below the last PDF page, below the
  /// lowest stroke, and while drawing one more screen of paper below it.
  double _bodyMinHeight(double viewportHeight) {
    var minHeight = _pdfRuns.contentBottom > 0
        ? _pdfRuns.contentBottom + 24
        : 0.0;
    final history = _history;
    final pageWidth = _inkPageWidth;
    if (history != null && pageWidth > 0) {
      final inkBottom = _inkCache.bottomOf(
        history.strokesView,
        history.strokesRevision,
        pageWidth,
      );
      if (inkBottom > 0) minHeight = math.max(minHeight, inkBottom + 48);
      if (_inkMode) {
        final scale = _lastBodyScale ?? 1.0;
        minHeight = math.max(
          minHeight,
          inkBottom + viewportHeight / (scale > 0 ? scale : 1.0),
        );
      }
    }
    return minHeight;
  }

  Widget _buildInkStrokes(InkPlane plane) {
    final history = _history!;
    return ListenableBuilder(
      listenable: history,
      builder: (context, _) => InkStrokesLayer(
        plane: plane,
        cache: _inkCache,
        strokes: history.strokesView,
        revision: history.strokesRevision,
        pageWidth: _inkPageWidth,
        hidden: _inkHidden,
      ),
    );
  }

  Widget _buildInkInput() {
    final history = _history!;
    return InkInputLayer(
      tool: _inkTool,
      settings: ref.watch(inkSettingsProvider),
      pageWidth: _inkPageWidth,
      readStrokes: () => history.strokesView,
      cache: _inkCache,
      hidden: _inkHidden,
      scrollController: _pageScrollController,
      onStrokeFinished: _commitStroke,
      onErase: _eraseStrokes,
      onInkStart: () => _autoSaver?.lockDraftTimer(),
      onInkEnd: () => _autoSaver?.unlockDraftTimer(),
      onStylusSeen: _onStylusSeen,
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final mediaQuery = MediaQuery.of(context);
    final keyboardInset = mediaQuery.viewInsets.bottom;

    if (keyboardInset != _lastKeyboardInset) {
      final growing = keyboardInset > _lastKeyboardInset;
      _lastKeyboardInset = keyboardInset;
      if (growing && _bodyFocusNode.hasPrimaryFocus) {
        _scheduleEnsureCaretVisible();
      }
    }
    // BUG-112: the visible area can also shrink without the keyboard or the
    // page scale changing (e.g. a tablet turned landscape whose page width
    // stays at its maximum). While typing, keep the caret on screen.
    final visibleHeight = mediaQuery.size.height - keyboardInset;
    if (visibleHeight != _lastVisibleHeight) {
      final shrinking = visibleHeight < _lastVisibleHeight;
      _lastVisibleHeight = visibleHeight;
      if (shrinking && _bodyFocusNode.hasPrimaryFocus) {
        _scheduleEnsureCaretVisible();
      }
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBackNavigation();
        }
      },
      child: LayoutBuilder(
        builder: (context, outerConstraints) {
          final totalHeight = outerConstraints.maxHeight.isFinite
              ? outerConstraints.maxHeight
              : mediaQuery.size.height;
          final availableTotalHeight =
              totalHeight - mediaQuery.padding.vertical - keyboardInset;
          final compactChrome = availableTotalHeight < 220;
          final mergeSearchIntoAppBar =
              !_isLoading && _searchController.isOpen && compactChrome;

          return Scaffold(
            appBar: mergeSearchIntoAppBar
                ? AppBar(
                    toolbarHeight: 42,
                    automaticallyImplyLeading: false,
                    titleSpacing: 0,
                    title: EditorSearchBar(
                      key: GlobalObjectKey(_searchController),
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      compact: true,
                    ),
                  )
                : AppBar(
                    toolbarHeight: compactChrome ? 42 : null,
                    titleSpacing: 0,
                    leading: IconButton(
                      tooltip: strings.backTooltip,
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: (_isDeleting || _isCreatingCopy)
                          ? null
                          : _handleBackNavigation,
                    ),
                    title: _buildStatusPill(context, strings),
                    actions: [
                      if (!_isLoading)
                        IconButton(
                          key: const Key('editor_search_button'),
                          tooltip: strings.searchTooltip,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            _searchController.isOpen
                                ? Icons.search_off_rounded
                                : Icons.search_rounded,
                          ),
                          onPressed: (_isDeleting || _isCreatingCopy)
                              ? null
                              : () {
                                  if (_searchController.isOpen) {
                                    _searchController.close();
                                  } else {
                                    _openSearchBar();
                                  }
                                },
                        ),
                      if (!_isLoading && !_hasUnreadableOfficialBody)
                        _insertButton(strings),
                      if (!_isLoading && _history != null)
                        ListenableBuilder(
                          listenable: _history!,
                          builder: (context, _) {
                            final history = _history!;
                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: strings.undo,
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.undo_rounded),
                                  onPressed:
                                      (!_isDeleting &&
                                          !_hasUnreadableOfficialBody &&
                                          (history.canUndo ||
                                              _hasPendingTableEdits))
                                      ? _performUndo
                                      : null,
                                ),
                                IconButton(
                                  tooltip: strings.redo,
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.redo_rounded),
                                  onPressed:
                                      (!_isDeleting &&
                                          !_hasUnreadableOfficialBody &&
                                          history.canRedo)
                                      ? _performRedo
                                      : null,
                                ),
                              ],
                            );
                          },
                        ),
                      if (!_isLoading && widget.noteId != null)
                        _isDeleting
                            ? const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 10),
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                              )
                            : IconButton(
                                tooltip: strings.deleteNoteTooltip,
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: _isCreatingCopy
                                    ? null
                                    : _deleteCurrentNote,
                              ),
                      const SizedBox(width: 4),
                    ],
                  ),
            body: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 680;
                      final textScale = MediaQuery.textScalerOf(
                        context,
                      ).scale(1.0);
                      final titleFontSize =
                          theme.textTheme.headlineSmall?.fontSize ?? 24.0;
                      final layoutKey = (
                        constraints.maxWidth,
                        textScale,
                        titleFontSize,
                      );

                      // BUG-26: Invalidate cached highlight geometry and re-check
                      // active hit visibility when viewport width, TextScaler, or
                      // typography changes.
                      if (_lastHighlightLayoutKey != layoutKey) {
                        _lastHighlightLayoutKey = layoutKey;
                        if (_searchController.isOpen &&
                            _searchController.hasHits) {
                          _invalidateHighlightCache();
                          _cachedHitsVersion = _searchController.hitsVersion;
                          _forceScrollCheckOnLayout = true;
                          _scheduleRecomputeHighlights(scrollToActive: false);
                        }
                      }

                      // BUG-33: Re-check active hit visibility when viewport height
                      // changes (e.g. software keyboard opening over the active
                      // match) without forcing scroll during user page drags.
                      final prevHeight = _lastViewportHeight;
                      if (prevHeight == null ||
                          (constraints.maxHeight - prevHeight).abs() > 0.5) {
                        final heightShrank =
                            prevHeight != null &&
                            constraints.maxHeight < prevHeight - 0.5;
                        _lastViewportHeight = constraints.maxHeight;
                        if (_searchController.isOpen &&
                            _searchController.hasHits) {
                          if (heightShrank && !_bodyFocusNode.hasFocus) {
                            _forceScrollCheckOnLayout = true;
                          }
                          _scheduleRecomputeHighlights(scrollToActive: false);
                        }
                      }

                      // BUG-30: In tight vertical viewports (e.g. landscape with
                      // keyboard open), collapse BottomFormatBar while searching so
                      // EditorSearchBar and note content never overflow and at least
                      // one line of text remains visible.
                      final hideFormatBarForSearch =
                          _searchController.isOpen &&
                          (compactChrome ||
                              constraints.maxHeight < 180 ||
                              (_searchFocusNode.hasFocus &&
                                  constraints.maxHeight < 220));

                      final editorSheet = GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTapUp: (details) =>
                            _handleTapToType(details.globalPosition),
                        child: Container(
                          constraints: BoxConstraints(
                            maxWidth: isWide ? 760 : double.infinity,
                            minHeight:
                                constraints.maxHeight - (isWide ? 32 : 0),
                          ),
                          decoration: isWide
                              ? BoxDecoration(
                                  color: theme.colorScheme.surface,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: theme.colorScheme.outlineVariant,
                                  ),
                                )
                              : BoxDecoration(color: theme.colorScheme.surface),
                          padding: EdgeInsets.fromLTRB(
                            isWide ? 36 : 20,
                            isWide ? 28 : 16,
                            isWide ? 36 : 20,
                            keyboardInset > 0 ? 120 : 64,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_hasUnreadableOfficialBody)
                                Container(
                                  key: const Key('unreadable_note_banner'),
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.errorContainer,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    alignment: WrapAlignment.spaceBetween,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.lock_outline_rounded,
                                            size: 18,
                                            color: theme
                                                .colorScheme
                                                .onErrorContainer,
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              _conflictingDraft != null
                                                  ? strings
                                                        .unreadableNoteWithDraftBanner
                                                  : (_hasExtractablePlainText
                                                        ? strings
                                                              .unreadableNoteBanner
                                                        : strings
                                                              .unreadableNoteNoTextBanner),
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    color: theme
                                                        .colorScheme
                                                        .onErrorContainer,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        children: [
                                          if (_conflictingDraft != null)
                                            TextButton(
                                              key: const Key(
                                                'open_draft_as_copy_button',
                                              ),
                                              onPressed:
                                                  (!_isCreatingCopy &&
                                                      !_isDeleting)
                                                  ? _openConflictingDraftAsCopy
                                                  : null,
                                              child: Text(
                                                strings.openDraftAsCopyAction,
                                              ),
                                            ),
                                          TextButton(
                                            key: const Key(
                                              'recover_unreadable_note_button',
                                            ),
                                            onPressed:
                                                (_hasExtractablePlainText &&
                                                    !_isCreatingCopy &&
                                                    !_isDeleting)
                                                ? _createPlainTextCopy
                                                : null,
                                            child: Text(
                                              strings.recoverPlainTextAction,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              Stack(
                                children: [
                                  TextField(
                                    key: _titleFieldKey,
                                    controller: _titleController,
                                    enabled: !_isDeleting,
                                    readOnly: _hasUnreadableOfficialBody,
                                    textInputAction: TextInputAction.next,
                                    maxLines: null,
                                    style: theme.textTheme.headlineSmall
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.4,
                                          color: theme.colorScheme.onSurface,
                                        ),
                                    decoration: InputDecoration(
                                      hintText: strings.titleHint,
                                      hintStyle: TextStyle(
                                        color: theme.colorScheme.outline,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      border: InputBorder.none,
                                      isCollapsed: true,
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                    ),
                                    onSubmitted: (_) {
                                      _bodyFocusNode.requestFocus();
                                    },
                                  ),
                                  if (_cachedTitleHitRects.isNotEmpty)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          key: const Key(
                                            'title_search_highlight_layer',
                                          ),
                                          painter: SearchHighlightPainter(
                                            hitRects: _cachedTitleHitRects,
                                            activeHitIndex:
                                                _searchController.currentIndex,
                                            brightness: theme.brightness,
                                            version: _highlightPaintVersion,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              Divider(
                                height: 28,
                                color: theme.colorScheme.outlineVariant,
                              ),
                              // PDF pages are a fixed background behind the
                              // body: blank paper is blank
                              // note space and P3 tap-to-type applies.
                              _buildScaledBody(PdfLayoutObserver(
                                onLayout: _schedulePdfRunsMeasure,
                                child: ListenableBuilder(
                                  listenable: Listenable.merge(<Listenable>[
                                    _pdfRuns,
                                    _history!,
                                  ]),
                                  builder: (context, child) => ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: _bodyMinHeight(
                                        constraints.maxHeight,
                                      ),
                                    ),
                                    child: child,
                                  ),
                                  child: Stack(
                                key: _bodyStackKey,
                                children: [
                                  Positioned.fill(
                                    child: PdfRunsBackground(
                                      controller: _pdfRuns,
                                      storage: ref.read(
                                        attachmentStorageProvider,
                                      ),
                                      scrollController: _pageScrollController,
                                      searchHighlightsForPdf:
                                          _pdfSearchHighlightsFor,
                                      activeSearchTextForPdf:
                                          _activePdfSearchTextFor,
                                      searchNavigationEpoch:
                                          _searchController.navigationEpoch,
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: _buildInkStrokes(
                                      InkPlane.underText,
                                    ),
                                  ),
                                  QuillEditor(
                                    controller: _quillController,
                                    focusNode: _bodyFocusNode,
                                    scrollController:
                                        _editorInternalScrollController,
                                    config: QuillEditorConfig(
                                      editorKey: _editorKey,
                                      onSingleLongTapStart: (_, _) {
                                        // An empty note has no word to select.
                                        // Get focus before Quill opens its menu
                                        // on release, without selecting a word.
                                        if (!_hasUnreadableOfficialBody &&
                                            _quillController.document.isEmpty()) {
                                          _bodyFocusNode.requestFocus();
                                          return true;
                                        }
                                        return false;
                                      },
                                      showCursor: !_cellFocused,
                                      scrollable: false,
                                      placeholder: strings.bodyHint,
                                      padding: const EdgeInsets.only(
                                        bottom: 160,
                                      ),
                                      customStyles: buildChalfEditorStyles(
                                        theme,
                                      ),
                                      contentInsertionConfiguration:
                                          _hasUnreadableOfficialBody
                                          ? null
                                          : ContentInsertionConfiguration(
                                              onContentInserted:
                                                  _handleKeyboardInsertedContent,
                                              allowedMimeTypes: const <String>[
                                                'image/png',
                                                'image/jpeg',
                                                'image/jpg',
                                                'image/webp',
                                                'image/gif',
                                                'image/heic',
                                                'image/heif',
                                              ],
                                            ),
                                      contextMenuBuilder:
                                          (menuContext, rawEditorState) =>
                                              _EditorContextMenu(
                                                rawEditorState: rawEditorState,
                                                clipboardService: ref.read(
                                                  systemClipboardServiceProvider,
                                                ),
                                              ),
                                      embedBuilders: <EmbedBuilder>[
                                        NoteImageEmbedBuilder(
                                          onUpdate: _updateEmbed,
                                          storage: ref.read(
                                            attachmentStorageProvider,
                                          ),
                                          onCopy: _copyMedia,
                                          onDeleteEmbed: _handleDeleteEmbedAt,
                                        ),
                                        NoteAudioEmbedBuilder(
                                          storage: ref.read(
                                            attachmentStorageProvider,
                                          ),
                                          playerFactory: ref.read(
                                            audioPlayerFactoryProvider,
                                          ),
                                          onCopy: _copyMedia,
                                          onDeleteEmbed: _handleDeleteEmbedAt,
                                        ),
                                        const NoteGapEmbedBuilder(),
                                        NotePdfEmbedBuilder(
                                          runsController: _pdfRuns,
                                        ),
                                        NoteTableEmbedBuilder(
                                          onUpdateTable: (offset, table) =>
                                              _updateEmbed(
                                                offset,
                                                table.toBlockEmbed(),
                                              ),
                                          onDeleteEmbed: _handleDeleteEmbedAt,
                                          flushCallbacks: _tableFlushCallbacks,
                                          shouldAutoFocusOffset: (offset) =>
                                              _pendingFocusTableOffset ==
                                              offset,
                                          onAutoFocusConsumed: () {
                                            _pendingFocusTableOffset = null;
                                          },
                                          onActiveCellChanged:
                                              (cellCtrl, onMutated) {
                                                _richTextController
                                                    ?.setActiveController(
                                                      cellCtrl,
                                                      onMutated: onMutated,
                                                    );
                                              },
                                          onPendingEditsChanged:
                                              _onPendingTableEditsChanged,
                                          searchHighlightsForTable:
                                              _tableSearchHighlightsFor,
                                          activeSearchCellForTable:
                                              _activeSearchCellFor,
                                          searchNavigationEpoch:
                                              _searchController.navigationEpoch,
                                        ),
                                      ],
                                      onTapUp: (details, _) => _handleTapToType(
                                        details.globalPosition,
                                      ),
                                      customShortcuts:
                                          const <ShortcutActivator, Intent>{
                                            SingleActivator(
                                              LogicalKeyboardKey.keyF,
                                              control: true,
                                            ): _OpenSearchIntent(),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyF,
                                              meta: true,
                                            ): _OpenSearchIntent(),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyZ,
                                              control: true,
                                              shift: true,
                                            ): RedoTextIntent(
                                              SelectionChangedCause.keyboard,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyZ,
                                              meta: true,
                                              shift: true,
                                            ): RedoTextIntent(
                                              SelectionChangedCause.keyboard,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyB,
                                              control: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.bold,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyB,
                                              meta: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.bold,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyI,
                                              control: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.italic,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyI,
                                              meta: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.italic,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyU,
                                              control: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.underline,
                                            ),
                                            SingleActivator(
                                              LogicalKeyboardKey.keyU,
                                              meta: true,
                                            ): _ToggleFormatIntent(
                                              Attribute.underline,
                                            ),
                                          },
                                      customActions: <Type, Action<Intent>>{
                                        _OpenSearchIntent:
                                            CallbackAction<_OpenSearchIntent>(
                                              onInvoke: (_) {
                                                _openSearchBar();
                                                return null;
                                              },
                                            ),
                                        UndoTextIntent:
                                            CallbackAction<UndoTextIntent>(
                                              onInvoke: (_) {
                                                _performUndo();
                                                return null;
                                              },
                                            ),
                                        RedoTextIntent:
                                            CallbackAction<RedoTextIntent>(
                                              onInvoke: (_) {
                                                _performRedo();
                                                return null;
                                              },
                                            ),
                                        _ToggleFormatIntent:
                                            CallbackAction<_ToggleFormatIntent>(
                                              onInvoke: (intent) {
                                                final rich =
                                                    _richTextController;
                                                if (rich == null) return null;
                                                if (intent.attribute ==
                                                    Attribute.bold) {
                                                  rich.toggleBold();
                                                } else if (intent.attribute ==
                                                    Attribute.italic) {
                                                  rich.toggleItalic();
                                                } else if (intent.attribute ==
                                                    Attribute.underline) {
                                                  rich.toggleUnderline();
                                                } else if (intent.attribute ==
                                                    Attribute.strikeThrough) {
                                                  rich.toggleStrikeThrough();
                                                }
                                                return null;
                                              },
                                            ),
                                      },
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: _buildInkStrokes(
                                      InkPlane.overText,
                                    ),
                                  ),
                                  if (_cachedBodyHitRects.isNotEmpty)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          key: const Key(
                                            'body_search_highlight_layer',
                                          ),
                                          painter: SearchHighlightPainter(
                                            hitRects: _cachedBodyHitRects,
                                            activeHitIndex:
                                                _searchController.currentIndex,
                                            brightness: theme.brightness,
                                            version: _highlightPaintVersion,
                                            visibleLocalYRange:
                                                _visibleBodyLocalYRange,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Positioned.fill(
                                    child: PdfRunsActionsLayer(
                                      controller: _pdfRuns,
                                    ),
                                  ),
                                  if (_inkMode)
                                    Positioned.fill(
                                      child: _buildInkInput(),
                                    ),
                                ],
                              ),
                                ),
                              )),
                            ],
                          ),
                        ),
                      );

                      return Shortcuts(
                        shortcuts: const <ShortcutActivator, Intent>{
                          SingleActivator(
                            LogicalKeyboardKey.keyF,
                            control: true,
                          ): _OpenSearchIntent(),
                          SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                              _OpenSearchIntent(),
                        },
                        child: Actions(
                          actions: <Type, Action<Intent>>{
                            _OpenSearchIntent:
                                CallbackAction<_OpenSearchIntent>(
                                  onInvoke: (_) {
                                    _openSearchBar();
                                    return null;
                                  },
                                ),
                          },
                          child: AbsorbPointer(
                            absorbing: _isDeleting,
                            child: Column(
                              children: [
                                if (!_hasUnreadableOfficialBody &&
                                    !compactChrome)
                                  InkToolbar(
                                    tool: _inkTool,
                                    onToolChanged: _setInkTool,
                                    onEraseAll: _eraseAllStrokes,
                                    hasStrokes: _noteHasInk,
                                    pageWidth: _inkPageWidth > 0
                                        ? _inkPageWidth
                                        : constraints.maxWidth,
                                  ),
                                if (_searchController.isOpen &&
                                    !mergeSearchIntoAppBar)
                                  EditorSearchBar(
                                    key: GlobalObjectKey(_searchController),
                                    controller: _searchController,
                                    focusNode: _searchFocusNode,
                                  ),
                                Expanded(
                                  key: _viewportKey,
                                  child: SingleChildScrollView(
                                    controller: _pageScrollController,
                                    padding: isWide
                                        ? const EdgeInsets.symmetric(
                                            horizontal: 24,
                                            vertical: 16,
                                          )
                                        : EdgeInsets.zero,
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: MediaGestureBoundary(
                                        child: editorSheet,
                                      ),
                                    ),
                                  ),
                                ),
                                if (_richTextController != null &&
                                    !_inkMode &&
                                    !hideFormatBarForSearch &&
                                    !_hasUnreadableOfficialBody)
                                  BottomFormatBar(
                                    key: _formatBarKey,
                                    controller: _richTextController!,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          );
        },
      ),
    );
  }
}

/// Refreshes the Paste action for text and image-only clipboard entries.
class _EditorContextMenu extends StatefulWidget {
  const _EditorContextMenu({
    required this.rawEditorState,
    required this.clipboardService,
  });

  final QuillRawEditorState rawEditorState;
  final SystemClipboardService clipboardService;

  @override
  State<_EditorContextMenu> createState() => _EditorContextMenuState();
}

class _EditorContextMenuState extends State<_EditorContextMenu> {
  bool _canPaste = false;

  @override
  void initState() {
    super.initState();
    _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    if (!widget.rawEditorState.pasteEnabled) return;
    // On a newly opened note the first toolbar build can precede Quill's
    // clipboard status update. Refresh this overlay when the result arrives.
    final available = await Clipboard.hasStrings() ||
        await widget.clipboardService.hasClipboardImage();
    if (mounted && available != _canPaste) {
      setState(() => _canPaste = available);
    }
  }

  @override
  Widget build(BuildContext context) {
    final raw = widget.rawEditorState;
    final items = List<ContextMenuButtonItem>.of(raw.contextMenuButtonItems);
    final hasPaste = items.any(
      (item) => item.type == ContextMenuButtonType.paste,
    );
    if (!hasPaste && _canPaste && raw.pasteEnabled) {
      final pasteItem = ContextMenuButtonItem(
        type: ContextMenuButtonType.paste,
        onPressed: () {
          raw.hideToolbar();
          raw.pasteText(SelectionChangedCause.toolbar);
        },
      );
      final copyIndex = items.indexWhere(
        (item) => item.type == ContextMenuButtonType.copy,
      );
      if (copyIndex >= 0) {
        items.insert(copyIndex + 1, pasteItem);
      } else {
        items.insert(0, pasteItem);
      }
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: raw.contextMenuAnchors,
      buttonItems: items,
    );
  }
}
