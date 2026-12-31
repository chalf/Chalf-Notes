// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:uuid/uuid.dart';

import '../../app/l10n.dart';
import '../../data/attachment_storage.dart';
import '../../data/note_json_codec.dart';
import '../../data/providers.dart';
import '../../domain/embeds.dart';
import '../../domain/note.dart';
import '../../domain/stroke.dart';
import '../editor/active_editor_registry.dart';
import '../editor/editor_navigator.dart';
import '../editor/media/pdf_metadata_service.dart';
import 'external_pdf_service.dart';

class _ActiveReaderSession {
  const _ActiveReaderSession({
    required this.token,
    required this.route,
    required this.filePath,
    required this.title,
    required this.sourceKey,
    required this.isExternalTemp,
    required this.showSaveToNoteAction,
    required this.getCurrentPage,
    required this.dismissOwnedPopups,
  });

  final Object token;
  final Route<dynamic> route;
  final String filePath;
  final String title;
  final String? sourceKey;
  final bool isExternalTemp;
  final bool showSaveToNoteAction;
  final int Function() getCurrentPage;
  final VoidCallback dismissOwnedPopups;
}

/// Tracks all open [PdfReaderScreen] sessions by canonical file path and
/// stable source identity (`sourceKey`) so re-opening the same external PDF
/// brings the existing reader to the front while preserving reading position,
/// and staged temp files are cleaned up only after the last reader closes and
/// any in-flight save finishes (BUG-80).
class ActivePdfReaderRegistry {
  ActivePdfReaderRegistry._();

  static final Map<String, int> _openPathCounts = <String, int>{};
  static final Map<String, int> _openSourceKeyCounts = <String, int>{};
  static final Map<String, int> _tempUseCounts = <String, int>{};
  static final Map<String, _ExternalTempCleanup> _pendingCleanups =
      <String, _ExternalTempCleanup>{};
  static final Map<String, GlobalKey> _sessionKeys = <String, GlobalKey>{};
  static final Map<String, ValueNotifier<bool>> _savingNotifiers =
      <String, ValueNotifier<bool>>{};
  static final List<_ActiveReaderSession> _sessions = <_ActiveReaderSession>[];

  static String _sessionId(String filePath, String? sourceKey) {
    if (sourceKey != null && sourceKey.isNotEmpty) {
      return 'src:$sourceKey';
    }
    return 'path:${p.canonicalize(filePath)}';
  }

  /// Returns a stable [GlobalKey] for this PDF session so moving an existing
  /// reader to the front reparents the live State + PdfViewerController without
  /// reloading PDFium or losing reading/search/night-mode state (BUG-86).
  static GlobalKey obtainSessionKey(String filePath, {String? sourceKey}) {
    final id = _sessionId(filePath, sourceKey);
    return _sessionKeys.putIfAbsent(id, GlobalKey.new);
  }

  /// Shared save-in-progress notifier per session so Save & Insert actions stay
  /// locked across route switches until an in-flight save completes (BUG-85).
  static ValueNotifier<bool> savingNotifierFor(
    String filePath, {
    String? sourceKey,
  }) {
    final id = _sessionId(filePath, sourceKey);
    return _savingNotifiers.putIfAbsent(id, () => ValueNotifier<bool>(false));
  }

  static bool isSaving(String filePath, {String? sourceKey}) {
    final id = _sessionId(filePath, sourceKey);
    return _savingNotifiers[id]?.value ?? false;
  }

  static bool tryBeginSave(String filePath, {String? sourceKey}) {
    final notifier = savingNotifierFor(filePath, sourceKey: sourceKey);
    if (notifier.value) return false;
    notifier.value = true;
    return true;
  }

  static void endSave(String filePath, {String? sourceKey}) {
    final id = _sessionId(filePath, sourceKey);
    final notifier = _savingNotifiers[id];
    if (notifier != null) {
      notifier.value = false;
      if (!isOpen(filePath, sourceKey: sourceKey)) {
        _savingNotifiers.remove(id);
      }
    }
  }

  static bool isPathOpen(String filePath) {
    final canon = p.canonicalize(filePath);
    return (_openPathCounts[canon] ?? 0) > 0;
  }

  static bool isOpen(String filePath, {String? sourceKey}) {
    if (isPathOpen(filePath)) return true;
    if (sourceKey != null && sourceKey.isNotEmpty) {
      return (_openSourceKeyCounts[sourceKey] ?? 0) > 0;
    }
    return false;
  }

  static void attachSession({
    required Object token,
    required Route<dynamic> route,
    required String filePath,
    required String title,
    required String? sourceKey,
    required bool isExternalTemp,
    required bool showSaveToNoteAction,
    required int Function() getCurrentPage,
    required VoidCallback dismissOwnedPopups,
  }) {
    _sessions.removeWhere((s) => identical(s.token, token));
    _sessions.add(
      _ActiveReaderSession(
        token: token,
        route: route,
        filePath: filePath,
        title: title,
        sourceKey: sourceKey,
        isExternalTemp: isExternalTemp,
        showSaveToNoteAction: showSaveToNoteAction,
        getCurrentPage: getCurrentPage,
        dismissOwnedPopups: dismissOwnedPopups,
      ),
    );
  }

  static void detachSession(Object token) {
    _sessions.removeWhere((s) => identical(s.token, token));
  }

  /// Brings an already-open reader matching [sourceKey] or [filePath] to the
  /// front of [navigator] without closing other open readers and while
  /// preserving its current page position.
  static bool bringToFront(
    NavigatorState navigator, {
    String? sourceKey,
    String? filePath,
  }) {
    _ActiveReaderSession? match;
    final canonPath = (filePath != null && filePath.isNotEmpty)
        ? p.canonicalize(filePath)
        : null;
    for (var i = _sessions.length - 1; i >= 0; i--) {
      final s = _sessions[i];
      if (sourceKey != null &&
          sourceKey.isNotEmpty &&
          s.sourceKey == sourceKey) {
        match = s;
        break;
      }
      if (canonPath != null && p.canonicalize(s.filePath) == canonPath) {
        match = s;
        break;
      }
    }
    if (match == null) return false;
    if (match.route.isCurrent || !match.route.isActive) return true;

    final savedPage = match.getCurrentPage();
    final target = match;
    // BUG-89: Dismiss any sheet or dialog owned by this reader session before
    // moving its route so no orphaned modal outlives the reader.
    target.dismissOwnedPopups();
    final sessionKey = obtainSessionKey(
      target.filePath,
      sourceKey: target.sourceKey,
    );
    if (target.isExternalTemp) {
      // Hold an extra lease across route removal -> push so the temp file is
      // never deleted while moving the reader to the front.
      beginExternalTempUse(target.filePath);
    }
    navigator.removeRoute(target.route);
    navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PdfReaderScreen(
          key: sessionKey,
          filePath: target.filePath,
          title: target.title,
          initialPage: savedPage,
          sourceKey: target.sourceKey,
          isExternalTemp: target.isExternalTemp,
          showSaveToNoteAction: target.showSaveToNoteAction,
        ),
      ),
    );
    if (target.isExternalTemp) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        endExternalTempUse(target.filePath);
      });
    }
    return true;
  }

  static void markOpen(
    String filePath, {
    String? sourceKey,
    bool isExternalTemp = false,
    ExternalPdfService? externalPdfService,
  }) {
    final canon = p.canonicalize(filePath);
    _openPathCounts[canon] = (_openPathCounts[canon] ?? 0) + 1;
    if (sourceKey != null && sourceKey.isNotEmpty) {
      _openSourceKeyCounts[sourceKey] =
          (_openSourceKeyCounts[sourceKey] ?? 0) + 1;
    }
    if (isExternalTemp) {
      _tempUseCounts[canon] = (_tempUseCounts[canon] ?? 0) + 1;
      _pendingCleanups[canon] = _ExternalTempCleanup(
        filePath: filePath,
        sourceKey: sourceKey,
        service: externalPdfService,
      );
    }
  }

  static void beginExternalTempUse(String filePath) {
    final canon = p.canonicalize(filePath);
    if (!_pendingCleanups.containsKey(canon)) return;
    _tempUseCounts[canon] = (_tempUseCounts[canon] ?? 0) + 1;
  }

  static void endExternalTempUse(String filePath) {
    final canon = p.canonicalize(filePath);
    final current = _tempUseCounts[canon];
    if (current == null) return;
    if (current <= 1) {
      _tempUseCounts.remove(canon);
      final cleanup = _pendingCleanups.remove(canon);
      if (cleanup != null) {
        unawaited(_performTempCleanup(cleanup));
      }
    } else {
      _tempUseCounts[canon] = current - 1;
    }
  }

  static void markClosed(
    String filePath, {
    String? sourceKey,
    bool isExternalTemp = false,
  }) {
    final canon = p.canonicalize(filePath);
    final pathCount = _openPathCounts[canon] ?? 0;
    if (pathCount <= 1) {
      _openPathCounts.remove(canon);
    } else {
      _openPathCounts[canon] = pathCount - 1;
    }
    if (sourceKey != null && sourceKey.isNotEmpty) {
      final keyCount = _openSourceKeyCounts[sourceKey] ?? 0;
      if (keyCount <= 1) {
        _openSourceKeyCounts.remove(sourceKey);
      } else {
        _openSourceKeyCounts[sourceKey] = keyCount - 1;
      }
    }
    if (isExternalTemp) {
      endExternalTempUse(filePath);
    }
    if (!isOpen(filePath, sourceKey: sourceKey)) {
      final id = _sessionId(filePath, sourceKey);
      _sessionKeys.remove(id);
      final notifier = _savingNotifiers[id];
      if (notifier != null && !notifier.value) {
        _savingNotifiers.remove(id);
      }
    }
  }

  static Future<void> _performTempCleanup(_ExternalTempCleanup cleanup) async {
    try {
      await cleanup.service?.releaseExternalPdf(
        sourceKey: cleanup.sourceKey,
        path: cleanup.filePath,
      );
    } catch (_) {}
    try {
      final file = File(cleanup.filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTest() {
    _openPathCounts.clear();
    _openSourceKeyCounts.clear();
    _tempUseCounts.clear();
    _pendingCleanups.clear();
    _sessionKeys.clear();
    _savingNotifiers.clear();
    _sessions.clear();
  }
}

class _ExternalTempCleanup {
  const _ExternalTempCleanup({
    required this.filePath,
    this.sourceKey,
    this.service,
  });

  final String filePath;
  final String? sourceKey;
  final ExternalPdfService? service;
}

/// Optional test override to render a lightweight stub viewer in VM widget
/// tests where native PDFium binaries are unavailable.
typedef PdfReaderViewerBuilder =
    Widget Function(
      BuildContext context,
      PdfViewerController controller,
      PdfTextSearcher? searcher,
      ValueChanged<int> onPageChanged,
      ValueChanged<int> onDocumentLoaded,
    );

/// Provider override used by VM widget tests exercising [ChalfNotesApp]
/// external-PDF navigation without native PDFium binaries.
@visibleForTesting
final pdfReaderViewerBuilderProvider = Provider<PdfReaderViewerBuilder?>(
  (ref) => null,
);

/// Integrated high-performance PDF reader backed by PDFium (`pdfrx`) with
/// lazy viewport/tile rendering, text selection, async text search, password
/// prompt, jump-to-page, night-reading filter, and external "Save as note" /
/// "Insert into existing note".
class PdfReaderScreen extends ConsumerStatefulWidget {
  const PdfReaderScreen({
    super.key,
    required this.filePath,
    required this.title,
    this.initialPage = 1,
    this.sourceKey,
    this.isExternalTemp = false,
    this.showSaveToNoteAction = false,
    this.onPageChanged,
    this.onDocumentLoaded,
    @visibleForTesting this.viewerBuilder,
  });

  final String filePath;
  final String title;
  final int initialPage;
  final String? sourceKey;
  final bool isExternalTemp;
  final bool showSaveToNoteAction;
  final ValueChanged<int>? onPageChanged;
  final ValueChanged<int>? onDocumentLoaded;

  @visibleForTesting
  final PdfReaderViewerBuilder? viewerBuilder;

  @override
  ConsumerState<PdfReaderScreen> createState() => _PdfReaderScreenState();
}

class _PdfReaderScreenState extends ConsumerState<PdfReaderScreen> {
  final PdfViewerController _controller = PdfViewerController();
  final Object _sessionToken = Object();
  final Set<Route<dynamic>> _ownedPopupRoutes = <Route<dynamic>>{};
  Route<dynamic>? _activePasswordRoute;
  bool _passwordDismissedBySessionSwitch = false;
  bool _needsPassword = false;
  int _viewerReloadNonce = 0;
  PdfTextSearcher? _textSearcher;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _searchDebounce;
  String _pendingSearchQuery = '';

  int _currentPage = 1;
  int _totalPages = 0;
  bool _isSearchOpen = false;
  bool _nightInvert = false;
  late ValueNotifier<bool> _savingNotifier;
  bool? _fileExists;
  bool _loadFailed = false;

  bool get _isSavingToNote => _savingNotifier.value;

  void _onSavingStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage < 1 ? 1 : widget.initialPage;
    _savingNotifier = ActivePdfReaderRegistry.savingNotifierFor(
      widget.filePath,
      sourceKey: widget.sourceKey,
    )..addListener(_onSavingStateChanged);
    ActivePdfReaderRegistry.markOpen(
      widget.filePath,
      sourceKey: widget.sourceKey,
      isExternalTemp: widget.isExternalTemp,
      externalPdfService: widget.isExternalTemp
          ? ref.read(externalPdfServiceProvider)
          : null,
    );
    unawaited(_checkFileExists());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) {
      ActivePdfReaderRegistry.attachSession(
        token: _sessionToken,
        route: route,
        filePath: widget.filePath,
        title: widget.title,
        sourceKey: widget.sourceKey,
        isExternalTemp: widget.isExternalTemp,
        showSaveToNoteAction: widget.showSaveToNoteAction,
        getCurrentPage: () => _currentPage,
        dismissOwnedPopups: _dismissOwnedPopups,
      );
    }
  }

  /// Pushes a modal sheet or dialog owned by this reader session so it can be
  /// surgically removed on session switch or disposal without touching other
  /// open routes (BUG-89, BUG-90).
  Future<T?> _pushOwnedPopupRoute<T>(PopupRoute<T> route) async {
    if (!mounted) return null;
    final currentRoute = ModalRoute.of(context);
    // BUG-90: Never push a popup owned by this reader if another route (e.g.
    // another PDF reader B) is currently on top.
    if (currentRoute != null && !currentRoute.isCurrent) {
      return null;
    }
    final nav = Navigator.of(context);
    _ownedPopupRoutes.add(route);
    try {
      return await nav.push<T>(route);
    } finally {
      _ownedPopupRoutes.remove(route);
    }
  }

  void _dismissOwnedPopups() {
    if (_ownedPopupRoutes.isEmpty) return;
    final routes = List<Route<dynamic>>.from(_ownedPopupRoutes);
    _ownedPopupRoutes.clear();
    for (final popup in routes) {
      if (identical(popup, _activePasswordRoute)) {
        // BUG-91: Distinguish session switch dismissal from user Cancel.
        _passwordDismissedBySessionSwitch = true;
      }
      if (popup.isActive) {
        popup.navigator?.removeRoute(popup);
      }
    }
  }

  @override
  void didUpdateWidget(covariant PdfReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.sourceKey != widget.sourceKey) {
      _savingNotifier.removeListener(_onSavingStateChanged);
      ActivePdfReaderRegistry.markClosed(
        oldWidget.filePath,
        sourceKey: oldWidget.sourceKey,
        isExternalTemp: oldWidget.isExternalTemp,
      );
      _savingNotifier = ActivePdfReaderRegistry.savingNotifierFor(
        widget.filePath,
        sourceKey: widget.sourceKey,
      )..addListener(_onSavingStateChanged);
      ActivePdfReaderRegistry.markOpen(
        widget.filePath,
        sourceKey: widget.sourceKey,
        isExternalTemp: widget.isExternalTemp,
        externalPdfService: widget.isExternalTemp
            ? ref.read(externalPdfServiceProvider)
            : null,
      );
      _fileExists = null;
      _loadFailed = false;
      unawaited(_checkFileExists());
    }
  }

  Future<void> _checkFileExists() async {
    final targetPath = widget.filePath;
    bool exists;
    try {
      exists = await File(targetPath).exists();
    } catch (_) {
      exists = false;
    }
    if (!mounted || widget.filePath != targetPath) return;
    setState(() {
      _fileExists = exists;
      if (!exists) _loadFailed = true;
    });
  }

  PdfTextSearcher? _ensureTextSearcher() {
    if (_textSearcher != null) return _textSearcher;
    if (!_controller.isReady) return null;
    _textSearcher = PdfTextSearcher(_controller)..addListener(_onSearchChanged);
    return _textSearcher;
  }

  @override
  void dispose() {
    _dismissOwnedPopups();
    _savingNotifier.removeListener(_onSavingStateChanged);
    ActivePdfReaderRegistry.detachSession(_sessionToken);
    ActivePdfReaderRegistry.markClosed(
      widget.filePath,
      sourceKey: widget.sourceKey,
      isExternalTemp: widget.isExternalTemp,
    );
    _searchDebounce?.cancel();
    _textSearcher?.removeListener(_onSearchChanged);
    _textSearcher?.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  void _handlePageChanged(int? pageNumber) {
    if (pageNumber == null || pageNumber < 1) return;
    if (mounted && pageNumber != _currentPage) {
      setState(() => _currentPage = pageNumber);
    }
    widget.onPageChanged?.call(pageNumber);
  }

  void _handleDocumentLoaded(int pageCount) {
    if (pageCount <= 0) return;
    if (mounted && (pageCount != _totalPages || _loadFailed)) {
      setState(() {
        _totalPages = pageCount;
        _loadFailed = false;
      });
    }
    widget.onDocumentLoaded?.call(pageCount);
  }

  void _markLoadFailed() {
    if (_loadFailed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_loadFailed) {
        setState(() => _loadFailed = true);
      }
    });
  }

  void _toggleSearch() {
    setState(() {
      _isSearchOpen = !_isSearchOpen;
      if (!_isSearchOpen) {
        _searchDebounce?.cancel();
        _pendingSearchQuery = '';
        _searchController.clear();
        _textSearcher?.resetTextSearch();
      }
    });
    if (_isSearchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  void _onSearchQueryChanged(String value) {
    _searchDebounce?.cancel();
    // Cancel any in-flight scan immediately so typing stays fluid on large PDFs.
    _textSearcher?.resetTextSearch();
    final query = value.trim();
    _pendingSearchQuery = query;
    if (query.isEmpty) {
      return;
    }
    // 200ms debounce so typing stays responsive on 100+ page PDFs (P5c).
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      _executePendingSearch();
    });
  }

  void _executePendingSearch() {
    if (!mounted || !_isSearchOpen || _pendingSearchQuery.isEmpty) return;
    final searcher = _ensureTextSearcher();
    if (searcher == null) {
      // Viewer not ready yet; onViewerReady will re-trigger _executePendingSearch.
      return;
    }
    searcher.startTextSearch(
      _pendingSearchQuery,
      caseInsensitive: true,
      goToFirstMatch: true,
      searchImmediately: true,
    );
  }

  Future<String?> _promptPassword() async {
    if (!mounted) return null;
    final strings = AppStrings.of(context);
    final route = DialogRoute<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _TextPromptDialog(
        title: strings.pdfPasswordTitle,
        hintText: strings.pdfPasswordHint,
        confirmLabel: strings.pdfUnlockAction,
        cancelLabel: strings.cancelAction,
        obscureText: true,
        inputKey: const Key('pdf_password_input'),
        confirmKey: const Key('pdf_password_confirm'),
        cancelKey: const Key('pdf_password_cancel'),
      ),
    );
    _activePasswordRoute = route;
    _passwordDismissedBySessionSwitch = false;
    try {
      return await _pushOwnedPopupRoute<String>(route);
    } finally {
      if (identical(_activePasswordRoute, route)) {
        _activePasswordRoute = null;
      }
    }
  }

  void _retryPasswordUnlock() {
    if (!mounted) return;
    setState(() {
      _needsPassword = false;
      _loadFailed = false;
      _passwordDismissedBySessionSwitch = false;
      _viewerReloadNonce++;
    });
  }

  Future<void> _showMoreActionsSheet() async {
    if (!mounted || _isSavingToNote || _loadFailed || _fileExists == false) {
      return;
    }
    final strings = AppStrings.of(context);
    final nav = Navigator.of(context);
    final action = await _pushOwnedPopupRoute<String>(
      ModalBottomSheetRoute<String>(
        showDragHandle: true,
        isScrollControlled: false,
        capturedThemes: InheritedTheme.capture(
          from: context,
          to: nav.context,
        ),
        builder: (sheetCtx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('pdf_insert_into_existing_note_action'),
                leading: const Icon(Icons.note_add_outlined),
                title: Text(strings.pdfInsertIntoExistingNote),
                onTap: () => Navigator.of(sheetCtx).pop('insert_existing'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action != 'insert_existing') return;
    await _insertExternalPdfIntoExistingNote();
  }

  Future<void> _showGoToPageDialog() async {
    if (_totalPages <= 1 || !mounted) return;
    final strings = AppStrings.of(context);
    final raw = await _pushOwnedPopupRoute<String>(
      DialogRoute<String>(
        context: context,
        builder: (_) => _TextPromptDialog(
          title: strings.pdfGoToPageTitle,
          hintText: '1 – $_totalPages',
          initialValue: '$_currentPage',
          confirmLabel: strings.pdfGoAction,
          cancelLabel: strings.cancelAction,
          keyboardType: TextInputType.number,
          inputKey: const Key('pdf_goto_page_input'),
          confirmKey: const Key('pdf_goto_page_confirm'),
        ),
      ),
    );
    if (!mounted || raw == null) return;
    final target = int.tryParse(raw.trim());
    if (target == null) return;
    final clamped = target.clamp(1, _totalPages);
    if (_controller.isReady) {
      await _controller.goToPage(pageNumber: clamped);
    } else {
      _handlePageChanged(clamped);
    }
  }

  Future<void> _saveExternalPdfToNewNote() async {
    if (_isSavingToNote || _loadFailed || _fileExists == false || !mounted) {
      return;
    }
    // BUG-85: Acquire session-wide save lock so A -> B -> A cannot trigger a
    // second concurrent save while the first save is still in flight.
    if (!ActivePdfReaderRegistry.tryBeginSave(
      widget.filePath,
      sourceKey: widget.sourceKey,
    )) {
      return;
    }
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final strings = AppStrings.of(context);
    final storage = ref.read(attachmentStorageProvider);
    final metadata = ref.read(pdfMetadataServiceProvider);
    final repo = ref.read(noteRepositoryProvider);
    final newNoteId = const Uuid().v4();

    if (widget.isExternalTemp) {
      ActivePdfReaderRegistry.beginExternalTempUse(widget.filePath);
    }

    try {
      final stored = await storage.importFile(
        noteId: newNoteId,
        sourcePath: widget.filePath,
        kind: AttachmentKind.pdf,
        originalFileName: widget.title,
      );
      final inspection = await metadata.inspectAndRenderThumbnail(
        stored.absolutePath,
      );
      // BUG-79: Reject corrupted PDFs (inspection == null) while still
      // permitting password-protected PDFs (non-null with isPasswordProtected).
      if (inspection == null) {
        await storage.deleteNoteAttachments(newNoteId);
        if (mounted) {
          setState(() => _loadFailed = true);
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.pdfLoadError)));
        }
        return;
      }

      String? thumbRel;
      if (inspection.thumbnailPngBytes != null) {
        thumbRel = await storage.savePdfThumbnailBytes(
          noteId: newNoteId,
          pdfRelativePath: stored.relativePath,
          pngBytes: inspection.thumbnailPngBytes!,
        );
      }

      final embed = PdfEmbedData(
        path: stored.relativePath,
        name: stored.fileName,
        pageCount: inspection.pageCount > 0
            ? inspection.pageCount
            : _totalPages,
        sizeBytes: stored.sizeBytes,
        lastPageIndex: _currentPage,
        thumbnailPath: thumbRel,
        isPasswordProtected: inspection.isPasswordProtected,
        // A new note is empty: the pages start at the top of the body.
        top: 0,
      );
      final deltaJson = jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{
          'insert': <String, dynamic>{NoteEmbedTypes.pdf: embed.toJsonString()},
        },
        <String, dynamic>{'insert': '\n\n'},
      ]);
      final noteTitle = p.basenameWithoutExtension(stored.fileName);
      final now = DateTime.now();
      final saved = await repo.saveNote(
        Note(
          id: newNoteId,
          title: noteTitle,
          bodyDeltaJson: deltaJson,
          strokes: const <Stroke>[],
          pageWidth: kDefaultPageWidth,
          plainFolded: NoteJsonCodec.foldPlainText(noteTitle, ''),
          createdAt: now,
          updatedAt: now,
        ),
      );
      if (!saved) {
        await storage.deleteNoteAttachments(newNoteId);
        if (mounted) {
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        }
        return;
      }
      if (!mounted) return;
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.pdfSavedToNote)));

      // BUG-78: Only replace when this reader is still the top route, and use
      // the shared coordinator so deleting the new note keeps Undo + cleanup.
      final activeRoute = ModalRoute.of(context);
      if (activeRoute != null && activeRoute.isCurrent) {
        unawaited(
          openEditorCoordinated(
            navigator: nav,
            messenger: messenger,
            repo: repo,
            storage: storage,
            strings: strings,
            noteId: newNoteId,
            replaceRoute: activeRoute,
          ),
        );
      }
    } catch (_) {
      try {
        await storage.deleteNoteAttachments(newNoteId);
      } catch (_) {}
      if (mounted) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(strings.attachmentImportFailed)),
          );
      }
    } finally {
      if (widget.isExternalTemp) {
        ActivePdfReaderRegistry.endExternalTempUse(widget.filePath);
      }
      ActivePdfReaderRegistry.endSave(
        widget.filePath,
        sourceKey: widget.sourceKey,
      );
    }
  }

  static String _firstNonEmptyLine(String plainText) {
    for (final line in plainText.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  /// Resolves picker title, draft badge, writability, and disabled reason for
  /// a single note row lazily (BUG-82, BUG-84, BUG-87, PERF-9).
  static ({
    String title,
    bool isDraft,
    bool canSelect,
    String? disabledReason,
  })
  _describePickerRow(Note note, AppStrings strings) {
    final live = ActiveEditorRegistry.getLiveSnapshot(note.id);
    if (live != null) {
      final title = live.title.isNotEmpty
          ? live.title
          : (live.firstLine.isNotEmpty ? live.firstLine : strings.untitledNote);
      return (
        title: title,
        isDraft: live.hasDraftOrUnsaved,
        canSelect: live.canAcceptExternalPdf,
        disabledReason: live.canAcceptExternalPdf
            ? null
            : strings.pdfTargetNoteUnreadable,
      );
    }

    // BUG-87: Evaluate official body readability FIRST (matching EditorScreen
    // protection mode) so a hidden draft is never surfaced when the official
    // note is unreadable.
    final officialDoc = NoteJsonCodec.tryParseDeltaJson(note.bodyDeltaJson);
    if (officialDoc == null) {
      final fallbackTitle = note.title.trim().isNotEmpty
          ? note.title.trim()
          : strings.untitledNote;
      return (
        title: fallbackTitle,
        isDraft: false,
        canSelect: false,
        disabledReason: strings.pdfTargetNoteUnreadable,
      );
    }

    // BUG-82: Match EditorScreen rule — ANY non-null draftJson (including empty
    // or whitespace-only strings) that fails to decode or parse is an
    // unreadable draft and must block insertion.
    if (note.draftJson != null) {
      final draft = NoteJsonCodec.tryDecodeDraft(note.draftJson);
      final draftDoc = draft != null
          ? NoteJsonCodec.tryParseDeltaJson(draft.bodyDeltaJson)
          : null;
      if (draft == null || draftDoc == null) {
        final fallbackTitle = note.title.trim().isNotEmpty
            ? note.title.trim()
            : strings.untitledNote;
        return (
          title: fallbackTitle,
          isDraft: false,
          canSelect: false,
          disabledReason: strings.pdfTargetDraftUnreadable,
        );
      }
      final draftTitle = draft.title.trim();
      final resolvedTitle = draftTitle.isNotEmpty
          ? draftTitle
          : _firstNonEmptyLine(
              Note.extractPlainTextFromDeltaJson(draft.bodyDeltaJson),
            );
      return (
        title: resolvedTitle.isNotEmpty ? resolvedTitle : strings.untitledNote,
        isDraft: true,
        canSelect: true,
        disabledReason: null,
      );
    }

    final officialTitle = note.title.trim();
    final resolvedTitle = officialTitle.isNotEmpty
        ? officialTitle
        : _firstNonEmptyLine(
            Note.extractPlainTextFromDeltaJson(note.bodyDeltaJson),
          );
    return (
      title: resolvedTitle.isNotEmpty ? resolvedTitle : strings.untitledNote,
      isDraft: false,
      canSelect: true,
      disabledReason: null,
    );
  }

  /// Validates that a closed [note] has a readable official body AND (if any
  /// non-null `draftJson` is present, including whitespace) a readable,
  /// parseable draft (BUG-82, BUG-87).
  static ({bool canWrite, NoteDraft? validDraft, List<dynamic>? baseOps})
  _validateClosedNoteForInsert(Note note) {
    final officialDoc = NoteJsonCodec.tryParseDeltaJson(note.bodyDeltaJson);
    if (officialDoc == null) {
      return (canWrite: false, validDraft: null, baseOps: null);
    }
    if (note.draftJson != null) {
      final draft = NoteJsonCodec.tryDecodeDraft(note.draftJson);
      if (draft == null) {
        // BUG-82: Never overwrite or clear an unreadable / whitespace /
        // future-version draft.
        return (canWrite: false, validDraft: null, baseOps: null);
      }
      final draftDoc = NoteJsonCodec.tryParseDeltaJson(draft.bodyDeltaJson);
      if (draftDoc == null) {
        return (canWrite: false, validDraft: null, baseOps: null);
      }
      return (
        canWrite: true,
        validDraft: draft,
        baseOps: List<dynamic>.from(draftDoc.toDelta().toJson()),
      );
    }
    return (
      canWrite: true,
      validDraft: null,
      baseOps: List<dynamic>.from(officialDoc.toDelta().toJson()),
    );
  }

  Future<void> _insertExternalPdfIntoExistingNote() async {
    if (_isSavingToNote || _loadFailed || _fileExists == false || !mounted) {
      return;
    }
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final strings = AppStrings.of(context);
    final repo = ref.read(noteRepositoryProvider);
    final storage = ref.read(attachmentStorageProvider);
    final metadata = ref.read(pdfMetadataServiceProvider);

    // PERF-9: Load note rows without eagerly parsing every note's full Quill
    // Document up front; inspect rows lazily in ListView.builder and cache row
    // metadata per sheet session so scrolling does not re-parse the same note.
    final allNotes = await repo.getAllNotes();
    if (!mounted) return;
    // BUG-90: Abort if another PDF reader or screen became active while
    // getAllNotes() was pending so A's picker never appears over B.
    final routeAfterLoad = ModalRoute.of(context);
    if (routeAfterLoad != null && !routeAfterLoad.isCurrent) {
      return;
    }
    if (allNotes.isEmpty) {
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.pdfNoNotesAvailable)));
      return;
    }

    final rowCache =
        <
          String,
          ({String title, bool isDraft, bool canSelect, String? disabledReason})
        >{};
    final selected = await _pushOwnedPopupRoute<Note>(
      ModalBottomSheetRoute<Note>(
        showDragHandle: true,
        isScrollControlled: true,
        capturedThemes: InheritedTheme.capture(
          from: context,
          to: nav.context,
        ),
        builder: (sheetCtx) {
          final sheetTheme = Theme.of(sheetCtx);
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.6,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.pdfSelectNoteTitle,
                          style: sheetTheme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: sheetTheme.textTheme.bodySmall?.copyWith(
                            color: sheetTheme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: allNotes.length,
                      itemBuilder: (_, index) {
                        final note = allNotes[index];
                        final row = rowCache.putIfAbsent(
                          note.id,
                          () => _describePickerRow(note, strings),
                        );
                        return ListTile(
                          key: Key('pdf_target_note_${note.id}'),
                          enabled: row.canSelect,
                          leading: const Icon(Icons.description_outlined),
                          subtitle: row.disabledReason != null
                              ? Text(
                                  row.disabledReason!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              : null,
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  row.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (row.isDraft) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: sheetTheme
                                        .colorScheme
                                        .secondaryContainer,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    strings.draftBadge,
                                    style: sheetTheme.textTheme.labelSmall
                                        ?.copyWith(
                                          color: sheetTheme
                                              .colorScheme
                                              .onSecondaryContainer,
                                        ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          onTap: row.canSelect
                              ? () => Navigator.of(sheetCtx).pop(note)
                              : null,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (selected == null || !mounted) return;

    // BUG-82: Pre-check target writability before importing any attachment.
    if (ActiveEditorRegistry.isNoteOpen(selected.id)) {
      final live = ActiveEditorRegistry.getLiveSnapshot(selected.id);
      if (live == null || !live.canAcceptExternalPdf) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        return;
      }
    } else {
      final precheck = await repo.getNoteById(selected.id);
      if (!mounted) return;
      if (precheck == null || !_validateClosedNoteForInsert(precheck).canWrite) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        return;
      }
    }

    if (!ActivePdfReaderRegistry.tryBeginSave(
      widget.filePath,
      sourceKey: widget.sourceKey,
    )) {
      return;
    }
    if (widget.isExternalTemp) {
      ActivePdfReaderRegistry.beginExternalTempUse(widget.filePath);
    }
    final createdPaths = <String>[];
    var committed = false;

    try {
      final stored = await storage.importFile(
        noteId: selected.id,
        sourcePath: widget.filePath,
        kind: AttachmentKind.pdf,
        originalFileName: widget.title,
      );
      createdPaths.add(stored.relativePath);

      final inspection = await metadata.inspectAndRenderThumbnail(
        stored.absolutePath,
      );
      if (inspection == null) {
        if (mounted) {
          setState(() => _loadFailed = true);
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.pdfLoadError)));
        }
        return;
      }

      String? thumbRel;
      if (inspection.thumbnailPngBytes != null) {
        thumbRel = await storage.savePdfThumbnailBytes(
          noteId: selected.id,
          pdfRelativePath: stored.relativePath,
          pngBytes: inspection.thumbnailPngBytes!,
        );
        if (thumbRel != null) createdPaths.add(thumbRel);
      }

      final embed = PdfEmbedData(
        path: stored.relativePath,
        name: stored.fileName,
        pageCount: inspection.pageCount > 0
            ? inspection.pageCount
            : _totalPages,
        sizeBytes: stored.sizeBytes,
        lastPageIndex: _currentPage,
        thumbnailPath: thumbRel,
        isPasswordProtected: inspection.isPasswordProtected,
      );

      // BUG-82: If the target note is open in an EditorScreen, NEVER fall
      // through to direct SQLite writes if the live editor refuses insertion.
      if (ActiveEditorRegistry.isNoteOpen(selected.id)) {
        final inserted = ActiveEditorRegistry.tryInsertPdf(selected.id, embed);
        if (!inserted) {
          if (mounted) {
            messenger
              ?..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
          }
          return;
        }
        committed = true;
        if (!mounted) return;
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(strings.pdfInsertedIntoNote)));
        // BUG-88 / BUG-98: If this reader is on top, bring the existing open
        // EditorScreen to the front (keeping its live State + unsaved edits AND
        // keeping any other open PDF reader B underneath for Back), and attach
        // coordinateEditorRoute so delete-with-Undo & attachment cleanup remain
        // intact on the moved route.
        final activeRoute = ModalRoute.of(context);
        if (activeRoute != null && activeRoute.isCurrent) {
          final rootMessenger =
              ScaffoldMessenger.maybeOf(nav.context) ?? messenger;
          final bringRes = ActiveEditorRegistry.bringToFront(
            nav,
            selected.id,
            removeTopRoute: activeRoute,
          );
          if (bringRes.brought) {
            if (bringRes.routeFuture != null) {
              unawaited(
                coordinateEditorRoute(
                  navigator: nav,
                  messenger: rootMessenger,
                  repo: repo,
                  storage: storage,
                  strings: strings,
                  routeFuture: bringRes.routeFuture!,
                ),
              );
            }
          } else if (nav.canPop()) {
            nav.pop();
          }
        }
        return;
      }

      // Re-fetch and re-validate right before writing so a newly arrived
      // unreadable draft is never cleared (BUG-82).
      final latest = await repo.getNoteById(selected.id);
      if (latest == null) {
        if (mounted) {
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        }
        return;
      }
      final validation = _validateClosedNoteForInsert(latest);
      if (!validation.canWrite || validation.baseOps == null) {
        if (mounted) {
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        }
        return;
      }

      final updatedOps = validation.baseOps!;
      final embedOp = <String, dynamic>{
        'insert': <String, dynamic>{NoteEmbedTypes.pdf: embed.toJsonString()},
      };
      // Preserve the final paragraph and its block attributes. Start the
      // PDF on its own line and leave an editable paragraph after it.
      if(updatedOps.length==1 && updatedOps.first['insert']=='\n' && updatedOps.first['attributes']==null){
        updatedOps.clear();
      }
      updatedOps.add(embedOp);
      updatedOps.add(<String,dynamic>{'insert':'\n\n'});
      final nextDeltaJson = jsonEncode(updatedOps);
      final now = DateTime.now();

      bool saved;
      final validDraft = validation.validDraft;
      if (validDraft != null) {
        final updatedDraft = NoteDraft(
          title: validDraft.title,
          bodyDeltaJson: nextDeltaJson,
          strokes: validDraft.strokes,
          pageWidth: validDraft.pageWidth,
          savedAt: now,
          confirmedRecoveryTokens: validDraft.confirmedRecoveryTokens,
        );
        saved = await repo.saveDraft(baseNote: latest, draft: updatedDraft);
      } else {
        saved = await repo.saveNote(
          latest.copyWith(bodyDeltaJson: nextDeltaJson, updatedAt: now),
        );
      }
      if (!saved) {
        if (mounted) {
          messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.saveFailed)));
        }
        return;
      }

      committed = true;
      if (!mounted) return;
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.pdfInsertedIntoNote)));

      // BUG-88: Re-read ModalRoute.of(context) after awaits so A -> B -> A
      // reparenting opens the target editor, while A -> B leaves B untouched.
      final activeRoute = ModalRoute.of(context);
      if (activeRoute != null && activeRoute.isCurrent) {
        unawaited(
          openEditorCoordinated(
            navigator: nav,
            messenger: messenger,
            repo: repo,
            storage: storage,
            strings: strings,
            noteId: latest.id,
            replaceRoute: activeRoute,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(strings.attachmentImportFailed)),
          );
      }
    } finally {
      if (!committed && createdPaths.isNotEmpty) {
        await storage.deleteFilesAndPruneEmptyDir(selected.id, createdPaths);
      }
      if (widget.isExternalTemp) {
        ActivePdfReaderRegistry.endExternalTempUse(widget.filePath);
      }
      ActivePdfReaderRegistry.endSave(
        widget.filePath,
        sourceKey: widget.sourceKey,
      );
    }
  }

  /// Identity matrix kept permanently in the tree so toggling night mode never
  /// changes widget tree depth or reloads `PdfViewer` / PDFium (BUG-86).
  static const ColorFilter _identityFilter = ColorFilter.matrix(<double>[
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  /// Gentle color-inversion matrix for dark-mode PDF night reading.
  static const ColorFilter _nightInvertFilter = ColorFilter.matrix(<double>[
    -0.92, 0, 0, 0, 238,
    0, -0.92, 0, 0, 238,
    0, 0, -0.92, 0, 238,
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final canSaveExternal =
        widget.showSaveToNoteAction &&
        !_isSavingToNote &&
        !_loadFailed &&
        _fileExists != false;

    final effectiveViewerBuilder =
        widget.viewerBuilder ?? ref.read(pdfReaderViewerBuilderProvider);
    Widget viewer;
    if (_fileExists == null) {
      viewer = const Center(child: CircularProgressIndicator());
    } else if (_fileExists == false) {
      viewer = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.picture_as_pdf_outlined,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                strings.pdfLoadError,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
            ],
          ),
        ),
      );
    } else if (effectiveViewerBuilder != null) {
      viewer = effectiveViewerBuilder(
        context,
        _controller,
        _textSearcher,
        _handlePageChanged,
        _handleDocumentLoaded,
      );
    } else {
      viewer = PdfViewer.file(
        widget.filePath,
        key: ValueKey<int>(_viewerReloadNonce),
        controller: _controller,
        initialPageNumber: _currentPage,
        passwordProvider: _promptPassword,
        params: PdfViewerParams(
          scaleEnabled: true,
          panEnabled: true,
          backgroundColor: isDark
              ? const Color(0xFF0F172A)
              : const Color(0xFFE2E8F0),
          limitRenderingCache: true,
          // 64 MB LRU cache cap prevents OOM on 200-500 page documents (P5c).
          maxImageBytesCachedOnMemory: 64 * 1024 * 1024,
          verticalCacheExtent: 1.0,
          pagePaintCallbacks: <PdfViewerPagePaintCallback>[
            (canvas, pageRect, page) {
              _textSearcher?.pageTextMatchPaintCallback(canvas, pageRect, page);
            },
          ],
          onPageChanged: _handlePageChanged,
          onViewerReady: (document, _) {
            if (_needsPassword && mounted) {
              setState(() => _needsPassword = false);
            }
            _ensureTextSearcher();
            _handleDocumentLoaded(document.pages.length);
            if (_isSearchOpen && _pendingSearchQuery.isNotEmpty) {
              _executePendingSearch();
            }
          },
          loadingBannerBuilder: (context, bytesDownloaded, totalBytes) =>
              const Center(child: CircularProgressIndicator()),
          errorBannerBuilder: (context, error, stackTrace, documentRef) {
            final isPasswordErr =
                error is PdfPasswordException ||
                _passwordDismissedBySessionSwitch;
            if (isPasswordErr) {
              // BUG-91: Keep password-protected PDFs unlockable on return or
              // retry instead of marking them permanently broken.
              if (!_needsPassword && mounted) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_needsPassword) {
                    setState(() => _needsPassword = true);
                  }
                });
              }
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        strings.pdfPasswordTitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        key: const Key('pdf_reader_unlock_retry_button'),
                        onPressed: _retryPasswordUnlock,
                        icon: const Icon(Icons.lock_open_rounded),
                        label: Text(strings.pdfUnlockAction),
                      ),
                    ],
                  ),
                ),
              );
            }
            _markLoadFailed();
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  strings.pdfLoadError,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            );
          },
          viewerOverlayBuilder: (context, size, handleLinkTap) => <Widget>[
            PdfViewerScrollThumb(
              controller: _controller,
              orientation: ScrollbarOrientation.right,
              thumbSize: const Size(44, 28),
              thumbBuilder: (context, thumbSize, pageNumber, controller) =>
                  Container(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.inverseSurface.withValues(
                        alpha: 0.85,
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${pageNumber ?? _currentPage}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onInverseSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
            ),
          ],
        ),
      );
    }

    viewer = ColorFiltered(
      colorFilter: _nightInvert ? _nightInvertFilter : _identityFilter,
      child: viewer,
    );

    final matchCount = _textSearcher?.matches.length ?? 0;
    final currentIdx = _textSearcher?.currentIndex;
    final matchLabel = matchCount > 0 && currentIdx != null
        ? '${currentIdx + 1}/$matchCount'
        : '0/0';

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const Key('pdf_reader_back_button'),
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        titleSpacing: 4,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_totalPages > 0)
            TextButton(
              key: const Key('pdf_page_indicator_button'),
              onPressed: _showGoToPageDialog,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(40, 40),
              ),
              child: Text(
                '$_currentPage/$_totalPages',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          IconButton(
            key: const Key('pdf_search_toggle_button'),
            tooltip: strings.pdfSearchHint,
            icon: Icon(_isSearchOpen ? Icons.search_off_rounded : Icons.search),
            onPressed: _toggleSearch,
          ),
          IconButton(
            key: const Key('pdf_night_filter_button'),
            tooltip: strings.pdfNightFilterTooltip,
            icon: Icon(
              _nightInvert
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
            ),
            onPressed: () => setState(() => _nightInvert = !_nightInvert),
          ),
          if (widget.showSaveToNoteAction) ...[
            IconButton(
              key: const Key('pdf_save_to_note_button'),
              tooltip: strings.pdfSaveToNewNote,
              icon: _isSavingToNote
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.note_add_outlined),
              onPressed: canSaveExternal ? _saveExternalPdfToNewNote : null,
            ),
            IconButton(
              key: const Key('pdf_more_actions_button'),
              tooltip: strings.pdfInsertIntoExistingNote,
              icon: const Icon(Icons.more_vert_rounded),
              onPressed: canSaveExternal ? _showMoreActionsSheet : null,
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          if (_isSearchOpen)
            Material(
              color: theme.colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('pdf_search_input'),
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        onChanged: _onSearchQueryChanged,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: strings.pdfSearchHint,
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    Text(
                      matchLabel,
                      key: const Key('pdf_search_match_count'),
                      style: theme.textTheme.labelMedium,
                    ),
                    IconButton(
                      key: const Key('pdf_search_prev_button'),
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                      onPressed: matchCount > 0
                          ? () => _textSearcher?.goToPrevMatch()
                          : null,
                    ),
                    IconButton(
                      key: const Key('pdf_search_next_button'),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                      onPressed: matchCount > 0
                          ? () => _textSearcher?.goToNextMatch()
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: viewer),
        ],
      ),
    );
  }
}

/// Self-disposing text input dialog so its [TextEditingController] stays alive
/// throughout the route pop transition animation.
class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.hintText,
    required this.confirmLabel,
    required this.cancelLabel,
    this.initialValue = '',
    this.obscureText = false,
    this.keyboardType,
    this.inputKey,
    this.confirmKey,
    this.cancelKey,
  });

  final String title;
  final String hintText;
  final String confirmLabel;
  final String cancelLabel;
  final String initialValue;
  final bool obscureText;
  final TextInputType? keyboardType;
  final Key? inputKey;
  final Key? confirmKey;
  final Key? cancelKey;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: widget.inputKey,
        controller: _controller,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        autofocus: true,
        decoration: InputDecoration(
          hintText: widget.hintText,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (val) => Navigator.of(context).pop(val),
      ),
      actions: [
        TextButton(
          key: widget.cancelKey,
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          key: widget.confirmKey,
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
