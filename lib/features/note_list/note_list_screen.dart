import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../app/app_settings.dart';
import '../../app/l10n.dart';
import '../../data/providers.dart';
import '../../domain/note.dart';
import '../editor/editor_screen.dart';

class NoteListScreen extends ConsumerWidget {
  const NoteListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final notesAsync = ref.watch(notesListProvider);
    final sortOrder = ref.watch(noteSortOrderProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          strings.appTitle,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        actions: [
          PopupMenuButton<NoteSortOrder>(
            tooltip: strings.sortTooltip,
            icon: const Icon(Icons.sort),
            initialValue: sortOrder,
            onSelected: (order) {
              ref.read(noteSortOrderProvider.notifier).setSortOrder(order);
            },
            itemBuilder: (context) => [
              _sortItem(
                NoteSortOrder.updatedDesc,
                strings.sortUpdatedDesc,
                sortOrder,
              ),
              _sortItem(
                NoteSortOrder.updatedAsc,
                strings.sortUpdatedAsc,
                sortOrder,
              ),
              _sortItem(
                NoteSortOrder.createdDesc,
                strings.sortCreatedDesc,
                sortOrder,
              ),
              _sortItem(
                NoteSortOrder.titleAsc,
                strings.sortTitleAsc,
                sortOrder,
              ),
            ],
          ),
          IconButton(
            tooltip: strings.settingsTooltip,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _showSettingsSheet(context),
          ),
        ],
      ),
      body: notesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(strings.loadError(err)),
          ),
        ),
        data: (notes) {
          if (notes.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.note_alt_outlined,
                      size: 64,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      strings.emptyNotesTitle,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      strings.emptyNotesSubtitle,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            itemCount: notes.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final note = notes[index];
              return _NoteListCard(
                note: note,
                strings: strings,
                onTap: () => _openEditor(context, noteId: note.id),
                onDelete: () =>
                    _deleteNoteWithUndo(context, ref, note, strings),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(context),
        icon: const Icon(Icons.add),
        label: Text(strings.newNote),
      ),
    );
  }

  PopupMenuItem<NoteSortOrder> _sortItem(
    NoteSortOrder value,
    String label,
    NoteSortOrder current,
  ) {
    return PopupMenuItem<NoteSortOrder>(
      value: value,
      child: Row(
        children: [
          Icon(
            current == value ? Icons.check : Icons.circle_outlined,
            size: 18,
          ),
          const SizedBox(width: 10),
          Text(label),
        ],
      ),
    );
  }

  Future<void> _showSettingsSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => const _SettingsSheet(),
    );
  }

  Future<void> _openEditor(BuildContext context, {String? noteId}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditorScreen(noteId: noteId),
      ),
    );
  }

  Future<void> _deleteNoteWithUndo(
    BuildContext context,
    WidgetRef ref,
    Note note,
    AppStrings strings,
  ) async {
    final repo = ref.read(noteRepositoryProvider);
    await repo.deleteNote(note.id);
    if (!context.mounted) return;
    final title = _localizedTitle(note, strings);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(strings.deletedNoteMessage(title)),
          action: SnackBarAction(
            label: strings.undo,
            onPressed: () {
              repo.saveNote(note);
            },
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

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.settingsTitle,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              strings.themeSection,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(
                  value: ThemeMode.system,
                  icon: const Icon(Icons.brightness_auto, size: 18),
                  label: Text(strings.themeSystem),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  icon: const Icon(Icons.light_mode_outlined, size: 18),
                  label: Text(strings.themeLight),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  icon: const Icon(Icons.dark_mode_outlined, size: 18),
                  label: Text(strings.themeDark),
                ),
              ],
              selected: {settings.themeMode},
              onSelectionChanged: (s) => notifier.setThemeMode(s.first),
            ),
            const SizedBox(height: 20),
            Text(
              strings.languageSection,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'system',
                  label: Text(strings.languageSystem),
                ),
                ButtonSegment(
                  value: 'vi',
                  label: Text(strings.languageVietnamese),
                ),
                ButtonSegment(
                  value: 'en',
                  label: Text(strings.languageEnglish),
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
    required this.onTap,
    required this.onDelete,
  });

  final Note note;
  final AppStrings strings;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = note.bodyPreview;
    final formattedDate = DateFormat('dd/MM/yyyy HH:mm').format(note.updatedAt);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _localizedTitle(note, strings),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (note.draftJson != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              strings.draftBadge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (preview.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        preview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      formattedDate,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: strings.deleteNoteTooltip,
                icon: Icon(
                  Icons.delete_outline,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
