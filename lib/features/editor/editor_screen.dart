import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../app/l10n.dart';
import '../../data/note_json_codec.dart';
import '../../data/providers.dart';
import '../../domain/note.dart';
import '../../domain/stroke.dart';
import 'editor_auto_saver.dart';

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({super.key, this.noteId});

  /// Null means creating a brand-new note (not persisted until non-empty).
  final String? noteId;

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
  final GlobalKey _viewportKey = GlobalKey();

  late String _noteId;
  late DateTime _createdAt;
  List<Stroke> _strokes = const <Stroke>[];
  double _pageWidth = kDefaultPageWidth;

  EditorAutoSaver? _autoSaver;
  SaveStatus _saveStatus = SaveStatus.idle;
  bool _isLoading = true;
  bool _isHydrating = false;
  bool _recoveredDraft = false;
  bool _isPopping = false;
  bool _deletedExplicitly = false;
  double _lastKeyboardInset = 0;
  bool _pendingScrollToCaret = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _quillController = QuillController.basic();
    _loadInitialNote();
  }

  Future<void> _loadInitialNote() async {
    final repo = ref.read(noteRepositoryProvider);
    final now = DateTime.now();

    Note? existing;
    if (widget.noteId != null) {
      existing = await repo.getNoteById(widget.noteId!);
    }

    _isHydrating = true;
    final previousController = _quillController;
    try {
      if (existing != null) {
        _noteId = existing.id;
        _createdAt = existing.createdAt;
        _pageWidth = existing.pageWidth;

        final draft = NoteJsonCodec.tryDecodeDraft(existing.draftJson);
        if (draft != null) {
          _recoveredDraft = true;
          _titleController.text = draft.title;
          _strokes = draft.strokes;
          _pageWidth = draft.pageWidth;
          _quillController = _controllerFromDeltaJson(draft.bodyDeltaJson);
        } else {
          _titleController.text = existing.title;
          _strokes = existing.strokes;
          _quillController = _controllerFromDeltaJson(existing.bodyDeltaJson);
        }
      } else {
        _noteId = widget.noteId ?? const Uuid().v4();
        _createdAt = now;
        _titleController.text = '';
        _strokes = const <Stroke>[];
        _quillController = QuillController.basic();
      }
      _lastBodyDeltaJson = jsonEncode(
        _quillController.document.toDelta().toJson(),
      );
    } finally {
      _isHydrating = false;
      previousController.dispose();
    }

    _autoSaver = EditorAutoSaver(
      repository: repo,
      buildSnapshot: _buildNoteSnapshot,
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

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  QuillController _controllerFromDeltaJson(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is List && decoded.isNotEmpty) {
        final doc = Document.fromJson(decoded);
        return QuillController(
          document: doc,
          selection: const TextSelection.collapsed(offset: 0),
        );
      }
    } catch (_) {
      // Fallback to empty document if corrupted.
    }
    return QuillController.basic();
  }

  Note _buildNoteSnapshot(DateTime now) {
    final deltaJson = jsonEncode(_quillController.document.toDelta().toJson());
    final plain = _quillController.document.toPlainText();
    return Note(
      id: _noteId,
      title: _titleController.text,
      bodyDeltaJson: deltaJson,
      strokes: _strokes,
      pageWidth: _pageWidth,
      plainFolded: NoteJsonCodec.foldPlainText(_titleController.text, plain),
      createdAt: _createdAt,
      updatedAt: now,
    );
  }

  void _onTitleChanged() {
    if (_isHydrating) return;
    _autoSaver?.markDirty();
  }

  String _lastBodyDeltaJson = '';
  void _onBodyChanged() {
    if (_isHydrating) return;
    if (_bodyFocusNode.hasFocus) {
      _scheduleEnsureCaretVisible();
    }
    final currentJson = jsonEncode(
      _quillController.document.toDelta().toJson(),
    );
    if (currentJson != _lastBodyDeltaJson) {
      _lastBodyDeltaJson = currentJson;
      _autoSaver?.markDirty();
    }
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
    if (state == AppLifecycleState.paused && !_deletedExplicitly) {
      _autoSaver?.saveOfficial();
    }
  }

  Future<void> _handleBackNavigation() async {
    if (_isPopping) return;
    _isPopping = true;
    if (!_deletedExplicitly) {
      await _autoSaver?.saveOfficial();
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _deleteCurrentNote() async {
    final repo = ref.read(noteRepositoryProvider);
    _deletedExplicitly = true;
    _autoSaver?.cancelTimer();
    await repo.deleteNote(_noteId);
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _titleController.removeListener(_onTitleChanged);
    _quillController.removeListener(_onBodyChanged);
    _autoSaver?.dispose();
    _titleController.dispose();
    _quillController.dispose();
    _bodyFocusNode.dispose();
    _pageScrollController.dispose();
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

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    if (keyboardInset != _lastKeyboardInset) {
      final growing = keyboardInset > _lastKeyboardInset;
      _lastKeyboardInset = keyboardInset;
      if (growing && _bodyFocusNode.hasFocus) {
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
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: strings.backTooltip,
            icon: const Icon(Icons.arrow_back),
            onPressed: _handleBackNavigation,
          ),
          title: Text(
            _statusLabel(strings),
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          actions: [
            if (widget.noteId != null)
              IconButton(
                tooltip: strings.deleteNoteTooltip,
                icon: const Icon(Icons.delete_outline),
                onPressed: _deleteCurrentNote,
              ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Expanded(
                    key: _viewportKey,
                    child: SingleChildScrollView(
                      controller: _pageScrollController,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        8,
                        20,
                        keyboardInset > 0 ? 120 : 64,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _titleController,
                            textInputAction: TextInputAction.next,
                            maxLines: null,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                            decoration: InputDecoration(
                              hintText: strings.titleHint,
                              border: InputBorder.none,
                              isCollapsed: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 8,
                              ),
                            ),
                            onSubmitted: (_) {
                              _bodyFocusNode.requestFocus();
                            },
                          ),
                          const Divider(height: 20),
                          QuillEditor(
                            controller: _quillController,
                            focusNode: _bodyFocusNode,
                            scrollController: _editorInternalScrollController,
                            config: QuillEditorConfig(
                              editorKey: _editorKey,
                              scrollable: false,
                              placeholder: strings.bodyHint,
                              padding: const EdgeInsets.only(bottom: 160),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
