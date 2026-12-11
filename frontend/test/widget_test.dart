import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/views/home/dashboard_screen.dart';
import 'package:frontend/state/profile_selection.dart'; // Import state quản lý profile
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets('Empty tracked metrics state uses Vietnamese text', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: DashboardEmptyMetricsState())),
    );
    expect(
      find.text('Chưa chọn chỉ số nào. Nhấn + để thêm chỉ số.'),
      findsOneWidget,
    );
  });

  testWidgets('Health dashboard loads and shows metric cards', (
    WidgetTester tester,
  ) async {
    // Bọc DashboardScreen trong ProfileSelectionScope và MaterialApp để cung cấp đủ context
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileSelectionScope(
          controller:
              ProfileSelectionController(), // Khởi tạo controller giả lập cho test
          child: const DashboardScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify the metrics currently displayed on the dashboard.
    expect(find.text('Nhịp tim'), findsOneWidget);
    // Defaults come from DashboardPreference.defaults: heart rate, blood
    // pressure, BMI and temperature; sleep is optional, not a default metric.
    expect(find.text('Huyết áp'), findsOneWidget);
    expect(find.text('Thân nhiệt'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(find.byIcon(Icons.monitor_heart_rounded), findsOneWidget);

    final latestInsightTitle = find.text('Nhận định sức khỏe gần nhất');
    await tester.scrollUntilVisible(
      latestInsightTitle,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(latestInsightTitle, findsOneWidget);
  });

  testWidgets('Dashboard saved risk summary is localized Vietnamese', (
    tester,
  ) async {
    final profiles = <Map<String, dynamic>>[
      {
        'id': 'owner-profile',
        'profile_type': 'SELF',
        'is_current_user': true,
        'full_name': 'Owner User',
        'viewer_role': 'OWNER',
      },
    ];
    final selection = ProfileSelectionController()
      ..setProfiles(profiles)
      ..selectProfileId('owner-profile');
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileSelectionScope(
          controller: selection,
          child: DashboardScreen(
            loadProfiles: () async => profiles,
            loadAIInsights: (profileId) async => [
              {
                'profile_id': profileId,
                'risk_level': 'MEDIUM',
                'summary':
                    'R08: Glucose result 12.5 mmol/L is outside the reference range 3.9-5.5. R09: Active medication Penicillin V matches recorded allergen Penicillin.',
              },
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text('Nhận định sức khỏe gần nhất');
    await tester.scrollUntilVisible(
      title,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Trung bình'), findsOneWidget);
    expect(find.textContaining('Kết quả xét nghiệm'), findsOneWidget);
    expect(find.textContaining('Thuốc đang dùng'), findsOneWidget);
    expect(find.textContaining('Active medication'), findsNothing);
    expect(find.textContaining('outside the reference range'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final textScale in [1.3, 1.5]) {
    testWidgets(
      'Dashboard profile header fits narrow width at scale $textScale',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final profiles = ProfileSelectionController()
          ..setProfiles([
            {
              'id': 'long-profile',
              'profile_type': 'SELF',
              'is_current_user': false,
              'full_name':
                  'Nguyễn Thị Thành viên có tên rất dài để kiểm tra tràn',
              'viewer_role': 'OWNER',
            },
          ]);

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: ProfileSelectionScope(
                controller: profiles,
                child: const DashboardScreen(),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.textContaining('Đang xem:'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
