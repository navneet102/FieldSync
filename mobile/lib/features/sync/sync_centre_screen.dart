import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import '../../data/db/app_database.dart';
import '../providers.dart';

class SyncCentreScreen extends ConsumerWidget {
  const SyncCentreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOnline = ref.watch(isOnlineProvider).valueOrNull ?? true;
    final lastSyncedAt = ref.watch(lastSyncedAtProvider).valueOrNull;
    final syncState = ref.watch(syncControllerProvider);
    final identity = ref.watch(identityProvider);

    final conflictsAsync = ref.watch(conflictsStreamProvider);
    final pendingAsync = ref.watch(pendingOutboxOpsProvider);
    final rejectedAsync = ref.watch(failedOrRejectedOpsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sync Centre'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                        color: isOnline
                            ? const Color(0xFF15803D)
                            : const Color(0xFFB3261E),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isOnline ? 'Connected' : 'Offline',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: syncState.isSyncing
                            ? null
                            : () async {
                                final report = await ref
                                    .read(syncControllerProvider.notifier)
                                    .syncNow();
                                if (!context.mounted) return;
                                final msg = report.succeeded
                                    ? 'Synced: ${report.appliedCount} applied, ${report.conflictCount} conflicts, ${report.pulledIncidents} updated.'
                                    : 'Sync failed: ${report.errorMessage}';
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(msg)),
                                );
                              },
                        icon: syncState.isSyncing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.sync_rounded, size: 18),
                        label: const Text('Sync Now'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Active user: ${identity.displayName} (${identity.userId} / ${identity.teamId})',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Last synced: ${lastSyncedAt ?? 'Never'}',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Section 1: Unresolved Conflicts
          _SectionHeader(
            title: 'Unresolved Conflicts',
            count: conflictsAsync.valueOrNull?.length ?? 0,
            color: const Color(0xFFB3261E),
          ),
          const SizedBox(height: 8),
          conflictsAsync.when(
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('Error: $err'),
            data: (conflicts) {
              if (conflicts.isEmpty) {
                return const _EmptySectionCard(
                  message: 'No conflicts. Concurrent edits merged cleanly.',
                );
              }
              return Column(
                children: [
                  for (final conflict in conflicts)
                    _ConflictCard(conflict: conflict),
                ],
              );
            },
          ),
          const SizedBox(height: 20),

          // Section 2: Pending Outbox Operations
          _SectionHeader(
            title: 'Pending Outbox Operations',
            count: pendingAsync.valueOrNull?.length ?? 0,
            color: const Color(0xFFB45309),
          ),
          const SizedBox(height: 8),
          pendingAsync.when(
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('Error: $err'),
            data: (ops) {
              if (ops.isEmpty) {
                return const _EmptySectionCard(
                  message: 'Outbox queue is empty.',
                );
              }
              return Column(
                children: [
                  for (final op in ops) _OutboxOpCard(op: op),
                ],
              );
            },
          ),
          const SizedBox(height: 20),

          // Section 3: Failed / Rejected Operations
          _SectionHeader(
            title: 'Failed / Rejected Operations',
            count: rejectedAsync.valueOrNull?.length ?? 0,
            color: const Color(0xFF991B1B),
          ),
          const SizedBox(height: 8),
          rejectedAsync.when(
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('Error: $err'),
            data: (ops) {
              if (ops.isEmpty) {
                return const _EmptySectionCard(
                  message: 'No failed or rejected operations.',
                );
              }
              return Column(
                children: [
                  for (final op in ops) _RejectedOpCard(op: op),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final Color color;

  const _SectionHeader({
    required this.title,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _EmptySectionCard extends StatelessWidget {
  final String message;

  const _EmptySectionCard({required this.message});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Text(
          message,
          style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
        ),
      ),
    );
  }
}

class _ConflictCard extends ConsumerWidget {
  final Conflict conflict;

  const _ConflictCard({required this.conflict});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final engine = ref.read(syncEngineProvider);
    final identity = ref.read(identityProvider);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFFCA5A5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.warning_amber_rounded,
                    color: Color(0xFFB3261E), size: 18),
                const SizedBox(width: 6),
                Text(
                  'Field Conflict: ${AppConstants.fieldLabel(conflict.fieldName)}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                Text(
                  'server v${conflict.serverVersion}',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _ValueBox(
                    label: 'Yours',
                    value: conflict.localValue.isEmpty
                        ? '(empty)'
                        : conflict.localValue,
                    bg: const Color(0xFFECFDF5),
                    accent: const Color(0xFF047857),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ValueBox(
                    label: 'Theirs',
                    value: conflict.serverValue.isEmpty
                        ? '(empty)'
                        : conflict.serverValue,
                    bg: const Color(0xFFEFF6FF),
                    accent: const Color(0xFF1D4ED8),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => engine.resolveKeepTheirs(conflict),
                    child: const Text('Keep Theirs'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => engine.resolveKeepMine(
                      conflict,
                      identity: identity,
                    ),
                    child: const Text('Keep Mine'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ValueBox extends StatelessWidget {
  final String label;
  final String value;
  final Color bg;
  final Color accent;

  const _ValueBox({
    required this.label,
    required this.value,
    required this.bg,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: accent,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _OutboxOpCard extends StatelessWidget {
  final OutboxOp op;

  const _OutboxOpCard({required this.op});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const Icon(Icons.cloud_upload_outlined,
            color: Color(0xFFB45309)),
        title: Text(
          '${op.opType.toUpperCase()} ${op.entityType}',
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        subtitle: Text(
          op.changedFields,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}

class _RejectedOpCard extends ConsumerWidget {
  final OutboxOp op;

  const _RejectedOpCard({required this.op});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final engine = ref.read(syncEngineProvider);
    final identity = ref.read(identityProvider);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFFCA5A5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.error_outline,
                    color: Color(0xFF991B1B), size: 18),
                const SizedBox(width: 6),
                Text(
                  '${op.opType.toUpperCase()} ${op.entityType}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              op.errorReason ?? 'Rejected by server.',
              style: const TextStyle(color: Color(0xFF991B1B), fontSize: 13),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => engine.discardOp(op),
                  child: const Text('Discard'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: () => engine.retryRejectedOp(
                    op,
                    identity: identity,
                  ),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
