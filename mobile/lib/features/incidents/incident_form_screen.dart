import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import '../providers.dart';

class IncidentFormScreen extends ConsumerStatefulWidget {
  final String? incidentId;

  const IncidentFormScreen({super.key, this.incidentId});

  bool get isEditing => incidentId != null;

  @override
  ConsumerState<IncidentFormScreen> createState() => _IncidentFormScreenState();
}

class _IncidentFormScreenState extends ConsumerState<IncidentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();

  String _priority = 'medium';
  String _status = 'open';
  String? _assignee;
  bool _initialized = false;
  bool _saving = false;

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _saving) return;
    setState(() => _saving = true);

    final db = ref.read(databaseProvider);
    final identity = ref.read(identityProvider);

    try {
      if (widget.isEditing) {
        await db.updateIncident(
          id: widget.incidentId!,
          title: _titleController.text,
          description: _descriptionController.text,
          priority: _priority,
          status: _status,
          assignee: _assignee,
          updateAssignee: true,
        );
      } else {
        await db.createIncident(
          teamId: identity.teamId,
          title: _titleController.text,
          description: _descriptionController.text,
          priority: _priority,
          status: _status,
          assignee: _assignee,
        );
      }

      // Enqueue background sync + immediate push if online (never blocks UI)
      await ref.read(syncControllerProvider.notifier).onOutboxWritten();

      if (mounted) {
        context.pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _softDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete incident?'),
        content: const Text(
          'This performs a soft-delete tombstone synced to your team. It will no longer appear in the incident list.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await ref.read(databaseProvider).softDeleteIncident(widget.incidentId!);
    await ref.read(syncControllerProvider.notifier).onOutboxWritten();

    if (mounted) {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isEditing && !_initialized) {
      final incidentAsync = ref.watch(incidentByIdProvider(widget.incidentId!));
      return incidentAsync.when(
        loading: () => const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
        error: (err, _) => Scaffold(body: Center(child: Text('Error: $err'))),
        data: (incident) {
          if (incident == null) {
            return const Scaffold(
              body: Center(child: Text('Incident not found.')),
            );
          }
          _titleController.text = incident.title;
          _descriptionController.text = incident.description;
          _priority = incident.priority;
          _status = incident.status;
          _assignee = incident.assignee;
          _initialized = true;
          return _buildFormScaffold(context);
        },
      );
    }

    return _buildFormScaffold(context);
  }

  Widget _buildFormScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit Incident' : 'New Incident'),
        actions: [
          if (widget.isEditing)
            IconButton(
              tooltip: 'Soft Delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: _softDelete,
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Title',
                hintText: 'e.g., HVAC compressor rattling on Roof Unit B',
              ),
              textInputAction: TextInputAction.next,
              validator: (val) => (val == null || val.trim().isEmpty)
                  ? 'Please enter a title'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'Add observations, location, or fault codes...',
                alignLabelWithHint: true,
              ),
              maxLines: 4,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _priority,
              decoration: const InputDecoration(labelText: 'Priority'),
              items: AppConstants.priorities
                  .map(
                    (p) => DropdownMenuItem(
                      value: p,
                      child: Text(AppConstants.priorityLabel(p)),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                if (val != null) setState(() => _priority = val);
              },
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _status,
              decoration: const InputDecoration(
                labelText: 'Status',
                helperText:
                    'Server enforces: open -> in_progress -> resolved -> closed',
              ),
              items: AppConstants.statuses
                  .map(
                    (s) => DropdownMenuItem(
                      value: s,
                      child: Text(AppConstants.statusLabel(s)),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                if (val != null) setState(() => _status = val);
              },
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String?>(
              value: _assignee,
              decoration: const InputDecoration(labelText: 'Assignee'),
              items: const [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Unassigned'),
                ),
                DropdownMenuItem<String?>(
                  value: AppConstants.userAId,
                  child: Text(AppConstants.userALabel),
                ),
                DropdownMenuItem<String?>(
                  value: AppConstants.userBId,
                  child: Text(AppConstants.userBLabel),
                ),
              ],
              onChanged: (val) => setState(() => _assignee = val),
            ),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(
                widget.isEditing ? 'Save Changes Locally' : 'Create Incident',
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
