import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/ai_service.dart';

void main() {
  test('analysis request uses an explicit seven-day profile-scoped window', () {
    final payload = AiApiService.buildRiskRequestPayload(
      profileId: 'owner-profile-id',
      periodEnd: DateTime.utc(2026, 11, 28, 12),
    );

    expect(payload['profile_id'], 'owner-profile-id');
    expect(
      DateTime.parse(payload['period_end']!).difference(
        DateTime.parse(payload['period_start']!),
      ),
      const Duration(days: 7),
    );
  });

  group('AiApiService.parseRiskResponse', () {
    test('returns UNKNOWN result for the HTTP 422 screening contract', () {
      final result = AiApiService.parseRiskResponse(
        statusCode: 422,
        payload: {
          'profile_id': 'profile-123',
          'risk_level': 'UNKNOWN',
          'analyzed_count': 0,
          'warnings': ['Chưa đủ dữ liệu hợp lệ.'],
          'recommendation': 'Cần thêm dữ liệu đo.',
          'recommendations': ['Bổ sung ít nhất 3 mẫu nhịp tim.'],
        },
      );

      expect(result, isA<RiskAssessmentResult>());
      expect(result.profileId, 'profile-123');
      expect(result.riskLevel, 'UNKNOWN');
      expect(result.analyzedCount, 0);
      expect(result.recommendations, ['Bổ sung ít nhất 3 mẫu nhịp tim.']);
      expect(result.generatedBy, 'RULE_ONLY');
      expect(result.interpretation, isNull);
    });

    test('parses a consented AI interpretation', () {
      final result = AiApiService.parseRiskResponse(
        statusCode: 200,
        payload: {
          'profile_id': 'profile-123',
          'risk_level': 'LOW',
          'analyzed_count': 3,
          'warnings': <String>[],
          'recommendation': 'Tiếp tục theo dõi.',
          'recommendations': <String>[],
          'generated_by': 'RULE_AND_AI',
          'interpretation': 'Các chỉ số hiện chưa có cảnh báo theo quy tắc.',
        },
      );

      expect(result.generatedBy, 'RULE_AND_AI');
      expect(
        result.interpretation,
        'Các chỉ số hiện chưa có cảnh báo theo quy tắc.',
      );
    });

    test('RULE_ONLY summary is not presented as an AI interpretation', () {
      final result = AiApiService.parseRiskResponse(
        statusCode: 200,
        payload: {
          'profile_id': 'owner-profile',
          'risk_level': 'MEDIUM',
          'analyzed_count': 2,
          'warnings': ['R07: High temperature (38.2 °C).'],
          'recommendation': 'Theo dõi chỉ số.',
          'recommendations': <String>[],
          'generated_by': 'RULE_ONLY',
          'summary': 'R07: High temperature (38.2 °C).',
          'analysis_metadata': {
            'period_start': '2026-11-21T00:00:00Z',
            'period_end': '2026-11-28T00:00:00Z',
            'window_days': 7,
            'measurement_count': 1,
            'measurement_counts': {'TEMPERATURE': 1},
            'latest_measurements': {
              'TEMPERATURE': {
                'measured_at': '2026-11-27T12:00:00Z',
                'value': 38.2,
                'value_secondary': null,
                'unit': '°C',
              },
            },
            'context_counts': {
              'lab_results': 0,
              'allergies': 0,
              'active_medications': 0,
              'medical_histories': 0,
            },
            'data_availability': {
              'heart_rate': false,
              'blood_pressure': false,
              'sleep': false,
              'temperature': true,
              'lab_results': false,
              'allergies': false,
              'medications': false,
              'medical_history': false,
            },
          },
        },
      );

      expect(result.generatedBy, 'RULE_ONLY');
      expect(result.summary, contains('R07'));
      expect(result.interpretation, isNull);
      expect(result.metadata?.windowDays, 7);
      expect(result.metadata?.measurementCounts['TEMPERATURE'], 1);
      expect(result.metadata?.latestMeasurements['TEMPERATURE']?['value'], 38.2);
    });

    test('uses summary as interpretation only for RULE_AND_AI legacy response', () {
      final result = AiApiService.parseRiskResponse(
        statusCode: 200,
        payload: {
          'profile_id': 'owner-profile',
          'risk_level': 'LOW',
          'analyzed_count': 1,
          'warnings': <String>[],
          'recommendation': 'Theo dõi.',
          'recommendations': <String>[],
          'generated_by': 'RULE_AND_AI',
          'summary': 'Diễn giải từ provider.',
        },
      );

      expect(result.interpretation, 'Diễn giải từ provider.');
    });

    test('does not treat other HTTP 422 responses as screening results', () {
      expect(
        () => AiApiService.parseRiskResponse(
          statusCode: 422,
          payload: {'detail': 'Invalid request.'},
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('RiskAnalysisWorkflow', () {
    test('preserves owner risk result when secondary statistics return 403', () async {
      const ownerProfileId = 'owner-profile-id';
      final analyzedProfiles = <String>[];
      final loadedProfiles = <String>[];
      RiskAssessmentResult? publishedRisk;
      final outcome = await RiskAnalysisWorkflow(
        analyze: (profileId) async {
          analyzedProfiles.add(profileId);
          return AiApiService.parseRiskResponse(
            statusCode: 200,
            payload: {
              'profile_id': ownerProfileId,
              'risk_level': 'LOW',
              'analyzed_count': 1,
              'warnings': <String>[],
              'recommendation': 'Theo dõi.',
              'recommendations': <String>[],
              'generated_by': 'RULE_ONLY',
            },
          );
        },
        loadMeasurements: (profileId) async {
          loadedProfiles.add(profileId);
          throw Exception('HTTP 403');
        },
      ).run(
        profileId: ownerProfileId,
        onRiskResult: (result) => publishedRisk = result,
      );

      expect(analyzedProfiles, [ownerProfileId]);
      expect(loadedProfiles, [ownerProfileId]);
      expect(publishedRisk?.profileId, ownerProfileId);
      expect(outcome.risk.riskLevel, 'LOW');
      expect(outcome.statisticsError, isNotNull);
    });

    test('rejects a risk response for a different profile', () async {
      var published = false;
      await expectLater(
        RiskAnalysisWorkflow(
          analyze: (_) async => AiApiService.parseRiskResponse(
            statusCode: 200,
            payload: {
              'profile_id': 'another-profile',
              'risk_level': 'LOW',
              'analyzed_count': 0,
              'warnings': <String>[],
              'recommendation': '',
              'recommendations': <String>[],
            },
          ),
          loadMeasurements: (_) async => <Map<String, dynamic>>[],
        ).run(
          profileId: 'owner-profile-id',
          onRiskResult: (_) => published = true,
        ),
        throwsA(isA<StateError>()),
      );
      expect(published, isFalse);
    });
  });
}
