// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/l10n.dart';
import 'note_search_controller.dart';

/// In-note search bar with query input, `"i/N"` match counter, previous/next
/// navigation buttons, and close button (rules R7, R8, R9).
///
/// Supports a [compact] single-line chrome mode for ultra-tight vertical
/// viewports (such as landscape phones with an open software keyboard, BUG-30)
/// as well as narrow screens (320–360dp) and large system font scales (2.0x–2.5x).
class EditorSearchBar extends StatefulWidget {
  const EditorSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    this.compact = false,
  });

  final NoteSearchController controller;
  final FocusNode focusNode;
  final bool compact;

  @override
  State<EditorSearchBar> createState() => _EditorSearchBarState();
}

class _EditorSearchBarState extends State<EditorSearchBar> {
  late final TextEditingController _textController;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.controller.query);
    widget.controller.addListener(_syncFromController);
  }

  @override
  void didUpdateWidget(covariant EditorSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
      _syncFromController();
    }
  }

  void _syncFromController() {
    if (_textController.text != widget.controller.query) {
      _textController.value = TextEditingValue(
        text: widget.controller.query,
        selection: TextSelection.collapsed(
          offset: widget.controller.query.length,
        ),
      );
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final counter = widget.controller.counterLabel;
    final hasHits = widget.controller.hasHits;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final isCompact = widget.compact;

    final btnConstraints = isCompact
        ? const BoxConstraints(minWidth: 32, minHeight: 32)
        : const BoxConstraints(minWidth: 38, minHeight: 38);
    final btnPadding = isCompact
        ? const EdgeInsets.all(4)
        : const EdgeInsets.all(8);

    return Material(
      color: isCompact
          ? Colors.transparent
          : theme.colorScheme.surfaceContainerLow,
      elevation: 0,
      child: Container(
        decoration: isCompact
            ? null
            : BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
              ),
        padding: EdgeInsets.symmetric(
          horizontal: isCompact ? 8 : 12,
          vertical: isCompact ? 2 : 6,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final useTwoRows =
                !isCompact && constraints.maxWidth < 380 && textScale >= 1.6;

            final inputField = Focus(
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  widget.controller.close();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
                key: const Key('editor_search_field'),
                controller: _textController,
                focusNode: widget.focusNode,
                textInputAction: TextInputAction.search,
                maxLines: 1,
                style: isCompact ? theme.textTheme.bodyMedium : null,
                onChanged: (value) => widget.controller.setQuery(value),
                onSubmitted: (_) {
                  if (!widget.controller.isSearching &&
                      widget.controller.hasHits) {
                    widget.controller.next();
                  } else {
                    widget.controller.setQuery(
                      _textController.text,
                      immediate: true,
                    );
                  }
                },
                decoration: InputDecoration(
                  hintText: strings.searchInNoteHint,
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: isCompact ? 18 : 20,
                  ),
                  prefixIconConstraints: BoxConstraints(
                    minWidth: isCompact ? 30 : 36,
                    minHeight: isCompact ? 28 : 36,
                  ),
                  suffixIcon: _textController.text.isNotEmpty
                      ? IconButton(
                          tooltip: strings.searchClearTooltip,
                          icon: Icon(
                            Icons.cancel_rounded,
                            size: isCompact ? 16 : 18,
                          ),
                          padding: EdgeInsets.zero,
                          constraints: BoxConstraints(
                            minWidth: isCompact ? 28 : 34,
                            minHeight: isCompact ? 28 : 34,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            _textController.clear();
                            widget.controller.setQuery('', immediate: true);
                            widget.focusNode.requestFocus();
                          },
                        )
                      : null,
                  isDense: true,
                  filled: true,
                  fillColor: theme.colorScheme.surface,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: isCompact ? 5 : 8,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(isCompact ? 10 : 12),
                    borderSide: BorderSide(
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(isCompact ? 10 : 12),
                    borderSide: BorderSide(
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                ),
              ),
            );

            final controls = MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(
                  textScale.clamp(1.0, isCompact ? 1.15 : 1.3),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (counter.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        counter,
                        key: const Key('editor_search_counter'),
                        maxLines: 1,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: hasHits
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.error,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  IconButton(
                    key: const Key('editor_search_prev'),
                    tooltip: strings.searchPreviousTooltip,
                    icon: const Icon(Icons.keyboard_arrow_up_rounded),
                    padding: btnPadding,
                    constraints: btnConstraints,
                    visualDensity: VisualDensity.compact,
                    onPressed: hasHits ? widget.controller.previous : null,
                  ),
                  IconButton(
                    key: const Key('editor_search_next'),
                    tooltip: strings.searchNextTooltip,
                    icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    padding: btnPadding,
                    constraints: btnConstraints,
                    visualDensity: VisualDensity.compact,
                    onPressed: hasHits ? widget.controller.next : null,
                  ),
                  IconButton(
                    key: const Key('editor_search_close'),
                    tooltip: strings.searchCloseTooltip,
                    icon: const Icon(Icons.close_rounded),
                    padding: btnPadding,
                    constraints: btnConstraints,
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.controller.close,
                  ),
                ],
              ),
            );

            if (useTwoRows) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  inputField,
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: controls,
                  ),
                ],
              );
            }

            return Row(
              children: [
                Expanded(child: inputField),
                const SizedBox(width: 4),
                controls,
              ],
            );
          },
        ),
      ),
    );
  }
}
