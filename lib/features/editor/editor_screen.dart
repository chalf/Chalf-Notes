import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../app/l10n.dart';
import '../../data/note_json_codec.dart';
import '../../data/providers.dart';
import '../../domain/note.dart';
import '../../domain/stroke.dart';
import 'editor_auto_saver.dart';
import 'history/unified_history.dart';
import 'text/presets.dart';
import 'text/rich_text_controller.dart';
import 'text/tap_to_type.dart';
import 'toolbar_bottom/bottom_format_bar.dart';

class _ToggleFormatIntent extends Intent {
  const _ToggleFormatIntent(this.attribute);

  final Attribute<bool?> attribute;
}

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
  final _formatBarKey = GlobalKey<BottomFormatBarState>();
  final GlobalKey _viewportKey = GlobalKey();

  late String _noteId;
  late DateTime _createdAt;
  List<Stroke> _strokes = const <Stroke>[];
  double _pageWidth = kDefaultPageWidth;

  EditorAutoSaver? _autoSaver;
  UnifiedHistory? _history;
  RichTextController? _richTextController;
  SaveStatus _saveStatus = SaveStatus.idle;
  bool _isLoading = true;
  bool _isHydrating = false;
  bool _recoveredDraft = false;
  bool _isPopping = false;
  bool _isDeleting = false;
  bool _deletedSuccessfully = false;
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
      if (!mounted) return;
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
      _lastTitle = _titleController.text;
    } finally {
      _isHydrating = false;
      previousController.dispose();
    }

    _history = UnifiedHistory(
      quillController: _quillController,
      initialStrokes: _strokes,
      onDocumentMutated: _onDocumentMutated,
    );
    _richTextController = RichTextController(
      quillController: _quillController,
      history: _history!,
    );

    _autoSaver = EditorAutoSaver(
      repository: repo,
      isNewNote: existing == null,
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

  String _lastTitle = '';
  void _onTitleChanged() {
    if (_isHydrating || _lastTitle == _titleController.text) return;
    _lastTitle = _titleController.text;
    _autoSaver?.markDirty();
  }

  void _onDocumentMutated() {
    if (_isHydrating) return;
    _autoSaver?.markDirty();
  }

  void _onBodyChanged() {
    if (_isHydrating) return;
    if (_bodyFocusNode.hasFocus) {
      _scheduleEnsureCaretVisible();
    }
  }

  bool _handleTapToType(Offset globalPosition) {
    if (_isDeleting || _deletedSuccessfully || _history == null) return false;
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
        !_deletedSuccessfully) {
      _autoSaver?.saveOfficial();
    }
  }

  Future<void> _handleBackNavigation() async {
    if (_formatBarKey.currentState?.closePopup() ?? false) return;
    // Block both AppBar Back and system Back while deletion is in flight so
    // the editor stays alive until delete finishes and returns the Undo Note
    // (BUG-18).
    if (_isDeleting || _deletedSuccessfully || _isPopping) return;
    _isPopping = true;
    final saver = _autoSaver;
    if (saver != null) {
      do {
        if (!await saver.saveOfficial()) break;
      } while (mounted && saver.isDirty);
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _deleteCurrentNote() async {
    if (_formatBarKey.currentState?.closePopup() ?? false) return;
    if (_isDeleting || _deletedSuccessfully || _isPopping) return;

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
        Navigator.of(context).pop<Note?>(deleted);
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
    WidgetsBinding.instance.removeObserver(this);
    _titleController.removeListener(_onTitleChanged);
    _quillController.removeListener(_onBodyChanged);
    _autoSaver?.dispose();
    _richTextController?.dispose();
    _history?.dispose();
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
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _isDeleting ? null : _handleBackNavigation,
          ),
          title: _buildStatusPill(context, strings),
          actions: [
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
                        icon: const Icon(Icons.undo_rounded),
                        onPressed: (!_isDeleting && history.canUndo)
                            ? history.undo
                            : null,
                      ),
                      IconButton(
                        tooltip: strings.redo,
                        icon: const Icon(Icons.redo_rounded),
                        onPressed: (!_isDeleting && history.canRedo)
                            ? history.redo
                            : null,
                      ),
                    ],
                  );
                },
              ),
            if (!_isLoading && widget.noteId != null)
              _isDeleting
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                    )
                  : IconButton(
                      tooltip: strings.deleteNoteTooltip,
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: _deleteCurrentNote,
                    ),
            const SizedBox(width: 8),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 680;
                  final editorSheet = GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTapUp: (details) =>
                        _handleTapToType(details.globalPosition),
                    child: Container(
                      constraints: BoxConstraints(
                        maxWidth: isWide ? 760 : double.infinity,
                        minHeight: constraints.maxHeight - (isWide ? 32 : 0),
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
                        TextField(
                          controller: _titleController,
                          enabled: !_isDeleting,
                          textInputAction: TextInputAction.next,
                          maxLines: null,
                          style: theme.textTheme.headlineSmall?.copyWith(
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
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 8,
                            ),
                          ),
                          onSubmitted: (_) {
                            _bodyFocusNode.requestFocus();
                          },
                        ),
                        Divider(
                          height: 28,
                          color: theme.colorScheme.outlineVariant,
                        ),
                        QuillEditor(
                          controller: _quillController,
                          focusNode: _bodyFocusNode,
                          scrollController: _editorInternalScrollController,
                          config: QuillEditorConfig(
                            editorKey: _editorKey,
                            scrollable: false,
                            placeholder: strings.bodyHint,
                            padding: const EdgeInsets.only(bottom: 160),
                            customStyles: buildChalfEditorStyles(theme),
                            onTapUp: (details, _) =>
                                _handleTapToType(details.globalPosition),
                            customShortcuts: const <ShortcutActivator, Intent>{
                              SingleActivator(
                                LogicalKeyboardKey.keyZ,
                                control: true,
                                shift: true,
                              ): RedoTextIntent(SelectionChangedCause.keyboard),
                              SingleActivator(
                                LogicalKeyboardKey.keyZ,
                                meta: true,
                                shift: true,
                              ): RedoTextIntent(SelectionChangedCause.keyboard),
                              SingleActivator(
                                LogicalKeyboardKey.keyB,
                                control: true,
                              ): _ToggleFormatIntent(Attribute.bold),
                              SingleActivator(
                                LogicalKeyboardKey.keyB,
                                meta: true,
                              ): _ToggleFormatIntent(Attribute.bold),
                              SingleActivator(
                                LogicalKeyboardKey.keyI,
                                control: true,
                              ): _ToggleFormatIntent(Attribute.italic),
                              SingleActivator(
                                LogicalKeyboardKey.keyI,
                                meta: true,
                              ): _ToggleFormatIntent(Attribute.italic),
                              SingleActivator(
                                LogicalKeyboardKey.keyU,
                                control: true,
                              ): _ToggleFormatIntent(Attribute.underline),
                              SingleActivator(
                                LogicalKeyboardKey.keyU,
                                meta: true,
                              ): _ToggleFormatIntent(Attribute.underline),
                            },
                            customActions: <Type, Action<Intent>>{
                              UndoTextIntent: CallbackAction<UndoTextIntent>(
                                onInvoke: (_) {
                                  _history?.undo();
                                  return null;
                                },
                              ),
                              RedoTextIntent: CallbackAction<RedoTextIntent>(
                                onInvoke: (_) {
                                  _history?.redo();
                                  return null;
                                },
                              ),
                              _ToggleFormatIntent:
                                  CallbackAction<_ToggleFormatIntent>(
                                    onInvoke: (intent) {
                                      final rich = _richTextController;
                                      if (rich == null) return null;
                                      if (intent.attribute == Attribute.bold) {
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
                      ],
                    ),
                  ),
                );

                  return AbsorbPointer(
                    absorbing: _isDeleting,
                    child: Column(
                      children: [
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
                              child: editorSheet,
                            ),
                          ),
                        ),
                        if (_richTextController != null)
                          BottomFormatBar(
                            key: _formatBarKey,
                            controller: _richTextController!,
                          ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}
