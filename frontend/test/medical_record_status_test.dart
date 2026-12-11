import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/views/home/medical_records_screen.dart';

void main() {
  test('legacy COMPLETED medication state keeps its Vietnamese label', () {
    expect(medicalRecordEnumLabel('COMPLETED'), 'Đã hoàn tất');
    expect(medicalRecordEnumLabel('ACTIVE'), 'Đang dùng');
    expect(medicalRecordEnumLabel('DISCONTINUED'), 'Đã ngừng');
  });
}
