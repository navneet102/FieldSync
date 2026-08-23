class AppConstants {
  AppConstants._();

  /// Android emulator loopback alias for host machine localhost:3000.
  /// Override with `--dart-define=API_BASE_URL=http://<host>:3000` on physical devices.
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:3000',
  );

  static const String defaultTeamId = 'team_1';

  static const String userAId = 'user_a';
  static const String userALabel = 'Tech A';

  static const String userBId = 'user_b';
  static const String userBLabel = 'Tech B';

  static const List<String> priorities = [
    'low',
    'medium',
    'high',
    'critical',
  ];

  static const List<String> statuses = [
    'open',
    'in_progress',
    'resolved',
    'closed',
  ];

  static const List<String> editableFields = [
    'title',
    'description',
    'priority',
    'status',
    'assignee',
  ];

  static const Map<String, String> fieldVersionKeys = {
    'title': 'title_ver',
    'description': 'description_ver',
    'priority': 'priority_ver',
    'status': 'status_ver',
    'assignee': 'assignee_ver',
    'is_deleted': 'delete_ver',
  };

  static const String syncMetaLastCursor = 'last_cursor';
  static const String syncMetaLastSyncedAt = 'last_synced_at';

  static const String workManagerTaskName = 'fieldsync.periodic_or_once_sync';
  static const String workManagerUniqueName = 'fieldsync_outbox_sync';

  static String userDisplayName(String? userId) {
    if (userId == userAId) return userALabel;
    if (userId == userBId) return userBLabel;
    if (userId == null || userId.isEmpty) return 'Unassigned';
    return userId;
  }

  static String statusLabel(String status) {
    switch (status) {
      case 'open':
        return 'Open';
      case 'in_progress':
        return 'In Progress';
      case 'resolved':
        return 'Resolved';
      case 'closed':
        return 'Closed';
      default:
        return status;
    }
  }

  static String priorityLabel(String priority) {
    if (priority.isEmpty) return priority;
    return priority[0].toUpperCase() + priority.substring(1);
  }

  static String fieldLabel(String fieldName) {
    switch (fieldName) {
      case 'title':
        return 'Title';
      case 'description':
        return 'Description';
      case 'priority':
        return 'Priority';
      case 'status':
        return 'Status';
      case 'assignee':
        return 'Assignee';
      case 'is_deleted':
        return 'Deleted State';
      default:
        return fieldName;
    }
  }
}
