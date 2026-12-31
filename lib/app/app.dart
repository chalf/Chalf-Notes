import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/note_list/note_list_screen.dart';
import '../features/pdf_reader/external_pdf_service.dart';
import '../features/pdf_reader/pdf_reader_screen.dart';
import 'app_settings.dart';
import 'l10n.dart';
import 'theme.dart';

class ChalfNotesApp extends ConsumerStatefulWidget {
  const ChalfNotesApp({super.key});

  @override
  ConsumerState<ChalfNotesApp> createState() => _ChalfNotesAppState();
}

class _ChalfNotesAppState extends ConsumerState<ChalfNotesApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<ExternalPdfRequest>? _externalPdfSub;
  StreamSubscription<String>? _alreadyOpenSub;
  StreamSubscription<String>? _externalErrorSub;
  final Set<String> _handledRequestIds = <String>{};

  @override
  void initState() {
    super.initState();
    final externalPdf = ref.read(externalPdfServiceProvider);
    _externalPdfSub = externalPdf.incomingStream.listen(_openExternalPdf);
    _alreadyOpenSub = externalPdf.alreadyOpenStream.listen(
      _handleExternalPdfAlreadyOpen,
    );
    _externalErrorSub = externalPdf.errorStream.listen(_showExternalPdfError);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_markReadyAndDrainExternalPdfs());
    });
  }

  Future<void> _markReadyAndDrainExternalPdfs() async {
    final service = ref.read(externalPdfServiceProvider);
    final pending = await service.markReadyAndConsumePending();
    if (!mounted) return;
    for (final req in pending) {
      _openExternalPdf(req);
    }
  }

  void _handleExternalPdfAlreadyOpen(String sourceKey) {
    final nav = _navigatorKey.currentState;
    if (nav != null && sourceKey.isNotEmpty) {
      ActivePdfReaderRegistry.bringToFront(nav, sourceKey: sourceKey);
    }
    _showPdfAlreadyOpenSnackBar();
  }

  void _showPdfAlreadyOpenSnackBar() {
    final ctx = _navigatorKey.currentContext;
    if (ctx == null) return;
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(AppStrings.of(ctx).pdfAlreadyOpen)),
      );
  }

  void _showExternalPdfError(String code) {
    final ctx = _navigatorKey.currentContext;
    if (ctx == null) return;
    final strings = AppStrings.of(ctx);
    final msg = switch (code) {
      'too_large' => strings.attachmentTooLarge,
      'invalid_pdf' => strings.pdfLoadError,
      _ => strings.attachmentImportFailed,
    };
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  void _openExternalPdf(ExternalPdfRequest req) {
    final service = ref.read(externalPdfServiceProvider);
    if (req.requestId.isNotEmpty) {
      if (!_handledRequestIds.add(req.requestId)) {
        return;
      }
      unawaited(service.acknowledgeRequest(req.requestId));
    }

    final nav = _navigatorKey.currentState;
    if (nav == null) return;

    if (ActivePdfReaderRegistry.isOpen(
      req.path,
      sourceKey: req.sourceKey.isEmpty ? null : req.sourceKey,
    )) {
      // Release any duplicate staged copy immediately (BUG-80).
      if (!ActivePdfReaderRegistry.isPathOpen(req.path)) {
        unawaited(
          service.releaseExternalPdf(path: req.path),
        );
      }
      ActivePdfReaderRegistry.bringToFront(
        nav,
        sourceKey: req.sourceKey.isEmpty ? null : req.sourceKey,
        filePath: req.path,
      );
      _showPdfAlreadyOpenSnackBar();
      return;
    }

    final resolvedSourceKey = req.sourceKey.isEmpty ? null : req.sourceKey;
    final sessionKey = ActivePdfReaderRegistry.obtainSessionKey(
      req.path,
      sourceKey: resolvedSourceKey,
    );
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => PdfReaderScreen(
          key: sessionKey,
          filePath: req.path,
          title: req.fileName,
          sourceKey: resolvedSourceKey,
          isExternalTemp: true,
          showSaveToNoteAction: true,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _externalPdfSub?.cancel();
    _alreadyOpenSub?.cancel();
    _externalErrorSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);

    return MaterialApp(
      title: 'Chalf Notes',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _messengerKey,
      theme: ChalfTheme.light(),
      darkTheme: ChalfTheme.dark(),
      themeMode: settings.themeMode,
      locale: settings.locale,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      supportedLocales: const [Locale('vi'), Locale('en')],
      home: const NoteListScreen(),
    );
  }
}
