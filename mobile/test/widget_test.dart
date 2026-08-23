import 'package:fieldsync/data/db/app_database.dart';
import 'package:fieldsync/features/incidents/incident_list_screen.dart';
import 'package:fieldsync/features/providers.dart';
import 'package:fieldsync/features/sync/sync_centre_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Offline incident creation renders immediately from Drift stream',
      (tester) async {
    final db = AppDatabase.forTesting();
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          isOnlineProvider.overrideWith((ref) => Stream.value(false)),
        ],
        child: const MaterialApp(home: IncidentListScreen()),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('No incidents yet'), findsOneWidget);
    expect(find.textContaining('Offline mode'), findsOneWidget);

    // Mutate Drift directly (simulating offline creation)
    await db.createIncident(
      teamId: 'team_1',
      title: 'Offline Generator Check',
      description: 'Fault E-14 logged in basement',
      priority: 'critical',
      status: 'open',
      assignee: 'user_a',
    );

    await tester.pumpAndSettle();
    expect(find.text('Offline Generator Check'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('CRITICAL'), findsOneWidget);
  });

  testWidgets('Conflict cards render in Sync Centre with Keep Mine / Keep Theirs',
      (tester) async {
    final db = AppDatabase.forTesting();
    addTearDown(db.close);

    await db.into(db.conflicts).insert(
          ConflictsCompanion.insert(
            id: 'c-1',
            incidentId: 'inc-1',
            fieldName: 'title',
            localValue: 'Pump rattling (Roof A)',
            serverValue: 'Pump rattling (Roof B)',
            serverVersion: 2,
            createdAt: DateTime.now().toUtc(),
          ),
        );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          isOnlineProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: const MaterialApp(home: SyncCentreScreen()),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Unresolved Conflicts'), findsOneWidget);
    expect(find.text('Field Conflict: Title'), findsOneWidget);
    expect(find.text('Pump rattling (Roof A)'), findsOneWidget);
    expect(find.text('Pump rattling (Roof B)'), findsOneWidget);
    expect(find.text('Keep Mine'), findsOneWidget);
    expect(find.text('Keep Theirs'), findsOneWidget);
  });
}
