import 'dart:convert';

import 'package:flutter/material.dart';
import 'main_navigation_wrapper.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/error_mapper.dart';
import 'package:frontend/services/ai_service.dart';
import 'package:frontend/services/risk_message_mapper.dart';
import 'package:frontend/state/profile_selection.dart';
import 'package:frontend/theme/app_colors.dart';
import 'package:frontend/theme/app_spacing.dart';
import 'package:frontend/utils/vietnamese_date_time.dart';
import 'package:frontend/views/home/quick_add_screen.dart';
import 'package:frontend/widgets/widgets.dart';

class AiAssistantScreen extends StatefulWidget {
  const AiAssistantScreen({
    super.key,
    this.initialMember = 'Tôi',
    this.initialProfileId,
    this.loadProfiles,
    this.loadInsights,
    this.loadConversations,
    this.loadConversationMessages,
  });

  final String initialMember;
  final String? initialProfileId;
  final Future<List<Map<String, dynamic>>> Function()? loadProfiles;
  final Future<List<Map<String, dynamic>>> Function(String profileId)?
  loadInsights;
  final Future<List<Map<String, dynamic>>> Function(String profileId)?
  loadConversations;
  final Future<List<Map<String, dynamic>>> Function(String conversationId)?
  loadConversationMessages;

  @override
  State<AiAssistantScreen> createState() => _AiAssistantScreenState();
}

class _AiAssistantScreenState extends State<AiAssistantScreen>
    with SingleTickerProviderStateMixin {
  static const _teal = AppColors.primary;
  static const _ink = AppColors.textPrimary;
  static const _quickQuestions = [
    'Tôi nên theo dõi chỉ số nào mỗi ngày?',
    'Làm sao để ngủ tốt hơn?',
    'Đi bộ bao lâu là phù hợp?',
  ];

  late final TabController _tabController;
  late String _selectedMember;
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  bool _keyboardVisible = false;
  final AiApiService _aiApiService = AiApiService();
  final List<_ChatMessage> _messages = [
    _ChatMessage(
      text:
          'Xin chào! Mình có thể giúp bạn tìm hiểu các chỉ số sức khỏe. Bạn muốn hỏi điều gì?',
      isUser: false,
      sentAt: DateTime.now(),
    ),
  ];
  List<Map<String, dynamic>> _conversations = [];

  bool _isAnalyzing = false;
  bool _isSendingChat = false;
  bool _isLoadingChatProfile = true;
  bool _isLoadingConversations = false;
  String? _chatProfileId;
  String? _chatProfileError;
  String? _chatHistoryError;
  String? _conversationId;
  bool _profileSelectionChanged = false;
  int _profileLoadRequest = 0;
  int _conversationLoadRequest = 0;
  bool _analysisLoaded = false;
  bool _isLoadingSavedAssessment = false;
  bool _resultIsSaved = false;
  int _savedAssessmentRequest = 0;
  DateTime? _assessmentCreatedAt;
  DateTime? _assessmentPeriodStart;
  DateTime? _assessmentPeriodEnd;
  String? _analysisError;
  int? _measurementsInPeriod;
  int? _peakHeartRate;
  DateTime? _peakHeartRateAt;
  bool _heartRateIsPeriodPeak = false;
  String? _riskLevel;
  List<String> _riskWarnings = [];
  List<String> _riskRecommendations = [];
  String? _riskRecommendation;
  String? _riskInterpretation;
  String? _riskGeneratedBy;
  int? _measurementCount;
  RiskAnalysisMetadata? _riskMetadata;
  String? _statisticsError;

  @override
  void initState() {
    super.initState();
    _selectedMember = widget.initialMember;
    _tabController = TabController(length: 2, vsync: this)
      ..addListener(_onTabChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadChatProfile());
  }

  void _onTabChanged() {
    if (_tabController.index != 1) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (keyboardVisible && !_keyboardVisible) _scrollToBottom();
    _keyboardVisible = keyboardVisible;
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _analyzeNow({String? profileIdOverride}) async {
    final requestProfileId = profileIdOverride ?? _chatProfileId;
    if (requestProfileId == null) {
      _showMessage('Hồ sơ đang xem chưa sẵn sàng.');
      return;
    }
    setState(() {
      _isAnalyzing = true;
      _resultIsSaved = false;
      _analysisError = null;
      _statisticsError = null;
    });
    try {
      final outcome =
          await RiskAnalysisWorkflow(
            analyze: (profileId) async {
              final result = await _aiApiService.assessRisk(
                profileId: profileId,
              );
              if (result.profileId != profileId) {
                throw const FormatException(
                  'Kết quả phân tích không khớp hồ sơ đang xem.',
                );
              }
              return result;
            },
            loadMeasurements: (profileId) =>
                ApiService.fetchHealthMeasurements(profileId: profileId),
          ).run(
            profileId: requestProfileId,
            onRiskResult: (risk) {
              if (!mounted || requestProfileId != _chatProfileId) return;
              final latestHeartRate =
                  risk.metadata?.latestMeasurements['HEART_RATE'];
              final rawLatestHeartRate = latestHeartRate?['value'];
              setState(() {
                _analysisLoaded = true;
                _assessmentCreatedAt =
                    risk.createdAt?.toLocal() ?? DateTime.now();
                _assessmentPeriodStart = risk.metadata?.periodStart;
                _assessmentPeriodEnd = risk.metadata?.periodEnd;
                _measurementCount = risk.metadata?.measurementCount;
                _measurementsInPeriod =
                    risk.metadata?.measurementCounts['HEART_RATE'];
                _peakHeartRate = rawLatestHeartRate is num
                    ? rawLatestHeartRate.toInt()
                    : int.tryParse(rawLatestHeartRate?.toString() ?? '');
                _peakHeartRateAt = DateTime.tryParse(
                  latestHeartRate?['measured_at']?.toString() ?? '',
                )?.toLocal();
                _riskLevel = risk.riskLevel;
                _riskWarnings = risk.warnings;
                _riskRecommendations = risk.recommendations;
                _riskRecommendation = risk.recommendation;
                _riskInterpretation = risk.generatedBy == 'RULE_AND_AI'
                    ? risk.interpretation
                    : null;
                _riskGeneratedBy = risk.generatedBy;
                _riskMetadata = risk.metadata;
                _analysisError = null;
                _isAnalyzing = false;
              });
            },
          );
      if (!mounted || requestProfileId != _chatProfileId) return;

      final allMeasurements = outcome.measurements;
      if (outcome.statisticsError != null || allMeasurements == null) {
        setState(() {
          _statisticsError =
              'Không tải được thống kê đo lường riêng. Kết quả đánh giá nguy cơ vẫn được giữ nguyên.';
        });
        _showMessage('Đã có kết quả nguy cơ; thống kê phụ chưa tải được.');
        return;
      }

      final metadata = outcome.risk.metadata;
      final periodStart = metadata?.periodStart;
      final periodEnd = metadata?.periodEnd;
      final fallbackCutoff = DateTime.now().subtract(const Duration(days: 7));
      var recordsInPeriod = 0;
      final recent = <({DateTime measuredAt, int heartRate})>[];
      for (final item in allMeasurements) {
        final measuredAt = DateTime.tryParse(
          item['measured_at']?.toString() ?? '',
        );
        if (measuredAt == null ||
            (periodStart != null && measuredAt.isBefore(periodStart)) ||
            (periodEnd != null && measuredAt.isAfter(periodEnd)) ||
            (periodStart == null && measuredAt.isBefore(fallbackCutoff))) {
          continue;
        }
        recordsInPeriod++;
        final rawHeartRate = item['measurement_type'] == 'HEART_RATE'
            ? item['value']
            : item['heart_rate'];
        final heartRate = rawHeartRate is num
            ? rawHeartRate.toInt()
            : int.tryParse(rawHeartRate?.toString() ?? '');
        if (heartRate == null) continue;
        recent.add((measuredAt: measuredAt.toLocal(), heartRate: heartRate));
      }
      recent.sort((a, b) => b.measuredAt.compareTo(a.measuredAt));
      final peakMeasurement = recent.isEmpty
          ? null
          : recent.reduce((a, b) => a.heartRate >= b.heartRate ? a : b);
      if (!mounted || requestProfileId != _chatProfileId) return;
      setState(() {
        _measurementsInPeriod =
            metadata?.measurementCounts['HEART_RATE'] ?? recent.length;
        _measurementCount = metadata?.measurementCount ?? recordsInPeriod;
        _peakHeartRate = peakMeasurement?.heartRate ?? _peakHeartRate;
        _peakHeartRateAt = peakMeasurement?.measuredAt ?? _peakHeartRateAt;
        _heartRateIsPeriodPeak = peakMeasurement != null;
        _statisticsError = null;
      });
      _showMessage(
        'Đã phân tích ${metadata?.measurementCount ?? recordsInPeriod} phép đo trong khoảng đã chọn.',
      );
    } catch (error) {
      if (!mounted || requestProfileId != _chatProfileId) return;
      setState(() {
        _analysisError = error.toString().contains('403')
            ? 'Bạn không có quyền xem đánh giá của hồ sơ này.'
            : 'Không thể tải đánh giá nguy cơ. Hãy kiểm tra kết nối và thử lại.';
        _isAnalyzing = false;
      });
    }
  }

  Future<void> _selectMember(String profileId) async {
    final selection = ProfileSelectionScope.of(context);
    final profile = selection.profiles
        .where((item) => item['id']?.toString() == profileId)
        .firstOrNull;
    if (profile == null || profileId == _chatProfileId) return;

    _profileSelectionChanged = true;
    _conversationLoadRequest++;
    setState(() {
      _selectedMember = profileDisplayName(profile);
      _chatProfileId = null;
      _conversationId = null;
      _conversations = [];
      _chatHistoryError = null;
      _analysisLoaded = false;
      _analysisError = null;
      _measurementsInPeriod = null;
      _peakHeartRate = null;
      _peakHeartRateAt = null;
      _heartRateIsPeriodPeak = false;
      _riskLevel = null;
      _riskWarnings = [];
      _riskRecommendations = [];
      _riskRecommendation = null;
      _riskInterpretation = null;
      _riskGeneratedBy = null;
      _measurementCount = null;
      _riskMetadata = null;
      _statisticsError = null;
      _resultIsSaved = true;
      _assessmentCreatedAt = null;
      _assessmentPeriodStart = null;
      _assessmentPeriodEnd = null;
      _isLoadingSavedAssessment = true;
      _isSendingChat = false;
      _isAnalyzing = false;
      _messages
        ..clear()
        ..add(_welcomeMessage());
    });
    selection.selectProfileId(profileId);
    await _loadChatProfile();
  }

  Future<void> _loadChatProfile() async {
    final requestId = ++_profileLoadRequest;
    setState(() {
      _isLoadingChatProfile = true;
      _chatProfileError = null;
    });
    try {
      final profiles =
          await (widget.loadProfiles?.call() ?? _aiApiService.fetchProfiles());
      if (!mounted || requestId != _profileLoadRequest) return;
      final selection = ProfileSelectionScope.of(context);
      selection.setProfiles(profiles);
      final requestedProfileId = !_profileSelectionChanged
          ? widget.initialProfileId ?? selection.selectedProfileId
          : selection.selectedProfileId;
      final profile =
          profiles
              .where((item) => item['id']?.toString() == requestedProfileId)
              .firstOrNull ??
          profiles.where(isCurrentUserProfile).firstOrNull;
      if (profile == null || profile['id'] == null) {
        throw Exception(
          'Không tìm thấy hồ sơ đang chọn. Vui lòng tải lại danh sách hồ sơ.',
        );
      }
      if (!mounted || requestId != _profileLoadRequest) return;
      final selectedProfileId = profile['id'].toString();
      selection.selectProfileId(selectedProfileId);
      _selectedMember = profileDisplayName(profile);
      setState(() => _chatProfileId = selectedProfileId);
      await _loadConversationHistory(selectedProfileId);
      await _loadLatestSavedAssessment(selectedProfileId);
    } catch (error) {
      if (!mounted || requestId != _profileLoadRequest) return;
      setState(
        () => _chatProfileError = ErrorMapper.toUserMessage(error.toString()),
      );
    } finally {
      if (mounted && requestId == _profileLoadRequest) {
        setState(() => _isLoadingChatProfile = false);
      }
    }
  }

  Future<void> _loadConversationHistory(String profileId) async {
    final requestId = ++_conversationLoadRequest;
    setState(() {
      _isLoadingConversations = true;
      _chatHistoryError = null;
    });
    try {
      final conversations =
          await (widget.loadConversations?.call(profileId) ??
              _aiApiService.fetchConversations(profileId: profileId));
      if (!mounted ||
          requestId != _conversationLoadRequest ||
          _chatProfileId != profileId) {
        return;
      }

      final latestConversation = conversations.isEmpty
          ? null
          : conversations.first;
      final conversationId = latestConversation?['id']?.toString();
      final messages = conversationId == null
          ? <Map<String, dynamic>>[]
          : await (widget.loadConversationMessages?.call(conversationId) ??
                _aiApiService.fetchConversationMessages(
                  conversationId: conversationId,
                ));
      if (!mounted ||
          requestId != _conversationLoadRequest ||
          _chatProfileId != profileId) {
        return;
      }

      setState(() {
        _conversations = List.of(conversations);
        _conversationId = conversationId;
        _messages
          ..clear()
          ..addAll(messages.map(_chatMessageFromJson));
        if (_messages.isEmpty) _messages.add(_welcomeMessage());
      });
      _scrollToBottom();
    } catch (error) {
      if (!mounted ||
          requestId != _conversationLoadRequest ||
          _chatProfileId != profileId) {
        return;
      }
      setState(() {
        _chatHistoryError =
            'Không thể tải lịch sử hội thoại. Vui lòng thử lại.';
      });
    } finally {
      if (mounted &&
          requestId == _conversationLoadRequest &&
          _chatProfileId == profileId) {
        setState(() => _isLoadingConversations = false);
      }
    }
  }

  Future<void> _loadLatestSavedAssessment(String profileId) async {
    final requestId = ++_savedAssessmentRequest;
    if (mounted && _chatProfileId == profileId) {
      setState(() => _isLoadingSavedAssessment = true);
    }
    try {
      final insights =
          await (widget.loadInsights?.call(profileId) ??
              ApiService.fetchAIInsights(profileId: profileId));
      if (!mounted ||
          requestId != _savedAssessmentRequest ||
          _chatProfileId != profileId) {
        return;
      }
      final insight = insights.firstWhere(
        (item) => item['profile_id']?.toString() == profileId,
        orElse: () => <String, dynamic>{},
      );
      final createdAt = DateTime.tryParse(
        insight['created_at']?.toString() ?? '',
      );
      final periodStart = DateTime.tryParse(
        insight['period_start']?.toString() ?? '',
      );
      final periodEnd = DateTime.tryParse(
        insight['period_end']?.toString() ?? '',
      );
      final summary = insight['summary']?.toString() ?? '';
      final matches = RegExp(r'R\d{2}:').allMatches(summary).toList();
      final warnings = <String>[];
      for (var index = 0; index < matches.length; index++) {
        final start = matches[index].start;
        final end = index + 1 < matches.length
            ? matches[index + 1].start
            : summary.length;
        warnings.add(
          RiskMessageMapper.toUserMessage(summary.substring(start, end).trim()),
        );
      }
      setState(() {
        _analysisLoaded = insight.isNotEmpty;
        _resultIsSaved = insight.isNotEmpty;
        _riskLevel = insight['risk_level']?.toString();
        _riskWarnings = warnings;
        _riskRecommendation = insight['recommendation']?.toString();
        _riskGeneratedBy = insight['generated_by']?.toString();
        _assessmentCreatedAt = createdAt?.toLocal();
        _assessmentPeriodStart = periodStart?.toLocal();
        _assessmentPeriodEnd = periodEnd?.toLocal();
        _analysisError = null;
      });
    } catch (_) {
      if (mounted &&
          requestId == _savedAssessmentRequest &&
          _chatProfileId == profileId) {
        setState(() => _analysisError = 'Không thể tải kết quả đã lưu.');
      }
    } finally {
      if (mounted &&
          requestId == _savedAssessmentRequest &&
          _chatProfileId == profileId) {
        setState(() => _isLoadingSavedAssessment = false);
      }
    }
  }

  Future<void> _selectConversation(String conversationId) async {
    if (_isLoadingConversations || conversationId == _conversationId) return;
    final profileId = _chatProfileId;
    if (profileId == null) return;
    final requestId = ++_conversationLoadRequest;
    setState(() {
      _isLoadingConversations = true;
      _chatHistoryError = null;
    });
    try {
      final messages =
          await (widget.loadConversationMessages?.call(conversationId) ??
              _aiApiService.fetchConversationMessages(
                conversationId: conversationId,
              ));
      if (!mounted ||
          requestId != _conversationLoadRequest ||
          _chatProfileId != profileId) {
        return;
      }
      setState(() {
        _conversationId = conversationId;
        _messages
          ..clear()
          ..addAll(messages.map(_chatMessageFromJson));
        if (_messages.isEmpty) _messages.add(_welcomeMessage());
      });
      _scrollToBottom();
    } catch (error) {
      if (mounted &&
          requestId == _conversationLoadRequest &&
          _chatProfileId == profileId) {
        setState(() {
          _chatHistoryError =
              'Không thể mở hội thoại đã chọn. Vui lòng thử lại.';
        });
      }
    } finally {
      if (mounted &&
          requestId == _conversationLoadRequest &&
          _chatProfileId == profileId) {
        setState(() => _isLoadingConversations = false);
      }
    }
  }

  _ChatMessage _chatMessageFromJson(Map<String, dynamic> json) {
    final role = json['role']?.toString();
    final sentAt = DateTime.tryParse(json['created_at']?.toString() ?? '');
    final content = json['content']?.toString() ?? '';
    return _ChatMessage(
      text: role == 'USER' ? content : _assistantDisplayText(content),
      isUser: role == 'USER',
      sentAt: sentAt?.toLocal() ?? DateTime.now(),
    );
  }

  String _assistantDisplayText(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return 'Trợ lý chưa trả về nội dung.';
    if (!value.startsWith('{') && !value.startsWith('[')) {
      return _localizeAssistantText(raw);
    }
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) {
        for (final key in const [
          'reply',
          'answer',
          'message',
          'content',
          'text',
        ]) {
          final text = decoded[key];
          if (text is String && text.trim().isNotEmpty) {
            return _localizeAssistantText(text.trim());
          }
        }
      }
    } on FormatException {
      // Avoid showing malformed provider payloads as raw data.
    }
    return 'Trợ lý chưa thể hiển thị phản hồi này. Vui lòng thử lại.';
  }

  String _localizeAssistantText(String text) {
    var localized = text
        .replaceAll(
          'Đây là thông tin tham khảo theo dữ liệu đã ghi nhận trong cửa sổ ngữ cảnh hiện tại (tối đa 90 ngày), không phải chẩn đoán. ',
          '',
        )
        .replaceAll(
          'cửa sổ ngữ cảnh hiện tại (tối đa 90 ngày)',
          '90 ngày gần nhất',
        );
    const metricNames = {
      'BLOOD_PRESSURE': 'Huyết áp',
      'HEART_RATE': 'Nhịp tim',
      'BLOOD_GLUCOSE': 'Đường huyết',
      'BMI': 'BMI',
      'STEPS': 'Số bước chân',
      'CALORIES': 'Năng lượng tiêu hao',
      'WEIGHT': 'Cân nặng',
      'HEIGHT': 'Chiều cao',
      'TEMPERATURE': 'Thân nhiệt',
      'SLEEP': 'Giấc ngủ',
    };
    for (final entry in metricNames.entries) {
      localized = localized.replaceAll(
        RegExp('\\b${entry.key}\\b'),
        entry.value,
      );
    }
    localized = localized
        .replaceAll(RegExp(r'\bR(?:0[1-9]|10)\b:?\s*'), '')
        .replaceAll('RULE_ONLY', 'chỉ dùng quy tắc nội bộ')
        .replaceAll('RULE_AND_AI', 'quy tắc và trợ lý AI')
        .replaceAll('HIGH', 'Cao')
        .replaceAll('MEDIUM', 'Trung bình')
        .replaceAll('LOW', 'Thấp');
    final isoTimestamp = RegExp(
      r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?',
    );
    localized = localized.replaceAllMapped(isoTimestamp, (match) {
      final date = DateTime.tryParse(match.group(0)!);
      return date == null ? '' : formatVietnamDateTime(date);
    });
    return localized;
  }

  _ChatMessage _welcomeMessage() => _ChatMessage(
    text:
        'Xin chào! Mình có thể giúp bạn tìm hiểu các chỉ số sức khỏe. Bạn muốn hỏi điều gì?',
    isUser: false,
    sentAt: DateTime.now(),
  );

  String _timeLabel(DateTime date) => formatVietnamTimeOfDay(date);

  String get _riskLabel => switch (_riskLevel) {
    'HIGH' => 'Cao',
    'MEDIUM' => 'Trung bình',
    'LOW' => 'Thấp',
    _ => 'Chưa đủ dữ liệu',
  };

  String get _analysisWindowLabel {
    final days = _riskMetadata?.windowDays;
    if (days == null) return 'khoảng thời gian yêu cầu';
    final rounded = days.round();
    return days == rounded.toDouble()
        ? '$rounded ngày'
        : '${days.toStringAsFixed(1)} ngày';
  }

  bool get _savedResultIsStale =>
      _resultIsSaved &&
      _assessmentCreatedAt != null &&
      formatVietnamDate(_assessmentCreatedAt!) !=
          formatVietnamDate(DateTime.now());

  String? get _latestTemperatureLabel {
    final latest = _riskMetadata?.latestMeasurements['TEMPERATURE'];
    if (latest == null) return null;
    final value = latest['value'];
    final unit = '°C';
    final measuredAt = DateTime.tryParse(
      latest['measured_at']?.toString() ?? '',
    )?.toLocal();
    if (value is! num) return null;
    return 'Thân nhiệt gần nhất trong khoảng: ${value.toString()} $unit'
        '${measuredAt == null ? '' : ' lúc ${_timeLabel(measuredAt)}'}.';
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _sendMessage([String? suggestedQuestion]) async {
    final text = (suggestedQuestion ?? _messageController.text).trim();
    if (text.isEmpty || _isSendingChat) return;
    if (_isLoadingChatProfile || _chatProfileId == null) {
      _showMessage(
        _chatProfileError ??
            'Đang tải hồ sơ hoặc hồ sơ được chọn chưa sẵn sàng.',
      );
      return;
    }
    final requestProfileId = _chatProfileId!;
    final requestConversationId = _conversationId;
    HapticFeedback.selectionClick();
    setState(() {
      _messages.add(
        _ChatMessage(text: text, isUser: true, sentAt: DateTime.now()),
      );
      _isSendingChat = true;
    });
    _messageController.clear();
    _scrollToBottom();
    try {
      final response = await _aiApiService.sendMessage(
        profileId: requestProfileId,
        message: text,
        conversationId: requestConversationId,
      );
      if (!mounted || _chatProfileId != requestProfileId) return;
      setState(() {
        _conversationId = response['conversation_id']?.toString();
        final conversationId = _conversationId;
        if (conversationId != null) {
          _conversations.removeWhere(
            (conversation) => conversation['id']?.toString() == conversationId,
          );
          _conversations.insert(0, {
            'id': conversationId,
            'profile_id': _chatProfileId,
            'title': response['title']?.toString() ?? text,
            'updated_at': DateTime.now().toIso8601String(),
          });
        }
        _messages.add(
          _ChatMessage(
            text: _assistantDisplayText(response['reply']?.toString() ?? ''),
            isUser: false,
            sentAt: DateTime.now(),
          ),
        );
      });
    } catch (error) {
      if (!mounted || _chatProfileId != requestProfileId) return;
      final message = error is AiFallbackException
          ? 'Phản hồi dự phòng (chưa được lưu): ${_assistantDisplayText(error.fallbackReply)}\n\n${ErrorMapper.toUserMessage(error.message)}'
          : 'Không gửi được tin nhắn. ${ErrorMapper.toUserMessage(error.toString())}';
      setState(() {
        if (error is AiFallbackException) {
          _conversationId = error.conversationId;
          _messageController.text = text;
        }
        _messages.add(
          _ChatMessage(text: message, isUser: false, sentAt: DateTime.now()),
        );
      });
    } finally {
      if (mounted && _chatProfileId == requestProfileId) {
        setState(() => _isSendingChat = false);
        _scrollToBottom();
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'Trợ lý AI & Đánh giá nguy cơ',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        leading: IconButton(
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(Icons.arrow_back_rounded, color: _ink),
          tooltip: 'Quay lại',
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(118),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.x4,
                  0,
                  AppSpacing.x4,
                  AppSpacing.x2,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: PopupMenuButton<String>(
                    onSelected: _selectMember,
                    itemBuilder: (context) => [
                      for (final profile in ProfileSelectionScope.of(
                        context,
                      ).profiles)
                        PopupMenuItem(
                          value: profile['id']?.toString() ?? '',
                          child: Text(profileDisplayName(profile)),
                        ),
                    ],
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 330),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.x3,
                        vertical: AppSpacing.x2,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface.withValues(alpha: .82),
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.person_outline,
                            color: _teal,
                            size: 18,
                          ),
                          const SizedBox(width: AppSpacing.x2),
                          Flexible(
                            child: Text(
                              'Đang xem: $_selectedMember',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: _ink,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.x1),
                          const Icon(
                            Icons.keyboard_arrow_down,
                            color: _ink,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              TabBar(
                controller: _tabController,
                isScrollable: false,
                labelColor: _teal,
                unselectedLabelColor: AppColors.textSecondary,
                indicatorColor: _teal,
                indicatorWeight: 3,
                labelStyle: Theme.of(
                  context,
                ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                tabs: const [
                  Tab(
                    icon: Icon(Icons.health_and_safety_outlined, size: 18),
                    text: 'Đánh giá nguy cơ',
                  ),
                  Tab(
                    icon: Icon(Icons.chat_bubble_outline_rounded, size: 18),
                    text: 'Trợ lý AI',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      body: SkyBackground(
        child: SafeArea(
          top: false,
          child: TabBarView(
            controller: _tabController,
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: _riskTab(),
                ),
              ),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: _chatTab(),
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: keyboardVisible
          ? null
          : SafeArea(
              top: false,
              child: MainNavigationWrapper(
                selectedIndex: 2,
                onSelected: (index) {
                  if (index == 0) Navigator.pop(context);
                  if (index == 1 || index == 3) {
                    _showMessage(index == 1 ? 'Nhật ký' : 'Thiết bị');
                  }
                },
                onQuickAdd: _openQuickAdd,
              ),
            ),
    );
  }

  Future<void> _openQuickAdd() async {
    final profileId = _chatProfileId;
    if (profileId == null) {
      _showMessage('Hồ sơ đang xem chưa sẵn sàng.');
      return;
    }
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) =>
            QuickAddScreen(member: _selectedMember, profileId: profileId),
      ),
    );
    if (saved == true && mounted) {
      await _analyzeNow(profileIdOverride: profileId);
    }
  }

  Widget _riskTab() => RefreshIndicator(
    color: _teal,
    onRefresh: _analyzeNow,
    child: ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.x4,
        AppSpacing.x3,
        AppSpacing.x4,
        AppSpacing.x6,
      ),
      children: [
        _riskOverviewCard(),
        const SizedBox(height: AppSpacing.x3),
        _systemWarningCard(),
        const SizedBox(height: AppSpacing.x3),
        _aiInsightCard(),
        const SizedBox(height: AppSpacing.x4),
      ],
    ),
  );

  Widget _riskOverviewCard() => AppCard(
    padding: const EdgeInsets.all(AppSpacing.x4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: SectionHeader(title: 'Tổng quan rủi ro sức khỏe'),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                visualDensity: VisualDensity.compact,
                foregroundColor: _savedResultIsStale
                    ? AppColors.warning
                    : _teal,
                backgroundColor: _savedResultIsStale
                    ? AppColors.warningSoft
                    : Colors.transparent,
              ),
              onPressed: _isAnalyzing ? null : _analyzeNow,
              icon: _isAnalyzing
                  ? const SizedBox.square(
                      dimension: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 17),
              label: Text(_savedResultIsStale ? 'Phân tích lại' : 'Phân tích'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.x2),
        Text(
          'Kết quả áp dụng cho hồ sơ đang xem, dựa trên nhật ký sức khỏe. '
          'Dữ liệu nhập thủ công là nguồn chính; Wear OS chỉ bổ sung khi có.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.x1),
        Text(
          'Các quy tắc hiện sàng lọc nhịp tim, bước chân, calo, huyết áp, '
          'giấc ngủ và thân nhiệt trong $_analysisWindowLabel.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.x2),
        StatusBadge(
          label: _analysisLoaded
              ? (_riskLevel == 'UNKNOWN'
                    ? 'Chưa đủ dữ liệu sàng lọc'
                    : 'Mức sàng lọc: $_riskLabel')
              : 'Chưa có đánh giá',
          tone: switch (_riskLevel) {
            'HIGH' => StatusTone.danger,
            'MEDIUM' || 'UNKNOWN' => StatusTone.warning,
            'LOW' => StatusTone.success,
            _ => StatusTone.neutral,
          },
          icon: _riskLevel == 'HIGH'
              ? Icons.error_outline_rounded
              : _riskLevel == 'UNKNOWN'
              ? Icons.help_outline_rounded
              : Icons.check_circle_rounded,
        ),
        if (_isLoadingSavedAssessment) ...[
          const SizedBox(height: AppSpacing.x2),
          const LinearProgressIndicator(),
        ],
        if (_analysisLoaded && _resultIsSaved) ...[
          const SizedBox(height: AppSpacing.x1),
          const StatusBadge(label: 'Kết quả đã lưu', tone: StatusTone.neutral),
          if (_assessmentCreatedAt != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.x1),
              child: Text(
                'Phân tích lúc ${formatVietnamDateTime(_assessmentCreatedAt!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (_assessmentPeriodStart != null && _assessmentPeriodEnd != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.x1),
              child: Text(
                'Kỳ đánh giá ${formatVietnamDateRange(_assessmentPeriodStart!, _assessmentPeriodEnd!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (_savedResultIsStale)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.x1),
              child: Text(
                'Kết quả đã cũ, nên phân tích lại.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppColors.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
        const SizedBox(height: AppSpacing.x2),
        if (_analysisLoaded && _riskLevel == 'UNKNOWN')
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Chưa đủ dữ liệu sàng lọc để áp dụng các quy tắc nguy cơ. Hãy bổ sung mẫu đo rồi phân tích lại.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: AppSpacing.x2),
              for (final recommendation
                  in _riskRecommendations.isEmpty
                      ? const [
                          'Bổ sung ít nhất 3 mẫu nhịp tim.',
                          'Hoặc nhập tổng số bước chân hoặc calo của ngày cần đánh giá.',
                        ]
                      : _riskRecommendations)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.x1),
                  child: Text(
                    '• ${RiskMessageMapper.toUserMessage(recommendation)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          )
        else if (_analysisLoaded)
          Text(
            'Trong $_analysisWindowLabel: ${_measurementCount ?? 'chưa có số liệu'} phép đo; '
            '${_measurementsInPeriod ?? 0} mẫu nhịp tim. '
            'Có ${_riskMetadata?.contextCounts.values.fold<int>(0, (sum, count) => sum + count) ?? 0} mục hồ sơ liên quan được xét riêng.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        const SizedBox(height: AppSpacing.x2),
        Text(
          _analysisLoaded && _riskMetadata != null
              ? 'Cửa sổ phân tích: ${formatVietnamDateRange(_riskMetadata!.periodStart, _riskMetadata!.periodEnd)}'
              : _analysisLoaded &&
                    _assessmentPeriodStart != null &&
                    _assessmentPeriodEnd != null
              ? 'Cửa sổ phân tích: ${formatVietnamDateRange(_assessmentPeriodStart!, _assessmentPeriodEnd!)}'
              : _analysisLoaded
              ? 'Cửa sổ phân tích: chưa rõ thời gian.'
              : 'Chạy phân tích để tải đánh giá từ dữ liệu của hồ sơ đang chọn.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_analysisLoaded && _latestTemperatureLabel != null) ...[
          const SizedBox(height: AppSpacing.x1),
          Text(
            _latestTemperatureLabel!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Text(
            'Thân nhiệt được hiển thị theo số đo gần nhất trong hồ sơ.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (_statisticsError != null) ...[
          const SizedBox(height: AppSpacing.x1),
          Text(
            _statisticsError!,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
          ),
        ],
        if (_riskWarnings.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.x2),
          for (final warning in _riskWarnings)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.x1),
              child: Text(
                '• ${RiskMessageMapper.toUserMessage(warning)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
        if (_riskRecommendation != null) ...[
          const SizedBox(height: 4),
          Text(
            _riskRecommendation!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (_riskInterpretation != null) ...[
          const SizedBox(height: AppSpacing.x2),
          const Text('Diễn giải từ trợ lý AI:'),
          const SizedBox(height: AppSpacing.x1),
          _MarkdownMessage(
            _assistantDisplayText(_riskInterpretation!),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppColors.textPrimary),
          ),
        ],
        if (_analysisError != null) ...[
          const SizedBox(height: AppSpacing.x2),
          ErrorState(message: _analysisError!),
        ],
        if (_riskGeneratedBy != 'RULE_ONLY' ||
            !(_riskRecommendation?.contains('không thay thế chẩn đoán') ??
                false)) ...[
          const SizedBox(height: AppSpacing.x2),
          Text(
            _riskGeneratedBy == 'RULE_AND_AI'
                ? 'Diễn giải chỉ mang tính tham khảo, không phải chẩn đoán y khoa.'
                : 'Kết quả chỉ dựa trên quy tắc sàng lọc, không phải chẩn đoán y khoa.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    ),
  );

  Widget _systemWarningCard() {
    final rawWarning = _riskWarnings.firstOrNull;
    final warning = rawWarning == null
        ? null
        : RiskMessageMapper.toUserMessage(rawWarning);
    final title = !_analysisLoaded
        ? 'Chưa chạy đánh giá nguy cơ'
        : warning ?? 'Không có cảnh báo theo các ngưỡng đã kiểm tra';
    final detail = _analysisLoaded
        ? [
            if (_peakHeartRate != null)
              '${_heartRateIsPeriodPeak && _statisticsError == null ? 'Nhịp tim cao nhất trong kỳ đánh giá' : 'Nhịp tim gần nhất'}: $_peakHeartRate bpm${_peakHeartRateAt == null ? '' : ' lúc ${_timeLabel(_peakHeartRateAt!)}'}.',
            _riskRecommendation ?? 'Chưa có đề xuất bổ sung từ hệ thống.',
          ].join(' ')
        : 'Chọn “Phân tích” để yêu cầu backend đánh giá hồ sơ này.';

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: _riskWarnings.length > 1
                ? 'Cảnh báo ưu tiên (1/${_riskWarnings.length})'
                : 'Cảnh báo từ hệ thống',
          ),
          const SizedBox(height: AppSpacing.x2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                _riskLevel == 'HIGH'
                    ? Icons.warning_rounded
                    : _analysisLoaded
                    ? Icons.check_circle_outline_rounded
                    : Icons.info_outline_rounded,
                color: _riskLevel == 'HIGH'
                    ? AppColors.danger
                    : AppColors.success,
                size: 21,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    if (_riskWarnings.length > 1) ...[
                      const SizedBox(height: AppSpacing.x1),
                      Text(
                        'Còn ${_riskWarnings.length - 1} cảnh báo khác trong danh sách ở phần tổng quan.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: AppSpacing.x1),
                    Text(detail, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _aiInsightCard() => AppCard(
    padding: const EdgeInsets.all(AppSpacing.x4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Nhận định từ hệ thống'),
        const SizedBox(height: AppSpacing.x3),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.x3),
          decoration: BoxDecoration(
            color: AppColors.primarySoft,
            borderRadius: BorderRadius.circular(14),
            border: const Border(left: BorderSide(color: _teal, width: 3)),
          ),
          child: Text(
            _analysisLoaded
                ? (_riskWarnings.isEmpty
                      ? _riskRecommendation ??
                            'Chưa có nhận định bổ sung từ hệ thống.'
                      : _riskWarnings
                            .map(RiskMessageMapper.toUserMessage)
                            .join(' '))
                : 'Chưa có dữ liệu phân tích. Hãy tải đánh giá nguy cơ cho hồ sơ đang chọn.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        const SizedBox(height: AppSpacing.x2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, color: AppColors.textSecondary, size: 15),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                'Đây là hệ thống quy tắc sàng lọc nội bộ, chưa kết nối mô hình AI tạo sinh. Thông tin chỉ tham khảo, không thay thế chẩn đoán y tế.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _chatTab() => Column(
    children: [
      Expanded(
        child: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.x4,
            AppSpacing.x3,
            AppSpacing.x4,
            AppSpacing.x2,
          ),
          children: [
            AppCard(
              padding: const EdgeInsets.all(AppSpacing.x3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, color: _teal, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _chatProfileError ??
                          (_isLoadingChatProfile
                              ? 'Đang tải hồ sơ để kết nối trợ lý AI...'
                              : _chatHistoryError ??
                                    (_isLoadingConversations
                                        ? 'Đang tải hội thoại cũ...'
                                        : 'Tin nhắn sẽ được phân tích theo dữ liệu sức khỏe của hồ sơ đang chọn.')),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            if (_conversations.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.x2),
              DropdownButtonFormField<String>(
                initialValue: _conversationId,
                decoration: const InputDecoration(
                  labelText: 'Lịch sử hội thoại',
                  isDense: true,
                  border: OutlineInputBorder(),
                  filled: true,
                  fillColor: AppColors.surface,
                ),
                items: [
                  for (final conversation in _conversations)
                    if (conversation['id'] != null)
                      DropdownMenuItem(
                        value: conversation['id'].toString(),
                        child: Text(
                          conversation['title']?.toString().isNotEmpty == true
                              ? conversation['title'].toString()
                              : 'Hội thoại',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
                onChanged: _isLoadingConversations
                    ? null
                    : (conversationId) {
                        if (conversationId != null) {
                          _selectConversation(conversationId);
                        }
                      },
              ),
            ],
            const SizedBox(height: AppSpacing.x3),
            for (final message in _messages) _messageBubble(message),
            if (_isSendingChat)
              Padding(
                padding: EdgeInsets.only(bottom: AppSpacing.x3),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _teal,
                    ),
                  ),
                ),
              ),
            if (_messages.length == 1) ...[
              Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.x2),
                child: Text(
                  'Gợi ý câu hỏi',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
              for (final question in _quickQuestions)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.x2),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ActionChip(
                      onPressed: () => _sendMessage(question),
                      label: Text(question),
                      labelStyle: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: AppColors.primary),
                      side: const BorderSide(color: AppColors.border),
                      backgroundColor: AppColors.surface.withValues(alpha: .8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
      _messageComposer(),
    ],
  );

  Widget _messageBubble(_ChatMessage message) {
    final color = message.isUser ? _teal : AppColors.surface;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.x3),
      child: Row(
        mainAxisAlignment: message.isUser
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!message.isUser) ...[
            const CircleAvatar(
              radius: 15,
              backgroundColor: AppColors.primarySoft,
              child: Icon(Icons.auto_awesome, color: _teal, size: 15),
            ),
            const SizedBox(width: AppSpacing.x2),
          ],
          Flexible(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.x3,
                vertical: AppSpacing.x3,
              ),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(18),
                  topRight: const Radius.circular(18),
                  bottomLeft: Radius.circular(message.isUser ? 18 : 5),
                  bottomRight: Radius.circular(message.isUser ? 5 : 18),
                ),
                border: message.isUser
                    ? null
                    : Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _MarkdownMessage(
                    message.text,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: message.isUser ? AppColors.surface : _ink,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.x1),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Text(
                      _timeLabel(message.sentAt),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: message.isUser
                            ? AppColors.surface.withValues(alpha: .82)
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (message.isUser) const SizedBox(width: 38),
        ],
      ),
    );
  }

  Widget _messageComposer() => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.x4,
      vertical: AppSpacing.x2,
    ),
    decoration: const BoxDecoration(
      color: AppColors.background,
      border: Border(top: BorderSide(color: AppColors.border)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: TextField(
            controller: _messageController,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: _isSendingChat ? null : (_) => _sendMessage(),
            decoration: InputDecoration(
              hintText: 'Nhập câu hỏi sức khỏe...',
              filled: true,
              fillColor: AppColors.surface,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.x4,
                vertical: AppSpacing.x3,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: const BorderSide(color: _teal),
              ),
            ),
          ),
        ),
        const SizedBox(width: 9),
        IconButton.filled(
          onPressed: _isSendingChat ? null : _sendMessage,
          icon: const Icon(Icons.send_rounded, size: 19),
          style: IconButton.styleFrom(
            backgroundColor: _teal,
            foregroundColor: AppColors.surface,
            minimumSize: const Size(46, 46),
          ),
          tooltip: 'Gửi câu hỏi',
        ),
      ],
    ),
  );
}

class _ChatMessage {
  const _ChatMessage({
    required this.text,
    required this.isUser,
    required this.sentAt,
  });

  final String text;
  final bool isUser;
  final DateTime sentAt;
}

/// Renders the small, common Markdown subset used in assistant replies.
/// Keeping this local avoids a new package dependency while preserving line
/// breaks, headings, bullet lists, bold text, and inline code.
class _MarkdownMessage extends StatelessWidget {
  const _MarkdownMessage(this.markdown, {required this.style});

  final String markdown;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final lines = markdown.replaceAll('\r\n', '\n').split('\n');
    final blocks = <Widget>[];
    final paragraph = <String>[];

    void flushParagraph() {
      if (paragraph.isEmpty) return;
      blocks.add(
        Text.rich(_inlineSpan(paragraph.join(' '), style), style: style),
      );
      paragraph.clear();
    }

    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      if (line.trim().isEmpty) {
        flushParagraph();
        continue;
      }
      final heading = RegExp(r'^(#{1,3})\s+(.+)$').firstMatch(line.trim());
      if (heading != null) {
        flushParagraph();
        final headingStyle = style?.copyWith(
          fontSize:
              (style?.fontSize ?? 14) + (heading.group(1)!.length == 1 ? 3 : 1),
          fontWeight: FontWeight.w700,
        );
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text.rich(
              _inlineSpan(heading.group(2)!, headingStyle),
              style: headingStyle,
            ),
          ),
        );
        continue;
      }
      final bullet = RegExp(r'^\s*[-*+]\s+(.+)$').firstMatch(line);
      if (bullet != null) {
        flushParagraph();
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('•  ', style: style),
                Expanded(
                  child: Text.rich(
                    _inlineSpan(bullet.group(1)!, style),
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }
      paragraph.add(line.trim());
    }
    flushParagraph();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < blocks.length; index++) ...[
          if (index > 0) const SizedBox(height: 4),
          blocks[index],
        ],
      ],
    );
  }

  static TextSpan _inlineSpan(String text, TextStyle? baseStyle) {
    final spans = <TextSpan>[];
    final matcher = RegExp(r'(\*\*|__)(.+?)\1|`([^`]+)`').allMatches(text);
    var offset = 0;
    for (final match in matcher) {
      if (match.start > offset) {
        spans.add(TextSpan(text: text.substring(offset, match.start)));
      }
      if (match.group(3) != null) {
        spans.add(
          TextSpan(
            text: match.group(3),
            style: baseStyle?.copyWith(
              fontFamily: 'monospace',
              backgroundColor: AppColors.background,
            ),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: match.group(2),
            style: baseStyle?.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      }
      offset = match.end;
    }
    if (offset < text.length) {
      spans.add(TextSpan(text: text.substring(offset)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }
}
