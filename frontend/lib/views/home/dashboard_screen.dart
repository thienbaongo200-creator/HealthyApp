import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/error_mapper.dart';
import 'package:frontend/services/mock_health_data_service.dart';
import 'package:frontend/services/risk_message_mapper.dart';
import 'package:frontend/services/watch_service.dart';
import 'package:frontend/services/watch_sync_config.dart';
import 'package:frontend/theme/app_colors.dart';
import 'package:frontend/services/wear_offline_queue.dart';
import 'package:frontend/state/profile_selection.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:frontend/widgets/widgets.dart';
import '../../controllers/dashboard_preference_controller.dart';
import '../../models/dashboard_preference.dart';
import 'manage_metrics_bottom_sheet.dart';
import 'all_measurements_screen.dart';

import 'devices_screen.dart';
import 'family_members_screen.dart';
import 'health_journal_screen.dart';
import 'ai_assistant_screen.dart';
import 'quick_add_screen.dart';
import 'health_trends_screen.dart';
import 'main_navigation_wrapper.dart';
import 'medical_records_screen.dart';
import 'settings_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.loadProfiles, this.loadAIInsights});

  final Future<List<Map<String, dynamic>>> Function()? loadProfiles;
  final Future<List<Map<String, dynamic>>> Function(String profileId)?
  loadAIInsights;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  static const _ink = Color(0xFF18343A);
  static const _teal = Color(0xFF168B83);
  static const _canvas = Color(0xFFF5F9F8);

  int _heartRate = 0;
  String _bloodPressure = '—';
  double? _glucose;
  double? _weight;
  double? _height;
  double? _sleepHours;
  bool _wearConnected = false;
  String? _wearConnectedProfileId;
  String? _wearConnectedDeviceId;
  int _selectedTab = 0;
  String _member = 'Tôi';
  Map<String, dynamic>? _latestAIInsight;
  final List<int> _heartRateHistory = [];
  final WearOfflineQueue _wearQueue = WearOfflineQueue.instance;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  late final StreamSubscription<Map<String, dynamic>> _wearSubscription;
  late final StreamSubscription<void> _queueSubscription;
  int _failedMeasurementCount = 0;
  bool _isRetryingFailed = false;
  Timer? _batchFlushTimer;
  Completer<void>? _flushInProgress;
  ProfileSelectionController? _profileSelection;
  String? _observedProfileId;
  int _measurementRequestId = 0;
  final DashboardPreferenceController _dashboardPreference =
      DashboardPreferenceController();
  List<Map<String, dynamic>> _measurementRecords = const [];

  String? get _profileId => _profileSelection?.selectedProfileId;

  List<Map<String, dynamic>> get _profiles =>
      _profileSelection?.profiles ?? const [];

  Map<String, dynamic>? get _selectedProfile => _profiles
      .where((profile) => profile['id']?.toString() == _profileId)
      .firstOrNull;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final selection = ProfileSelectionScope.of(context);
    if (identical(selection, _profileSelection)) return;
    _profileSelection?.removeListener(_onProfileSelectionChanged);
    _profileSelection = selection;
    _observedProfileId = selection.selectedProfileId;
    selection.addListener(_onProfileSelectionChanged);
  }

  void _onProfileSelectionChanged() {
    if (!mounted) return;
    final profileId = _profileId;
    if (profileId == _observedProfileId) {
      setState(() {});
      return;
    }

    _observedProfileId = profileId;
    final profile = _selectedProfile;
    setState(() {
      _member = profile == null ? 'Tôi' : profileDisplayName(profile);
      _heartRate = 0;
      _bloodPressure = '—';
      _glucose = null;
      _weight = null;
      _height = null;
      _sleepHours = null;
      _wearConnected = false;
      _wearConnectedProfileId = null;
      _wearConnectedDeviceId = null;
      _heartRateHistory.clear();
      _measurementRecords = const [];
      _latestAIInsight = null;
    });
    if (profileId != null) {
      unawaited(_refreshFailedQueueCount());
      unawaited(_loadLatestAIInsight());
      unawaited(_refreshData());
      unawaited(_dashboardPreference.loadPreference(profileId));
    } else {
      setState(() => _failedMeasurementCount = 0);
      _dashboardPreference.clear();
    }
  }

  String? get _profileSummary {
    final profile = _selectedProfile;
    return profile == null ? null : profileDemographicSubtitle(profile);
  }

  double? get _bmi {
    final height = _height;
    final weight = _weight;
    if (height == null || height <= 0 || weight == null || weight <= 0) {
      return null;
    }
    final heightInMeters = height / 100;
    return weight / (heightInMeters * heightInMeters);
  }

  @override
  void initState() {
    super.initState();
    _dashboardPreference.addListener(_onDashboardPreferenceChanged);
    _batchFlushTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_flushMeasurements(profileId: _profileId)),
    );
    _wearSubscription = WatchService().wearDataStream.listen(
      (data) {
        if (!mounted) return;
        final eventProfileId = data['profile_id']?.toString();
        final eventDeviceId = data['device_id']?.toString();
        if (eventProfileId == null ||
            eventDeviceId == null ||
            eventProfileId != _profileId) {
          return;
        }
        final heartRate =
            (data['heart_rate'] as num?)?.toInt() ??
            (data['heartRate'] as num?)?.toInt();
        final steps = (data['steps'] as num?)?.toInt();
        final calories = (data['calories'] as num?)?.toDouble();
        if (heartRate == null || steps == null || calories == null) {
          debugPrint('[Phone] Message Wear không đủ dữ liệu: $data');
          return;
        }

        setState(() {
          _wearConnected = true;
          _wearConnectedProfileId = eventProfileId;
          _wearConnectedDeviceId = eventDeviceId;
          _heartRate = heartRate;
          _heartRateHistory.add(heartRate);
          if (_heartRateHistory.length > 12) _heartRateHistory.removeAt(0);
        });
      },
      onError: (Object error) {
        debugPrint('[Phone] Lỗi khi nhận dữ liệu từ Wear: $error');
      },
    );
    _queueSubscription = _wearQueue.changes.listen((_) {
      unawaited(_refreshFailedQueueCount());
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        _loadProfilesAndRefresh().whenComplete(() {
          if (!mounted) return;
          unawaited(_initWatchListener());
        }),
      );
    });
  }

  void _onDashboardPreferenceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadProfilesAndRefresh() async {
    try {
      final profiles =
          await (widget.loadProfiles?.call() ?? ApiService.fetchProfiles());
      if (!mounted) return;
      final previousProfileId = _profileId;
      _profileSelection!.setProfiles(profiles);
      if (previousProfileId == _profileId) {
        await _loadLatestAIInsight();
        await _refreshData();
        final profileId = _profileId;
        if (profileId != null) {
          await _dashboardPreference.loadPreference(profileId);
        } else {
          _dashboardPreference.clear();
        }
      }
    } catch (error) {
      if (mounted) _showMessage(ErrorMapper.toUserMessage(error.toString()));
    }
    unawaited(_flushMeasurements(profileId: _profileId));
  }

  Future<void> _loadLatestAIInsight() async {
    final profileId = _profileId;
    if (profileId == null) return;
    try {
      final insights =
          await (widget.loadAIInsights?.call(profileId) ??
              ApiService.fetchAIInsights(profileId: profileId));
      if (!mounted || profileId != _profileId) return;
      setState(
        () => _latestAIInsight = insights
            .where((item) => item['profile_id']?.toString() == profileId)
            .firstOrNull,
      );
    } catch (error) {
      debugPrint('[Dashboard] Unable to load latest AI insight: $error');
      if (mounted && profileId == _profileId) {
        setState(() => _latestAIInsight = null);
      }
    }
  }

  Future<void> _refreshFailedQueueCount() async {
    final profileId = _profileId;
    if (profileId == null) {
      if (mounted && _failedMeasurementCount != 0) {
        setState(() => _failedMeasurementCount = 0);
      }
      return;
    }
    final failed = await _wearQueue.failedCount(profileId: profileId);
    if (!mounted || profileId != _profileId) return;
    if (_failedMeasurementCount != failed) {
      setState(() => _failedMeasurementCount = failed);
    }
  }

  Future<void> _retryFailedMeasurements() async {
    final profileId = _profileId;
    if (profileId == null || _isRetryingFailed) return;
    setState(() => _isRetryingFailed = true);
    try {
      final result = await _flushMeasurements(
        profileId: profileId,
        retryFailed: true,
      );
      if (!mounted || profileId != _profileId) return;
      await _refreshFailedQueueCount();
      _showMessage(
        'Đặt lại ${result.reset}; gửi ${result.attempted}, tạo mới ${result.created}, '
        'trùng ${result.duplicates}, từ chối ${result.rejected}, '
        'còn chờ ${result.retryPending}.',
      );
    } finally {
      if (mounted) setState(() => _isRetryingFailed = false);
    }
  }

  Future<void> _enqueueWearSnapshot(
    String profileId,
    String deviceId,
    String sampleKey,
    int heartRate,
    int steps,
    double calories,
    String measuredAt,
    String startTime,
  ) async {
    for (final measurement in <Map<String, dynamic>>[
      {
        'measurement_type': 'HEART_RATE',
        'value': heartRate,
        'unit': 'bpm',
        'measured_at': measuredAt,
        'idempotency_key': '${sampleKey}_heart_rate',
        'device_id': deviceId,
      },
      {
        'measurement_type': 'STEPS',
        'value': steps,
        'unit': 'steps',
        'start_time': startTime,
        'end_time': measuredAt,
        'measured_at': measuredAt,
        'idempotency_key': '${sampleKey}_steps',
        'device_id': deviceId,
      },
      {
        'measurement_type': 'CALORIES',
        // The backend model stores DecimalField(max_digits=10, decimal_places=2).
        'value': double.parse(calories.toStringAsFixed(2)),
        'unit': 'kcal',
        'start_time': startTime,
        'end_time': measuredAt,
        'measured_at': measuredAt,
        'idempotency_key': '${sampleKey}_calories',
        'device_id': deviceId,
      },
    ]) {
      await _wearQueue.enqueue(profileId, measurement);
    }
    unawaited(_flushMeasurements(profileId: profileId));
  }

  Future<void> _persistWearData(Map<String, dynamic> data) async {
    final heartRate =
        (data['heart_rate'] as num?)?.toInt() ??
        (data['heartRate'] as num?)?.toInt();
    final steps = (data['steps'] as num?)?.toInt();
    final calories = (data['calories'] as num?)?.toDouble();
    if (heartRate == null || steps == null || calories == null) {
      throw const FormatException(
        'Wear payload is missing required measurements.',
      );
    }
    final identifier = data['device_identifier']?.toString().trim() ?? '';
    if (identifier.isEmpty) {
      throw const FormatException(
        'Wear payload must include its paired device identifier.',
      );
    }
    final accessibleProfileIds = _profiles
        .map((profile) => profile['id']?.toString())
        .whereType<String>()
        .toSet();
    final storedDevices = await _secureStorage.readAll();
    const identifierPrefix = 'paired_device_identifier_';
    final matches = <({String profileId, String deviceId})>[];
    for (final entry in storedDevices.entries.where((entry) {
      if (!entry.key.startsWith(identifierPrefix) ||
          entry.value != identifier) {
        return false;
      }
      final profileId = entry.key.substring(identifierPrefix.length);
      return accessibleProfileIds.contains(profileId);
    })) {
      final profileId = entry.key.substring(identifierPrefix.length);
      final deviceId = storedDevices['paired_device_$profileId'];
      if (deviceId != null && deviceId.isNotEmpty) {
        matches.add((profileId: profileId, deviceId: deviceId));
      }
    }
    if (matches.isEmpty) {
      for (final profileId in accessibleProfileIds) {
        final devices = await ApiService.fetchDevices(profileId: profileId);
        for (final device in devices) {
          if (device['device_identifier']?.toString() != identifier ||
              device['status'] != 'ACTIVE') {
            continue;
          }
          final deviceId = device['id']?.toString();
          if (deviceId != null && deviceId.isNotEmpty) {
            matches.add((profileId: profileId, deviceId: deviceId));
          }
        }
      }
    }
    if (matches.length != 1) {
      throw FormatException(
        matches.isEmpty
            ? 'Không tìm thấy thiết bị đang hoạt động đã ghép với mã "$identifier" trong các hồ sơ được phép truy cập.'
            : 'The device identifier matches more than one accessible profile; keep it paired to one profile.',
      );
    }
    final owner = matches.single;
    await _secureStorage.write(
      key: 'paired_device_${owner.profileId}',
      value: owner.deviceId,
    );
    await _secureStorage.write(
      key: 'paired_device_identifier_${owner.profileId}',
      value: identifier,
    );
    final measuredAt =
        DateTime.tryParse(
          (data['measured_at'] ?? data['timestamp'])?.toString() ?? '',
        ) ??
        DateTime.now().toUtc();
    final endTime = measuredAt.toUtc();
    final intervalSeconds = (data['interval_seconds'] as num?)?.toInt() ?? 60;
    final startTime = endTime.subtract(
      Duration(seconds: intervalSeconds.clamp(1, 3600).toInt()),
    );
    await _enqueueWearSnapshot(
      owner.profileId,
      owner.deviceId,
      data['idempotency_key']?.toString() ?? createIdempotencyKey(),
      heartRate,
      steps,
      calories,
      endTime.toIso8601String(),
      startTime.toIso8601String(),
    );
    // These identities are resolved locally from the current authorized
    // profile/device mapping; never trust profile/device fields from the watch.
    data['profile_id'] = owner.profileId;
    data['device_id'] = owner.deviceId;
  }

  Future<void> _initWatchListener() async {
    if (!mounted || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await WatchService().initPhoneListener(
        port: phoneSyncPort,
        persistBeforeAcknowledgement: _persistWearData,
      );
    } catch (error, stackTrace) {
      debugPrint(
        '[Phone] Không thể khởi tạo Watch listener: $error\n$stackTrace',
      );
    }
  }

  Future<BatchQueueSyncSummary> _flushMeasurements({
    String? profileId,
    bool retryFailed = false,
  }) async {
    if (profileId == null) return const BatchQueueSyncSummary();
    while (_flushInProgress != null) {
      await _flushInProgress!.future;
    }
    final flushCompleter = Completer<void>();
    _flushInProgress = flushCompleter;
    var reset = 0;
    final syncedProfileIds = <String>{};
    var attempted = 0;
    var created = 0;
    var duplicates = 0;
    var rejected = 0;
    try {
      if (retryFailed) {
        final failed = await _wearQueue.failedItems(profileId: profileId);
        for (final item in failed) {
          await _wearQueue.retryFailed(item.key);
        }
        reset = failed.length;
      }
      while (true) {
        final ready = await _wearQueue.ready(limit: 100, profileId: profileId);
        if (ready.isEmpty) break;
        final firstValid = ready.where((item) {
          final deviceId = item.measurement['device_id']?.toString() ?? '';
          return deviceId.isNotEmpty;
        }).firstOrNull;
        if (firstValid == null) {
          for (final item in ready) {
            await _wearQueue.markFailed(
              item.key,
              'Không có thiết bị đã ghép nối được ghi nhận cùng mẫu đo này.',
            );
          }
          break;
        }
        final selectedProfileId = firstValid.profileId;
        final batch = ready
            .where(
              (item) =>
                  item.profileId == selectedProfileId &&
                  (item.measurement['device_id']?.toString().isNotEmpty ??
                      false),
            )
            .toList();
        List<Map<String, dynamic>> activeDevices;
        try {
          activeDevices = await ApiService.fetchDevices(
            profileId: selectedProfileId,
          );
        } on ApiException catch (error) {
          if (error.statusCode == 403 || error.statusCode == 404) {
            for (final item in batch) {
              await _wearQueue.markFailed(item.key, error.message);
            }
            rejected += batch.length;
            continue;
          }
          for (final item in batch) {
            await _wearQueue.scheduleRetry(item, error.message);
          }
          break;
        } catch (error) {
          for (final item in batch) {
            await _wearQueue.scheduleRetry(
              item,
              'Device verification failed: $error',
            );
          }
          break;
        }
        final activeDeviceIds = activeDevices
            .where((device) => device['status'] == 'ACTIVE')
            .map((device) => device['id']?.toString())
            .whereType<String>()
            .toSet();
        final validBatch = <WearQueueItem>[];
        for (final item in batch) {
          final deviceId = item.measurement['device_id']?.toString();
          if (deviceId != null && activeDeviceIds.contains(deviceId)) {
            validBatch.add(item);
          } else {
            await _wearQueue.markFailed(
              item.key,
              'Thiết bị không còn ACTIVE hoặc không thuộc hồ sơ này.',
            );
            rejected++;
          }
        }
        if (validBatch.isEmpty) continue;
        final sendBatch = validBatch;
        final payloads = sendBatch.map((item) => item.measurement).toList();
        attempted += sendBatch.length;
        await _wearQueue.markSending(sendBatch);
        final result = await ApiService.sendHealthMeasurements(
          payloads,
          profileId: selectedProfileId,
        );
        if (result == null) {
          for (final item in sendBatch) {
            await _wearQueue.scheduleRetry(item, 'Network or server error');
          }
          break;
        }
        debugPrint(
          '[Dashboard] Wear batch result: '
          'created=${result.createdKeys.length}, '
          'duplicate=${result.duplicateKeys.length}, '
          'rejected=${result.rejectedKeys.length}, '
          'retry=${result.retryKeys.length}.',
        );
        created += result.createdKeys.length;
        duplicates += result.duplicateKeys.length;
        rejected += result.rejectedKeys.length;
        for (final item in sendBatch) {
          if (result.acknowledgedKeys.contains(item.key)) {
            await _wearQueue.markSynced(item.key);
            syncedProfileIds.add(selectedProfileId);
          } else if (result.rejectedKeys.contains(item.key)) {
            await _wearQueue.markFailed(
              item.key,
              result.errorsByKey[item.key] ??
                  'Máy chủ từ chối dữ liệu theo kiểm tra hợp lệ.',
            );
          } else {
            await _wearQueue.scheduleRetry(item, 'Server requested retry');
          }
        }
      }
    } finally {
      _flushInProgress = null;
      flushCompleter.complete();
      if (syncedProfileIds.contains(_profileId)) await _refreshData();
    }
    return BatchQueueSyncSummary(
      reset: reset,
      attempted: attempted,
      created: created,
      duplicates: duplicates,
      rejected: rejected,
      retryPending: await _wearQueue.pendingCount(profileId: profileId),
    );
  }

  @override
  void dispose() {
    WatchService().removePersister(_persistWearData);
    _profileSelection?.removeListener(_onProfileSelectionChanged);
    _dashboardPreference.removeListener(_onDashboardPreferenceChanged);
    _batchFlushTimer?.cancel();
    _wearSubscription.cancel();
    _queueSubscription.cancel();
    _dashboardPreference.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refreshData() async {
    final requestId = ++_measurementRequestId;
    final requestProfileId = _profileId;
    if (requestProfileId == null) {
      if (mounted) {
        setState(() {
          _heartRate = 0;
          _bloodPressure = '—';
          _glucose = null;
          _weight = null;
          _height = null;
          _sleepHours = null;
          _heartRateHistory.clear();
        });
      }
      return;
    }
    try {
      final records = await ApiService.fetchHealthMeasurements(
        profileId: requestProfileId,
      );
      if (!mounted ||
          requestId != _measurementRequestId ||
          requestProfileId != _profileId) {
        return;
      }
      Map<String, dynamic>? latest(String type) {
        final record = records
            .where((r) => r['measurement_type'] == type)
            .firstOrNull;
        return record;
      }

      Map<String, dynamic>? latestByMeasuredAt(String type) {
        Map<String, dynamic>? result;
        DateTime? latestAt;
        for (final record in records) {
          if (record['measurement_type'] != type) continue;
          final measuredAt = DateTime.tryParse(
            record['measured_at']?.toString() ?? '',
          );
          if (result == null ||
              (measuredAt != null &&
                  (latestAt == null || measuredAt.isAfter(latestAt)))) {
            result = record;
            latestAt = measuredAt;
          }
        }
        return result;
      }

      num? numeric(dynamic value) =>
          value is num ? value : num.tryParse(value?.toString() ?? '');
      final heartRate = numeric(latest('HEART_RATE')?['value'])?.toInt();
      final bloodPressure = latest('BLOOD_PRESSURE');
      final glucose = numeric(latest('BLOOD_GLUCOSE')?['value'])?.toDouble();
      final profile = _selectedProfile;
      final weight =
          numeric(latestByMeasuredAt('WEIGHT')?['value'])?.toDouble() ??
          numeric(profile?['weight_kg'])?.toDouble();
      final height =
          numeric(latestByMeasuredAt('HEIGHT')?['value'])?.toDouble() ??
          numeric(profile?['height_cm'])?.toDouble();
      final sleep = latest('SLEEP');
      setState(() {
        _measurementRecords = records;
        if (heartRate != null) _heartRate = heartRate;
        if (bloodPressure != null) {
          final systolic = numeric(bloodPressure['value']);
          final diastolic = numeric(bloodPressure['value_secondary']);
          if (systolic != null && diastolic != null) {
            _bloodPressure =
                '${systolic.toStringAsFixed(0)}/${diastolic.toStringAsFixed(0)}';
          }
        }
        if (glucose != null) _glucose = glucose;
        _weight = weight;
        _height = height;
        if (sleep != null) _sleepHours = numeric(sleep['value'])?.toDouble();
        if (heartRate != null &&
            (_heartRateHistory.isEmpty ||
                _heartRateHistory.last != heartRate)) {
          _heartRateHistory.add(heartRate);
          if (_heartRateHistory.length > 12) _heartRateHistory.removeAt(0);
        }
      });
    } catch (error) {
      if (mounted &&
          requestId == _measurementRequestId &&
          requestProfileId == _profileId) {
        _showMessage(
          error is ApiException
              ? error.message
              : 'Không thể tải dữ liệu sức khỏe.',
        );
      }
    }
  }

  String _metricValue(String code) {
    num? value(String type) {
      final rows =
          _measurementRecords
              .where((row) => row['measurement_type'] == type)
              .toList()
            ..sort(
              (a, b) => (b['measured_at'] ?? '').toString().compareTo(
                (a['measured_at'] ?? '').toString(),
              ),
            );
      final raw = rows.isEmpty ? null : rows.first['value'];
      return raw is num ? raw : num.tryParse(raw?.toString() ?? '');
    }

    switch (code) {
      case 'HEART_RATE':
        return _heartRate > 0 ? '$_heartRate bpm' : '—';
      case 'BLOOD_PRESSURE':
        return '$_bloodPressure mmHg';
      case 'BMI':
        return _bmi?.toStringAsFixed(1) ?? '—';
      case 'TEMPERATURE':
        return '${value(code)?.toStringAsFixed(1) ?? '—'} °C';
      case 'WEIGHT':
        return '${_weight?.toStringAsFixed(1) ?? '—'} kg';
      case 'HEIGHT':
        return '${_formatHeight(_height)} cm';
      case 'SLEEP':
        return '${_sleepHours?.toStringAsFixed(1) ?? '—'} giờ';
      case 'BLOOD_GLUCOSE':
        return '${_glucose?.toStringAsFixed(1) ?? '—'} mg/dL';
      case 'STEPS':
        return '${value(code)?.toStringAsFixed(0) ?? '—'} bước';
      case 'CALORIES':
        return '${value(code)?.toStringAsFixed(0) ?? '—'} kcal';
      default:
        return '—';
    }
  }

  Widget _trackedMetricsSection() {
    final preference = _dashboardPreference.preference;
    final order = preference?.metricOrder ?? DashboardPreference.defaults;
    final selected =
        preference?.selectedMetrics ?? DashboardPreference.defaults;
    final metrics = order.where(selected.contains).toList();
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _sectionTitle('Trạng thái sức khỏe', 'Cập nhật gần đây'),
            ),
            IconButton(
              tooltip: 'Quản lý chỉ số theo dõi',
              onPressed: _profileId == null
                  ? null
                  : () async {
                      await ManageMetricsBottomSheet.show(
                        context,
                        _dashboardPreference,
                        _profileId!,
                      );
                      if (mounted) setState(() {});
                    },
              icon: const Icon(Icons.add_circle_outline, color: _teal),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (metrics.isEmpty)
          _card(
            child: const Padding(
              padding: EdgeInsets.all(18),
              child: DashboardEmptyMetricsState(),
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: metrics.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              mainAxisExtent: 56 + 28 * textScale,
            ),
            itemBuilder: (context, index) {
              final code = metrics[index];
              final style = _metricStyle(code);
              return Material(
                color: Colors.white.withValues(alpha: .82),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _openMetric(code),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: style.color.withValues(alpha: .15),
                      ),
                    ),
                    child: _metric(
                      icon: style.icon,
                      color: style.color,
                      label: MetricDefinition.byCode(code).label,
                      value: _metricValue(code),
                      unit: '',
                    ),
                  ),
                ),
              );
            },
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) =>
                    AllMeasurementsScreen(measurements: _measurementRecords),
              ),
            ),
            icon: const Icon(Icons.arrow_forward, size: 18),
            label: const Text('Xem tất cả'),
          ),
        ),
      ],
    );
  }

  ({IconData icon, Color color}) _metricStyle(String code) => switch (code) {
    'HEART_RATE' => (
      icon: Icons.favorite_rounded,
      color: const Color(0xFFE66B71),
    ),
    'BLOOD_PRESSURE' => (
      icon: Icons.monitor_heart_rounded,
      color: const Color(0xFF28A99A),
    ),
    'BMI' => (icon: Icons.calculate_outlined, color: const Color(0xFF9A7BC1)),
    'TEMPERATURE' => (
      icon: Icons.thermostat_rounded,
      color: const Color(0xFFEF8756),
    ),
    'WEIGHT' => (
      icon: Icons.monitor_weight_outlined,
      color: const Color(0xFF438ED8),
    ),
    'HEIGHT' => (icon: Icons.height_rounded, color: const Color(0xFF7D9B68)),
    'SLEEP' => (icon: Icons.bedtime_rounded, color: const Color(0xFF8B83D7)),
    'BLOOD_GLUCOSE' => (
      icon: Icons.water_drop_rounded,
      color: const Color(0xFF52A8D5),
    ),
    'STEPS' => (
      icon: Icons.directions_walk_rounded,
      color: const Color(0xFFE9A340),
    ),
    'CALORIES' => (
      icon: Icons.local_fire_department_rounded,
      color: const Color(0xFFE57C4D),
    ),
    _ => (icon: Icons.health_and_safety_outlined, color: _teal),
  };

  void _openMetric(String code) {
    if (code == 'HEART_RATE') {
      unawaited(_openTrends());
    } else {
      unawaited(_openQuickAdd(measurementType: code));
    }
  }

  Future<void> _openQuickAdd({String? measurementType}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => QuickAddScreen(
          member: _member,
          profileId: _profileId,
          initialMeasurementType: measurementType,
        ),
      ),
    );
    if (saved == true && mounted) {
      await _refreshData();
      if (mounted) _showMessage('Đã lưu và cập nhật chỉ số sức khỏe.');
    }
  }

  Future<void> _openTrends() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            HealthTrendsScreen(member: _member, profileId: _profileId),
      ),
    );
  }

  Future<void> _selectMember() async {
    if (_profiles.isEmpty) {
      try {
        _profileSelection!.setProfiles(await ApiService.fetchProfiles());
      } catch (error) {
        if (mounted) _showMessage(ErrorMapper.toUserMessage(error.toString()));
        return;
      }
    }
    if (!mounted) return;
    final member = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('Chọn hồ sơ đang xem')),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE6F4F1),
                  child: Icon(Icons.groups_outlined, color: _teal),
                ),
                title: const Text('Quản lý thành viên gia đình'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, '__manage_members__'),
              ),
              const Divider(height: 1),
              for (final profile in _profiles)
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: const Color(0xFFE6F4F1),
                    child: Icon(
                      profile['profile_type'] == 'SELF'
                          ? Icons.person
                          : Icons.family_restroom,
                      color: _teal,
                    ),
                  ),
                  title: Text(profileDisplayName(profile)),
                  subtitle: Text(profileDemographicSubtitle(profile)),
                  trailing: profile['id']?.toString() == _profileId
                      ? const Icon(Icons.check, color: _teal)
                      : null,
                  onTap: () =>
                      Navigator.pop(context, profile['id']?.toString()),
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    if (member == '__manage_members__' && mounted) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => const FamilyMembersScreen()),
      );
      return;
    }
    if (member != null && mounted) {
      final profile = _profiles
          .where((item) => item['id']?.toString() == member)
          .firstOrNull;
      if (profile == null) return;
      _profileSelection!.selectProfileId(member);
    }
  }

  Widget _card({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.all(18),
  }) {
    return GlassCard(
      padding: padding,
      borderRadius: 20,
      blur: 10,
      backgroundColor: Colors.white.withValues(alpha: .46),
      borderColor: Colors.white.withValues(alpha: .62),
      borderWidth: .5,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _canvas,
      body: SkyBackground(
        child: SafeArea(
          child: RefreshIndicator(
            color: _teal,
            onRefresh: _refreshData,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Chào mừng bạn!',
                            style: TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w800,
                              color: _ink,
                              letterSpacing: -.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Cùng chăm sóc sức khỏe mỗi ngày',
                            style: TextStyle(
                              color: Colors.blueGrey.shade500,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton.filledTonal(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsScreen(),
                        ),
                      ),
                      icon: const Icon(Icons.settings_outlined),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: _ink,
                        side: const BorderSide(color: Color(0xFFE7EFED)),
                      ),
                      tooltip: 'Cài đặt',
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: _selectMember,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(color: const Color(0xFFE7EFED)),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.person_outline,
                                size: 18,
                                color: _teal,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  'Đang xem: $_member',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _ink,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.keyboard_arrow_down,
                                size: 18,
                                color: _ink,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _connectionPill(),
                  ],
                ),
                if (_failedMeasurementCount > 0) ...[
                  const SizedBox(height: 10),
                  _card(
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$_failedMeasurementCount bản ghi cần xử lý',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _isRetryingFailed
                              ? null
                              : _retryFailedMeasurements,
                          icon: const Icon(Icons.replay_rounded),
                          label: Text(
                            _isRetryingFailed ? 'Đang thử...' : 'Thử lại',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_profileSummary case final summary?) ...[
                  const SizedBox(height: 8),
                  Text(
                    summary,
                    style: const TextStyle(
                      color: Color(0xFF83918F),
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 23),
                _trackedMetricsSection(),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => const MedicalRecordsScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('Hồ sơ y tế & đơn thuốc'),
                ),
                const SizedBox(height: 23),
                _sectionTitle('Xu hướng sức khỏe', 'Trong ngày'),
                const SizedBox(height: 12),
                _card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            _heartRate > 0 ? '$_heartRate' : '—',
                            style: const TextStyle(
                              color: _ink,
                              fontWeight: FontWeight.w800,
                              fontSize: 28,
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(left: 5, bottom: 5),
                            child: Text(
                              'bpm hiện tại',
                              style: TextStyle(
                                color: Color(0xFF83918F),
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            _heartRateHistory.length >= 2
                                ? 'Dữ liệu từ đồng hồ'
                                : 'Chưa có đủ dữ liệu',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Color(0xFF83918F),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 116,
                        width: double.infinity,
                        child: _heartRateHistory.length < 2
                            ? _emptyChart()
                            : _HeartRateChart(
                                values: List.of(_heartRateHistory),
                              ),
                      ),
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _openTrends,
                    icon: const Icon(Icons.insights_outlined, size: 17),
                    label: const Text('Chi tiết thống kê'),
                    style: TextButton.styleFrom(foregroundColor: _teal),
                  ),
                ),
                const SizedBox(height: 16),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => _selectNavigationTab(2),
                  child: _card(
                    padding: const EdgeInsets.all(15),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: const Color(0xFFEAF6F3),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(
                            Icons.auto_awesome_outlined,
                            color: _teal,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'Nhận định sức khỏe gần nhất',
                                      style: TextStyle(
                                        color: _ink,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  if (_latestAIInsight?['risk_level'] is String)
                                    Text(
                                      switch (_latestAIInsight!['risk_level']) {
                                        'HIGH' => 'Cao',
                                        'MEDIUM' => 'Trung bình',
                                        'LOW' => 'Thấp',
                                        _ => 'Chưa đủ dữ liệu',
                                      },
                                      style: TextStyle(
                                        color:
                                            switch (_latestAIInsight!['risk_level']) {
                                              'HIGH' => AppColors.danger,
                                              'MEDIUM' => AppColors.warning,
                                              _ => AppColors.success,
                                            },
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                RiskMessageMapper.summaryToUserMessage(
                                  _latestAIInsight?['summary']?.toString(),
                                ),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF667572),
                                  fontSize: 12,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Mở Trợ lý sức khỏe',
                                style: TextStyle(
                                  color: _teal,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                _card(
                  padding: const EdgeInsets.all(15),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: const Color(0xFFEAF6F3),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.lightbulb_outline_rounded,
                          color: _teal,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Một chút nhắc nhở',
                              style: TextStyle(
                                color: _ink,
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Đeo đồng hồ để cập nhật chỉ số hoạt động.',
                              style: TextStyle(
                                color: Color(0xFF83918F),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: MainNavigationWrapper(
        selectedIndex: _selectedTab,
        onSelected: _selectNavigationTab,
        onQuickAdd: _openQuickAdd,
      ),
    );
  }

  Widget _connectionPill() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
    decoration: BoxDecoration(
      color: _wearConnected ? const Color(0xFFE8F5EF) : const Color(0xFFF1F4F3),
      borderRadius: BorderRadius.circular(24),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.circle,
          size: 7,
          color: _wearConnected
              ? const Color(0xFF35A77B)
              : const Color(0xFF9AA7A4),
        ),
        const SizedBox(width: 6),
        Text(
          _wearConnected ? 'Đã kết nối' : 'Chưa kết nối',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: _wearConnected
                ? const Color(0xFF318461)
                : const Color(0xFF7D8987),
          ),
        ),
      ],
    ),
  );

  Widget _sectionTitle(String title, String trailing) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          softWrap: true,
          style: const TextStyle(
            fontSize: 17,
            color: _ink,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          trailing,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.end,
          style: const TextStyle(fontSize: 11, color: Color(0xFF899592)),
        ),
      ),
    ],
  );

  Widget _metric({
    required IconData icon,
    required Color color,
    required String label,
    required String value,
    required String unit,
  }) => Row(
    children: [
      Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Icon(icon, size: 19, color: color),
      ),
      const SizedBox(width: 9),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF83918F), fontSize: 11),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      value,
                      maxLines: 1,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        unit,
                        maxLines: 1,
                        style: const TextStyle(
                          color: Color(0xFF83918F),
                          fontSize: 9,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  String _formatHeight(double? height) {
    if (height == null || !height.isFinite || height <= 0) return '—';
    return height == height.roundToDouble()
        ? height.toStringAsFixed(0)
        : height.toStringAsFixed(1);
  }

  Widget _metricDivider() => Container(
    width: 1,
    height: 46,
    margin: const EdgeInsets.symmetric(horizontal: 12),
    color: const Color(0xFFEDF1F0),
  );

  Widget _emptyChart() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.show_chart_rounded,
          size: 27,
          color: _teal.withValues(alpha: .55),
        ),
        const SizedBox(height: 3),
        const Text(
          'Biểu đồ sẽ xuất hiện khi có dữ liệu đo',
          style: TextStyle(color: Color(0xFF83918F), fontSize: 11),
        ),
      ],
    ),
  );

  Future<void> _selectNavigationTab(int index) async {
    if (index == 0) return;
    setState(() => _selectedTab = index);
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => switch (index) {
          1 => HealthJournalScreen(
            initialMember: _member,
            initialProfileId: _profileId,
          ),
          2 => AiAssistantScreen(
            initialMember: _member,
            initialProfileId: _profileId,
          ),
          _ => DevicesScreen(
            isWatchConnected: _wearConnected,
            wearConnectedProfileId: _wearConnectedProfileId,
            wearConnectedDeviceId: _wearConnectedDeviceId,
            profileId: _profileId,
            member: _member,
            onSync: (profileId, {required retryFailed}) => _flushMeasurements(
              profileId: profileId,
              retryFailed: retryFailed,
            ),
          ),
        },
      ),
    );
    if (mounted) setState(() => _selectedTab = 0);
  }
}

class _HeartRateChart extends StatelessWidget {
  const _HeartRateChart({required this.values});
  final List<int> values;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _HeartRatePainter(values),
    child: const SizedBox.expand(),
  );
}

const dashboardEmptyMetricsMessage =
    'Chưa chọn chỉ số nào. Nhấn + để thêm chỉ số.';

class DashboardEmptyMetricsState extends StatelessWidget {
  const DashboardEmptyMetricsState({super.key});

  @override
  Widget build(BuildContext context) =>
      const Text(dashboardEmptyMetricsMessage);
}

class _HeartRatePainter extends CustomPainter {
  const _HeartRatePainter(this.values);
  final List<int> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;
    final grid = Paint()
      ..color = const Color(0xFFEDF1F0)
      ..strokeWidth = 1;
    for (var i = 0; i < 3; i++) {
      final y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final minPoint = values.reduce((a, b) => a < b ? a : b);
    final maxPoint = values.reduce((a, b) => a > b ? a : b);
    final minValue = math.max(35, minPoint - 12).toDouble();
    final maxValue = math.max(minValue + 1, maxPoint + 12).toDouble();
    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y =
          size.height -
          (values[i] - minValue) / (maxValue - minValue) * size.height;
      points.add(Offset(x, y));
    }
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final previous = points[i - 1];
      final current = points[i];
      final controlX = (previous.dx + current.dx) / 2;
      line.cubicTo(
        controlX,
        previous.dy,
        controlX,
        current.dy,
        current.dx,
        current.dy,
      );
    }
    final fill = Path.from(line)
      ..lineTo(points.last.dx, size.height)
      ..lineTo(points.first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x4439A99C), Color(0x0039A99C)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = const Color(0xFF168B83)
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final dot = Paint()..color = const Color(0xFF168B83);
    canvas.drawCircle(points.last, 4, Paint()..color = Colors.white);
    canvas.drawCircle(points.last, 3, dot);
  }

  @override
  bool shouldRepaint(covariant _HeartRatePainter oldDelegate) =>
      oldDelegate.values != values;
}
