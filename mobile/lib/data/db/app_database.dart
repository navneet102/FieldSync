import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';

part 'app_database.g.dart';

class Incidents extends Table {
  TextColumn get id => text()();
  TextColumn get teamId => text()();
  TextColumn get title => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get priority => text().withDefault(const Constant('medium'))();
  TextColumn get status => text().withDefault(const Constant('open'))();
  TextColumn get assignee => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// Local-only sync state: 'synced' | 'pending' | 'conflict' | 'error'
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();

  /// Per-field monotonic version counters
  IntColumn get titleVer => integer().withDefault(const Constant(1))();
  IntColumn get descriptionVer => integer().withDefault(const Constant(1))();
  IntColumn get priorityVer => integer().withDefault(const Constant(1))();
  IntColumn get statusVer => integer().withDefault(const Constant(1))();
  IntColumn get assigneeVer => integer().withDefault(const Constant(1))();
  IntColumn get deleteVer => integer().withDefault(const Constant(1))();

  /// Last known server global monotonic sequence
  IntColumn get seq => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

class Comments extends Table {
  TextColumn get id => text()();
  TextColumn get incidentId => text()();
  TextColumn get teamId => text()();
  TextColumn get author => text()();
  TextColumn get body => text()();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get seq => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

class OutboxOps extends Table {
  TextColumn get opId => text()();
  TextColumn get entityType => text()(); // 'incident' | 'comment'
  TextColumn get entityId => text()();
  TextColumn get opType => text()(); // 'create' | 'update' | 'delete'
  TextColumn get changedFields => text()(); // JSON map of only changed fields
  TextColumn get baseVersions => text()(); // JSON map of base versions at edit time
  TextColumn get status =>
      text().withDefault(const Constant('pending'))(); // 'pending' | 'failed' | 'rejected'
  TextColumn get errorReason => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {opId};
}

class Conflicts extends Table {
  TextColumn get id => text()();
  TextColumn get incidentId => text()();
  TextColumn get fieldName => text()();
  TextColumn get localValue => text()();
  TextColumn get serverValue => text()();
  IntColumn get serverVersion => integer()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class SyncMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [Incidents, Comments, OutboxOps, Conflicts, SyncMeta])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  factory AppDatabase.forTesting() => AppDatabase(NativeDatabase.memory());

  static const _uuid = Uuid();

  @override
  int get schemaVersion => 1;

  // ---------------------------------------------------------------------------
  // Reactive streams (Single Source of Truth for UI)
  // ---------------------------------------------------------------------------

  Stream<List<Incident>> watchIncidents({String? statusFilter}) {
    final query = select(incidents)
      ..where((t) => t.isDeleted.equals(false));
    if (statusFilter != null && statusFilter.isNotEmpty) {
      query.where((t) => t.status.equals(statusFilter));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch();
  }

  Stream<Incident?> watchIncidentById(String id) {
    final query = select(incidents)..where((t) => t.id.equals(id));
    return query.watchSingleOrNull();
  }

  Stream<List<Comment>> watchCommentsForIncident(String incidentId) {
    final query = select(comments)
      ..where((t) => t.incidentId.equals(incidentId))
      ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]);
    return query.watch();
  }

  Stream<List<OutboxOp>> watchPendingOutboxOps() {
    final query = select(outboxOps)
      ..where((t) => t.status.equals('pending'))
      ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]);
    return query.watch();
  }

  Stream<List<OutboxOp>> watchFailedOrRejectedOps() {
    final query = select(outboxOps)
      ..where((t) => t.status.isIn(const ['failed', 'rejected']))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return query.watch();
  }

  Stream<List<Conflict>> watchConflicts() {
    final query = select(conflicts)
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return query.watch();
  }

  Stream<String?> watchSyncMeta(String key) {
    final query = select(syncMeta)..where((t) => t.key.equals(key));
    return query.watchSingleOrNull().map((row) => row?.value);
  }

  Stream<int> watchSyncBadgeCount() {
    final pendingCount = outboxOps.opId.count(
      filter: outboxOps.status.equals('pending'),
    );
    final rejectedCount = outboxOps.opId.count(
      filter: outboxOps.status.isIn(const ['failed', 'rejected']),
    );
    final conflictCount = conflicts.id.count();

    final queryOps = selectOnly(outboxOps)
      ..addColumns([pendingCount, rejectedCount]);
    final queryConflicts = selectOnly(conflicts)..addColumns([conflictCount]);

    return queryOps.watchSingle().asyncMap((opRow) async {
      final cRow = await queryConflicts.getSingle();
      return (opRow.read(pendingCount) ?? 0) +
          (opRow.read(rejectedCount) ?? 0) +
          (cRow.read(conflictCount) ?? 0);
    });
  }

  // ---------------------------------------------------------------------------
  // Sync metadata helpers
  // ---------------------------------------------------------------------------

  Future<String?> getSyncMeta(String key) async {
    final row = await (select(syncMeta)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  Future<void> setSyncMeta(String key, String value) async {
    await into(syncMeta).insertOnConflictUpdate(
      SyncMetaCompanion.insert(key: key, value: value),
    );
  }

  Future<int> getLastCursor() async {
    final raw = await getSyncMeta(AppConstants.syncMetaLastCursor);
    return int.tryParse(raw ?? '0') ?? 0;
  }

  // ---------------------------------------------------------------------------
  // Transactional Outbox Mutations (entity + outbox_ops in ONE transaction)
  // ---------------------------------------------------------------------------

  Future<String> createIncident({
    required String teamId,
    required String title,
    required String description,
    required String priority,
    required String status,
    String? assignee,
    String? explicitId,
    String? explicitOpId,
  }) async {
    final id = explicitId ?? _uuid.v4();
    final opId = explicitOpId ?? _uuid.v4();
    final now = DateTime.now().toUtc();

    final changedFields = <String, dynamic>{
      'title': title.trim(),
      'description': description.trim(),
      'priority': priority,
      'status': status,
      'assignee': assignee,
      'created_at': now.toIso8601String(),
    };

    await transaction(() async {
      await into(incidents).insert(
        IncidentsCompanion.insert(
          id: id,
          teamId: teamId,
          title: title.trim(),
          description: Value(description.trim()),
          priority: Value(priority),
          status: Value(status),
          assignee: Value(assignee),
          createdAt: now,
          updatedAt: now,
          syncStatus: const Value('pending'),
        ),
      );

      await into(outboxOps).insert(
        OutboxOpsCompanion.insert(
          opId: opId,
          entityType: 'incident',
          entityId: id,
          opType: 'create',
          changedFields: jsonEncode(changedFields),
          baseVersions: jsonEncode(const <String, int>{}),
          status: const Value('pending'),
          createdAt: now,
        ),
      );
    });

    return id;
  }

  Future<void> updateIncident({
    required String id,
    String? title,
    String? description,
    String? priority,
    String? status,
    String? assignee,
    bool updateAssignee = false,
    String? explicitOpId,
  }) async {
    final opId = explicitOpId ?? _uuid.v4();
    final now = DateTime.now().toUtc();

    await transaction(() async {
      final current = await (select(incidents)..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (current == null) {
        throw StateError('Incident $id not found locally.');
      }

      final changedFields = <String, dynamic>{};
      final baseVersions = <String, int>{};

      if (title != null && title.trim() != current.title) {
        changedFields['title'] = title.trim();
        baseVersions['title_ver'] = current.titleVer;
      }
      if (description != null && description.trim() != current.description) {
        changedFields['description'] = description.trim();
        baseVersions['description_ver'] = current.descriptionVer;
      }
      if (priority != null && priority != current.priority) {
        changedFields['priority'] = priority;
        baseVersions['priority_ver'] = current.priorityVer;
      }
      if (status != null && status != current.status) {
        changedFields['status'] = status;
        baseVersions['status_ver'] = current.statusVer;
      }
      if (updateAssignee && assignee != current.assignee) {
        changedFields['assignee'] = assignee;
        baseVersions['assignee_ver'] = current.assigneeVer;
      }

      if (changedFields.isEmpty) {
        return;
      }

      await (update(incidents)..where((t) => t.id.equals(id))).write(
        IncidentsCompanion(
          title: changedFields.containsKey('title')
              ? Value(changedFields['title'] as String)
              : const Value.absent(),
          description: changedFields.containsKey('description')
              ? Value(changedFields['description'] as String)
              : const Value.absent(),
          priority: changedFields.containsKey('priority')
              ? Value(changedFields['priority'] as String)
              : const Value.absent(),
          status: changedFields.containsKey('status')
              ? Value(changedFields['status'] as String)
              : const Value.absent(),
          assignee: changedFields.containsKey('assignee')
              ? Value(changedFields['assignee'] as String?)
              : const Value.absent(),
          updatedAt: Value(now),
          syncStatus: const Value('pending'),
        ),
      );

      await into(outboxOps).insert(
        OutboxOpsCompanion.insert(
          opId: opId,
          entityType: 'incident',
          entityId: id,
          opType: 'update',
          changedFields: jsonEncode(changedFields),
          baseVersions: jsonEncode(baseVersions),
          status: const Value('pending'),
          createdAt: now,
        ),
      );
    });
  }

  Future<void> softDeleteIncident(String id, {String? explicitOpId}) async {
    final opId = explicitOpId ?? _uuid.v4();
    final now = DateTime.now().toUtc();

    await transaction(() async {
      final current = await (select(incidents)..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (current == null || current.isDeleted) return;

      await (update(incidents)..where((t) => t.id.equals(id))).write(
        IncidentsCompanion(
          isDeleted: const Value(true),
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value('pending'),
        ),
      );

      await into(outboxOps).insert(
        OutboxOpsCompanion.insert(
          opId: opId,
          entityType: 'incident',
          entityId: id,
          opType: 'delete',
          changedFields: jsonEncode(const {'is_deleted': true}),
          baseVersions: jsonEncode({'delete_ver': current.deleteVer}),
          status: const Value('pending'),
          createdAt: now,
        ),
      );
    });
  }

  Future<String> addComment({
    required String incidentId,
    required String teamId,
    required String author,
    required String body,
    String? explicitId,
    String? explicitOpId,
  }) async {
    final id = explicitId ?? _uuid.v4();
    final opId = explicitOpId ?? _uuid.v4();
    final now = DateTime.now().toUtc();
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Comment body cannot be empty.');
    }

    await transaction(() async {
      await into(comments).insert(
        CommentsCompanion.insert(
          id: id,
          incidentId: incidentId,
          teamId: teamId,
          author: author,
          body: trimmed,
          createdAt: now,
        ),
      );

      await into(outboxOps).insert(
        OutboxOpsCompanion.insert(
          opId: opId,
          entityType: 'comment',
          entityId: id,
          opType: 'create',
          changedFields: jsonEncode({
            'incident_id': incidentId,
            'author': author,
            'body': trimmed,
            'created_at': now.toIso8601String(),
          }),
          baseVersions: jsonEncode(const <String, int>{}),
          status: const Value('pending'),
          createdAt: now,
        ),
      );
    });

    return id;
  }

  Future<void> recomputeIncidentSyncStatus(String incidentId) async {
    final openConflicts = await (select(conflicts)
          ..where((t) => t.incidentId.equals(incidentId)))
        .get();
    if (openConflicts.isNotEmpty) {
      await (update(incidents)..where((t) => t.id.equals(incidentId))).write(
        const IncidentsCompanion(syncStatus: Value('conflict')),
      );
      return;
    }

    final ops = await (select(outboxOps)
          ..where((t) => t.entityId.equals(incidentId)))
        .get();
    if (ops.any((op) => op.status == 'rejected' || op.status == 'failed')) {
      await (update(incidents)..where((t) => t.id.equals(incidentId))).write(
        const IncidentsCompanion(syncStatus: Value('error')),
      );
      return;
    }
    if (ops.any((op) => op.status == 'pending')) {
      await (update(incidents)..where((t) => t.id.equals(incidentId))).write(
        const IncidentsCompanion(syncStatus: Value('pending')),
      );
      return;
    }

    await (update(incidents)..where((t) => t.id.equals(incidentId))).write(
      const IncidentsCompanion(syncStatus: Value('synced')),
    );
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'fieldsync.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
