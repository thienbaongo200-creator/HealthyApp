import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/state/profile_selection.dart';
import 'package:frontend/views/home/ai_assistant_screen.dart';
import 'package:frontend/views/home/health_journal_screen.dart';

void main() {
  final profiles = <Map<String, dynamic>>[
    {'id': 'profile-a', 'profile_type': 'SELF', 'full_name': 'Hồ sơ A'},
    {'id': 'profile-b', 'profile_type': 'DEPENDENT', 'full_name': 'Hồ sơ B'},
  ];

  ProfileSelectionController selectionFor(String id) =>
      ProfileSelectionController()
        ..setProfiles(profiles)
        ..selectProfileId(id);

  Map<String, dynamic> savedInsight(String profileId, String createdAt) => {
    'id': 'insight-$profileId',
    'profile_id': profileId,
    'created_at': createdAt,
    'period_start': '2026-12-04T00:00:00Z',
    'period_end': '2026-12-11T00:00:00Z',
    'risk_level': 'MEDIUM',
    'generated_by': 'RULE_ONLY',
    'summary': profileId == 'profile-a'
        ? 'R08: Kết quả xét nghiệm Đường huyết (12.5 mmol/L) nằm ngoài khoảng tham chiếu 3.9-5.5.'
        : 'R02: Có ít nhất 3 lần đo nhịp tim liên tiếp vượt 120 bpm.',
    'recommendation': 'Theo dõi các chỉ số được cảnh báo.',
  };

  Widget assistant(
    String profileId, {
    bool hasInsight = true,
    bool stale = false,
  }) {
    final insights = hasInsight
        ? [
            savedInsight(
              profileId,
              stale ? '2026-12-09T15:00:00Z' : '2026-12-11T08:00:00Z',
            ),
          ]
        : <Map<String, dynamic>>[];
    return MaterialApp(
      home: ProfileSelectionScope(
        controller: selectionFor(profileId),
        child: AiAssistantScreen(
          initialProfileId: profileId,
          loadProfiles: () async => profiles,
          loadInsights: (_) async => insights,
          loadConversations: (_) async => [],
          loadConversationMessages: (_) async => [],
        ),
      ),
    );
  }

  testWidgets('risk tabs occupy equal widths', (tester) async {
    await tester.pumpWidget(assistant('profile-a'));
    await tester.pumpAndSettle();
    final tabs = tester
        .widgetList<Tab>(
          find.descendant(of: find.byType(TabBar), matching: find.byType(Tab)),
        )
        .toList();
    expect(tabs, hasLength(2));
    final tabFinder = find.descendant(
      of: find.byType(TabBar),
      matching: find.byType(Tab),
    );
    final sizes = [
      tester.getSize(tabFinder.at(0)),
      tester.getSize(tabFinder.at(1)),
    ];
    expect(sizes[0].width, closeTo(sizes[1].width, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('risk content remains centered and capped on a wide screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(assistant('profile-a'));
    await tester.pumpAndSettle();
    final listRect = tester.getRect(find.byType(ListView).first);
    expect(listRect.width, lessThanOrEqualTo(900));
    expect(listRect.left, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved, missing and stale assessments have distinct states', (
    tester,
  ) async {
    await tester.pumpWidget(assistant('profile-a'));
    await tester.pumpAndSettle();
    expect(find.text('Kết quả đã lưu'), findsOneWidget);
    expect(find.textContaining('Kỳ đánh giá'), findsOneWidget);
    expect(find.textContaining('Kết quả xét nghiệm'), findsOneWidget);

    await tester.pumpWidget(assistant('profile-a', hasInsight: false));
    await tester.pumpAndSettle();
    expect(find.text('Chưa có đánh giá'), findsOneWidget);
    expect(find.text('Phân tích'), findsOneWidget);

    await tester.pumpWidget(assistant('profile-a', stale: true));
    await tester.pumpAndSettle();
    expect(find.text('Kết quả đã cũ, nên phân tích lại.'), findsOneWidget);
    expect(find.text('Phân tích lại'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing selected profile replaces the saved result', (
    tester,
  ) async {
    final selection = selectionFor('profile-a');
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileSelectionScope(
          controller: selection,
          child: AiAssistantScreen(
            initialProfileId: 'profile-a',
            loadProfiles: () async => profiles,
            loadInsights: (id) async => [
              savedInsight(id, '2026-12-11T08:00:00Z'),
            ],
            loadConversations: (_) async => [],
            loadConversationMessages: (_) async => [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Kết quả xét nghiệm'), findsOneWidget);
    await tester.tap(find.textContaining('Đang xem:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hồ sơ B').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Có ít nhất 3 lần đo'), findsOneWidget);
    expect(find.textContaining('Kết quả xét nghiệm'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'health journal displays optional notes and expands the full text',
    (tester) async {
      final longNote =
          'Ghi chú kiểm tra dài hơn hai dòng để xác nhận nội dung đầy đủ trong cửa sổ chi tiết.';
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileSelectionScope(
            controller: selectionFor('profile-a'),
            child: HealthJournalScreen(
              initialProfileId: 'profile-a',
              loadMeasurements: (_) async => [
                {
                  'measurement_type': 'HEART_RATE',
                  'value': 72,
                  'unit': 'bpm',
                  'measured_at': DateTime.now().toUtc().toIso8601String(),
                  'source': 'MANUAL',
                  'note': longNote,
                },
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Ghi chú kiểm tra'), findsOneWidget);
      await tester.tap(find.textContaining('Nhịp tim'));
      await tester.pumpAndSettle();
      expect(find.text(longNote), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileSelectionScope(
            controller: selectionFor('profile-a'),
            child: HealthJournalScreen(
              initialProfileId: 'profile-a',
              loadMeasurements: (_) async => [
                {
                  'measurement_type': 'HEART_RATE',
                  'value': 72,
                  'unit': 'bpm',
                  'measured_at': DateTime.now().toUtc().toIso8601String(),
                  'source': 'MANUAL',
                },
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Ghi chú kiểm tra'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
