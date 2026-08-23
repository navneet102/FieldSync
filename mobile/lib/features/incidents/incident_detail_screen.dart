import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import '../../data/db/app_database.dart';
import '../providers.dart';
import '../widgets/status_badges.dart';

class IncidentDetailScreen extends ConsumerStatefulWidget {
  final String incidentId;

  const IncidentDetailScreen({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentDetailScreen> createState() =>
      _IncidentDetailScreenState();
}

class _IncidentDetailScreenState extends ConsumerState<IncidentDetailScreen> {
  final _commentController = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _addComment() async {
    final body = _commentController.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);

    try {
      final identity = ref.read(identityProvider);
      await ref.read(databaseProvider).addComment(
            incidentId: widget.incidentId,
            teamId: identity.teamId,
            author: identity.userId,
            body: body,
          );
      _commentController.clear();
      await ref.read(syncControllerProvider.notifier).onOutboxWritten();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final incidentAsync = ref.watch(incidentByIdProvider(widget.incidentId));
    final commentsAsync =
        ref.watch(commentsForIncidentProvider(widget.incidentId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Incident Details'),
        actions: [
          IconButton(
            tooltip: 'Edit Incident',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () =>
                context.push('/incidents/${widget.incidentId}/edit'),
          ),
        ],
      ),
      body: incidentAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
        data: (incident) {
          if (incident == null || incident.isDeleted) {
            return const Center(
              child: Text('This incident was deleted or is unavailable.'),
            );
          }

          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                PriorityBadge(priority: incident.priority),
                                StatusPill(status: incident.status),
                                SyncStatusBadge(
                                    syncStatus: incident.syncStatus),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text(
                              incident.title,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              incident.description.isEmpty
                                  ? 'No description provided.'
                                  : incident.description,
                              style: TextStyle(
                                color: Colors.grey.shade800,
                                height: 1.4,
                              ),
                            ),
                            const Divider(height: 24),
                            Row(
                              children: [
                                const Icon(Icons.engineering_outlined,
                                    size: 16),
                                const SizedBox(width: 6),
                                Text(
                                  'Assignee: ${AppConstants.userDisplayName(incident.assignee)}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w500),
                                ),
                                const Spacer(),
                                Text(
                                  'seq #${incident.seq}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Comments (Append-Only)',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 10),
                    commentsAsync.when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (err, _) => Text('Failed to load comments: $err'),
                      data: (comments) {
                        if (comments.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            child: Text(
                              'No comments yet. Comments append offline and always merge cleanly.',
                              style: TextStyle(color: Colors.grey.shade600),
                            ),
                          );
                        }

                        return Column(
                          children: [
                            for (final comment in comments)
                              _CommentTile(comment: comment),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      top: BorderSide(color: Colors.grey.shade200),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _commentController,
                          decoration: const InputDecoration(
                            hintText: 'Write a field note (works offline)...',
                            isDense: true,
                          ),
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _addComment(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: _sending ? null : _addComment,
                        icon: const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CommentTile extends StatelessWidget {
  final Comment comment;

  const _CommentTile({required this.comment});

  @override
  Widget build(BuildContext context) {
    final timeStr = comment.createdAt
        .toLocal()
        .toIso8601String()
        .substring(11, 16);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  AppConstants.userDisplayName(comment.author),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const Spacer(),
                Text(
                  timeStr,
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(comment.body),
          ],
        ),
      ),
    );
  }
}
