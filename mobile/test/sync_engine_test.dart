import 'package:fieldsync/core/identity.dart';
import 'package:fieldsync/data/db/app_database.dart';
import 'package:fieldsync/data/sync/sync_api_client.dart';
import 'package:fieldsync/data/sync/sync_engine.dart';
import 'package:fieldsync/data/sync/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSyncApiClient implements SyncApiClient {
  final List<PushOpPayload> pushedOps = [];
  final Map<String, PushOpResult> _processedByOpId = {};
  List<PushOpResult> Function(List<PushOpPayload> ops)? onPush;
  PullResponseDto nextPullResponse = const PullResponseDto(
    incidents: [],
    comments: [],
    latestCursor: 0,
  );

  @override
  Future<List<PushOpResult>> pushOps({
    required UserIdentity identity,
    required List<PushOpPayload> ops,
  }) async {
    pushedOps.addAll(ops);
    if (onPush != null) {
      return onPush!(ops);
    }

    final results = <PushOpResult>[];
    for (final op in ops) {
      final cached = _processedByOpId[op.opId];
      if (cached != null) {
        results.add(cached);
        continue;
      }
      final res = PushOpResult(
        opId: op.opId,
        status: 'applied',
        appliedFields: op.changedFields,
        newVersions: const {
          'title_ver': 1,
          'description_ver': 1,
          'priority_ver': 1,
          'status_ver': 1,
          'assignee_ver': 1,
          'delete_ver': 1,
        },
        seq: results.length + 1,
      );
      _processedByOpId[op.opId] = res;
      results.add(res);
    }
    return results;
  }

  @override
  Future<PullResponseDto> pullChanges({
    required UserIdentity identity,
    required int cursor,
  }) async {
    return nextPullResponse;
  }
}

void main() {
  late AppDatabase db;
  late FakeSyncApiClient fakeApi;
  late SyncEngine engine;

  setUp(() {
    db = AppDatabase.forTesting();
    fakeApi = FakeSyncApiClient();
    engine = SyncEngine(db: db, api: fakeApi);
  });

  tearDown(() async {
    await db.close();
  });

  test('1. Offline create and edit write entity + outbox op atomically',
      () async {
    final id = await db.createIncident(
      teamId: 'team_1',
      title: 'Compressor fault',
      description: 'Unit B rattling',
      priority: 'high',
      status: 'open',
      assignee: 'user_a',
      explicitId: 'inc-1',
      explicitOpId: 'op-create-1',
    );

    final created = await db.watchIncidentById(id).first;
    final pendingAfterCreate = await db.watchPendingOutboxOps().first;

    expect(created, isNotNull);
    expect(created!.title, 'Compressor fault');
    expect(created.syncStatus, 'pending');
    expect(pendingAfterCreate.length, 1);
    expect(pendingAfterCreate.first.opId, 'op-create-1');
    expect(pendingAfterCreate.first.opType, 'create');

    await db.updateIncident(
      id: id,
      title: 'Compressor fault (urgent)',
      explicitOpId: 'op-edit-1',
    );

    final updated = await db.watchIncidentById(id).first;
    final pendingAfterEdit = await db.watchPendingOutboxOps().first;

    expect(updated!.title, 'Compressor fault (urgent)');
    expect(pendingAfterEdit.length, 2);
    expect(pendingAfterEdit.last.opId, 'op-edit-1');
    expect(pendingAfterEdit.last.opType, 'update');
  });

  test('2. Idempotent retry of same op_id produces no duplicates', () async {
    await db.createIncident(
      teamId: 'team_1',
      title: 'Idempotent check',
      description: '',
      priority: 'medium',
      status: 'open',
      explicitId: 'inc-idem',
      explicitOpId: 'op-idem',
    );

    final firstReport = await engine.syncNow(identity: UserIdentity.techA);
    expect(firstReport.appliedCount, 1);

    // Re-insert same op_id to simulate retry after dropped response
    final now = DateTime.now().toUtc();
    await db.into(db.outboxOps).insert(
          OutboxOpsCompanion.insert(
            opId: 'op-idem',
            entityType: 'incident',
            entityId: 'inc-idem',
            opType: 'create',
            changedFields: '{"title":"Idempotent check"}',
            baseVersions: '{}',
            createdAt: now,
          ),
        );

    final secondReport = await engine.syncNow(identity: UserIdentity.techA);
    expect(secondReport.appliedCount, 1);

    final allIncidents = await db.watchIncidents().first;
    expect(allIncidents.length, 1);
    final pending = await db.watchPendingOutboxOps().first;
    expect(pending, isEmpty);
  });

  test('3. Non-overlapping edits auto-merge on pull without clobbering dirty field',
      () async {
    await db.createIncident(
      teamId: 'team_1',
      title: 'Original Title',
      description: 'Original Desc',
      priority: 'low',
      status: 'open',
      explicitId: 'inc-merge',
      explicitOpId: 'op-c',
    );
    await engine.syncNow(identity: UserIdentity.techA);

    // Local dirty edit ONLY on title (never pushed yet)
    await db.updateIncident(
      id: 'inc-merge',
      title: 'Local Dirty Title',
    );

    // Pull server delta where Tech B changed priority to critical
    final now = DateTime.now().toUtc();
    fakeApi.nextPullResponse = PullResponseDto(
      incidents: [
        RemoteIncidentDto(
          id: 'inc-merge',
          teamId: 'team_1',
          title: 'Stale Server Title',
          description: 'Original Desc',
          priority: 'critical',
          status: 'open',
          assignee: 'user_b',
          isDeleted: false,
          deletedAt: null,
          createdAt: now,
          updatedAt: now,
          titleVer: 1,
          descriptionVer: 1,
          priorityVer: 2,
          statusVer: 1,
          assigneeVer: 2,
          deleteVer: 1,
          seq: 10,
        ),
      ],
      comments: const [],
      latestCursor: 10,
    );

    // Prevent push of local title op during this pull check
    fakeApi.onPush = (ops) => ops
        .map((op) => PushOpResult(opId: op.opId, status: 'pending'))
        .toList();

    await engine.syncNow(identity: UserIdentity.techA);

    final merged = await db.watchIncidentById('inc-merge').first;
    expect(merged!.title, 'Local Dirty Title'); // Protected!
    expect(merged.priority, 'critical'); // Auto-merged from server!
    expect(merged.priorityVer, 2);
    expect(merged.assignee, 'user_b');
    expect(merged.syncStatus, 'pending');
  });

  test('4. Same-field conflict creates conflict row; Keep Theirs and Keep Mine resolve it',
      () async {
    await db.createIncident(
      teamId: 'team_1',
      title: 'Initial',
      description: '',
      priority: 'medium',
      status: 'open',
      explicitId: 'inc-conf',
      explicitOpId: 'op-conf-c',
    );
    await engine.syncNow(identity: UserIdentity.techA);

    await db.updateIncident(
      id: 'inc-conf',
      title: 'Mine',
      explicitOpId: 'op-conf-u',
    );

    fakeApi.onPush = (ops) => ops.map((op) {
          return PushOpResult(
            opId: op.opId,
            status: 'conflict',
            conflicts: const [
              FieldConflictDto(
                fieldName: 'title',
                localValue: 'Mine',
                serverValue: 'Theirs',
                serverVersion: 2,
              ),
            ],
            seq: 20,
          );
        }).toList();

    await engine.syncNow(identity: UserIdentity.techA);

    var conflicts = await db.watchConflicts().first;
    expect(conflicts.length, 1);
    expect(conflicts.first.localValue, 'Mine');
    expect(conflicts.first.serverValue, 'Theirs');

    // Resolve with Keep Theirs
    await engine.resolveKeepTheirs(conflicts.first);
    conflicts = await db.watchConflicts().first;
    expect(conflicts, isEmpty);
    var inc = await db.watchIncidentById('inc-conf').first;
    expect(inc!.title, 'Theirs');
    expect(inc.titleVer, 2);
    expect(inc.syncStatus, 'synced');

    // Now test Keep Mine re-queues op with serverVersion base
    await db.into(db.conflicts).insert(
          ConflictsCompanion.insert(
            id: 'conf-2',
            incidentId: 'inc-conf',
            fieldName: 'title',
            localValue: 'My Final Title',
            serverValue: 'Theirs',
            serverVersion: 3,
            createdAt: DateTime.now().toUtc(),
          ),
        );
    conflicts = await db.watchConflicts().first;
    await engine.resolveKeepMine(
      conflicts.first,
      identity: UserIdentity.techA,
      triggerSync: false,
    );

    conflicts = await db.watchConflicts().first;
    expect(conflicts, isEmpty);
    final pending = await db.watchPendingOutboxOps().first;
    expect(pending.length, 1);
    expect(pending.first.baseVersions, '{"title_ver":3}');
    inc = await db.watchIncidentById('inc-conf').first;
    expect(inc!.title, 'My Final Title');
    expect(inc.syncStatus, 'pending');
  });

  test('5. Tombstone delete hides incident and prevents resurrection on pull',
      () async {
    await db.createIncident(
      teamId: 'team_1',
      title: 'To delete',
      description: '',
      priority: 'low',
      status: 'open',
      explicitId: 'inc-del',
      explicitOpId: 'op-del-c',
    );
    await engine.syncNow(identity: UserIdentity.techA);

    await db.softDeleteIncident('inc-del', explicitOpId: 'op-del');

    // Verify hidden from list stream
    final visible = await db.watchIncidents().first;
    expect(visible, isEmpty);

    // Server sends an older non-deleted snapshot before receiving our delete op
    final now = DateTime.now().toUtc();
    fakeApi.onPush = (ops) => ops
        .map((op) => PushOpResult(opId: op.opId, status: 'pending'))
        .toList();
    fakeApi.nextPullResponse = PullResponseDto(
      incidents: [
        RemoteIncidentDto(
          id: 'inc-del',
          teamId: 'team_1',
          title: 'To delete',
          description: '',
          priority: 'low',
          status: 'open',
          assignee: null,
          isDeleted: false,
          deletedAt: null,
          createdAt: now,
          updatedAt: now,
          titleVer: 1,
          descriptionVer: 1,
          priorityVer: 1,
          statusVer: 1,
          assigneeVer: 1,
          deleteVer: 1,
          seq: 5,
        ),
      ],
      comments: const [],
      latestCursor: 5,
    );

    await engine.syncNow(identity: UserIdentity.techA);

    final afterPull = await db.watchIncidents().first;
    expect(afterPull, isEmpty); // Not resurrected!
  });

  test('6. Server-rejected invalid status transition surfaces in rejected ops list',
      () async {
    await db.createIncident(
      teamId: 'team_1',
      title: 'Gate sensor',
      description: '',
      priority: 'medium',
      status: 'open',
      explicitId: 'inc-rej',
      explicitOpId: 'op-rej-c',
    );
    await engine.syncNow(identity: UserIdentity.techA);

    await db.updateIncident(
      id: 'inc-rej',
      status: 'closed',
      explicitOpId: 'op-rej-status',
    );

    fakeApi.onPush = (ops) => ops
        .map(
          (op) => PushOpResult(
            opId: op.opId,
            status: 'rejected',
            errorReason:
                'Invalid status transition: open -> closed. Allowed transitions follow open -> in_progress -> resolved -> closed.',
          ),
        )
        .toList();

    final report = await engine.syncNow(identity: UserIdentity.techA);
    expect(report.rejectedCount, 1);

    final rejected = await db.watchFailedOrRejectedOps().first;
    expect(rejected.length, 1);
    expect(rejected.first.opId, 'op-rej-status');
    expect(rejected.first.errorReason, contains('open -> closed'));

    final inc = await db.watchIncidentById('inc-rej').first;
    expect(inc!.syncStatus, 'error');
  });
}
