import 'package:flutter/material.dart';

import '../../core/constants.dart';

class PriorityBadge extends StatelessWidget {
  final String priority;

  const PriorityBadge({super.key, required this.priority});

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (priority) {
      'critical' => (const Color(0xFFFDECEC), const Color(0xFFB3261E)),
      'high' => (const Color(0xFFFFF1E6), const Color(0xFFB45309)),
      'medium' => (const Color(0xFFEFF6FF), const Color(0xFF1D4ED8)),
      _ => (const Color(0xFFF3F4F6), const Color(0xFF4B5563)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        AppConstants.priorityLabel(priority).toUpperCase(),
        style: TextStyle(
          color: fg,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class StatusPill extends StatelessWidget {
  final String status;

  const StatusPill({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      'open' => (const Color(0xFFE0F2FE), const Color(0xFF0369A1)),
      'in_progress' => (const Color(0xFFFEF3C7), const Color(0xFF92400E)),
      'resolved' => (const Color(0xFFDCFCE7), const Color(0xFF166534)),
      'closed' => (const Color(0xFFE5E7EB), const Color(0xFF374151)),
      _ => (const Color(0xFFF3F4F6), const Color(0xFF374151)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        AppConstants.statusLabel(status),
        style: TextStyle(
          color: fg,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class SyncStatusBadge extends StatelessWidget {
  final String syncStatus;

  const SyncStatusBadge({super.key, required this.syncStatus});

  @override
  Widget build(BuildContext context) {
    if (syncStatus == 'synced') {
      return const Tooltip(
        message: 'Synced',
        child: Icon(Icons.cloud_done_outlined, size: 18, color: Color(0xFF15803D)),
      );
    }

    final (icon, color, label) = switch (syncStatus) {
      'conflict' => (Icons.warning_amber_rounded, const Color(0xFFB3261E), 'Conflict'),
      'error' => (Icons.error_outline, const Color(0xFFB3261E), 'Rejected'),
      _ => (Icons.cloud_upload_outlined, const Color(0xFFB45309), 'Pending'),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
