import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/views/home/medical_records_screen.dart';

void main() {
  testWidgets('medical record section selector shows Vietnamese labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MedicalRecordSectionSelector(
            selectedSection: 0,
            onSelected: (_) {},
          ),
        ),
      ),
    );

    for (final label in ['Tài liệu', 'Dị ứng', 'Thuốc', 'Xét nghiệm', 'Bệnh sử']) {
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('lab unit dropdown selects a suggested unit and returns it', (
    tester,
  ) async {
    final result = await _openLabForm(tester);
    await _fillRequiredLabFields(tester);
    await tester.tap(find.byKey(const Key('lab-unit-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('mmol/L').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();

    expect(await result.future, containsPair('unit', 'mmol/L'));
  });

  testWidgets('lab unit dropdown allows a custom unit', (tester) async {
    final result = await _openLabForm(tester);
    await _fillRequiredLabFields(tester);
    await tester.tap(find.byKey(const Key('lab-unit-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Khác').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('lab-custom-unit')), 'cells/L');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();

    expect(await result.future, containsPair('unit', 'cells/L'));
  });

  testWidgets('editing an unsupported old unit selects Khác and preserves it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LabHistoryFormDialog(
            labResult: true,
            initial: {
              'test_name': 'Test',
              'result': '1.2',
              'unit': 'cells/L',
              'tested_at': '2026-12-01T00:00:00Z',
            },
          ),
        ),
      ),
    );

    final dropdown = tester.widget<DropdownButtonFormField<String>>(
      find.byKey(const Key('lab-unit-dropdown')),
    );
    expect(dropdown.initialValue, '__OTHER__');
    expect(find.byKey(const Key('lab-custom-unit')), findsOneWidget);
    expect(
      tester.widget<TextFormField>(find.byKey(const Key('lab-custom-unit')))
          .controller!
          .text,
      'cells/L',
    );
  });
}

Future<Completer<Map<String, dynamic>?>> _openLabForm(
  WidgetTester tester,
) async {
  final result = Completer<Map<String, dynamic>?>();
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () {
              showDialog<Map<String, dynamic>>(
                context: context,
                builder: (_) => const LabHistoryFormDialog(labResult: true),
              ).then(result.complete);
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return result;
}

Future<void> _fillRequiredLabFields(WidgetTester tester) async {
  final fields = find.byType(TextFormField);
  await tester.enterText(fields.at(0), 'Glucose');
  await tester.enterText(fields.at(1), '4.5');
  await tester.enterText(fields.at(2), '3.9-5.5');
  await tester.enterText(fields.at(3), '04/12/2026');
}

