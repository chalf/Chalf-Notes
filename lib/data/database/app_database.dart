import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'app_database.g.dart';

@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get bodyDeltaJson => text().named('body_delta_json')();
  TextColumn get strokesJson =>
      text().named('strokes_json').withDefault(const Constant('[]'))();
  RealColumn get pageWidth =>
      real().named('page_width').withDefault(const Constant(1000.0))();
  TextColumn get plainFolded =>
      text().named('plain_folded').withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().named('created_at')();
  DateTimeColumn get updatedAt => dateTime().named('updated_at')();
  TextColumn get draftJson => text().named('draft_json').nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [Notes])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 1;

  static QueryExecutor _openConnection() {
    return driftDatabase(name: 'chalf_notes');
  }
}
