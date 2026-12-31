// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../app/l10n.dart';
import '../../../data/attachment_storage.dart';
import '../../../domain/embeds.dart';
import '../pdf/pdf_background_pages_layer.dart';
import '../pdf/pdf_runs_controller.dart';

export '../pdf/pdf_background_pages_layer.dart' show PdfTextSearchHighlight;
export '../pdf/pdf_runs_controller.dart' show PdfRunsController;

/// Renders a `pdf` embed as an invisible anchor in the note body.
///
/// Like Samsung Notes, an inserted PDF is a fixed background: its pages are
/// painted by [PdfRunsBackground] at the stored [PdfEmbedData.top], behind the
/// Quill text, and typing above them never pushes them down. There is no
/// remove button; Undo removes a PDF that was just inserted. Taps on the
/// paper reach the note body (P3 tap-to-type).
class NotePdfEmbedBuilder extends EmbedBuilder {
  const NotePdfEmbedBuilder({required this.runsController});

  final PdfRunsController runsController;

  @override
  String get key => NoteEmbedTypes.pdf;

  @override
  bool get expanded => true;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = PdfEmbedData.tryFromPayload(embedContext.node.value.data);
    if (data == null) return const SizedBox.shrink();

    return _PdfAnchor(
      key: ValueKey('pdf-anchor-${data.path}'),
      documentOffset: embedContext.node.documentOffset,
      data: data,
      readOnly: embedContext.readOnly,
      runsController: runsController,
    );
  }
}

class _PdfAnchor extends StatefulWidget {
  const _PdfAnchor({
    super.key,
    required this.documentOffset,
    required this.data,
    required this.readOnly,
    required this.runsController,
  });

  final int documentOffset;
  final PdfEmbedData data;
  final bool readOnly;
  final PdfRunsController runsController;

  @override
  State<_PdfAnchor> createState() => _PdfAnchorState();
}

class _PdfAnchorState extends State<_PdfAnchor> {
  late PdfRun _run;

  @override
  void initState() {
    super.initState();
    _run = _attach(widget.runsController);
  }

  PdfRun _attach(PdfRunsController controller) => controller.attach(
    data: widget.data,
    documentOffset: widget.documentOffset,
    readOnly: widget.readOnly,
  );

  @override
  void didUpdateWidget(covariant _PdfAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runsController != widget.runsController ||
        oldWidget.data.path != widget.data.path) {
      oldWidget.runsController.detach(_run);
      _run = _attach(widget.runsController);
      return;
    }
    widget.runsController.update(
      _run,
      data: widget.data,
      documentOffset: widget.documentOffset,
      readOnly: widget.readOnly,
    );
  }

  @override
  void dispose() {
    widget.runsController.detach(_run);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(key: _run.anchorKey, width: double.infinity, height: 0);
  }
}

/// Small unlock / retry chips drawn over the top-left corner of a PDF that is
/// locked or failed to load. Only the chips take taps; the rest of the paper
/// stays free for typing.
class PdfRunsActionsLayer extends StatelessWidget {
  const PdfRunsActionsLayer({super.key, required this.controller});

  final PdfRunsController controller;

  Future<void> _promptUnlockPassword(BuildContext context, PdfRun run) async {
    final strings = AppStrings.of(context);
    final entered = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PdfPasswordPromptDialog(
        title: strings.pdfPasswordTitle,
        hintText: strings.pdfPasswordHint,
        confirmLabel: strings.pdfUnlockAction,
        cancelLabel: strings.cancelAction,
      ),
    );
    if (entered == null || entered.isEmpty) return;
    // BUG-93: Keep the unlock chip until the page layer confirms success.
    run.password = entered;
    controller.markChanged();
  }

  void _retry(PdfRun run) {
    run
      ..hasLoadProblem = false
      ..retryEpoch += 1;
    controller.markChanged();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final strings = AppStrings.of(context);
        final chips = <Widget>[];
        for (final run in controller.orderedRuns) {
          final top = run.runTop;
          if (top == null || run.readOnly) continue;
          final showUnlock = run.requiresPassword && !run.isUnlocked;
          final showRetry = run.hasLoadProblem && !showUnlock;
          if (!showUnlock && !showRetry) continue;
          chips.add(
            Positioned(
              key: ObjectKey(run),
              top: top + 8,
              left: 8,
              child: Material(
                color: theme.colorScheme.surfaceContainerHigh,
                elevation: 1,
                borderRadius: BorderRadius.circular(18),
                child: showUnlock
                    ? TextButton.icon(
                        key: const Key('pdf_unlock_background_button'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(36, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _promptUnlockPassword(context, run),
                        icon: const Icon(Icons.lock_outline_rounded, size: 16),
                        label: Text(strings.pdfUnlockAction),
                      )
                    : Tooltip(
                        message: strings.pdfRetryAction,
                        child: InkResponse(
                          key: const Key('pdf_background_retry_button'),
                          radius: 20,
                          onTap: () => _retry(run),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Icons.refresh_rounded,
                              size: 20,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          );
        }
        if (chips.isEmpty) return const SizedBox.shrink();
        return Stack(clipBehavior: Clip.none, children: chips);
      },
    );
  }
}

/// Paints every PDF run's pages behind the note body at their fixed
/// positions from [PdfRunsController]. Never receives pointer events:
/// taps on the paper reach the Quill body and P3 tap-to-type.
class PdfRunsBackground extends StatelessWidget {
  const PdfRunsBackground({
    super.key,
    required this.controller,
    required this.storage,
    required this.scrollController,
    this.searchHighlightsForPdf,
    this.activeSearchTextForPdf,
    this.searchNavigationEpoch = 0,
  });

  final PdfRunsController controller;
  final AttachmentStorage storage;
  final ScrollController scrollController;
  final Map<int, List<PdfTextSearchHighlight>> Function(int documentOffset)?
  searchHighlightsForPdf;
  final int? Function(int documentOffset)? activeSearchTextForPdf;
  final int searchNavigationEpoch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          return ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final runs = controller.orderedRuns
                  .where((r) => r.runTop != null)
                  .toList(growable: false);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final run in runs)
                    Positioned(
                      key: ObjectKey(run),
                      top: run.runTop,
                      left: 0,
                      width: constraints.maxWidth,
                      child: PdfBackgroundPagesLayer(
                        entries: <PdfBackgroundEntry>[
                          PdfBackgroundEntry(
                            documentOffset: run.documentOffset,
                            data: run.data,
                            password: run.password,
                          ),
                        ],
                        storage: storage,
                        scrollController: scrollController,
                        contentWidth: constraints.maxWidth,
                        darkModeInvert: theme.brightness == Brightness.dark,
                        readOnly: run.readOnly,
                        retryEpoch: run.retryEpoch,
                        searchHighlightsByTextIndex:
                            searchHighlightsForPdf?.call(run.documentOffset) ??
                            const <int, List<PdfTextSearchHighlight>>{},
                        activeSearchTextIndex: activeSearchTextForPdf?.call(
                          run.documentOffset,
                        ),
                        searchNavigationEpoch: searchNavigationEpoch,
                        onTotalHeightChanged: (height) {
                          if ((height - run.runHeight).abs() > 0.5) {
                            run.runHeight = height;
                            controller.markChanged();
                          }
                        },
                        onLoadProblemChanged: (hasProblem) {
                          if (run.hasLoadProblem != hasProblem) {
                            run.hasLoadProblem = hasProblem;
                            controller.markChanged();
                          }
                        },
                        onDocumentOpened: (relPath, pageCount) {
                          if (relPath != run.data.path) return;
                          run
                            ..isUnlocked = true
                            ..requiresPassword = false
                            ..actualPageCount = pageCount;
                          controller.markChanged();
                        },
                        onPasswordRequired: (_) {
                          run
                            ..requiresPassword = true
                            ..isUnlocked = false;
                          controller.markChanged();
                        },
                        onPasswordRejected: (_) {
                          run
                            ..password = null
                            ..requiresPassword = true
                            ..isUnlocked = false;
                          controller.markChanged();
                          ScaffoldMessenger.maybeOf(context)
                            ?..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(content: Text(strings.pdfWrongPassword)),
                            );
                        },
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _PdfPasswordPromptDialog extends StatefulWidget {
  const _PdfPasswordPromptDialog({
    required this.title,
    required this.hintText,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  final String title;
  final String hintText;
  final String confirmLabel;
  final String cancelLabel;

  @override
  State<_PdfPasswordPromptDialog> createState() =>
      _PdfPasswordPromptDialogState();
}

class _PdfPasswordPromptDialogState extends State<_PdfPasswordPromptDialog> {
  final TextEditingController _controller = TextEditingController();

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
        key: const Key('pdf_bg_password_input'),
        controller: _controller,
        obscureText: true,
        autofocus: true,
        decoration: InputDecoration(
          hintText: widget.hintText,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (val) => Navigator.of(context).pop(val),
      ),
      actions: [
        TextButton(
          key: const Key('pdf_bg_password_cancel'),
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          key: const Key('pdf_bg_password_confirm'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
