import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/note.dart';
import 'database/app_database.dart';
import 'note_repository.dart';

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

final notesListProvider = StreamProvider<List<Note>>((ref) {
  final repository = ref.watch(noteRepositoryProvider);
  final sortOrder = ref.watch(noteSortOrderProvider);
  return repository.watchAllNotes(sortOrder: sortOrder);
});
