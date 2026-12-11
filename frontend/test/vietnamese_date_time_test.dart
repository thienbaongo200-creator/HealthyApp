import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/utils/vietnamese_date_time.dart';

void main() {
  test('formats API timestamps in Vietnam time without seconds', () {
    final utc = DateTime.parse('2026-12-03T15:18:26.670072Z');

    expect(formatVietnamDate(utc), '03/12/2026');
    expect(formatVietnamTimeOfDay(utc), '22:18');
    expect(formatVietnamDateTime(utc), '03/12/2026 22:18');
    expect(
      formatVietnamDateRange(
        utc,
        DateTime.parse('2026-12-10T15:18:26.670072Z'),
      ),
      '03/12/2026 – 10/12/2026',
    );
  });
}
