import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../app/app_settings.dart';
import '../../app/l10n.dart';
import '../../data/providers.dart';
import '../../domain/note.dart';
import '../editor/editor_screen.dart';

class NoteListScreen extends ConsumerStatefulWidget {
  const NoteListScreen({super.key});

  @override
  ConsumerState<NoteListScreen> createState() => _NoteListScreenState();
}

class _NoteListScreenState extends ConsumerState<NoteListScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _searchDebounce;
  bool _isSearching = false;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _openSearch() {
    if (_isSearching) return;
    setState(() => _isSearching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _closeSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    ref.read(noteSearchQueryProvider.notifier).clear();
    if (_isSearching) {
      setState(() => _isSearching = false);
    }
  }

  void _clearSearchQuery() {
    _searchDebounce?.cancel();
    _searchController.clear();
    ref.read(noteSearchQueryProvider.notifier).clear();
    setState(() {});
    _searchFocusNode.requestFocus();
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      ref.read(noteSearchQueryProvider.notifier).clear();
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      ref.read(noteSearchQueryProvider.notifier).setQuery(value);
    });
  }

  void _onSearchSubmitted(String value) {
    _searchDebounce?.cancel();
    ref.read(noteSearchQueryProvider.notifier).setQuery(value);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final notesAsync = ref.watch(notesListProvider);
    final sortOrder = ref.watch(noteSortOrderProvider);
    final activeQuery = ref.watch(noteSearchQueryProvider);
    final theme = Theme.of(context);
    final count = notesAsync.asData?.value.length;

    return PopScope(
      canPop: !_isSearching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isSearching) {
          _closeSearch();
        }
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final textScale = MediaQuery.textScalerOf(context).scale(1.0);
              final isTablet = width >= 640;
              final crossAxisCount = width >= 1024 ? 3 : (isTablet ? 2 : 1);
              final horizontalPad = isTablet ? 24.0 : 16.0;
              final appBarHeight = math.max(
                68.0,
                MediaQuery.textScalerOf(context).scale(40) + 28,
              );
              final gridCardExtent =
                  168.0 + (textScale - 1.0).clamp(0.0, 2.0) * 116.0;

              return CustomScrollView(
                slivers: [
                  SliverAppBar(
                    pinned: true,
                    toolbarHeight: appBarHeight,
                    titleSpacing: _isSearching ? 4 : horizontalPad,
                    leading: _isSearching
                        ? IconButton(
                            tooltip: strings.searchCloseTooltip,
                            icon: const Icon(Icons.arrow_back_rounded),
                            onPressed: _closeSearch,
                          )
                        : null,
                    title: _isSearching
                        ? TextField(
                            key: const Key('note_list_search_field'),
                            controller: _searchController,
                            focusNode: _searchFocusNode,
                            textInputAction: TextInputAction.search,
                            maxLines: 1,
                            onChanged: _onSearchChanged,
                            onSubmitted: _onSearchSubmitted,
                            decoration: InputDecoration(
                              hintText: strings.searchNotesHint,
                              border: InputBorder.none,
                              isDense: true,
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                strings.appTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (count != null && count > 0)
                                Text(
                                  strings.noteCount(count),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                            ],
                          ),
                    actions: _isSearching
                        ? [
                            if (_searchController.text.isNotEmpty)
                              IconButton(
                                tooltip: strings.searchClearTooltip,
                                icon: const Icon(Icons.close_rounded),
                                onPressed: _clearSearchQuery,
                              ),
                            const SizedBox(width: 8),
                          ]
                        : [
                            IconButton(
                              key: const Key('note_list_search_button'),
                              tooltip: strings.searchTooltip,
                              icon: const Icon(Icons.search_rounded),
                              onPressed: _openSearch,
                            ),
                            PopupMenuButton<NoteSortOrder>(
                              tooltip: strings.sortTooltip,
                              icon: const Icon(Icons.swap_vert_rounded),
                              initialValue: sortOrder,
                              onSelected: (order) {
                                ref
                                    .read(noteSortOrderProvider.notifier)
                                    .setSortOrder(order);
                              },
                              itemBuilder: (context) => [
                                _sortItem(
                                  context,
                                  NoteSortOrder.updatedDesc,
                                  strings.sortUpdatedDesc,
                                  sortOrder,
                                ),
                                _sortItem(
                                  context,
                                  NoteSortOrder.updatedAsc,
                                  strings.sortUpdatedAsc,
                                  sortOrder,
                                ),
                                _sortItem(
                                  context,
                                  NoteSortOrder.createdDesc,
                                  strings.sortCreatedDesc,
                                  sortOrder,
                                ),
                                _sortItem(
                                  context,
                                  NoteSortOrder.titleAsc,
                                  strings.sortTitleAsc,
                                  sortOrder,
                                ),
                              ],
                            ),
                            IconButton(
                              tooltip: strings.settingsTooltip,
                              icon: const Icon(Icons.tune_rounded),
                              onPressed: () => _showSettingsSheet(context),
                            ),
                            SizedBox(width: math.max(0.0, horizontalPad - 8)),
                          ],
                  ),
                  ...notesAsync.when(
                    loading: () => const [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    ],
                    error: (err, _) => [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(strings.loadError(err)),
                          ),
                        ),
                      ),
                    ],
                    data: (notes) {
                      if (notes.isEmpty) {
                        if (activeQuery.trim().isNotEmpty) {
                          return [
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: _EmptySearchView(
                                strings: strings,
                                query: activeQuery.trim(),
                                onClear: _clearSearchQuery,
                              ),
                            ),
                          ];
                        }
                        return [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _EmptyNotesView(
                              strings: strings,
                              onCreate: () =>
                                  _openEditor(context, ref, strings),
                            ),
                          ),
                        ];
                      }

                      final openQuery = activeQuery.trim().isNotEmpty
                          ? activeQuery.trim()
                          : null;

                      if (crossAxisCount == 1) {
                        return [
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              horizontalPad,
                              8,
                              horizontalPad,
                              104,
                            ),
                            sliver: SliverList.separated(
                              itemCount: notes.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 12),
                              itemBuilder: (context, index) {
                                final note = notes[index];
                                return _NoteListCard(
                                  note: note,
                                  strings: strings,
                                  isGrid: false,
                                  onTap: () => _openEditor(
                                    context,
                                    ref,
                                    strings,
                                    noteId: note.id,
                                    initialSearchQuery: openQuery,
                                  ),
                                  onDelete: () => _deleteNoteWithUndo(
                                    context,
                                    ref,
                                    note,
                                    strings,
                                  ),
                                );
                              },
                            ),
                          ),
                        ];
                      }

                      return [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontalPad,
                            12,
                            horizontalPad,
                            104,
                          ),
                          sliver: SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: crossAxisCount,
                                  mainAxisSpacing: 16,
                                  crossAxisSpacing: 16,
                                  mainAxisExtent: gridCardExtent,
                                ),
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final note = notes[index];
                                return _NoteListCard(
                                  note: note,
                                  strings: strings,
                                  isGrid: true,
                                  onTap: () => _openEditor(
                                    context,
                                    ref,
                                    strings,
                                    noteId: note.id,
                                    initialSearchQuery: openQuery,
                                  ),
                                  onDelete: () => _deleteNoteWithUndo(
                                    context,
                                    ref,
                                    note,
                                    strings,
                                  ),
                                );
                              },
                              childCount: notes.length,
                            ),
                          ),
                        ),
                      ];
                    },
                  ),
                ],
              );
            },
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _openEditor(context, ref, strings),
          icon: const Icon(Icons.edit_outlined),
          label: Text(
            strings.newNote,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<NoteSortOrder> _sortItem(
    BuildContext context,
    NoteSortOrder value,
    String label,
    NoteSortOrder current,
  ) {
    final selected = current == value;
    final color = selected
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.onSurface;
    return PopupMenuItem<NoteSortOrder>(
      value: value,
      child: Row(
        children: [
          Icon(
            selected ? Icons.check_rounded : Icons.circle_outlined,
            size: 18,
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(width: 12),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showSettingsSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _SettingsSheet(),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref,
    AppStrings strings, {
    String? noteId,
    String? initialSearchQuery,
  }) async {
    String? targetNoteId = noteId;
    String? targetSearchQuery = initialSearchQuery;
    while (context.mounted) {
      final result = await Navigator.of(context).push<EditorCloseResult?>(
        MaterialPageRoute<EditorCloseResult?>(
          builder: (_) => EditorScreen(
            noteId: targetNoteId,
            initialSearchQuery: targetSearchQuery,
          ),
        ),
      );
      if (!context.mounted) return;
      if (result is EditorOpenCopyResult) {
        // BUG-44: Re-enter the same navigation loop for the newly created copy
        // so deleting the copy returns EditorDeletedResult with Undo SnackBar.
        targetNoteId = result.noteId;
        targetSearchQuery = null;
        continue;
      }
      if (result is EditorDeletedResult) {
        final deleted = result.deletedNote;
        final repo = ref.read(noteRepositoryProvider);
        final storage = ref.read(attachmentStorageProvider);
        final title = _localizedTitle(deleted, strings);
        final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
        final controller = messenger.showSnackBar(
          SnackBar(
            content: Text(strings.deletedNoteMessage(title)),
            action: SnackBarAction(
              label: strings.undo,
              onPressed: () {
                repo.restoreNote(deleted);
              },
            ),
          ),
        );
        controller.closed.then((reason) {
          if (reason != SnackBarClosedReason.action) {
            storage.deleteNoteAttachments(deleted.id);
          }
        });
      }
      return;
    }
  }

  Future<void> _deleteNoteWithUndo(
    BuildContext context,
    WidgetRef ref,
    Note note,
    AppStrings strings,
  ) async {
    final repo = ref.read(noteRepositoryProvider);
    final storage = ref.read(attachmentStorageProvider);
    await repo.deleteNote(note.id);
    if (!context.mounted) return;
    final title = _localizedTitle(note, strings);
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: Text(strings.deletedNoteMessage(title)),
        action: SnackBarAction(
          label: strings.undo,
          onPressed: () {
            repo.restoreNote(note);
          },
        ),
      ),
    );
    controller.closed.then((reason) {
      if (reason != SnackBarClosedReason.action) {
        storage.deleteNoteAttachments(note.id);
      }
    });
  }
}

class _EmptySearchView extends StatelessWidget {
  const _EmptySearchView({
    required this.strings,
    required this.query,
    required this.onClear,
  });

  final AppStrings strings;
  final String query;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                Icons.search_off_rounded,
                size: 36,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              strings.searchNoResultsTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              strings.searchNoResultsSubtitle(query),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: onClear,
              icon: const Icon(Icons.close_rounded, size: 18),
              label: Text(strings.clearSearchAction),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyNotesView extends StatelessWidget {
  const _EmptyNotesView({
    required this.strings,
    required this.onCreate,
  });

  final AppStrings strings;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  Icons.description_outlined,
                  size: 40,
                  color: primary,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                strings.emptyNotesTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                strings.emptyNotesSubtitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: onCreate,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(160, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.add_rounded),
                label: Text(
                  strings.newNote,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _localizedTitle(Note note, AppStrings strings) {
  final trimmed = note.title.trim();
  if (trimmed.isNotEmpty) return trimmed;
  final firstLine = note.bodyPlainText
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '');
  return firstLine.isNotEmpty ? firstLine : strings.untitledNote;
}

class _SettingsSheet extends ConsumerWidget {
  const _SettingsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final settings = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final theme = Theme.of(context);
    final localeCode = settings.locale?.languageCode ?? 'system';
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final useWrapChips = width < 400 || textScale >= 1.3;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.settingsTitle,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              strings.themeSection,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            if (useWrapChips)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    avatar: const Icon(Icons.brightness_auto_outlined, size: 18),
                    label: Text(strings.themeSystem),
                    selected: settings.themeMode == ThemeMode.system,
                    onSelected: (_) => notifier.setThemeMode(ThemeMode.system),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.light_mode_outlined, size: 18),
                    label: Text(strings.themeLight),
                    selected: settings.themeMode == ThemeMode.light,
                    onSelected: (_) => notifier.setThemeMode(ThemeMode.light),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.dark_mode_outlined, size: 18),
                    label: Text(strings.themeDark),
                    selected: settings.themeMode == ThemeMode.dark,
                    onSelected: (_) => notifier.setThemeMode(ThemeMode.dark),
                  ),
                ],
              )
            else
              SegmentedButton<ThemeMode>(
                style: SegmentedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                ),
                segments: [
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: const Icon(Icons.brightness_auto_outlined, size: 18),
                    label: Text(
                      strings.themeSystem,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: const Icon(Icons.light_mode_outlined, size: 18),
                    label: Text(
                      strings.themeLight,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: const Icon(Icons.dark_mode_outlined, size: 18),
                    label: Text(
                      strings.themeDark,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (s) => notifier.setThemeMode(s.first),
              ),
            const SizedBox(height: 24),
            Text(
              strings.languageSection,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            if (useWrapChips)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(strings.languageSystem),
                    selected: localeCode == 'system',
                    onSelected: (_) => notifier.setLocale(null),
                  ),
                  ChoiceChip(
                    label: Text(strings.languageVietnamese),
                    selected: localeCode == 'vi',
                    onSelected: (_) => notifier.setLocale(const Locale('vi')),
                  ),
                  ChoiceChip(
                    label: Text(strings.languageEnglish),
                    selected: localeCode == 'en',
                    onSelected: (_) => notifier.setLocale(const Locale('en')),
                  ),
                ],
              )
            else
              SegmentedButton<String>(
                style: SegmentedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                ),
                segments: [
                  ButtonSegment(
                    value: 'system',
                    label: Text(
                      strings.languageSystem,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: 'vi',
                    label: Text(
                      strings.languageVietnamese,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: 'en',
                    label: Text(
                      strings.languageEnglish,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {localeCode},
                onSelectionChanged: (s) {
                  final code = s.first;
                  notifier.setLocale(code == 'system' ? null : Locale(code));
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _NoteListCard extends StatelessWidget {
  const _NoteListCard({
    required this.note,
    required this.strings,
    required this.isGrid,
    required this.onTap,
    required this.onDelete,
  });

  final Note note;
  final AppStrings strings;
  final bool isGrid;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = note.bodyPreview;
    final formattedDate = DateFormat('dd/MM/yyyy · HH:mm').format(
      note.updatedAt,
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      _localizedTitle(note, strings),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  if (note.draftJson != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.14,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        strings.draftBadge,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                ],
              ),
              if (preview.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  preview,
                  maxLines:
                      isGrid &&
                          MediaQuery.textScalerOf(context).scale(1.0) > 1.3
                      ? 2
                      : (isGrid ? 3 : 2),
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
              ],
              if (isGrid) const Spacer() else const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 14,
                    color: theme.colorScheme.outline,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      formattedDate,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: strings.deleteNoteTooltip,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    onPressed: onDelete,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
