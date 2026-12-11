import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/state/profile_selection.dart';
import 'package:frontend/views/home/ai_assistant_screen.dart';
import 'package:frontend/views/home/dashboard_screen.dart';
import 'package:frontend/views/home/medical_records_screen.dart';
import 'package:frontend/widgets/profile_context_banner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final screens = <String, Widget Function()>{
    'Dashboard and profile selector': () => const DashboardScreen(),
    'Medical records': () => const MedicalRecordsScreen(),
    'AI assistant tabs': () => const AiAssistantScreen(),
    'Profile permission banner': () =>
        const Scaffold(body: ProfileContextBanner()),
  };

  for (final scale in [1.3, 1.5]) {
    for (final entry in screens.entries) {
      testWidgets('${entry.key} at 360dp and text scale $scale has no overflow', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final selection = ProfileSelectionController()
          ..setProfiles([
            {
              'id': 'owner-profile',
              'profile_type': 'SELF',
              'is_current_user': false,
              'full_name':
                  'Nguyễn Thị Thành viên có họ tên rất dài để thử kiểm tra tràn giao diện',
              'viewer_role': 'OWNER',
              'household_role': 'CAREGIVER',
              'share_level': 'VIEW_AND_LOG',
            },
            {
              'id': 'member-profile',
              'profile_type': 'DEPENDENT',
              'is_current_user': false,
              'full_name': 'Thành viên gia đình với tên dài và nhiều vai trò',
              'viewer_role': 'MEMBER',
              'household_role': 'MEMBER',
              'relation_type': 'FATHER',
              'share_level': 'VIEW_ONLY',
            },
          ])
          ..selectProfileId('owner-profile');
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: ProfileSelectionScope(
                controller: selection,
                child: entry.value(),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        if (entry.key == 'AI assistant tabs') {
          await tester.tap(find.text('Đánh giá nguy cơ'));
          await tester.pump(const Duration(milliseconds: 250));
        }
        if (entry.key == 'Dashboard and profile selector') {
          expect(find.text('Trạng thái sức khỏe'), findsOneWidget);
        }
        expect(tester.takeException(), isNull, reason: entry.key);
      });
    }
  }
}
