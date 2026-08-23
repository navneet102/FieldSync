import 'package:dio/dio.dart';

import '../../core/constants.dart';
import '../../core/identity.dart';
import 'sync_models.dart';

abstract class SyncApiClient {
  Future<List<PushOpResult>> pushOps({
    required UserIdentity identity,
    required List<PushOpPayload> ops,
  });

  Future<PullResponseDto> pullChanges({
    required UserIdentity identity,
    required int cursor,
  });
}

class DioSyncApiClient implements SyncApiClient {
  final Dio _dio;

  DioSyncApiClient({String? baseUrl})
      : _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl ?? AppConstants.apiBaseUrl,
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 12),
            headers: const {'Content-Type': 'application/json'},
          ),
        );

  Options _identityHeaders(UserIdentity identity) => Options(
        headers: {
          'X-User-Id': identity.userId,
          'X-Team-Id': identity.teamId,
        },
      );

  @override
  Future<List<PushOpResult>> pushOps({
    required UserIdentity identity,
    required List<PushOpPayload> ops,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/sync/push',
      data: {'ops': ops.map((op) => op.toJson()).toList()},
      options: _identityHeaders(identity),
    );
    final rawResults = (response.data?['results'] as List<dynamic>?) ?? [];
    return rawResults
        .map((e) => PushOpResult.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<PullResponseDto> pullChanges({
    required UserIdentity identity,
    required int cursor,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/sync/pull',
      queryParameters: {'cursor': cursor},
      options: _identityHeaders(identity),
    );
    return PullResponseDto.fromJson(response.data ?? const {});
  }
}
