import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/incidents/incident_detail_screen.dart';
import 'features/incidents/incident_form_screen.dart';
import 'features/incidents/incident_list_screen.dart';
import 'features/providers.dart';
import 'features/sync/sync_centre_screen.dart';

final _router = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      builder: (context, state) => const IncidentListScreen(),
    ),
    GoRoute(
      path: '/incidents/new',
      builder: (context, state) => const IncidentFormScreen(),
    ),
    GoRoute(
      path: '/incidents/:id',
      builder: (context, state) => IncidentDetailScreen(
        incidentId: state.pathParameters['id']!,
      ),
    ),
    GoRoute(
      path: '/incidents/:id/edit',
      builder: (context, state) => IncidentFormScreen(
        incidentId: state.pathParameters['id']!,
      ),
    ),
    GoRoute(
      path: '/sync',
      builder: (context, state) => const SyncCentreScreen(),
    ),
  ],
);

class FieldSyncApp extends ConsumerStatefulWidget {
  const FieldSyncApp({super.key});

  @override
  ConsumerState<FieldSyncApp> createState() => _FieldSyncAppState();
}

class _FieldSyncAppState extends ConsumerState<FieldSyncApp> {
  late final AppLifecycleListener _lifecycleListener;
  bool _wasOnline = true;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        // Trigger sync automatically whenever app returns to foreground
        ref.read(syncControllerProvider.notifier).syncNow();
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Trigger sync automatically when connectivity is regained
    ref.listen<AsyncValue<bool>>(isOnlineProvider, (prev, next) {
      final online = next.valueOrNull ?? false;
      if (online && !_wasOnline) {
        ref.read(syncControllerProvider.notifier).syncNow();
      }
      _wasOnline = online;
    });

    return MaterialApp.router(
      title: 'FieldSync',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF6F8F8),
        cardTheme: CardTheme(
          color: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE5E7EB)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFD1D5DB)),
          ),
        ),
      ),
      routerConfig: _router,
    );
  }
}
