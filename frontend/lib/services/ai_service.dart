import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'authenticated_http.dart';
import 'api_config.dart';

class AiFallbackException implements Exception {
  const AiFallbackException({
    required this.conversationId,
    required this.message,
    required this.fallbackReply,
  });

  final String? conversationId;
  final String message;
  final String fallbackReply;

  @override
  String toString() => message;
}

class RiskAssessmentResult {
  const RiskAssessmentResult({
    required this.riskLevel,
    required this.analyzedCount,
    required this.warnings,
    required this.recommendation,
    required this.recommendations,
    required this.generatedBy,
    required this.interpretation,
    required this.summary,
    this.metadata,
    this.profileId,
    this.createdAt,
  });

  final String? profileId;
  final DateTime? createdAt;
  final String riskLevel;
  final int analyzedCount;
  final List<String> warnings;
  final String recommendation;
  final List<String> recommendations;
  final String generatedBy;
  final String? interpretation;
  final String? summary;
  final RiskAnalysisMetadata? metadata;

  static RiskAnalysisMetadata? _parseMetadata(Object? value) {
    if (value == null) return null;
    if (value is! Map<String, dynamic>) {
      throw const FormatException(
        'Risk API trả về analysis_metadata không hợp lệ.',
      );
    }
    Map<String, int> integerMap(String key) {
      final raw = value[key];
      if (raw is! Map) {
        throw FormatException(
          'Risk API trả về analysis_metadata.$key không hợp lệ.',
        );
      }
      return raw.map((entryKey, entryValue) {
        if (entryValue is! num) {
          throw FormatException(
            'Risk API trả về analysis_metadata.$key không hợp lệ.',
          );
        }
        return MapEntry(entryKey.toString(), entryValue.toInt());
      });
    }

    final start = DateTime.tryParse(value['period_start']?.toString() ?? '');
    final end = DateTime.tryParse(value['period_end']?.toString() ?? '');
    final windowDays = value['window_days'];
    final measurementCount = value['measurement_count'];
    final rawLatest = value['latest_measurements'];
    final rawAvailability = value['data_availability'];
    if (start == null ||
        end == null ||
        windowDays is! num ||
        measurementCount is! num ||
        rawLatest is! Map ||
        rawAvailability is! Map) {
      throw const FormatException(
        'Risk API trả về analysis_metadata thiếu trường hợp lệ.',
      );
    }
    final latest = <String, Map<String, dynamic>>{};
    for (final entry in rawLatest.entries) {
      if (entry.value is! Map) {
        throw const FormatException(
          'Risk API trả về latest_measurements không hợp lệ.',
        );
      }
      latest[entry.key.toString()] = Map<String, dynamic>.from(
        entry.value as Map,
      );
    }
    final availability = <String, bool>{};
    for (final entry in rawAvailability.entries) {
      if (entry.value is! bool) {
        throw const FormatException(
          'Risk API trả về data_availability không hợp lệ.',
        );
      }
      availability[entry.key.toString()] = entry.value as bool;
    }
    return RiskAnalysisMetadata(
      periodStart: start,
      periodEnd: end,
      windowDays: windowDays.toDouble(),
      measurementCount: measurementCount.toInt(),
      measurementCounts: integerMap('measurement_counts'),
      latestMeasurements: latest,
      contextCounts: integerMap('context_counts'),
      dataAvailability: availability,
    );
  }

  factory RiskAssessmentResult.fromJson(Map<String, dynamic> json) {
    final riskLevel = json['risk_level'];
    if (riskLevel is! String ||
        !const {'HIGH', 'MEDIUM', 'LOW', 'UNKNOWN'}.contains(riskLevel)) {
      throw const FormatException('Risk API trả về risk_level không hợp lệ.');
    }

    final analyzedCount = json['analyzed_count'] ?? 0;
    if (analyzedCount is! num) {
      throw const FormatException(
        'Risk API trả về analyzed_count không hợp lệ.',
      );
    }

    List<String> stringList(String key) {
      final value = json[key] ?? const <dynamic>[];
      if (value is! List || value.any((item) => item is! String)) {
        throw FormatException('Risk API trả về $key không hợp lệ.');
      }
      return List<String>.unmodifiable(value.cast<String>());
    }

    final recommendation = json['recommendation'] ?? '';
    final profileId = json['profile_id'];
    final generatedBy = json['generated_by'] ?? 'RULE_ONLY';
    final summary = json['summary'];
    final interpretation = generatedBy == 'RULE_AND_AI'
        ? (json['interpretation'] ?? summary)
        : null;
    if (recommendation is! String ||
        (profileId != null && profileId is! String) ||
        generatedBy is! String ||
        !const {'RULE_ONLY', 'RULE_AND_AI'}.contains(generatedBy) ||
        (interpretation != null && interpretation is! String) ||
        (summary != null && summary is! String)) {
      throw const FormatException('Risk API trả về trường không hợp lệ.');
    }

    return RiskAssessmentResult(
      profileId: profileId as String?,
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? ''),
      riskLevel: riskLevel,
      analyzedCount: analyzedCount.toInt(),
      warnings: stringList('warnings'),
      recommendation: recommendation,
      recommendations: stringList('recommendations'),
      generatedBy: generatedBy,
      interpretation: interpretation as String?,
      summary: summary as String?,
      metadata: _parseMetadata(json['analysis_metadata']),
    );
  }
}

class RiskAnalysisMetadata {
  const RiskAnalysisMetadata({
    required this.periodStart,
    required this.periodEnd,
    required this.windowDays,
    required this.measurementCount,
    required this.measurementCounts,
    required this.latestMeasurements,
    required this.contextCounts,
    required this.dataAvailability,
  });

  final DateTime periodStart;
  final DateTime periodEnd;
  final double windowDays;
  final int measurementCount;
  final Map<String, int> measurementCounts;
  final Map<String, Map<String, dynamic>> latestMeasurements;
  final Map<String, int> contextCounts;
  final Map<String, bool> dataAvailability;
}

typedef RiskAnalyzer = Future<RiskAssessmentResult> Function(String profileId);
typedef RiskMeasurementLoader =
    Future<List<Map<String, dynamic>>> Function(String profileId);

class RiskAnalysisOutcome {
  const RiskAnalysisOutcome({
    required this.risk,
    this.measurements,
    this.statisticsError,
  });

  final RiskAssessmentResult risk;
  final List<Map<String, dynamic>>? measurements;
  final Object? statisticsError;
}

/// Runs the primary analysis independently from optional UI statistics.
class RiskAnalysisWorkflow {
  const RiskAnalysisWorkflow({
    required this.analyze,
    required this.loadMeasurements,
  });

  final RiskAnalyzer analyze;
  final RiskMeasurementLoader loadMeasurements;

  Future<RiskAnalysisOutcome> run({
    required String profileId,
    required void Function(RiskAssessmentResult result) onRiskResult,
  }) async {
    final risk = await analyze(profileId);
    if (risk.profileId != profileId) {
      throw StateError('Risk API returned a result for a different profile.');
    }
    onRiskResult(risk);
    try {
      final measurements = await loadMeasurements(profileId);
      return RiskAnalysisOutcome(risk: risk, measurements: measurements);
    } catch (error) {
      return RiskAnalysisOutcome(risk: risk, statisticsError: error);
    }
  }
}

class AiApiService {
  static const riskAnalysisWindow = Duration(days: 7);
  final _storage = const FlutterSecureStorage();
  final _httpClient = AuthenticatedHttpClient();

  static Map<String, String> buildRiskRequestPayload({
    required String profileId,
    required DateTime periodEnd,
  }) {
    final end = periodEnd.toUtc();
    return {
      'profile_id': profileId,
      'period_start': end.subtract(riskAnalysisWindow).toIso8601String(),
      'period_end': end.toIso8601String(),
    };
  }

  Future<RiskAssessmentResult> assessRisk({required String profileId}) async {
    final token = await _storage.read(key: 'access_token');
    final periodEnd = DateTime.now().toUtc();
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$apiBaseUrl/ai-insights/analyze/'),
      headers: {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      },
      body: jsonEncode(
        buildRiskRequestPayload(profileId: profileId, periodEnd: periodEnd),
      ),
    );
    return parseRiskResponse(
      statusCode: response.statusCode,
      payload: jsonDecode(utf8.decode(response.bodyBytes)),
    );
  }

  static RiskAssessmentResult parseRiskResponse({
    required int statusCode,
    required Object? payload,
  }) {
    final body = payload;
    if (body is! Map<String, dynamic>) {
      throw const FormatException('Risk API phải trả về JSON object.');
    }
    if (statusCode == 422 && body['risk_level'] == 'UNKNOWN') {
      return RiskAssessmentResult.fromJson(body);
    }
    if (statusCode != 200 && statusCode != 201) {
      throw Exception('Không thể tải đánh giá nguy cơ (HTTP $statusCode).');
    }
    return RiskAssessmentResult.fromJson(body);
  }

  Future<List<Map<String, dynamic>>> fetchProfiles() async {
    final token = await _storage.read(key: 'access_token');
    final authorization = token == null ? null : 'Bearer $token';
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$apiBaseUrl/profiles/'),
      headers: {'Accept': 'application/json', 'Authorization': ?authorization},
    );
    if (response.statusCode != 200) {
      throw Exception('Không thể tải hồ sơ (HTTP ${response.statusCode}).');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final results = body is List
        ? body
        : (body is Map ? body['results'] : null);
    if (results is! List) {
      throw const FormatException('Profile API phải trả về danh sách.');
    }
    return results.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> fetchConversations({
    required String profileId,
  }) async {
    final token = await _storage.read(key: 'access_token');
    final response = await _httpClient.request(
      'GET',
      Uri.parse(
        '$apiBaseUrl/ai/conversations/',
      ).replace(queryParameters: {'profile': profileId}),
      headers: {
        'Accept': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode != 200) {
      throw Exception(
        'Không thể tải lịch sử hội thoại (HTTP ${response.statusCode}).',
      );
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final results = body is List
        ? body
        : body is Map<String, dynamic>
        ? body['results']
        : null;
    if (results is! List) {
      throw const FormatException('Conversation API phải trả về danh sách.');
    }
    return results.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> fetchConversationMessages({
    required String conversationId,
  }) async {
    final token = await _storage.read(key: 'access_token');
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$apiBaseUrl/ai/conversations/$conversationId/messages/'),
      headers: {
        'Accept': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode != 200) {
      throw Exception(
        'Không thể tải tin nhắn hội thoại (HTTP ${response.statusCode}).',
      );
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final results = body is List
        ? body
        : body is Map<String, dynamic>
        ? body['results']
        : null;
    if (results is! List) {
      throw const FormatException('Message API phải trả về danh sách.');
    }
    return results.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Future<Map<String, dynamic>> sendMessage({
    required String profileId,
    required String message,
    String? conversationId,
  }) async {
    final token = await _storage.read(key: 'access_token');
    final authorization = token == null ? null : 'Bearer $token';
    final url = Uri.parse('$apiBaseUrl/ai/chat/$profileId/');

    final response = await _httpClient.request(
      'POST',
      url,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': ?authorization,
      },
      body: jsonEncode({
        'message': message,
        'conversation_id': ?conversationId,
      }),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is Map<String, dynamic>) {
        if (data['profile_id'] != profileId) {
          throw StateError(
            'Chat API returned a result for a different profile.',
          );
        }
        return data;
      }
      throw const FormatException('Chat API phải trả về JSON object.');
    } else {
      final body = utf8.decode(response.bodyBytes);
      if (response.statusCode == 503) {
        final payload = jsonDecode(body);
        if (payload is Map<String, dynamic> &&
            payload['fallback'] == true &&
            payload['retryable'] == true &&
            payload['profile_id'] == profileId &&
            (payload['conversation_id'] == null ||
                payload['conversation_id'] is String) &&
            payload['message'] is String &&
            payload['fallback_reply'] is String) {
          throw AiFallbackException(
            conversationId: payload['conversation_id'] as String?,
            message: payload['message'] as String,
            fallbackReply: payload['fallback_reply'] as String,
          );
        }
      }
      throw Exception(
        'Không thể gửi tin nhắn (HTTP ${response.statusCode}): $body',
      );
    }
  }
}
