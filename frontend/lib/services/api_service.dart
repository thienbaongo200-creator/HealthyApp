import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../core/network/token_storage.dart';
import 'authenticated_http.dart';
import 'api_config.dart';
import 'error_mapper.dart';

class ApiException implements Exception {
  ApiException(this.statusCode, String message)
    : message = ErrorMapper.toUserMessage(message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

class BatchSyncResult {
  const BatchSyncResult({
    required this.createdKeys,
    required this.duplicateKeys,
    required this.rejectedKeys,
    required this.retryKeys,
    required this.errorsByKey,
  });

  final Set<String> createdKeys;
  final Set<String> duplicateKeys;
  Set<String> get acknowledgedKeys => {...createdKeys, ...duplicateKeys};

  /// Terminal validation failures; log/report these, then remove from the queue.
  final Set<String> rejectedKeys;

  /// Temporary server/database failures; keep these queued for a later retry.
  final Set<String> retryKeys;
  final Map<String, String> errorsByKey;

  int get rejectedCount => rejectedKeys.length;
  int get retryCount => retryKeys.length;
}

class BatchQueueSyncSummary {
  const BatchQueueSyncSummary({
    this.reset = 0,
    this.attempted = 0,
    this.created = 0,
    this.duplicates = 0,
    this.rejected = 0,
    this.retryPending = 0,
  });

  final int reset;
  final int attempted;
  final int created;
  final int duplicates;
  final int rejected;
  final int retryPending;
}

class ApiService {
  static const String baseUrl = apiBaseUrl;
  static const Duration _loginTimeout = Duration(seconds: 15);

  static final AuthenticatedHttpClient _httpClient = AuthenticatedHttpClient();

  static Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    bool retryUnauthorized = true,
  }) => _httpClient.request(
    method,
    uri,
    headers: headers,
    body: body,
    retryUnauthorized: retryUnauthorized,
  );

  static String? _token;
  static bool? _profileCompletedFromAuth;
  static final ApiService instance = ApiService();

  static Future<Map<String, String>> _authHeaders() async {
    final token = _token ?? await TokenStorage.getAccessToken();
    return {
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  static Future<Map<String, dynamic>> register({
    required String email,
    required String password,
    required String passwordConfirm,
  }) async {
    try {
      final response = await _send(
        'POST',
        Uri.parse('$baseUrl/auth/register/'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'password_confirm': passwordConfirm,
        }),
        retryUnauthorized: false,
      );
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 201) {
        return {
          'success': true,
          'message': data['message'] ?? 'Đăng ký thành công.',
          'fieldErrors': <String, String>{},
        };
      }

      final fieldErrors = <String, String>{};
      for (final field in ['email', 'password', 'password_confirm']) {
        final value = data[field];
        if (value is String && value.isNotEmpty) {
          fieldErrors[field] = ErrorMapper.toUserMessage(value);
        } else if (value is List && value.isNotEmpty) {
          fieldErrors[field] = ErrorMapper.toUserMessage(
            value.map((item) => item.toString()).join(' '),
          );
        }
      }

      final detail = data['detail']?.toString() ?? '';
      final normalizedDetail = ErrorMapper.toUserMessage(detail);
      if (fieldErrors.isEmpty &&
          normalizedDetail == 'Email này đã được đăng ký tài khoản trước đó.') {
        fieldErrors['email'] = normalizedDetail;
      }

      return {
        'success': false,
        'message': ErrorMapper.toUserMessage(
          detail.isNotEmpty ? detail : 'Đăng ký thất bại.',
        ),
        'fieldErrors': fieldErrors,
      };
    } catch (_) {
      return {
        'success': false,
        'message': 'Mất kết nối server hoặc lỗi hệ thống.',
        'fieldErrors': <String, String>{},
      };
    }
  }

  Future<Map<String, dynamic>> updateProfile({
    required String gender,
    required String dob,
    required double height,
    required double weight,
  }) async {
    try {
      final response = await _httpClient.request(
        'PATCH',
        Uri.parse('$baseUrl/auth/profile/'),
        headers: {
          'Content-Type': 'application/json',
          if (_token != null) 'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({
          'gender': gender,
          'date_of_birth': dob,
          'height': height,
          'weight': weight,
        }),
      );
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final profileCompleted = data['is_profile_completed'];
        _profileCompletedFromAuth = profileCompleted is bool
            ? profileCompleted
            : null;
      }
      return {
        'success': response.statusCode >= 200 && response.statusCode < 300,
        'message': data['detail'] ?? data['message'] ?? 'Cập nhật thất bại.',
        'is_profile_completed': data['is_profile_completed'],
      };
    } catch (_) {
      return {
        'success': false,
        'message': 'Mất kết nối server hoặc lỗi hệ thống.',
      };
    }
  }

  Future<String> login(String account, String password) async {
    // A new login starts a new identity boundary. Clear both token slots first
    // so a response without a rotated refresh token cannot inherit another
    // account's refresh credential.
    await clearLocalSession();
    final uri = Uri.parse('$baseUrl/auth/login/');
    developer.log('Login request to $uri', name: 'ApiService');

    final response = await _httpClient.request(
      'POST',
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'account': account, 'password': password}),
      retryUnauthorized: false,
    );

    dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      if (response.statusCode != 200) {
        throw ApiException(
          response.statusCode,
          'Server trả về nội dung không phải JSON.',
        );
      }
      rethrow;
    }

    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('API login response must be a JSON object.');
    }

    if (response.statusCode != 200) {
      final detail = decoded['detail'] ?? decoded['message'];
      throw ApiException(
        response.statusCode,
        detail is String ? detail : 'Yêu cầu đăng nhập không thành công.',
      );
    }

    final accessToken = decoded['access'] ?? decoded['token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const FormatException(
        'API login response does not contain an access token.',
      );
    }
    final refreshToken = decoded['refresh'];
    if (refreshToken is String && refreshToken.isNotEmpty) {
      await TokenStorage.saveRefreshToken(refreshToken);
    }
    await TokenStorage.saveAccessToken(accessToken);
    _token = accessToken;
    final profileCompleted =
        decoded['is_profile_completed'] ??
        (decoded['user'] is Map<String, dynamic>
            ? (decoded['user'] as Map<String, dynamic>)['is_profile_completed']
            : null);
    _profileCompletedFromAuth = profileCompleted is bool
        ? profileCompleted
        : null;
    return accessToken;
  }

  Future<void> requestPasswordReset(String email) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/auth/forgot-password/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email}),
      retryUnauthorized: false,
    );
    if (response.statusCode != 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      throw ApiException(
        response.statusCode,
        data['detail']?.toString() ?? 'Không thể gửi yêu cầu đặt lại mật khẩu.',
      );
    }
  }

  Future<void> resetPassword({
    required String email,
    required String otp,
    required String newPassword,
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/auth/reset-password/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'email': email,
        'otp': otp,
        'new_password': newPassword,
      }),
      retryUnauthorized: false,
    );
    if (response.statusCode != 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      throw ApiException(
        response.statusCode,
        data['detail']?.toString() ??
            data['new_password']?.toString() ??
            'Không thể đặt lại mật khẩu.',
      );
    }
  }

  Future<void> setToken(String token) async {
    _token = token;
    await TokenStorage.saveAccessToken(token);
  }

  /// Clears all in-memory and secure credentials without contacting the API.
  /// Useful when registration succeeds but the user must authenticate first.
  static Future<void> clearLocalSession() async {
    _token = null;
    _profileCompletedFromAuth = null;
    await _httpClient.clearSession();
  }

  static Future<void> logout() async {
    try {
      final refreshToken = await TokenStorage.getRefreshToken();
      if (refreshToken != null && refreshToken.isNotEmpty) {
        final response = await _httpClient.send((accessToken) async {
          final currentRefreshToken = await TokenStorage.getRefreshToken();
          final headers = AuthenticatedHttpClient.headersWithToken(const {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          }, accessToken);
          return http.post(
            Uri.parse('$baseUrl/auth/logout/'),
            headers: headers,
            body: jsonEncode({'refresh': currentRefreshToken ?? refreshToken}),
          );
        });
        if (response.statusCode != 205 &&
            response.statusCode != 200 &&
            response.statusCode != 401) {
          throw ApiException(
            response.statusCode,
            'Không thể đăng xuất khỏi máy chủ.',
          );
        }
      }
    } finally {
      await clearLocalSession();
    }
  }

  static Future<bool> sendHealthData({
    required int heartRate,
    required int steps,
    required double calories,
  }) async {
    try {
      final response = await _httpClient.request(
        'POST',
        Uri.parse('$baseUrl/health/'),
        headers: {
          'Content-Type': 'application/json',
          if (_token != null) 'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({
          'heart_rate': heartRate,
          'steps': steps,
          'calories': calories,
        }),
      );

      if (response.statusCode == 201) {
        developer.log(
          '[API] Đã lưu bản ghi sức khỏe lên Django thành công!',
          name: 'ApiService',
        );
        return true;
      } else {
        developer.log(
          '[API] Health request failed with HTTP ${response.statusCode}.',
          name: 'ApiService',
          level: 900,
        );
        return false;
      }
    } catch (_) {
      developer.log(
        '[API] Health request could not be completed.',
        name: 'ApiService',
        level: 1000,
      );
      return false;
    }
  }

  static Future<BatchSyncResult?> sendHealthMeasurements(
    List<Map<String, dynamic>> measurements, {
    required String profileId,
  }) async {
    try {
      final headers = await _authHeaders();
      final response = await _httpClient.request(
        'POST',
        Uri.parse('$baseUrl/health-measurements/batch/'),
        headers: {'Content-Type': 'application/json', ...headers},
        body: jsonEncode({
          'measurements': measurements,
          'profile_id': profileId,
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        final payload = jsonDecode(utf8.decode(response.bodyBytes));
        final rawResults = payload is Map<String, dynamic>
            ? payload['results']
            : null;
        final created = <String>{};
        final duplicates = <String>{};
        final rejected = <String>{};
        final retry = <String>{};
        final errorsByKey = <String, String>{};

        if (rawResults is List) {
          for (final raw in rawResults) {
            if (raw is! Map<String, dynamic>) continue;
            final key = raw['idempotency_key']?.toString();
            if (key == null || key.isEmpty) continue;
            final rawErrors = raw['errors'];
            if (rawErrors != null) errorsByKey[key] = jsonEncode(rawErrors);
            switch (raw['status']) {
              case 'ĐÃ_TẠO':
                created.add(key);
                break;
              case 'TRÙNG_LẶP':
                duplicates.add(key);
                break;
              case 'BỊ_TỪ_CHỐI':
                rejected.add(key);
                developer.log(
                  '[Batch] A measurement was rejected by validation.',
                  name: 'ApiService',
                  level: 900,
                );
                break;
              case 'CẦN_THỬ_LẠI':
              default:
                retry.add(key);
                break;
            }
          }
        } else if (response.statusCode == 201) {
          // Compatibility with older servers that returned no per-item results.
          created.addAll(
            measurements
                .map((item) => item['idempotency_key']?.toString())
                .whereType<String>(),
          );
        }

        final knownKeys = {...created, ...duplicates, ...rejected, ...retry};
        for (final measurement in measurements) {
          final key = measurement['idempotency_key']?.toString();
          if (key != null && key.isNotEmpty && !knownKeys.contains(key)) {
            retry.add(key);
          }
        }
        return BatchSyncResult(
          createdKeys: created,
          duplicateKeys: duplicates,
          rejectedKeys: rejected,
          retryKeys: retry,
          errorsByKey: errorsByKey,
        );
      }
      if (response.statusCode == 400 || response.statusCode == 403) {
        final body = utf8.decode(response.bodyBytes, allowMalformed: true);
        final message = body.isEmpty ? 'HTTP ${response.statusCode}' : body;
        final keys = measurements
            .map((item) => item['idempotency_key']?.toString())
            .whereType<String>()
            .where((key) => key.isNotEmpty)
            .toSet();
        return BatchSyncResult(
          createdKeys: const {},
          duplicateKeys: const {},
          rejectedKeys: keys,
          retryKeys: const {},
          errorsByKey: {for (final key in keys) key: message},
        );
      }
      developer.log(
        '[API] Batch request failed with HTTP ${response.statusCode}.',
        name: 'ApiService',
        level: 900,
      );
      return null;
    } catch (_) {
      developer.log(
        '[API] Batch request could not be completed.',
        name: 'ApiService',
        level: 1000,
      );
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> fetchHealthMeasurements({
    String? profileId,
  }) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('$baseUrl/medical/measurements/').replace(
      queryParameters: profileId == null ? null : {'profile_id': profileId},
    );
    final records = <Map<String, dynamic>>[];
    final visitedPages = <Uri>{};
    var nextPage = uri;

    while (true) {
      if (!visitedPages.add(nextPage)) {
        throw const FormatException(
          'Measurement API returned a pagination cycle.',
        );
      }

      final response = await _httpClient.request(
        'GET',
        nextPage,
        headers: headers,
      );
      if (response.statusCode != 200) {
        throw ApiException(
          response.statusCode,
          'Không thể tải nhật ký sức khỏe.',
        );
      }

      final payload = jsonDecode(response.body);
      if (payload is List) {
        records.addAll(payload.whereType<Map<String, dynamic>>());
        break;
      }
      if (payload is! Map<String, dynamic> || payload['results'] is! List) {
        throw const FormatException(
          'Measurement response must contain a list.',
        );
      }
      records.addAll(
        (payload['results'] as List).whereType<Map<String, dynamic>>(),
      );

      final next = payload['next'];
      if (next == null || next == '') break;
      if (next is! String) {
        throw const FormatException(
          'Measurement pagination URL must be a string.',
        );
      }

      final resolvedNext = nextPage.resolve(next);
      final apiUri = Uri.parse(baseUrl);
      final apiPath = apiUri.path.replaceFirst(RegExp(r'/$'), '');
      if (resolvedNext.scheme != apiUri.scheme ||
          resolvedNext.host != apiUri.host ||
          resolvedNext.port != apiUri.port ||
          !resolvedNext.path.startsWith('$apiPath/')) {
        throw const FormatException(
          'Measurement pagination URL must remain within the configured API.',
        );
      }
      nextPage = resolvedNext;
    }

    return records.toList(growable: false);
  }

  static Future<List<Map<String, dynamic>>> fetchProfiles() async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/profiles/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể tải hồ sơ gia đình.');
    }
    final payload = jsonDecode(response.body);
    final profiles = payload is List
        ? payload
        : payload is Map<String, dynamic>
        ? payload['results']
        : null;
    if (profiles is! List) {
      throw const FormatException('Profile response must contain a list.');
    }
    return profiles.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<bool> isCurrentProfileComplete() async {
    final authStatus = _profileCompletedFromAuth;
    if (authStatus != null) return authStatus;

    final profiles = await fetchProfiles();
    Map<String, dynamic>? self;
    for (final profile in profiles) {
      if (profile['profile_type'] == 'SELF' &&
          profile['is_current_user'] == true) {
        self = profile;
        break;
      }
    }
    if (self == null) return false;
    final height = double.tryParse(self['height_cm']?.toString() ?? '');
    final weight = double.tryParse(self['weight_kg']?.toString() ?? '');
    return self['date_of_birth']?.toString().isNotEmpty == true &&
        self['gender']?.toString().trim().isNotEmpty == true &&
        height != null &&
        height > 0 &&
        weight != null &&
        weight > 0;
  }

  static Future<List<Map<String, dynamic>>> fetchAIInsights({
    required String profileId,
  }) async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse(
        '$baseUrl/ai-insights/',
      ).replace(queryParameters: {'profile_id': profileId}),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể tải nhận định AI.');
    }
    final payload = jsonDecode(response.body);
    final insights = payload is List
        ? payload
        : payload is Map<String, dynamic>
        ? payload['results']
        : null;
    if (insights is! List) {
      throw const FormatException('AI insight response must contain a list.');
    }
    return insights.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<List<Map<String, dynamic>>> fetchHouseholds() async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/households/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        'Không thể tải danh sách hộ gia đình.',
      );
    }
    final payload = jsonDecode(response.body);
    if (payload is! List) {
      throw const FormatException('Household response must be a list.');
    }
    return payload.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<Map<String, dynamic>> createHousehold({
    required String name,
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/households/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({'name': name}),
    );
    if (response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(
          response.body,
          'Kh\u00f4ng th\u1ec3 t\u1ea1o h\u1ed9 gia \u0111\u00ecnh.',
        ),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Household response must be an object.');
    }
    return payload;
  }

  static Future<List<Map<String, dynamic>>> fetchHouseholdMembers(
    String householdId,
  ) async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/households/$householdId/members/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(
          response.body,
          'Không thể tải thành viên hộ gia đình.',
        ),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! List) {
      throw const FormatException('Household member response must be a list.');
    }
    return payload.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<void> updateHouseholdMember({
    required String householdId,
    required String memberId,
    String? role,
    String? shareLevel,
    String? shareProfileId,
  }) async {
    final response = await _httpClient.request(
      'PATCH',
      Uri.parse('$baseUrl/households/$householdId/members/$memberId/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({
        if (role != null) 'role': role,
        if (shareLevel != null) 'share_level': shareLevel,
        if (shareProfileId != null) 'share_profile_id': shareProfileId,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể cập nhật thành viên.'),
      );
    }
  }

  static Future<void> removeHouseholdMember({
    required String householdId,
    required String memberId,
  }) async {
    final response = await _httpClient.request(
      'DELETE',
      Uri.parse('$baseUrl/households/$householdId/members/$memberId/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể gỡ thành viên.'),
      );
    }
  }

  static Future<List<Map<String, dynamic>>> fetchDevices({
    required String profileId,
  }) async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse(
        '$baseUrl/devices/',
      ).replace(queryParameters: {'profile_id': profileId}),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể tải thiết bị.');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is! List) throw const FormatException('Device API phải trả list.');
    return body.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<Map<String, dynamic>> pairDevice({
    required String profileId,
    required String identifier,
    String? name,
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/devices/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({
        'profile_id': profileId,
        'device_identifier': identifier,
        if (name != null && name.isNotEmpty) 'device_name': name,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể ghép nối thiết bị.'),
      );
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is! Map<String, dynamic>) {
      throw const FormatException('Device API phải trả object.');
    }
    return body;
  }

  static Future<void> revokeDevice(String deviceId) async {
    final response = await _httpClient.request(
      'PATCH',
      Uri.parse('$baseUrl/devices/$deviceId/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({'status': 'REVOKED'}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể thu hồi thiết bị.');
    }
  }

  static Future<Map<String, dynamic>> inviteHouseholdMember({
    required String householdId,
    required String email,
    String role = 'MEMBER',
    String shareLevel = 'VIEW_ONLY',
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/households/$householdId/members/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({
        'email': email,
        'role': role,
        'share_level': shareLevel,
      }),
    );
    if (response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể gửi lời mời.'),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Invitation response must be an object.');
    }
    return payload;
  }

  static Future<List<Map<String, dynamic>>> fetchHouseholdInvitations() async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/households/invitations/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể tải lời mời.'),
      );
    }
    final payload = jsonDecode(response.body);
    if (payload is! List) {
      throw const FormatException('Invitation response must be a list.');
    }
    return payload.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<void> respondToHouseholdInvitation({
    required String memberId,
    required String action,
  }) async {
    if (action != 'accept' && action != 'decline') {
      throw ArgumentError.value(action, 'action', 'Must be accept or decline.');
    }
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/households/invitations/$memberId/respond/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({'action': action}),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể phản hồi lời mời.'),
      );
    }
  }

  static Future<void> leaveHousehold(String householdId) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/households/$householdId/leave/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: '{}',
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể rời hộ gia đình.'),
      );
    }
  }

  static Future<void> dissolveHousehold(String householdId) async {
    final response = await _httpClient.request(
      'DELETE',
      Uri.parse('$baseUrl/households/$householdId/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể giải tán hộ gia đình.'),
      );
    }
  }

  static Future<Map<String, dynamic>> createDependentProfile({
    required String fullName,
    required String relationType,
    required String gender,
    String householdRole = 'MEMBER',
    String? dateOfBirth,
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/profiles/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({
        'profile_type': 'DEPENDENT',
        'full_name': fullName,
        'relation_type': relationType,
        'gender': gender,
        'household_role': householdRole,
        'date_of_birth': ?dateOfBirth,
      }),
    );
    if (response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể thêm hồ sơ thành viên.'),
      );
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> updateProfileDetails({
    required String profileId,
    required String fullName,
    required String relationType,
    required String gender,
    String? householdRole,
    String? dateOfBirth,
  }) async {
    final response = await _httpClient.request(
      'PATCH',
      Uri.parse('$baseUrl/profiles/$profileId/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({
        'full_name': fullName,
        'relation_type': relationType,
        'gender': gender,
        ...?(householdRole == null ? null : {'household_role': householdRole}),
        'date_of_birth': dateOfBirth,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể cập nhật hồ sơ thành viên.'),
      );
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  static Future<void> archiveProfile(String profileId) async {
    final response = await _httpClient.request(
      'DELETE',
      Uri.parse('$baseUrl/profiles/$profileId/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể xóa hồ sơ thành viên.'),
      );
    }
  }

  static Future<bool> fetchAiConsent({required String profileId}) async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/profiles/$profileId/ai-consent/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể tải tùy chọn AI.');
    }
    final payload = jsonDecode(response.body);
    if (payload is! Map<String, dynamic> || payload['consent'] is! bool) {
      throw const FormatException(
        'AI consent response must contain a boolean.',
      );
    }
    return payload['consent'] as bool;
  }

  static Future<bool> updateAiConsent({
    required String profileId,
    required bool consent,
  }) async {
    final response = await _httpClient.request(
      'PUT',
      Uri.parse('$baseUrl/profiles/$profileId/ai-consent/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({'consent': consent, 'consent_version': '1.0'}),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể cập nhật tùy chọn AI.'),
      );
    }
    final payload = jsonDecode(response.body);
    if (payload is! Map<String, dynamic> || payload['consent'] is! bool) {
      throw const FormatException(
        'AI consent response must contain a boolean.',
      );
    }
    return payload['consent'] as bool;
  }

  static Future<List<Map<String, dynamic>>> fetchMedicalDocuments({
    String? profileId,
  }) async {
    final uri = Uri.parse('$baseUrl/medical-records/documents/').replace(
      queryParameters: profileId == null ? null : {'profile_id': profileId},
    );
    final response = await _httpClient.request(
      'GET',
      uri,
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Không thể tải hồ sơ y tế.');
    }

    final payload = jsonDecode(response.body);
    final documents = payload is List
        ? payload
        : payload is Map<String, dynamic>
        ? payload['results']
        : null;
    if (documents is! List) {
      throw const FormatException(
        'Medical document response must contain a list.',
      );
    }
    return documents.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static Future<List<Map<String, dynamic>>> _fetchProfileMedicalRecords(
    String recordType, {
    required String profileId,
  }) async {
    final headers = await _authHeaders();
    final records = <Map<String, dynamic>>[];
    final visitedPages = <Uri>{};
    var nextPage = Uri.parse(
      '$baseUrl/medical-records/$recordType/',
    ).replace(queryParameters: {'profile_id': profileId});
    while (true) {
      if (!visitedPages.add(nextPage)) {
        throw const FormatException('Medical record pagination cycle.');
      }
      final response = await _httpClient.request(
        'GET',
        nextPage,
        headers: headers,
      );
      if (response.statusCode != 200) {
        throw ApiException(
          response.statusCode,
          'Không thể tải dữ liệu hồ sơ.',
        );
      }
      final payload = jsonDecode(utf8.decode(response.bodyBytes));
      if (payload is List) {
        records.addAll(payload.whereType<Map<String, dynamic>>());
        break;
      }
      if (payload is! Map<String, dynamic> || payload['results'] is! List) {
        throw const FormatException(
          'Medical record response must contain a list.',
        );
      }
      records.addAll(
        (payload['results'] as List).whereType<Map<String, dynamic>>(),
      );
      final next = payload['next'];
      if (next == null || next == '') break;
      if (next is! String) {
        throw const FormatException('Medical record next page must be a URL.');
      }
      final resolvedNext = nextPage.resolve(next);
      final apiUri = Uri.parse(baseUrl);
      final apiPath = apiUri.path.replaceFirst(RegExp(r'/$'), '');
      if (resolvedNext.scheme != apiUri.scheme ||
          resolvedNext.host != apiUri.host ||
          resolvedNext.port != apiUri.port ||
          !resolvedNext.path.startsWith('$apiPath/')) {
        throw const FormatException(
          'Medical record pagination URL is outside the API origin.',
        );
      }
      nextPage = resolvedNext;
    }
    return records;
  }

  static Future<Map<String, dynamic>> _createProfileMedicalRecord(
    String recordType,
    Map<String, dynamic> record, {
    required String profileId,
  }) async {
    final response = await _httpClient.request(
      'POST',
      Uri.parse('$baseUrl/medical-records/$recordType/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({...record, 'profile_id': profileId}),
    );
    if (response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(
          response.body,
          'Không thể tạo bản ghi hồ sơ.',
        ),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Medical record response must be an object.');
    }
    return payload;
  }

  static Future<Map<String, dynamic>> _updateProfileMedicalRecord(
    String recordType,
    String recordId,
    Map<String, dynamic> record, {
    required String profileId,
  }) async {
    final response = await _httpClient.request(
      'PATCH',
      Uri.parse('$baseUrl/medical-records/$recordType/$recordId/'),
      headers: {'Content-Type': 'application/json', ...await _authHeaders()},
      body: jsonEncode({...record, 'profile_id': profileId}),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(
          response.body,
          'Không thể cập nhật bản ghi hồ sơ.',
        ),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Medical record response must be an object.');
    }
    return payload;
  }

  static Future<void> _deleteProfileMedicalRecord(
    String recordType,
    String recordId,
  ) async {
    final response = await _httpClient.request(
      'DELETE',
      Uri.parse('$baseUrl/medical-records/$recordType/$recordId/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể xóa bản ghi hồ sơ.'),
      );
    }
  }

  static Future<List<Map<String, dynamic>>> fetchAllergies({
    required String profileId,
  }) => _fetchProfileMedicalRecords('allergies', profileId: profileId);

  static Future<Map<String, dynamic>> createAllergy(
    Map<String, dynamic> allergy, {
    required String profileId,
  }) => _createProfileMedicalRecord('allergies', allergy, profileId: profileId);

  static Future<Map<String, dynamic>> updateAllergy(
    String allergyId,
    Map<String, dynamic> allergy, {
    required String profileId,
  }) => _updateProfileMedicalRecord(
    'allergies',
    allergyId,
    allergy,
    profileId: profileId,
  );

  static Future<void> deleteAllergy(String allergyId) =>
      _deleteProfileMedicalRecord('allergies', allergyId);

  static Future<List<Map<String, dynamic>>> fetchMedications({
    required String profileId,
  }) => _fetchProfileMedicalRecords('medications', profileId: profileId);

  static Future<Map<String, dynamic>> createMedication(
    Map<String, dynamic> medication, {
    required String profileId,
  }) => _createProfileMedicalRecord(
    'medications',
    medication,
    profileId: profileId,
  );

  static Future<Map<String, dynamic>> updateMedication(
    String medicationId,
    Map<String, dynamic> medication, {
    required String profileId,
  }) => _updateProfileMedicalRecord(
    'medications',
    medicationId,
    medication,
    profileId: profileId,
  );

  static Future<void> deleteMedication(String medicationId) =>
      _deleteProfileMedicalRecord('medications', medicationId);

  static Future<List<Map<String, dynamic>>> fetchLabResults({
    required String profileId,
  }) => _fetchProfileMedicalRecords('lab-results', profileId: profileId);

  static Future<Map<String, dynamic>> createLabResult(
    Map<String, dynamic> labResult, {
    required String profileId,
  }) => _createProfileMedicalRecord(
    'lab-results', labResult, profileId: profileId,
  );

  static Future<Map<String, dynamic>> updateLabResult(
    String id,
    Map<String, dynamic> labResult, {
    required String profileId,
  }) => _updateProfileMedicalRecord(
    'lab-results', id, labResult, profileId: profileId,
  );

  static Future<void> deleteLabResult(String id) =>
      _deleteProfileMedicalRecord('lab-results', id);

  static Future<List<Map<String, dynamic>>> fetchMedicalHistories({
    required String profileId,
  }) => _fetchProfileMedicalRecords('histories', profileId: profileId);

  static Future<Map<String, dynamic>> createMedicalHistory(
    Map<String, dynamic> history, {
    required String profileId,
  }) => _createProfileMedicalRecord('histories', history, profileId: profileId);

  static Future<Map<String, dynamic>> updateMedicalHistory(
    String id,
    Map<String, dynamic> history, {
    required String profileId,
  }) => _updateProfileMedicalRecord(
    'histories', id, history, profileId: profileId,
  );

  static Future<void> deleteMedicalHistory(String id) =>
      _deleteProfileMedicalRecord('histories', id);

  static Future<Map<String, dynamic>> uploadMedicalDocument({
    required String profileId,
    required String documentType,
    required String title,
    required String fileName,
    required Uint8List fileBytes,
    String description = '',
  }) async {
    final request =
        http.MultipartRequest(
            'POST',
            Uri.parse('$baseUrl/medical-records/documents/'),
          )
          ..headers.addAll(await _authHeaders())
          ..fields.addAll({
            'profile_id': profileId,
            'document_type': documentType,
            'title': title,
            'description': description,
          })
          ..files.add(
            http.MultipartFile.fromBytes('file', fileBytes, filename: fileName),
          );
    final streamedResponse = await request.send().timeout(_loginTimeout);
    final response = await http.Response.fromStream(streamedResponse);
    if (response.statusCode != 201) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể tải tài liệu lên.'),
      );
    }
    final payload = jsonDecode(utf8.decode(response.bodyBytes));
    if (payload is! Map<String, dynamic>) {
      throw const FormatException(
        'Medical document response must be an object.',
      );
    }
    return payload;
  }

  static Future<Uint8List> downloadMedicalDocument(String documentId) async {
    final response = await _httpClient.request(
      'GET',
      Uri.parse('$baseUrl/medical-records/documents/$documentId/download/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể tải tài liệu xuống.'),
      );
    }
    return response.bodyBytes;
  }

  static Future<void> deleteMedicalDocument(String documentId) async {
    final response = await _httpClient.request(
      'DELETE',
      Uri.parse('$baseUrl/medical-records/documents/$documentId/'),
      headers: await _authHeaders(),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        _responseMessage(response.body, 'Không thể xóa tài liệu.'),
      );
    }
  }

  static String _responseMessage(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final detail =
            decoded['detail'] ?? decoded['file'] ?? decoded['profile_id'];
        if (detail is String) return ErrorMapper.toUserMessage(detail);
        if (detail is List && detail.isNotEmpty) {
          return ErrorMapper.toUserMessage(detail.first.toString());
        }
      }
    } on FormatException {
      if (body.trim().isNotEmpty) return ErrorMapper.toUserMessage(body);
    }
    return fallback;
  }

  /// Persist a manually entered measurement using the same API as device data.
  static Future<void> createManualMeasurements(
    List<Map<String, dynamic>> measurements, {
    String? profileId,
  }) async {
    final headers = {
      'Content-Type': 'application/json',
      ...await _authHeaders(),
    };
    for (final measurement in measurements) {
      final payload = <String, dynamic>{...measurement};
      if (profileId != null) payload['profile_id'] = profileId;
      final response = await _httpClient.request(
        'POST',
        Uri.parse('$baseUrl/health-measurements/'),
        headers: headers,
        body: jsonEncode(payload),
      );
      if (response.statusCode != 201) {
        throw ApiException(
          response.statusCode,
          _responseMessage(response.body, 'Không thể lưu chỉ số sức khỏe.'),
        );
      }
    }
  }
}
