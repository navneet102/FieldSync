import 'dart:convert';
import '../db/app_database.dart';

class PushOpPayload {
  final String opId;
  final String entityType;
  final String entityId;
  final String opType;
  final Map<String, dynamic> changedFields;
  final Map<String, dynamic> baseVersions;
  final DateTime createdAt;

  const PushOpPayload({
    required this.opId,
    required this.entityType,
    required this.entityId,
    required this.opType,
    required this.changedFields,
    required this.baseVersions,
    required this.createdAt,
  });

  factory PushOpPayload.fromOutboxOp(OutboxOp op) {
    return PushOpPayload(
      opId: op.opId,
      entityType: op.entityType,
      entityId: op.entityId,
      opType: op.opType,
      changedFields: jsonDecode(op.changedFields) as Map<String, dynamic>,
      baseVersions: jsonDecode(op.baseVersions) as Map<String, dynamic>,
      createdAt: op.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'op_id': opId,
        'entity_type': entityType,
        'entity_id': entityId,
        'op_type': opType,
        'changed_fields': changedFields,
        'base_versions': baseVersions,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

class FieldConflictDto {
  final String fieldName;
  final String localValue;
  final String serverValue;
  final int serverVersion;

  const FieldConflictDto({
    required this.fieldName,
    required this.localValue,
    required this.serverValue,
    required this.serverVersion,
  });

  factory FieldConflictDto.fromJson(Map<String, dynamic> json) {
    return FieldConflictDto(
      fieldName: json['field_name'] as String,
      localValue: (json['local_value'] ?? '').toString(),
      serverValue: (json['server_value'] ?? '').toString(),
      serverVersion: (json['server_version'] as num).toInt(),
    );
  }
}

class PushOpResult {
  final String opId;
  final String status; // 'applied' | 'conflict' | 'rejected'
  final Map<String, dynamic> appliedFields;
  final Map<String, int> newVersions;
  final List<FieldConflictDto> conflicts;
  final String? errorReason;
  final int? seq;

  const PushOpResult({
    required this.opId,
    required this.status,
    this.appliedFields = const {},
    this.newVersions = const {},
    this.conflicts = const [],
    this.errorReason,
    this.seq,
  });

  factory PushOpResult.fromJson(Map<String, dynamic> json) {
    final rawVersions = (json['new_versions'] as Map<String, dynamic>?) ?? {};
    return PushOpResult(
      opId: json['op_id'] as String,
      status: json['status'] as String,
      appliedFields: (json['applied_fields'] as Map<String, dynamic>?) ?? {},
      newVersions: rawVersions.map(
        (k, v) => MapEntry(k, (v as num).toInt()),
      ),
      conflicts: ((json['conflicts'] as List<dynamic>?) ?? [])
          .map((e) => FieldConflictDto.fromJson(e as Map<String, dynamic>))
          .toList(),
      errorReason: json['error_reason'] as String?,
      seq: (json['seq'] as num?)?.toInt(),
    );
  }
}

class RemoteIncidentDto {
  final String id;
  final String teamId;
  final String title;
  final String description;
  final String priority;
  final String status;
  final String? assignee;
  final bool isDeleted;
  final DateTime? deletedAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int titleVer;
  final int descriptionVer;
  final int priorityVer;
  final int statusVer;
  final int assigneeVer;
  final int deleteVer;
  final int seq;

  const RemoteIncidentDto({
    required this.id,
    required this.teamId,
    required this.title,
    required this.description,
    required this.priority,
    required this.status,
    required this.assignee,
    required this.isDeleted,
    required this.deletedAt,
    required this.createdAt,
    required this.updatedAt,
    required this.titleVer,
    required this.descriptionVer,
    required this.priorityVer,
    required this.statusVer,
    required this.assigneeVer,
    required this.deleteVer,
    required this.seq,
  });

  factory RemoteIncidentDto.fromJson(Map<String, dynamic> json) {
    return RemoteIncidentDto(
      id: json['id'] as String,
      teamId: json['team_id'] as String,
      title: json['title'] as String,
      description: (json['description'] ?? '') as String,
      priority: json['priority'] as String,
      status: json['status'] as String,
      assignee: json['assignee'] as String?,
      isDeleted: (json['is_deleted'] as bool?) ?? false,
      deletedAt: json['deleted_at'] != null
          ? DateTime.parse(json['deleted_at'] as String).toUtc()
          : null,
      createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
      updatedAt: DateTime.parse(json['updated_at'] as String).toUtc(),
      titleVer: (json['title_ver'] as num).toInt(),
      descriptionVer: (json['description_ver'] as num).toInt(),
      priorityVer: (json['priority_ver'] as num).toInt(),
      statusVer: (json['status_ver'] as num).toInt(),
      assigneeVer: (json['assignee_ver'] as num).toInt(),
      deleteVer: (json['delete_ver'] as num).toInt(),
      seq: (json['seq'] as num).toInt(),
    );
  }
}

class RemoteCommentDto {
  final String id;
  final String incidentId;
  final String teamId;
  final String author;
  final String body;
  final DateTime createdAt;
  final int seq;

  const RemoteCommentDto({
    required this.id,
    required this.incidentId,
    required this.teamId,
    required this.author,
    required this.body,
    required this.createdAt,
    required this.seq,
  });

  factory RemoteCommentDto.fromJson(Map<String, dynamic> json) {
    return RemoteCommentDto(
      id: json['id'] as String,
      incidentId: json['incident_id'] as String,
      teamId: json['team_id'] as String,
      author: json['author'] as String,
      body: json['body'] as String,
      createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
      seq: (json['seq'] as num).toInt(),
    );
  }
}

class PullResponseDto {
  final List<RemoteIncidentDto> incidents;
  final List<RemoteCommentDto> comments;
  final int latestCursor;

  const PullResponseDto({
    required this.incidents,
    required this.comments,
    required this.latestCursor,
  });

  factory PullResponseDto.fromJson(Map<String, dynamic> json) {
    return PullResponseDto(
      incidents: ((json['incidents'] as List<dynamic>?) ?? [])
          .map((e) => RemoteIncidentDto.fromJson(e as Map<String, dynamic>))
          .toList(),
      comments: ((json['comments'] as List<dynamic>?) ?? [])
          .map((e) => RemoteCommentDto.fromJson(e as Map<String, dynamic>))
          .toList(),
      latestCursor: (json['latest_cursor'] as num).toInt(),
    );
  }
}

class SyncCycleReport {
  final int pushedCount;
  final int appliedCount;
  final int conflictCount;
  final int rejectedCount;
  final int pulledIncidents;
  final int pulledComments;
  final int latestCursor;
  final String? errorMessage;

  const SyncCycleReport({
    this.pushedCount = 0,
    this.appliedCount = 0,
    this.conflictCount = 0,
    this.rejectedCount = 0,
    this.pulledIncidents = 0,
    this.pulledComments = 0,
    this.latestCursor = 0,
    this.errorMessage,
  });

  bool get succeeded => errorMessage == null;
}
