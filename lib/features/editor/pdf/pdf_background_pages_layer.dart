// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfPageText;

import '../../../app/l10n.dart';
import '../../../data/attachment_storage.dart';
import '../../../domain/embeds.dart';

/// Thrown when opening a password-protected PDF background without a valid
/// password.
class PdfBackgroundPasswordRequiredException implements Exception {
  const PdfBackgroundPasswordRequiredException();
}

/// Abstract handle over an opened PDF document for lazy page-by-page
/// background rendering inside the note editor.
abstract class PdfBackgroundDocumentHandle {
  int get pageCount;
  List<Size> get pageSizes;

  /// Renders [pageIndex] (0-based) into a [ui.Image] of [widthPx] × [heightPx].
  /// Caller owns the returned [ui.Image] and MUST call `dispose()` on it.
  Future<ui.Image?> renderPage(
    int pageIndex, {
    required int widthPx,
    required int heightPx,
  });

  Future<void> dispose();
}

/// Injectable PDF document opener so VM widget tests can verify spread PDF
/// page layout, page-anchored text overlays, password retry, and render
/// budgets without native PDFium.
abstract class PdfBackgroundDocumentService {
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  });
}

class _PdfrxDocumentHandle implements PdfBackgroundDocumentHandle {
  _PdfrxDocumentHandle(this._doc)
    : _pageSizes = _doc.pages
          .map(
            (page) => Size(
              page.width > 0 ? page.width : 595.0,
              page.height > 0 ? page.height : 842.0,
            ),
          )
          .toList(growable: false);

  final PdfDocument _doc;
  final List<Size> _pageSizes;
  bool _disposed = false;

  @override
  int get pageCount => _pageSizes.length;

  @override
  List<Size> get pageSizes => _pageSizes;

  @override
  Future<ui.Image?> renderPage(
    int pageIndex, {
    required int widthPx,
    required int heightPx,
  }) async {
    if (_disposed || pageIndex < 0 || pageIndex >= _doc.pages.length) {
      return null;
    }
    PdfImage? rendered;
    try {
      final page = _doc.pages[pageIndex];
      rendered = await page.render(
        fullWidth: widthPx.toDouble(),
        fullHeight: heightPx.toDouble(),
        width: widthPx,
        height: heightPx,
      );
      if (rendered == null || _disposed) return null;
      return await rendered.createImage();
    } catch (_) {
      return null;
    } finally {
      rendered?.dispose();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _doc.dispose();
  }
}

class PdfrxPdfBackgroundDocumentService
    implements PdfBackgroundDocumentService {
  @override
  Future<PdfBackgroundDocumentHandle?> openDocument(
    String filePath, {
    String? password,
  }) async {
    try {
      // BUG-93: Supply [password] at most once; returning null on a subsequent
      // callback terminates pdfrx's password retry loop cleanly instead of
      // spinning forever on an incorrect password.
      var supplied = false;
      final doc = await PdfDocument.openFile(
        filePath,
        firstAttemptByEmptyPassword: password == null,
        passwordProvider: () {
          if (supplied || password == null) return null;
          supplied = true;
          return password;
        },
      );
      if (doc.pages.isEmpty) {
        await doc.dispose();
        return null;
      }
      return _PdfrxDocumentHandle(doc);
    } on PdfPasswordException {
      throw const PdfBackgroundPasswordRequiredException();
    } catch (_) {
      return null;
    }
  }
}

final pdfBackgroundDocumentServiceProvider =
    Provider<PdfBackgroundDocumentService>(
      (ref) => PdfrxPdfBackgroundDocumentService(),
    );

/// Represents a single PDF attached to the note whose pages are spread
/// vertically as note page backgrounds.
class PdfBackgroundEntry {
  const PdfBackgroundEntry({
    required this.documentOffset,
    required this.data,
    this.password,
  });

  final int documentOffset;
  final PdfEmbedData data;
  final String? password;
}

enum _PdfLoadStatus { loading, ready, locked, missing, error }

class _PageLayoutItem {
  const _PageLayoutItem({
    required this.entryIndex,
    required this.pdfPath,
    required this.pageIndex,
    required this.globalPageNumber,
    required this.totalPagesInDoc,
    required this.topY,
    required this.height,
  });

  final int entryIndex;
  final String pdfPath;
  final int pageIndex;
  final int globalPageNumber;
  final int totalPagesInDoc;
  final double topY;
  final double height;
}

/// Highlight range inside a single [PdfPageText] overlay for in-note search
/// (BUG-99).
class PdfTextSearchHighlight {
  const PdfTextSearchHighlight({
    required this.start,
    required this.end,
    required this.isActive,
  });

  final int start;
  final int end;
  final bool isActive;
}

class _CachedPageEntry {
  const _CachedPageEntry({required this.image, required this.byteSize});

  final ui.Image image;
  final int byteSize;
}

class _PendingRenderJob {
  const _PendingRenderJob({
    required this.handle,
    required this.pdfPath,
    required this.pageIndex,
    required this.cacheKey,
    required this.widthPx,
    required this.heightPx,
  });

  final PdfBackgroundDocumentHandle handle;
  final String pdfPath;
  final int pageIndex;
  final String cacheKey;
  final int widthPx;
  final int heightPx;
}

/// Spreads every page of attached PDFs vertically with exact original aspect
/// ratios, lazy viewport rendering, bounded memory budget (PERF-10), clear
/// loading/missing/error/locked states (BUG-95), and page-anchored text
/// overlays (`PdfPageText`, BUG-92) that never drift across pages when the
/// note width or text scale changes.
class PdfBackgroundPagesLayer extends ConsumerStatefulWidget {
  const PdfBackgroundPagesLayer({
    super.key,
    required this.entries,
    required this.storage,
    required this.scrollController,
    required this.contentWidth,
    this.darkModeInvert = false,
    this.readOnly = false,
    this.retryEpoch = 0,
    this.onLoadProblemChanged,
    this.searchHighlightsByTextIndex =
        const <int, List<PdfTextSearchHighlight>>{},
    this.activeSearchTextIndex,
    this.searchNavigationEpoch = 0,
    this.onTotalHeightChanged,
    this.onPasswordRequired,
    this.onPasswordRejected,
    this.onDocumentOpened,
  });

  final List<PdfBackgroundEntry> entries;
  final AttachmentStorage storage;
  final ScrollController scrollController;
  final double contentWidth;
  final bool darkModeInvert;
  final bool readOnly;

  /// Bumped by the anchor header's Retry button; retries failed pages and
  /// documents that could not be opened (BUG-95, BUG-107).
  final int retryEpoch;

  /// Reports whether any page or document of this layer failed to load, so
  /// the reachable anchor header can offer Retry.
  final ValueChanged<bool>? onLoadProblemChanged;
  final Map<int, List<PdfTextSearchHighlight>> searchHighlightsByTextIndex;
  final int? activeSearchTextIndex;
  final int searchNavigationEpoch;
  final ValueChanged<double>? onTotalHeightChanged;
  final ValueChanged<PdfBackgroundEntry>? onPasswordRequired;
  final ValueChanged<PdfBackgroundEntry>? onPasswordRejected;
  final void Function(String relativePath, int actualPageCount)?
  onDocumentOpened;

  static const double pageGap = 12.0;

  /// Computes exact rendered height for a PDF page of [pageSize] fitted to
  /// [contentWidth], preserving the original aspect ratio even for landscape
  /// or very tall pages (P5c plan).
  static double computeFittedPageHeight(Size pageSize, double contentWidth) {
    final safeWidth = contentWidth > 0 ? contentWidth : 320.0;
    if (pageSize.width <= 0 || pageSize.height <= 0) {
      return safeWidth * (842.0 / 595.0);
    }
    return math.max(1.0, safeWidth * (pageSize.height / pageSize.width));
  }

  /// Computes uniform render pixel dimensions capped within safe GPU texture
  /// bounds while preserving the exact page aspect ratio.
  static ({int widthPx, int heightPx}) computeRenderPixelSize(
    double logicalWidth,
    double logicalHeight,
    double dpr, {
    int maxWidthPx = 1440,
    int maxHeightPx = 2880,
  }) {
    if (logicalWidth <= 0 || logicalHeight <= 0) {
      return (widthPx: 320, heightPx: 453);
    }
    // PERF-11: Honour a reduced DPR below 1 so the byte budget really holds
    // when many pages are visible at once.
    final renderDpr = dpr.clamp(0.25, 2.0);
    final desiredW = logicalWidth * renderDpr;
    final desiredH = logicalHeight * renderDpr;
    final scale = math.min(
      1.0,
      math.min(maxWidthPx / desiredW, maxHeightPx / desiredH),
    );
    final widthPx = math.max(1, (desiredW * scale).round());
    final heightPx = math.max(1, (desiredH * scale).round());
    return (widthPx: widthPx, heightPx: heightPx);
  }

  @override
  ConsumerState<PdfBackgroundPagesLayer> createState() =>
      _PdfBackgroundPagesLayerState();
}

class _PdfBackgroundPagesLayerState
    extends ConsumerState<PdfBackgroundPagesLayer> {
  static const int _maxCachedPages = 10;
  static const int _maxCacheBytes = 32 * 1024 * 1024; // 32 MiB RGBA budget
  static const int _maxConcurrentRenders = 2;
  static const double _defaultAspectRatio = 842.0 / 595.0; // A4 portrait

  // Shared global concurrency gate across all PDF layers in a note (BUG-100).
  static int _globalInFlightRenders = 0;

  // PERF-11: The 32 MiB image budget is shared by every PDF layer mounted in
  // the note, not granted to each one.
  static int _mountedLayers = 0;
  static int get _layerBudgetBytes =>
      _maxCacheBytes ~/ math.max(1, _mountedLayers);
  static final List<VoidCallback> _globalWaitingPumpers = <VoidCallback>[];

  static const ColorFilter _identityFilter = ColorFilter.matrix(<double>[
    1,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);

  static const ColorFilter _darkInvertFilter = ColorFilter.matrix(<double>[
    -0.92,
    0,
    0,
    0,
    238,
    0,
    -0.92,
    0,
    0,
    238,
    0,
    0,
    -0.92,
    0,
    238,
    0,
    0,
    0,
    1,
    0,
  ]);

  final Map<String, PdfBackgroundDocumentHandle> _handles =
      <String, PdfBackgroundDocumentHandle>{};
  final Map<String, _PdfLoadStatus> _statuses = <String, _PdfLoadStatus>{};
  final Set<String> _openingPaths = <String>{};
  final Map<String, String?> _attemptedPasswords = <String, String?>{};
  final LinkedHashMap<String, _CachedPageEntry> _pageImageCache =
      LinkedHashMap<String, _CachedPageEntry>();
  final Set<String> _failedPageKeys = <String>{};
  int _cachedBytes = 0;
  double _activeRenderDpr = 1.5;

  // PERF-10: Active desired keys and bounded concurrency queue prevent
  // eviction/re-request thrashing loops when idle.
  Set<String> _desiredRenderKeys = <String>{};
  final Set<String> _inFlightRenderKeys = <String>{};
  final List<_PendingRenderJob> _pendingRenderQueue = <_PendingRenderJob>[];

  // Cached layout geometry invalidated only when width, entries, or handles
  // change. Never stores PdfBackgroundEntry so text updates are always fresh
  // (BUG-96).
  String _layoutSignature = '';
  List<_PageLayoutItem> _cachedLayoutItems = const <_PageLayoutItem>[];
  double _lastReportedHeight = -1;
  bool _disposed = false;

  // Active search hit scroll support (BUG-99).
  final GlobalKey _activeSearchTextKey = GlobalKey();
  int _lastScrolledSearchEpoch = -1;

  @override
  void initState() {
    super.initState();
    _mountedLayers++;
    widget.scrollController.addListener(_onScrollChanged);
    _syncDocuments();
    _maybeScrollActiveSearchText();
  }

  @override
  void didUpdateWidget(covariant PdfBackgroundPagesLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onScrollChanged);
      widget.scrollController.addListener(_onScrollChanged);
    }
    if (oldWidget.retryEpoch != widget.retryEpoch) {
      _retryAllFailures();
    }
    _syncDocuments();
    if (oldWidget.searchNavigationEpoch != widget.searchNavigationEpoch ||
        oldWidget.activeSearchTextIndex != widget.activeSearchTextIndex) {
      _maybeScrollActiveSearchText();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _mountedLayers = math.max(0, _mountedLayers - 1);
    widget.scrollController.removeListener(_onScrollChanged);
    _globalWaitingPumpers.remove(_pumpRenderQueue);
    _pendingRenderQueue.clear();
    for (final entry in _pageImageCache.values) {
      entry.image.dispose();
    }
    _pageImageCache.clear();
    _failedPageKeys.clear();
    _cachedBytes = 0;
    for (final handle in _handles.values) {
      unawaited(handle.dispose());
    }
    _handles.clear();
    super.dispose();
  }

  void _maybeScrollActiveSearchText() {
    if (widget.activeSearchTextIndex == null) return;
    if (_lastScrolledSearchEpoch == widget.searchNavigationEpoch) return;
    _lastScrolledSearchEpoch = widget.searchNavigationEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !mounted) return;
      final ctx = _activeSearchTextKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 180),
          alignment: 0.3,
        );
      }
    });
  }

  PdfBackgroundEntry? _latestEntryFor(int entryIndex, String pdfPath) {
    if (entryIndex >= 0 &&
        entryIndex < widget.entries.length &&
        widget.entries[entryIndex].data.path == pdfPath) {
      return widget.entries[entryIndex];
    }
    for (final e in widget.entries) {
      if (e.data.path == pdfPath) return e;
    }
    return null;
  }

  void _onScrollChanged() {
    if (!_disposed && mounted) {
      _scheduleVisibleRenders();
    }
  }

  void _syncDocuments() {
    final activeRelPaths = widget.entries.map((e) => e.data.path).toSet();

    // Dispose handles and cached pages for PDFs no longer in the note.
    final stalePaths = <String>{
      ..._handles.keys,
      ..._statuses.keys,
    }.where((k) => !activeRelPaths.contains(k)).toList();
    for (final stale in stalePaths) {
      final handle = _handles.remove(stale);
      _statuses.remove(stale);
      _attemptedPasswords.remove(stale);
      if (handle != null) unawaited(handle.dispose());
      _evictImagesForPath(stale);
    }

    for (final entry in widget.entries) {
      final relPath = entry.data.path;
      final status = _statuses[relPath];
      final passwordChanged =
          entry.password != null &&
          _attemptedPasswords[relPath] != entry.password &&
          status == _PdfLoadStatus.locked;
      if (_handles.containsKey(relPath) && !passwordChanged) continue;
      if (_openingPaths.contains(relPath)) continue;
      if (status == _PdfLoadStatus.locked && !passwordChanged) continue;
      if (status == _PdfLoadStatus.missing || status == _PdfLoadStatus.error) {
        continue;
      }
      unawaited(_openDocumentForEntry(entry));
    }
  }

  void _evictImagesForPath(String relPath) {
    final prefix = '$relPath#';
    final keysToRemove = _pageImageCache.keys
        .where((k) => k.startsWith(prefix))
        .toList();
    for (final k in keysToRemove) {
      final removed = _pageImageCache.remove(k);
      if (removed != null) {
        _cachedBytes -= removed.byteSize;
        removed.image.dispose();
      }
    }
  }

  void _retryAllFailures() {
    _failedPageKeys.clear();
    for (final entry in widget.entries) {
      final status = _statuses[entry.data.path];
      if (status == _PdfLoadStatus.missing || status == _PdfLoadStatus.error) {
        _retryEntry(entry);
      }
    }
    if (mounted) setState(() {});
    _scheduleVisibleRenders();
  }

  bool? _lastReportedProblem;

  void _reportLoadProblem() {
    final hasProblem =
        _failedPageKeys.isNotEmpty ||
        _statuses.values.any(
          (s) => s == _PdfLoadStatus.missing || s == _PdfLoadStatus.error,
        );
    if (_lastReportedProblem == hasProblem) return;
    _lastReportedProblem = hasProblem;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && mounted) widget.onLoadProblemChanged?.call(hasProblem);
    });
  }

  void _retryEntry(PdfBackgroundEntry entry) {
    if (_openingPaths.contains(entry.data.path)) return;
    _statuses.remove(entry.data.path);
    unawaited(_openDocumentForEntry(entry));
  }

  Future<void> _openDocumentForEntry(PdfBackgroundEntry entry) async {
    if (_disposed || !mounted) return;
    final service = ref.read(pdfBackgroundDocumentServiceProvider);
    final relPath = entry.data.path;
    final suppliedPassword = entry.password;
    _openingPaths.add(relPath);
    _statuses[relPath] = _PdfLoadStatus.loading;
    _attemptedPasswords[relPath] = suppliedPassword;
    try {
      final File? resolved =
          widget.storage.resolveFileSync(relPath) ??
          await widget.storage.resolveFile(relPath);
      if (_disposed || !mounted) return;
      if (resolved == null || !await resolved.exists()) {
        if (_disposed || !mounted) return;
        setState(() => _statuses[relPath] = _PdfLoadStatus.missing);
        return;
      }

      final handle = await service.openDocument(
        resolved.path,
        password: suppliedPassword,
      );
      if (_disposed || !mounted) {
        await handle?.dispose();
        return;
      }
      final stillNeeded = widget.entries.any((e) => e.data.path == relPath);
      if (!stillNeeded) {
        await handle?.dispose();
        return;
      }
      if (handle == null) {
        setState(() => _statuses[relPath] = _PdfLoadStatus.error);
        return;
      }

      _statuses[relPath] = _PdfLoadStatus.ready;
      final old = _handles[relPath];
      _handles[relPath] = handle;
      if (old != null) unawaited(old.dispose());
      widget.onDocumentOpened?.call(relPath, handle.pageCount);
      setState(() {});
      _scheduleVisibleRenders();
    } on PdfBackgroundPasswordRequiredException {
      if (_disposed || !mounted) return;
      setState(() => _statuses[relPath] = _PdfLoadStatus.locked);
      if (suppliedPassword != null) {
        widget.onPasswordRejected?.call(entry);
      } else {
        widget.onPasswordRequired?.call(entry);
      }
    } finally {
      _openingPaths.remove(relPath);
    }
  }

  List<_PageLayoutItem> _getLayoutItems(double width) {
    final safeWidth = width > 0 ? width : 320.0;
    final sigBuf = StringBuffer('${safeWidth.toStringAsFixed(1)}|');
    for (final e in widget.entries) {
      final h = _handles[e.data.path];
      sigBuf.write(
        '${e.documentOffset}:${e.data.path}:${h != null ? identityHashCode(h) : 0}:${h?.pageCount ?? e.data.pageCount},',
      );
    }
    final sig = sigBuf.toString();
    if (sig == _layoutSignature && _cachedLayoutItems.isNotEmpty) {
      return _cachedLayoutItems;
    }

    final items = <_PageLayoutItem>[];
    var y = 0.0;
    var globalPage = 0;

    for (var entryIdx = 0; entryIdx < widget.entries.length; entryIdx++) {
      final entry = widget.entries[entryIdx];
      final relPath = entry.data.path;
      final handle = _handles[relPath];
      final count = handle != null
          ? handle.pageCount
          : math.max(1, entry.data.pageCount);
      for (var i = 0; i < count; i++) {
        globalPage++;
        double pageHeight;
        if (handle != null && i < handle.pageSizes.length) {
          pageHeight = PdfBackgroundPagesLayer.computeFittedPageHeight(
            handle.pageSizes[i],
            safeWidth,
          );
        } else {
          pageHeight = safeWidth * _defaultAspectRatio;
        }
        items.add(
          _PageLayoutItem(
            entryIndex: entryIdx,
            pdfPath: relPath,
            pageIndex: i,
            globalPageNumber: globalPage,
            totalPagesInDoc: count,
            topY: y,
            height: pageHeight,
          ),
        );
        y += pageHeight + PdfBackgroundPagesLayer.pageGap;
      }
    }
    _layoutSignature = sig;
    _cachedLayoutItems = items;
    return items;
  }

  double _totalHeightFor(List<_PageLayoutItem> items) {
    if (items.isEmpty) return 0.0;
    final last = items.last;
    return last.topY + last.height;
  }

  String _cacheKey(String relPath, int pageIndex, int widthPx, int heightPx) =>
      '$relPath#$pageIndex#${widthPx}x$heightPx';

  String _pageFailureKey(String relPath, int pageIndex) =>
      '$relPath#$pageIndex';

  void _scheduleVisibleRenders() {
    if (_disposed || !mounted) return;
    final width = widget.contentWidth;
    if (width <= 0) return;

    final baseDpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.5;
    final items = _getLayoutItems(width);
    if (items.isEmpty) {
      _desiredRenderKeys = <String>{};
      _pendingRenderQueue.clear();
      return;
    }

    double viewportHeight = 900.0;
    if (widget.scrollController.hasClients) {
      final pos = widget.scrollController.position;
      if (pos.viewportDimension > 0) {
        viewportHeight = pos.viewportDimension;
      }
    }

    // BUG-100: Compute exact visible range relative to the Scrollable's
    // viewport origin (never clamp negative values to 0, so off-screen PDFs
    // below the fold don't falsely render their first pages).
    double relScrollStart = 0.0;
    double relScrollEnd = viewportHeight;
    final renderObj = context.findRenderObject();
    final scrollable = Scrollable.maybeOf(context);
    final viewportObj = scrollable?.context.findRenderObject();
    var pageScale = 1.0;
    if (renderObj is RenderBox && renderObj.hasSize) {
      if (viewportObj is RenderBox && viewportObj.hasSize) {
        // BUG-109: The note page may be scaled to the screen, so map the
        // viewport edges into this layer's own (logical) coordinates.
        final viewportTop = viewportObj.localToGlobal(Offset.zero);
        final viewportBottom = viewportObj.localToGlobal(
          Offset(0, viewportObj.size.height),
        );
        relScrollStart = renderObj.globalToLocal(viewportTop).dy;
        relScrollEnd = renderObj.globalToLocal(viewportBottom).dy;
        viewportHeight = math.max(1.0, relScrollEnd - relScrollStart);
        final scaled = renderObj.localToGlobal(const Offset(0, 100)).dy -
            renderObj.localToGlobal(Offset.zero).dy;
        if (scaled > 0) pageScale = scaled / 100;
      } else {
        final globalTop = renderObj.localToGlobal(Offset.zero).dy;
        relScrollStart = -globalTop;
        relScrollEnd = viewportHeight - globalTop;
      }
    }
    final bufferStart = relScrollStart - viewportHeight * 0.5;
    final bufferEnd = relScrollEnd + viewportHeight * 0.5;

    final visibleCandidates = <_PageLayoutItem>[];
    final bufferCandidates = <_PageLayoutItem>[];
    for (final item in items) {
      final bottomY = item.topY + item.height;
      if (bottomY >= relScrollStart && item.topY <= relScrollEnd) {
        visibleCandidates.add(item);
      } else if (bottomY >= bufferStart && item.topY <= bufferEnd) {
        bufferCandidates.add(item);
      }
    }

    // BUG-100: Guarantee ALL visible pages fit inside the shared budget by
    // scaling down render DPR when many thin pages are simultaneously visible.
    // Render at the on-screen resolution of the (possibly scaled) page.
    var effectiveDpr = (baseDpr * pageScale).clamp(1.0, 2.0);
    if (visibleCandidates.isNotEmpty) {
      var visibleBytesAtBase = 0;
      for (final item in visibleCandidates) {
        final px = PdfBackgroundPagesLayer.computeRenderPixelSize(
          width,
          item.height,
          effectiveDpr,
        );
        visibleBytesAtBase += px.widthPx * px.heightPx * 4;
      }
      if (visibleBytesAtBase > _layerBudgetBytes) {
        final ratio = math.sqrt(_layerBudgetBytes / visibleBytesAtBase);
        effectiveDpr = math.max(0.25, effectiveDpr * ratio);
      }
    }
    _activeRenderDpr = effectiveDpr;

    final desiredKeys = <String>{};
    final jobsToEnqueue = <_PendingRenderJob>[];
    var projectedBytes = 0;

    void consider(_PageLayoutItem item, {required bool isVisible}) {
      if (!isVisible) {
        final maxTotal = math.max(
          _maxCachedPages,
          visibleCandidates.length + 2,
        );
        if (desiredKeys.length >= maxTotal) return;
      }
      final handle = _handles[item.pdfPath];
      if (handle == null) return;
      if (_failedPageKeys.contains(
        _pageFailureKey(item.pdfPath, item.pageIndex),
      )) {
        return;
      }
      final renderPx = PdfBackgroundPagesLayer.computeRenderPixelSize(
        width,
        item.height,
        effectiveDpr,
      );
      final estBytes = renderPx.widthPx * renderPx.heightPx * 4;
      if (!isVisible &&
          desiredKeys.isNotEmpty &&
          projectedBytes + estBytes > _layerBudgetBytes) {
        return;
      }
      final key = _cacheKey(
        item.pdfPath,
        item.pageIndex,
        renderPx.widthPx,
        renderPx.heightPx,
      );
      if (!desiredKeys.add(key)) return;
      projectedBytes += estBytes;

      if (_pageImageCache.containsKey(key)) {
        // Touch LRU entry.
        final cached = _pageImageCache.remove(key)!;
        _pageImageCache[key] = cached;
        return;
      }
      if (_inFlightRenderKeys.contains(key)) return;
      jobsToEnqueue.add(
        _PendingRenderJob(
          handle: handle,
          pdfPath: item.pdfPath,
          pageIndex: item.pageIndex,
          cacheKey: key,
          widthPx: renderPx.widthPx,
          heightPx: renderPx.heightPx,
        ),
      );
    }

    for (final item in visibleCandidates) {
      consider(item, isVisible: true);
    }
    for (final item in bufferCandidates) {
      consider(item, isVisible: false);
    }

    _desiredRenderKeys = desiredKeys;
    _pendingRenderQueue
      ..clear()
      ..addAll(jobsToEnqueue);
    _pumpRenderQueue();
  }

  void _pumpRenderQueue() {
    while (!_disposed &&
        _globalInFlightRenders < _maxConcurrentRenders &&
        _pendingRenderQueue.isNotEmpty) {
      final job = _pendingRenderQueue.removeAt(0);
      if (!_desiredRenderKeys.contains(job.cacheKey) ||
          _pageImageCache.containsKey(job.cacheKey) ||
          _inFlightRenderKeys.contains(job.cacheKey)) {
        continue;
      }
      unawaited(_renderAndCachePage(job));
    }
    if (!_disposed &&
        _pendingRenderQueue.isNotEmpty &&
        !_globalWaitingPumpers.contains(_pumpRenderQueue)) {
      _globalWaitingPumpers.add(_pumpRenderQueue);
    }
  }

  Future<void> _renderAndCachePage(_PendingRenderJob job) async {
    _inFlightRenderKeys.add(job.cacheKey);
    _globalInFlightRenders++;
    try {
      final image = await job.handle.renderPage(
        job.pageIndex,
        widthPx: job.widthPx,
        heightPx: job.heightPx,
      );
      if (image == null) {
        // BUG-95: Surface per-page render failures with a Retry action instead
        // of leaving a silent blank page.
        if (!_disposed &&
            mounted &&
            _desiredRenderKeys.contains(job.cacheKey)) {
          _failedPageKeys.add(_pageFailureKey(job.pdfPath, job.pageIndex));
          setState(() {});
        }
        return;
      }
      // PERF-10: Discard stale renders if the page scrolled out of the active
      // desired set while rendering.
      if (_disposed || !mounted || !_desiredRenderKeys.contains(job.cacheKey)) {
        image.dispose();
        return;
      }
      _failedPageKeys.remove(_pageFailureKey(job.pdfPath, job.pageIndex));
      final byteSize = image.width * image.height * 4;
      final existing = _pageImageCache.remove(job.cacheKey);
      if (existing != null) {
        _cachedBytes -= existing.byteSize;
        existing.image.dispose();
      }
      _pageImageCache[job.cacheKey] = _CachedPageEntry(
        image: image,
        byteSize: byteSize,
      );
      _cachedBytes += byteSize;

      // Evict ONLY entries outside _desiredRenderKeys so visible pages are
      // never evicted while in view (eliminates idle render thrashing).
      final maxPages = math.max(_maxCachedPages, _desiredRenderKeys.length);
      while (_pageImageCache.length > maxPages ||
          _cachedBytes > _layerBudgetBytes) {
        final evictKey = _pageImageCache.keys.firstWhere(
          (k) => !_desiredRenderKeys.contains(k),
          orElse: () => '',
        );
        if (evictKey.isEmpty) break;
        final evicted = _pageImageCache.remove(evictKey);
        if (evicted != null) {
          _cachedBytes -= evicted.byteSize;
          evicted.image.dispose();
        }
      }
      if (mounted) setState(() {});
    } finally {
      _inFlightRenderKeys.remove(job.cacheKey);
      _globalInFlightRenders = math.max(0, _globalInFlightRenders - 1);
      if (!_disposed && mounted) {
        _pumpRenderQueue();
      }
      if (_globalInFlightRenders < _maxConcurrentRenders &&
          _globalWaitingPumpers.isNotEmpty) {
        final next = _globalWaitingPumpers.removeAt(0);
        next();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    final width = widget.contentWidth;
    final items = _getLayoutItems(width);
    final totalHeight = _totalHeightFor(items);

    if ((totalHeight - _lastReportedHeight).abs() > 0.5) {
      _lastReportedHeight = totalHeight;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          widget.onTotalHeightChanged?.call(totalHeight);
          _scheduleVisibleRenders();
        }
      });
    } else if (_desiredRenderKeys.isEmpty && _handles.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          _scheduleVisibleRenders();
        }
      });
    }

    if (items.isEmpty) {
      _reportLoadProblem();
      return const SizedBox.shrink();
    }

    final dpr = _activeRenderDpr > 0
        ? _activeRenderDpr
        : (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.5);

    final content = SizedBox(
      key: const Key('pdf_background_pages_layer'),
      width: width,
      height: totalHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var idx = 0; idx < items.length; idx++) ...[
            if (idx > 0)
              const SizedBox(height: PdfBackgroundPagesLayer.pageGap),
            _buildPageBox(
              theme: theme,
              strings: strings,
              item: items[idx],
              index: idx,
              width: width,
              dpr: dpr,
            ),
          ],
        ],
      ),
    );

    _reportLoadProblem();
    // BUG-107: Pages are paper behind the note body. They never take taps, so
    // blank paper behaves like blank note space (P3 tap-to-type).
    return IgnorePointer(child: content);
  }

  Widget _buildHighlightedPageText({
    required ThemeData theme,
    required String text,
    required TextStyle baseStyle,
    required List<PdfTextSearchHighlight> highlights,
    required Key textKey,
  }) {
    if (highlights.isEmpty) {
      return Text(text, key: textKey, style: baseStyle);
    }
    final isDark = theme.brightness == Brightness.dark;
    final activeBg = isDark ? const Color(0xCCFFB300) : const Color(0xCCFF9800);
    final inactiveBg = isDark
        ? const Color(0x88FFE082)
        : const Color(0x99FFF176);

    final sorted = List<PdfTextSearchHighlight>.of(highlights)
      ..sort((a, b) => a.start.compareTo(b.start));
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final h in sorted) {
      final start = h.start.clamp(0, text.length);
      final end = h.end.clamp(start, text.length);
      if (start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, start)));
      }
      if (end > start) {
        spans.add(
          TextSpan(
            text: text.substring(start, end),
            style: TextStyle(
              backgroundColor: h.isActive ? activeBg : inactiveBg,
            ),
          ),
        );
        cursor = end;
      }
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      key: textKey,
    );
  }

  Widget _buildPageBox({
    required ThemeData theme,
    required AppStrings strings,
    required _PageLayoutItem item,
    required int index,
    required double width,
    required double dpr,
  }) {
    final latestEntry = _latestEntryFor(item.entryIndex, item.pdfPath);
    if (latestEntry == null) return const SizedBox.shrink();

    final renderPx = PdfBackgroundPagesLayer.computeRenderPixelSize(
      width,
      item.height,
      dpr,
    );
    final cacheKey = _cacheKey(
      item.pdfPath,
      item.pageIndex,
      renderPx.widthPx,
      renderPx.heightPx,
    );
    final cached = _pageImageCache[cacheKey];
    final status = _statuses[item.pdfPath] ?? _PdfLoadStatus.loading;
    final pageRenderFailed =
        cached == null &&
        _failedPageKeys.contains(_pageFailureKey(item.pdfPath, item.pageIndex));
    final pageNumber = item.pageIndex + 1;
    final pageTexts = <(int, PdfPageText)>[];
    for (var i = 0; i < latestEntry.data.texts.length; i++) {
      final t = latestEntry.data.texts[i];
      if (t.page == pageNumber) {
        pageTexts.add((i, t));
      }
    }

    // BUG-101: Paint border as foregroundDecoration so RawImage fills 100% of
    // [width] without losing 2 dp to inner border insets.
    Widget backgroundSurface = Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cached != null)
            RawImage(
              image: cached.image,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium,
            )
          else if (status == _PdfLoadStatus.locked)
            Center(
              child: Icon(
                Icons.lock_outline_rounded,
                size: 36,
                color: theme.colorScheme.outline,
              ),
            )
          else if (status == _PdfLoadStatus.missing ||
              status == _PdfLoadStatus.error ||
              pageRenderFailed)
            Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(120.0, width - 24.0),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 28,
                          color: theme.colorScheme.error,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          status == _PdfLoadStatus.missing
                              ? strings.attachmentMissing
                              : strings.pdfLoadError,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (status == _PdfLoadStatus.loading && index == 0)
            const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          Positioned(
            right: 8,
            bottom: 6,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$pageNumber/${item.totalPagesInDoc}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    backgroundSurface = ColorFiltered(
      colorFilter: widget.darkModeInvert ? _darkInvertFilter : _identityFilter,
      child: backgroundSurface,
    );

    return SizedBox(
      key: Key('pdf_background_page_$index'),
      width: width,
      height: item.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          backgroundSurface,
          // Saved page-anchored texts from earlier versions stay visible and
          // searchable, read-only (BUG-92, BUG-99, BUG-107).
          for (final (textIdx, t) in pageTexts)
            Positioned(
              left: t.x * width,
              top: t.y * item.height,
              child: ConstrainedBox(
                key: widget.activeSearchTextIndex == textIdx
                    ? _activeSearchTextKey
                    : null,
                constraints: BoxConstraints(
                  maxWidth: math.max(40.0, width - t.x * width - 8.0),
                ),
                child: _buildHighlightedPageText(
                  theme: theme,
                  text: t.text,
                  textKey: Key('pdf_page_text_${pageNumber}_$textIdx'),
                  highlights:
                      widget.searchHighlightsByTextIndex[textIdx] ??
                      const <PdfTextSearchHighlight>[],
                  baseStyle: TextStyle(
                    fontSize: (t.font * width).clamp(11.0, 48.0),
                    color: theme.colorScheme.onSurface,
                    height: 1.25,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
