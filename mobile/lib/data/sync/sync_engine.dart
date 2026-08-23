import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import '../db/app_database.dart';
import 'sync_api_client.dart';
import 'sync_models.dart';

class SyncEngine {
  final AppDatabase db;
  final SyncApiClient api;
  final Uuid _uuid;
  bool _isSyncing = false;

  SyncEngine({
    required this.db,
    required this.api,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  bool get isSyncing => _isSyncing;

  /// Full sync cycle:
  /// 1. Push pending outbox ops chronologically
  /// 2. Delete succeeded ops & update local field versions
  /// 3. Record rejected ops with server error reason
  /// 4. Record same-field conflicts into local `conflicts` table
  /// 5. Pull deltas since `last_cursor`
  /// 6. Apply deltas safely without clobbering dirty local fields
  /// 7. Update `last_cursor` and `last_synced_at`
  Future<SyncCycleReport> syncNow({required UserIdentity identity}) async {
    if (_isSyncing) {
      return const SyncCycleReport();
    }
    _isSyncing = true;

    int pushedCount = 0;
    int appliedCount = 0;
    int conflictCount = 0;
    int rejectedCount = 0;

    try {
      final pendingOps = await (db.select(db.outboxOps)
            ..where((t) => t.status.equals('pending'))
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .get();

      if (pendingOps.isNotEmpty) {
        pushedCount = pendingOps.length;
        final payload =
            pendingOps.map(PushOpPayload.fromOutboxOp).toList(growable: false);
        final results = await api.pushOps(identity: identity, ops: payload);

        final opsById = {for (final op in pendingOps) op.opId: op};

        for (final result in results) {
          final op = opsById[result.opId];
          if (op == null) continue;

          if (result.status == 'applied') {
            appliedCount += 1;
            await _handleAppliedOp(op, result);
          } else if (result.status == 'conflict') {
            conflictCount += result.conflicts.length;
            await _handleConflictOp(op, result);
          } else if (result.status == 'rejected') {
            rejectedCount += 1;
            await _handleRejectedOp(op, result);
          }
        }
      }

      final cursor = await db.getLastCursor();
      final pullResponse = await api.pullChanges(
        identity: identity,
        cursor: cursor,
      );

      await _applyPulledDeltas(pullResponse);

      await db.setSyncMeta(
        AppConstants.syncMetaLastCursor,
        pullResponse.latestCursor.toString(),
      );
      await db.setSyncMeta(
        AppConstants.syncMetaLastSyncedAt,
        DateTime.now().toUtc().toIso8601String(),
      );

      return SyncCycleReport(
        pushedCount: pushedCount,
        appliedCount: appliedCount,
        conflictCount: conflictCount,
        rejectedCount: rejectedCount,
        pulledIncidents: pullResponse.incidents.length,
        pulledComments: pullResponse.comments.length,
        latestCursor: pullResponse.latestCursor,
      );
    } catch (e) {
      return SyncCycleReport(
        pushedCount: pushedCount,
        appliedCount: appliedCount,
        conflictCount: conflictCount,
        rejectedCount: rejectedCount,
        errorMessage: e.toString(),
      );
    } finally {
      _isSyncing = false;
    }
  }

  Future<void> _handleAppliedOp(OutboxOp op, PushOpResult result) async {
    await db.transaction(() async {
      if (op.entityType == 'incident' && result.newVersions.isNotEmpty) {
        await db.update(db.incidents).replace(
              await _withUpdatedVersions(
                op.entityId,
                result.newVersions,
                seq: result.seq,
              ),
            );
      } else if (op.entityType == 'comment' && result.seq != null) {
        await (db.update(db.comments)..where((t) => t.id.equals(op.entityId)))
            .write(CommentsCompanion(seq: Value(result.seq!)));
      }

      await (db.delete(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
          .go();

      if (op.entityType == 'incident') {
        await db.recomputeIncidentSyncStatus(op.entityId);
      }
    });
  }

  Future<Incident> _withUpdatedVersions(
    String incidentId,
    Map<String, int> newVersions, {
    int? seq,
  }) async {
    final current = await (db.select(db.incidents)
          ..where((t) => t.id.equals(incidentId)))
        .getSingle();

    return current.copyWith(
      titleVer: newVersions['title_ver'] ?? current.titleVer,
      descriptionVer: newVersions['description_ver'] ?? current.descriptionVer,
      priorityVer: newVersions['priority_ver'] ?? current.priorityVer,
      statusVer: newVersions['status_ver'] ?? current.statusVer,
      assigneeVer: newVersions['assignee_ver'] ?? current.assigneeVer,
      deleteVer: newVersions['delete_ver'] ?? current.deleteVer,
      seq: seq ?? current.seq,
    );
  }

  Future<void> _handleConflictOp(OutboxOp op, PushOpResult result) async {
    await db.transaction(() async {
      // Apply versions for any non-conflicting fields that merged on server
      if (op.entityType == 'incident' && result.newVersions.isNotEmpty) {
        await db.update(db.incidents).replace(
              await _withUpdatedVersions(
                op.entityId,
                result.newVersions,
                seq: result.seq,
              ),
            );
      }

      final now = DateTime.now().toUtc();
      for (final c in result.conflicts) {
        // Avoid duplicating an identical unresolved conflict for same field
        final existing = await (db.select(db.conflicts)
              ..where(
                (t) =>
                    t.incidentId.equals(op.entityId) &
                    t.fieldName.equals(c.fieldName),
              ))
            .getSingleOrNull();

        if (existing != null) {
          await (db.update(db.conflicts)
                ..where((t) => t.id.equals(existing.id)))
              .write(
            ConflictsCompanion(
              localValue: Value(c.localValue),
              serverValue: Value(c.serverValue),
              serverVersion: Value(c.serverVersion),
              createdAt: Value(now),
            ),
          );
        } else {
          await db.into(db.conflicts).insert(
                ConflictsCompanion.insert(
                  id: _uuid.v4(),
                  incidentId: op.entityId,
                  fieldName: c.fieldName,
                  localValue: c.localValue,
                  serverValue: c.serverValue,
                  serverVersion: c.serverVersion,
                  createdAt: now,
                ),
              );
        }
      }

      // Remove original conflicting op since it is now surfaced in `conflicts`
      await (db.delete(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
          .go();

      if (op.entityType == 'incident') {
        await db.recomputeIncidentSyncStatus(op.entityId);
      }
    });
  }

  Future<void> _handleRejectedOp(OutboxOp op, PushOpResult result) async {
    await db.transaction(() async {
      await (db.update(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
          .write(
        OutboxOpsCompanion(
          status: const Value('rejected'),
          errorReason: Value(result.errorReason ?? 'Rejected by server.'),
        ),
      );
      if (op.entityType == 'incident') {
        await db.recomputeIncidentSyncStatus(op.entityId);
      }
    });
  }

  /// Applies pulled server deltas safely WITHOUT clobbering locally dirty fields
  /// (fields referenced by pending/rejected `outbox_ops` or unresolved `conflicts`).
  Future<void> _applyPulledDeltas(PullResponseDto pull) async {
    await db.transaction(() async {
      for (final remote in pull.incidents) {
        final local = await (db.select(db.incidents)
              ..where((t) => t.id.equals(remote.id)))
            .getSingleOrNull();

        if (local == null) {
          await db.into(db.incidents).insert(
                IncidentsCompanion.insert(
                  id: remote.id,
                  teamId: remote.teamId,
                  title: remote.title,
                  description: Value(remote.description),
                  priority: Value(remote.priority),
                  status: Value(remote.status),
                  assignee: Value(remote.assignee),
                  isDeleted: Value(remote.isDeleted),
                  deletedAt: Value(remote.deletedAt),
                  createdAt: remote.createdAt,
                  updatedAt: remote.updatedAt,
                  syncStatus: const Value('synced'),
                  titleVer: Value(remote.titleVer),
                  descriptionVer: Value(remote.descriptionVer),
                  priorityVer: Value(remote.priorityVer),
                  statusVer: Value(remote.statusVer),
                  assigneeVer: Value(remote.assigneeVer),
                  deleteVer: Value(remote.deleteVer),
                  seq: Value(remote.seq),
                ),
              );
          continue;
        }

        // Gather all dirty fields protected by pending outbox ops or unresolved conflicts
        final ops = await (db.select(db.outboxOps)
              ..where((t) => t.entityId.equals(remote.id)))
            .get();
        final openConflicts = await (db.select(db.conflicts)
              ..where((t) => t.incidentId.equals(remote.id)))
            .get();

        final dirtyFields = <String>{};
        bool hasPendingDelete = false;
        for (final op in ops) {
          if (op.opType == 'delete') {
            hasPendingDelete = true;
            dirtyFields.add('is_deleted');
          } else {
            final map = jsonDecode(op.changedFields) as Map<String, dynamic>;
            dirtyFields.addAll(map.keys);
          }
        }
        for (final conflict in openConflicts) {
          dirtyFields.add(conflict.fieldName);
        }

        // Protect local tombstone deletes from resurrection
        final keepDeleted = local.isDeleted &&
            (hasPendingDelete || local.deleteVer >= remote.deleteVer);
        final resolvedIsDeleted = keepDeleted ? true : remote.isDeleted;

        // Build non-clobbering update
        await (db.update(db.incidents)..where((t) => t.id.equals(remote.id)))
            .write(
          IncidentsCompanion(
            title: dirtyFields.contains('title')
                ? const Value.absent()
                : Value(remote.title),
            titleVer: dirtyFields.contains('title')
                ? const Value.absent()
                : Value(remote.titleVer),
            description: dirtyFields.contains('description')
                ? const Value.absent()
                : Value(remote.description),
            descriptionVer: dirtyFields.contains('description')
                ? const Value.absent()
                : Value(remote.descriptionVer),
            priority: dirtyFields.contains('priority')
                ? const Value.absent()
                : Value(remote.priority),
            priorityVer: dirtyFields.contains('priority')
                ? const Value.absent()
                : Value(remote.priorityVer),
            status: dirtyFields.contains('status')
                ? const Value.absent()
                : Value(remote.status),
            statusVer: dirtyFields.contains('status')
                ? const Value.absent()
                : Value(remote.statusVer),
            assignee: dirtyFields.contains('assignee')
                ? const Value.absent()
                : Value(remote.assignee),
            assigneeVer: dirtyFields.contains('assignee')
                ? const Value.absent()
                : Value(remote.assigneeVer),
            isDeleted: Value(resolvedIsDeleted),
            deletedAt: Value(
              keepDeleted ? local.deletedAt : remote.deletedAt,
            ),
            deleteVer: Value(
              keepDeleted ? local.deleteVer : remote.deleteVer,
            ),
            updatedAt: Value(remote.updatedAt),
            seq: Value(remote.seq > local.seq ? remote.seq : local.seq),
          ),
        );

        await db.recomputeIncidentSyncStatus(remote.id);
      }

      // Comments are append-only — insert ignoring duplicates
      for (final remoteComment in pull.comments) {
        await db.into(db.comments).insert(
              CommentsCompanion.insert(
                id: remoteComment.id,
                incidentId: remoteComment.incidentId,
                teamId: remoteComment.teamId,
                author: remoteComment.author,
                body: remoteComment.body,
                createdAt: remoteComment.createdAt,
                seq: Value(remoteComment.seq),
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Conflict Resolution Actions
  // ---------------------------------------------------------------------------

  /// "Keep Theirs": adopt the server's value and version locally and clear the conflict.
  Future<void> resolveKeepTheirs(Conflict conflict) async {
    await db.transaction(() async {
      final companion = _buildCompanionForField(
        conflict.fieldName,
        conflict.serverValue,
        conflict.serverVersion,
      );
      await (db.update(db.incidents)
            ..where((t) => t.id.equals(conflict.incidentId)))
          .write(companion);

      await (db.delete(db.conflicts)..where((t) => t.id.equals(conflict.id)))
          .go();
      await db.recomputeIncidentSyncStatus(conflict.incidentId);
    });
  }

  /// "Keep Mine": rebase the local field's version to `serverVersion`, enqueue a fresh
  /// outbox update op, clear the conflict row, and trigger sync.
  Future<void> resolveKeepMine(
    Conflict conflict, {
    required UserIdentity identity,
    bool triggerSync = true,
  }) async {
    final opId = _uuid.v4();
    final now = DateTime.now().toUtc();

    await db.transaction(() async {
      final verKey =
          AppConstants.fieldVersionKeys[conflict.fieldName] ??
              '${conflict.fieldName}_ver';

      final companion = _buildCompanionForField(
        conflict.fieldName,
        conflict.localValue,
        conflict.serverVersion,
      );
      await (db.update(db.incidents)
            ..where((t) => t.id.equals(conflict.incidentId)))
          .write(companion);

      final dynamic typedLocalValue = conflict.fieldName == 'is_deleted'
          ? conflict.localValue == 'true'
          : (conflict.fieldName == 'assignee' && conflict.localValue.isEmpty)
              ? null
              : conflict.localValue;

      await db.into(db.outboxOps).insert(
            OutboxOpsCompanion.insert(
              opId: opId,
              entityType: 'incident',
              entityId: conflict.incidentId,
              opType: conflict.fieldName == 'is_deleted' ? 'delete' : 'update',
              changedFields: jsonEncode({conflict.fieldName: typedLocalValue}),
              baseVersions: jsonEncode({verKey: conflict.serverVersion}),
              status: const Value('pending'),
              createdAt: now,
            ),
          );

      await (db.delete(db.conflicts)..where((t) => t.id.equals(conflict.id)))
          .go();
      await db.recomputeIncidentSyncStatus(conflict.incidentId);
    });

    if (triggerSync) {
      await syncNow(identity: identity);
    }
  }

  Future<void> retryRejectedOp(
    OutboxOp op, {
    required UserIdentity identity,
    bool triggerSync = true,
  }) async {
    await db.transaction(() async {
      await (db.update(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
          .write(
        const OutboxOpsCompanion(
          status: Value('pending'),
          errorReason: Value(null),
        ),
      );
      if (op.entityType == 'incident') {
        await db.recomputeIncidentSyncStatus(op.entityId);
      }
    });

    if (triggerSync) {
      await syncNow(identity: identity);
    }
  }

  Future<void> discardOp(OutboxOp op) async {
    await db.transaction(() async {
      await (db.delete(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
          .go();
      if (op.entityType == 'incident') {
        await db.recomputeIncidentSyncStatus(op.entityId);
      }
    });
  }

  IncidentsCompanion _buildCompanionForField(
    String fieldName,
    String value,
    int version,
  ) {
    final now = DateTime.now().toUtc();
    switch (fieldName) {
      case 'title':
        return IncidentsCompanion(
          title: Value(value),
          titleVer: Value(version),
          updatedAt: Value(now),
        );
      case 'description':
        return IncidentsCompanion(
          description: Value(value),
          descriptionVer: Value(version),
          updatedAt: Value(now),
        );
      case 'priority':
        return IncidentsCompanion(
          priority: Value(value),
          priorityVer: Value(version),
          updatedAt: Value(now),
        );
      case 'status':
        return IncidentsCompanion(
          status: Value(value),
          statusVer: Value(version),
          updatedAt: Value(now),
        );
      case 'assignee':
        return IncidentsCompanion(
          assignee: Value(value.isEmpty ? null : value),
          assigneeVer: Value(version),
          updatedAt: Value(now),
        );
      case 'is_deleted':
        return IncidentsCompanion(
          isDeleted: Value(value == 'true'),
          deleteVer: Value(version),
          updatedAt: Value(now),
        );
      default:
        return IncidentsCompanion(updatedAt: Value(now));
    }
  }
}
