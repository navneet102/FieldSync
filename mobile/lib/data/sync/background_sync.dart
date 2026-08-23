import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import '../db/app_database.dart';
import 'sync_api_client.dart';
import 'sync_engine.dart';

/// Top-level WorkManager entry point. Must be a top-level function annotated
/// with `@pragma('vm:entry-point')` for release/AOT builds.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      final db = AppDatabase();
      final api = DioSyncApiClient();
      final engine = SyncEngine(db: db, api: api);
      final userId = (inputData?['userId'] as String?) ?? AppConstants.userAId;
      final teamId =
          (inputData?['teamId'] as String?) ?? AppConstants.defaultTeamId;
      final identity = UserIdentity(
        userId: userId,
        displayName: AppConstants.userDisplayName(userId),
        teamId: teamId,
      );
      final report = await engine.syncNow(identity: identity);
      await db.close();
      return report.succeeded;
    } catch (e) {
      debugPrint('[WorkManager] background sync failed: $e');
      return false;
    }
  });
}

Future<void> initBackgroundSync() async {
  await Workmanager().initialize(callbackDispatcher, isInDebugMode: kDebugMode);
}

Future<void> enqueueOutboxSyncTask(UserIdentity identity) async {
  try {
    await Workmanager().registerOneOffTask(
      AppConstants.workManagerUniqueName,
      AppConstants.workManagerTaskName,
      existingWorkPolicy: ExistingWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
      inputData: {
        'userId': identity.userId,
        'teamId': identity.teamId,
      },
    );
  } catch (e) {
    // Graceful no-op on unsupported platforms (e.g., widget tests / desktop)
    debugPrint('[WorkManager] unable to enqueue sync task: $e');
  }
}
