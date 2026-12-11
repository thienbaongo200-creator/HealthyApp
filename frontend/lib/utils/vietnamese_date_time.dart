const Duration _vietnamOffset = Duration(hours: 7);

DateTime _toVietnamTime(DateTime value) => value.toUtc().add(_vietnamOffset);

String formatVietnamDateTime(DateTime value) {
  return '${formatVietnamDate(value)} ${formatVietnamTimeOfDay(value)}';
}

String formatVietnamDate(DateTime value) {
  final vietnamTime = _toVietnamTime(value);
  return '${vietnamTime.day.toString().padLeft(2, '0')}/'
      '${vietnamTime.month.toString().padLeft(2, '0')}/'
      '${vietnamTime.year}';
}

String formatVietnamTimeOfDay(DateTime value) {
  final vietnamTime = _toVietnamTime(value);
  return '${vietnamTime.hour.toString().padLeft(2, '0')}:'
      '${vietnamTime.minute.toString().padLeft(2, '0')}';
}

String formatVietnamDateRange(DateTime start, DateTime end) =>
    '${formatVietnamDate(start)} – ${formatVietnamDate(end)}';
