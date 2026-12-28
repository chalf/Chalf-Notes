// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $NotesTable extends Notes with TableInfo<$NotesTable, NoteRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $NotesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _bodyDeltaJsonMeta = const VerificationMeta(
    'bodyDeltaJson',
  );
  @override
  late final GeneratedColumn<String> bodyDeltaJson = GeneratedColumn<String>(
    'body_delta_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _strokesJsonMeta = const VerificationMeta(
    'strokesJson',
  );
  @override
  late final GeneratedColumn<String> strokesJson = GeneratedColumn<String>(
    'strokes_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _pageWidthMeta = const VerificationMeta(
    'pageWidth',
  );
  @override
  late final GeneratedColumn<double> pageWidth = GeneratedColumn<double>(
    'page_width',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const Constant(1000.0),
  );
  static const VerificationMeta _plainFoldedMeta = const VerificationMeta(
    'plainFolded',
  );
  @override
  late final GeneratedColumn<String> plainFolded = GeneratedColumn<String>(
    'plain_folded',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _draftJsonMeta = const VerificationMeta(
    'draftJson',
  );
  @override
  late final GeneratedColumn<String> draftJson = GeneratedColumn<String>(
    'draft_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    bodyDeltaJson,
    strokesJson,
    pageWidth,
    plainFolded,
    createdAt,
    updatedAt,
    draftJson,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'notes';
  @override
  VerificationContext validateIntegrity(
    Insertable<NoteRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('body_delta_json')) {
      context.handle(
        _bodyDeltaJsonMeta,
        bodyDeltaJson.isAcceptableOrUnknown(
          data['body_delta_json']!,
          _bodyDeltaJsonMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_bodyDeltaJsonMeta);
    }
    if (data.containsKey('strokes_json')) {
      context.handle(
        _strokesJsonMeta,
        strokesJson.isAcceptableOrUnknown(
          data['strokes_json']!,
          _strokesJsonMeta,
        ),
      );
    }
    if (data.containsKey('page_width')) {
      context.handle(
        _pageWidthMeta,
        pageWidth.isAcceptableOrUnknown(data['page_width']!, _pageWidthMeta),
      );
    }
    if (data.containsKey('plain_folded')) {
      context.handle(
        _plainFoldedMeta,
        plainFolded.isAcceptableOrUnknown(
          data['plain_folded']!,
          _plainFoldedMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('draft_json')) {
      context.handle(
        _draftJsonMeta,
        draftJson.isAcceptableOrUnknown(data['draft_json']!, _draftJsonMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  NoteRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return NoteRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      bodyDeltaJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}body_delta_json'],
      )!,
      strokesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}strokes_json'],
      )!,
      pageWidth: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}page_width'],
      )!,
      plainFolded: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}plain_folded'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
      draftJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}draft_json'],
      ),
    );
  }

  @override
  $NotesTable createAlias(String alias) {
    return $NotesTable(attachedDatabase, alias);
  }
}

class NoteRow extends DataClass implements Insertable<NoteRow> {
  final String id;
  final String title;
  final String bodyDeltaJson;
  final String strokesJson;
  final double pageWidth;
  final String plainFolded;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? draftJson;
  const NoteRow({
    required this.id,
    required this.title,
    required this.bodyDeltaJson,
    required this.strokesJson,
    required this.pageWidth,
    required this.plainFolded,
    required this.createdAt,
    required this.updatedAt,
    this.draftJson,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['body_delta_json'] = Variable<String>(bodyDeltaJson);
    map['strokes_json'] = Variable<String>(strokesJson);
    map['page_width'] = Variable<double>(pageWidth);
    map['plain_folded'] = Variable<String>(plainFolded);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    if (!nullToAbsent || draftJson != null) {
      map['draft_json'] = Variable<String>(draftJson);
    }
    return map;
  }

  NotesCompanion toCompanion(bool nullToAbsent) {
    return NotesCompanion(
      id: Value(id),
      title: Value(title),
      bodyDeltaJson: Value(bodyDeltaJson),
      strokesJson: Value(strokesJson),
      pageWidth: Value(pageWidth),
      plainFolded: Value(plainFolded),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      draftJson: draftJson == null && nullToAbsent
          ? const Value.absent()
          : Value(draftJson),
    );
  }

  factory NoteRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return NoteRow(
      id: serializer.fromJson<String>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      bodyDeltaJson: serializer.fromJson<String>(json['bodyDeltaJson']),
      strokesJson: serializer.fromJson<String>(json['strokesJson']),
      pageWidth: serializer.fromJson<double>(json['pageWidth']),
      plainFolded: serializer.fromJson<String>(json['plainFolded']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      draftJson: serializer.fromJson<String?>(json['draftJson']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'title': serializer.toJson<String>(title),
      'bodyDeltaJson': serializer.toJson<String>(bodyDeltaJson),
      'strokesJson': serializer.toJson<String>(strokesJson),
      'pageWidth': serializer.toJson<double>(pageWidth),
      'plainFolded': serializer.toJson<String>(plainFolded),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'draftJson': serializer.toJson<String?>(draftJson),
    };
  }

  NoteRow copyWith({
    String? id,
    String? title,
    String? bodyDeltaJson,
    String? strokesJson,
    double? pageWidth,
    String? plainFolded,
    DateTime? createdAt,
    DateTime? updatedAt,
    Value<String?> draftJson = const Value.absent(),
  }) => NoteRow(
    id: id ?? this.id,
    title: title ?? this.title,
    bodyDeltaJson: bodyDeltaJson ?? this.bodyDeltaJson,
    strokesJson: strokesJson ?? this.strokesJson,
    pageWidth: pageWidth ?? this.pageWidth,
    plainFolded: plainFolded ?? this.plainFolded,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    draftJson: draftJson.present ? draftJson.value : this.draftJson,
  );
  NoteRow copyWithCompanion(NotesCompanion data) {
    return NoteRow(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      bodyDeltaJson: data.bodyDeltaJson.present
          ? data.bodyDeltaJson.value
          : this.bodyDeltaJson,
      strokesJson: data.strokesJson.present
          ? data.strokesJson.value
          : this.strokesJson,
      pageWidth: data.pageWidth.present ? data.pageWidth.value : this.pageWidth,
      plainFolded: data.plainFolded.present
          ? data.plainFolded.value
          : this.plainFolded,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      draftJson: data.draftJson.present ? data.draftJson.value : this.draftJson,
    );
  }

  @override
  String toString() {
    return (StringBuffer('NoteRow(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('bodyDeltaJson: $bodyDeltaJson, ')
          ..write('strokesJson: $strokesJson, ')
          ..write('pageWidth: $pageWidth, ')
          ..write('plainFolded: $plainFolded, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('draftJson: $draftJson')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    bodyDeltaJson,
    strokesJson,
    pageWidth,
    plainFolded,
    createdAt,
    updatedAt,
    draftJson,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NoteRow &&
          other.id == this.id &&
          other.title == this.title &&
          other.bodyDeltaJson == this.bodyDeltaJson &&
          other.strokesJson == this.strokesJson &&
          other.pageWidth == this.pageWidth &&
          other.plainFolded == this.plainFolded &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.draftJson == this.draftJson);
}

class NotesCompanion extends UpdateCompanion<NoteRow> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> bodyDeltaJson;
  final Value<String> strokesJson;
  final Value<double> pageWidth;
  final Value<String> plainFolded;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<String?> draftJson;
  final Value<int> rowid;
  const NotesCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.bodyDeltaJson = const Value.absent(),
    this.strokesJson = const Value.absent(),
    this.pageWidth = const Value.absent(),
    this.plainFolded = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.draftJson = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  NotesCompanion.insert({
    required String id,
    this.title = const Value.absent(),
    required String bodyDeltaJson,
    this.strokesJson = const Value.absent(),
    this.pageWidth = const Value.absent(),
    this.plainFolded = const Value.absent(),
    required DateTime createdAt,
    required DateTime updatedAt,
    this.draftJson = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       bodyDeltaJson = Value(bodyDeltaJson),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<NoteRow> custom({
    Expression<String>? id,
    Expression<String>? title,
    Expression<String>? bodyDeltaJson,
    Expression<String>? strokesJson,
    Expression<double>? pageWidth,
    Expression<String>? plainFolded,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<String>? draftJson,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (bodyDeltaJson != null) 'body_delta_json': bodyDeltaJson,
      if (strokesJson != null) 'strokes_json': strokesJson,
      if (pageWidth != null) 'page_width': pageWidth,
      if (plainFolded != null) 'plain_folded': plainFolded,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (draftJson != null) 'draft_json': draftJson,
      if (rowid != null) 'rowid': rowid,
    });
  }

  NotesCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? bodyDeltaJson,
    Value<String>? strokesJson,
    Value<double>? pageWidth,
    Value<String>? plainFolded,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<String?>? draftJson,
    Value<int>? rowid,
  }) {
    return NotesCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      bodyDeltaJson: bodyDeltaJson ?? this.bodyDeltaJson,
      strokesJson: strokesJson ?? this.strokesJson,
      pageWidth: pageWidth ?? this.pageWidth,
      plainFolded: plainFolded ?? this.plainFolded,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      draftJson: draftJson ?? this.draftJson,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (bodyDeltaJson.present) {
      map['body_delta_json'] = Variable<String>(bodyDeltaJson.value);
    }
    if (strokesJson.present) {
      map['strokes_json'] = Variable<String>(strokesJson.value);
    }
    if (pageWidth.present) {
      map['page_width'] = Variable<double>(pageWidth.value);
    }
    if (plainFolded.present) {
      map['plain_folded'] = Variable<String>(plainFolded.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (draftJson.present) {
      map['draft_json'] = Variable<String>(draftJson.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('NotesCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('bodyDeltaJson: $bodyDeltaJson, ')
          ..write('strokesJson: $strokesJson, ')
          ..write('pageWidth: $pageWidth, ')
          ..write('plainFolded: $plainFolded, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('draftJson: $draftJson, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $NotesTable notes = $NotesTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [notes];
}

typedef $$NotesTableCreateCompanionBuilder =
    NotesCompanion Function({
      required String id,
      Value<String> title,
      required String bodyDeltaJson,
      Value<String> strokesJson,
      Value<double> pageWidth,
      Value<String> plainFolded,
      required DateTime createdAt,
      required DateTime updatedAt,
      Value<String?> draftJson,
      Value<int> rowid,
    });
typedef $$NotesTableUpdateCompanionBuilder =
    NotesCompanion Function({
      Value<String> id,
      Value<String> title,
      Value<String> bodyDeltaJson,
      Value<String> strokesJson,
      Value<double> pageWidth,
      Value<String> plainFolded,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<String?> draftJson,
      Value<int> rowid,
    });

class $$NotesTableFilterComposer extends Composer<_$AppDatabase, $NotesTable> {
  $$NotesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get bodyDeltaJson => $composableBuilder(
    column: $table.bodyDeltaJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get strokesJson => $composableBuilder(
    column: $table.strokesJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get pageWidth => $composableBuilder(
    column: $table.pageWidth,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get plainFolded => $composableBuilder(
    column: $table.plainFolded,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get draftJson => $composableBuilder(
    column: $table.draftJson,
    builder: (column) => ColumnFilters(column),
  );
}

class $$NotesTableOrderingComposer
    extends Composer<_$AppDatabase, $NotesTable> {
  $$NotesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get bodyDeltaJson => $composableBuilder(
    column: $table.bodyDeltaJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get strokesJson => $composableBuilder(
    column: $table.strokesJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get pageWidth => $composableBuilder(
    column: $table.pageWidth,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get plainFolded => $composableBuilder(
    column: $table.plainFolded,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get draftJson => $composableBuilder(
    column: $table.draftJson,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$NotesTableAnnotationComposer
    extends Composer<_$AppDatabase, $NotesTable> {
  $$NotesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get bodyDeltaJson => $composableBuilder(
    column: $table.bodyDeltaJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get strokesJson => $composableBuilder(
    column: $table.strokesJson,
    builder: (column) => column,
  );

  GeneratedColumn<double> get pageWidth =>
      $composableBuilder(column: $table.pageWidth, builder: (column) => column);

  GeneratedColumn<String> get plainFolded => $composableBuilder(
    column: $table.plainFolded,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<String> get draftJson =>
      $composableBuilder(column: $table.draftJson, builder: (column) => column);
}

class $$NotesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $NotesTable,
          NoteRow,
          $$NotesTableFilterComposer,
          $$NotesTableOrderingComposer,
          $$NotesTableAnnotationComposer,
          $$NotesTableCreateCompanionBuilder,
          $$NotesTableUpdateCompanionBuilder,
          (NoteRow, BaseReferences<_$AppDatabase, $NotesTable, NoteRow>),
          NoteRow,
          PrefetchHooks Function()
        > {
  $$NotesTableTableManager(_$AppDatabase db, $NotesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$NotesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$NotesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$NotesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> bodyDeltaJson = const Value.absent(),
                Value<String> strokesJson = const Value.absent(),
                Value<double> pageWidth = const Value.absent(),
                Value<String> plainFolded = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<String?> draftJson = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => NotesCompanion(
                id: id,
                title: title,
                bodyDeltaJson: bodyDeltaJson,
                strokesJson: strokesJson,
                pageWidth: pageWidth,
                plainFolded: plainFolded,
                createdAt: createdAt,
                updatedAt: updatedAt,
                draftJson: draftJson,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                Value<String> title = const Value.absent(),
                required String bodyDeltaJson,
                Value<String> strokesJson = const Value.absent(),
                Value<double> pageWidth = const Value.absent(),
                Value<String> plainFolded = const Value.absent(),
                required DateTime createdAt,
                required DateTime updatedAt,
                Value<String?> draftJson = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => NotesCompanion.insert(
                id: id,
                title: title,
                bodyDeltaJson: bodyDeltaJson,
                strokesJson: strokesJson,
                pageWidth: pageWidth,
                plainFolded: plainFolded,
                createdAt: createdAt,
                updatedAt: updatedAt,
                draftJson: draftJson,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$NotesTable, NoteRow>(table),
                  BaseReferences<_$AppDatabase, $NotesTable, NoteRow>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$NotesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $NotesTable,
      NoteRow,
      $$NotesTableFilterComposer,
      $$NotesTableOrderingComposer,
      $$NotesTableAnnotationComposer,
      $$NotesTableCreateCompanionBuilder,
      $$NotesTableUpdateCompanionBuilder,
      (NoteRow, BaseReferences<_$AppDatabase, $NotesTable, NoteRow>),
      NoteRow,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$NotesTableTableManager get notes =>
      $$NotesTableTableManager(_db, _db.notes);
}
