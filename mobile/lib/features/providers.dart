import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants.dart';
import '../core/identity.dart';
import '../data/db/app_database.dart';
import '../data/sync/background_sync.dart';
import '../data/sync/sync_api_client.dart';
import '../data/sync/sync_engine.dart';
import '../data/sync/sync_models.dart';

/// Singleton Drift database provider (overridable in tests with NativeDatabase.memory()).
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Sync API client provider (overridable in tests with a fake SyncApiClient).
final syncApiClientProvider = Provider<SyncApiClient>((ref) {
  return DioSyncApiClient();
});

/// Core SyncEngine orchestrator.
final syncEngineProvider = Provider<SyncEngine>((ref) {
  return SyncEngine(
    db: ref.watch(databaseProvider),
    api: ref.watch(syncApiClientProvider),
  );
});

/// Live connectivity status stream.
final isOnlineProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  final initial = await connectivity.checkConnectivity();
  yield _hasConnection(initial);
  await for (final results in connectivity.onConnectivityChanged) {
    yield _hasConnection(results);
  }
});

bool _hasConnection(List<ConnectivityResult> results) {
  return results.any((r) => r != ConnectivityResult.none);
}

/// Selected status filter chip on the Incident List screen (null = All).
final statusFilterProvider = StateProvider<String?>((ref) => null);

/// Single source of truth streams (strictly from Drift SQLite).
final incidentsStreamProvider = StreamProvider<List<Incident>>((ref) {
  final db = ref.watch(databaseProvider);
  final statusFilter = ref.watch(statusFilterProvider);
  return db.watchIncidents(statusFilter: statusFilter);
});

final incidentByIdProvider =
    StreamProvider.family<Incident?, String>((ref, incidentId) {
  final db = ref.watch(databaseProvider);
  return db.watchIncidentById(incidentId);
});

final commentsForIncidentProvider =
    StreamProvider.family<List<Comment>, String>((ref, incidentId) {
  final db = ref.watch(databaseProvider);
  return db.watchCommentsForIncident(incidentId);
});

final pendingOutboxOpsProvider = StreamProvider<List<OutboxOp>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchPendingOutboxOps();
});

final failedOrRejectedOpsProvider = StreamProvider<List<OutboxOp>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchFailedOrRejectedOps();
});

final conflictsStreamProvider = StreamProvider<List<Conflict>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchConflicts();
});

final syncBadgeCountProvider = StreamProvider<int>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchSyncBadgeCount();
});

final lastSyncedAtProvider = StreamProvider<String?>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchSyncMeta(AppConstants.syncMetaLastSyncedAt);
});

/// Sync controller for triggering manual/automatic sync and surfacing UI state.
class SyncControllerState {
  final bool isSyncing;
  final SyncCycleReport? lastReport;

  const SyncControllerState({this.isSyncing = false, this.lastReport});
}

class SyncController extends Notifier<SyncControllerState> {
  @override
  SyncControllerState build() => const SyncControllerState();

  Future<SyncCycleReport> syncNow() async {
    if (state.isSyncing) {
      return state.lastReport ?? const SyncCycleReport();
    }
    state = SyncControllerState(isSyncing: true, lastReport: state.lastReport);
    final identity = ref.read(identityProvider);
    final report = await ref.read(syncEngineProvider).syncNow(identity: identity);
    state = SyncControllerState(isSyncing: false, lastReport: report);
    return report;
  }

  Future<void> onOutboxWritten() async {
    final identity = ref.read(identityProvider);
    await enqueueOutboxSyncTask(identity);
    final online = ref.read(isOnlineProvider).valueOrNull ?? false;
    if (online) {
      await syncNow();
    }
  }
}

final syncControllerProvider =
    NotifierProvider<SyncController, SyncControllerState>(SyncController.new);
