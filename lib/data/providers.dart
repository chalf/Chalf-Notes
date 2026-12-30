import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/note.dart';
import 'attachment_storage.dart';
import 'database/app_database.dart';
import 'note_repository.dart';

final attachmentStorageProvider = Provider<AttachmentStorage>((ref) {
  return AttachmentStorage();
});

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final noteRepositoryProvider = Provider<NoteRepository>((ref) {
  return NoteRepository(ref.watch(appDatabaseProvider));
});

class NoteSortOrderNotifier extends Notifier<NoteSortOrder> {
  @override
  NoteSortOrder build() => NoteSortOrder.updatedDesc;

  void setSortOrder(NoteSortOrder order) {
    state = order;
  }
}

final noteSortOrderProvider =
    NotifierProvider<NoteSortOrderNotifier, NoteSortOrder>(
      NoteSortOrderNotifier.new,
    );

class NoteSearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void setQuery(String query) {
    if (state != query) {
      state = query;
    }
  }

  void clear() {
    if (state.isNotEmpty) {
      state = '';
    }
  }
}

final noteSearchQueryProvider =
    NotifierProvider<NoteSearchQueryNotifier, String>(
      NoteSearchQueryNotifier.new,
    );

final notesListProvider = StreamProvider<List<Note>>((ref) {
  final repository = ref.watch(noteRepositoryProvider);
  final sortOrder = ref.watch(noteSortOrderProvider);
  final searchQuery = ref.watch(noteSearchQueryProvider);
  return repository.watchNotes(
    sortOrder: sortOrder,
    searchQuery: searchQuery,
  );
});
