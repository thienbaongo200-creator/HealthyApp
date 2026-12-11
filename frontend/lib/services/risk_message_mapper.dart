class RiskMessageMapper {
  const RiskMessageMapper._();

  static const Map<String, String> _messages = {
    'R01': 'Nhịp tim vượt ngưỡng 120 bpm; cần theo dõi và đo lại.',
    'R02': 'Có ít nhất 3 lần đo liên tiếp vượt ngưỡng nhịp tim.',
    'R03': 'Tổng số bước trong ngày thấp hơn mục tiêu 6.000 bước.',
    'R04': 'Lượng calo trong ngày thấp hơn mục tiêu 300 kcal.',
    'R05': 'Huyết áp cao hơn ngưỡng theo dõi.',
    'R06': 'Thời lượng giấc ngủ khai báo thấp hơn mức khuyến nghị.',
    'R07': 'Thân nhiệt đạt hoặc vượt ngưỡng 37,8 °C.',
    'R08': 'Kết quả xét nghiệm có giá trị cần theo dõi thêm.',
    'R09': 'Phát hiện nguy cơ liên quan giữa thuốc sử dụng và tiền sử dị ứng.',
    'R10':
        'Bệnh sử kết hợp với các dấu hiệu hiện tại làm tăng mức độ cần theo dõi.',
  };

  static String toUserMessage(String? raw) {
    var value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Chưa phát hiện cảnh báo sức khỏe.';
    value = value
        .replaceAll(
          'Không có cảnh báo nào được kích hoạt',
          'Không phát hiện bất thường theo các ngưỡng sàng lọc hiện tại',
        )
        .replaceAll('R01–R10', 'các ngưỡng sàng lọc sức khỏe');
    final match = RegExp(
      r'^(R\d{2}):?\s*(.*)$',
      dotAll: true,
    ).firstMatch(value);
    if (match == null) return value;
    final code = match.group(1)!;
    final knownMessage = _messages[code];
    final detail = match.group(2)?.trim() ?? '';
    if (knownMessage == null) {
      return 'Có cảnh báo sức khỏe cần được theo dõi thêm.';
    }
    final measurement = RegExp(r'\(([^()]*)\)').firstMatch(detail)?.group(1);
    if (code == 'R08') {
      if (detail.startsWith('Kết quả xét nghiệm ')) {
        return _localizeNumbers(detail);
      }
      final lab = RegExp(
        r'^(.*?) result (.*?) is outside the reference range (.+?)\.?$',
        caseSensitive: false,
      ).firstMatch(detail);
      return lab == null
          ? knownMessage
          : '$knownMessage Xét nghiệm: ${_localizedLabName(lab.group(1)!)}; kết quả ${_localizeNumbers(lab.group(2)!)}; khoảng tham chiếu ${_localizeNumbers(lab.group(3)!)}.';
    }
    if (code == 'R09') {
      if (detail.startsWith('Thuốc đang dùng ')) return detail;
      final exposure = RegExp(
        r'^Active medication (.+?) matches recorded allergen (.+?)\.?$',
        caseSensitive: false,
      ).firstMatch(detail);
      return exposure == null
          ? knownMessage
          : '$knownMessage Thuốc đang dùng: ${exposure.group(1)}; dị ứng đã ghi nhận: ${exposure.group(2)}.';
    }
    final legacyDetails = switch (code) {
      'R01' => RegExp(r'(\d+(?:[.,]\d+)?\s*bpm)', caseSensitive: false),
      'R03' => RegExp(r'\((\d[\d,.]*\s*steps?)\)', caseSensitive: false),
      'R04' => RegExp(r'\((\d[\d,.]*\s*kcal)\)', caseSensitive: false),
      'R05' => RegExp(
        r'\((\d+(?:[.,]\d+)?/\d+(?:[.,]\d+)?\s*mmHg)\)',
        caseSensitive: false,
      ),
      'R06' => RegExp(r'\((\d+(?:[.,]\d+)?\s*hours?)\)', caseSensitive: false),
      'R07' => RegExp(r'\((\d+(?:[.,]\d+)?\s*°?C)\)', caseSensitive: false),
      _ => null,
    };
    if (legacyDetails != null) {
      final detailValue = legacyDetails.firstMatch(detail)?.group(1);
      if (detailValue != null) {
        final localizedValue = _localizeNumbers(detailValue)
            .replaceAll(RegExp(r'\s*steps?$', caseSensitive: false), ' bước')
            .replaceAll(RegExp(r'\s*hours?$', caseSensitive: false), ' giờ')
            .replaceAll(RegExp(r'\s*°?\s*C$', caseSensitive: false), ' °C');
        return '$knownMessage Giá trị ghi nhận: $localizedValue.';
      }
    }
    if (code == 'R10' && detail.startsWith('Bệnh sử đã ghi nhận ')) {
      return detail;
    }
    if (code == 'R10' && measurement != null) {
      return '$knownMessage Bệnh sử ghi nhận: ${_localizedCondition(measurement)}.';
    }
    if (RegExp(r'^R\d{2}:').hasMatch(value)) {
      return detail.runes.any((rune) => rune >= 0x00C0 && rune <= 0x1EF9)
          ? _localizeNumbers(detail)
          : knownMessage;
    }
    return measurement == null
        ? knownMessage
        : '$knownMessage Giá trị ghi nhận: $measurement.';
  }

  static String _localizeNumbers(String value) => value
      .replaceAllMapped(RegExp(r'(?<=\d)\.(?=\d)'), (_) => ',')
      .replaceAll(RegExp(r'(?<=\d)\s*-\s*(?=\d)'), '–');

  static String _localizedLabName(String name) =>
      switch (name.trim().toLowerCase()) {
        'glucose' || 'blood glucose' => 'Đường huyết',
        'fasting glucose' || 'blood glucose fasting' => 'Đường huyết lúc đói',
        _ => name,
      };

  static String _localizedCondition(String value) =>
      switch (value.trim().toLowerCase()) {
        'hypertension' => 'tăng huyết áp',
        'diabetes' => 'đái tháo đường',
        'type 2 diabetes' => 'đái tháo đường típ 2',
        'asthma' => 'hen phế quản',
        'chronic kidney disease' => 'bệnh thận mạn',
        'copd' => 'bệnh phổi tắc nghẽn mạn tính',
        _ => value,
      };

  static String summaryToUserMessage(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Chưa có nhận định được lưu.';
    final matches = RegExp(r'R\d{2}:').allMatches(value).toList();
    if (matches.isEmpty) {
      if (RegExp(
        r'\b(result|outside|reference range|active medication|rule-only|rule-based|blood pressure|heart rate|temperature|steps|calories|sleep|allergy|medication|history|screening|warning|risk|high|medium|low)\b',
        caseSensitive: false,
      ).hasMatch(value)) {
        return 'Nhận định đã được lưu. Mở tab Đánh giá nguy cơ để xem kết quả chi tiết bằng tiếng Việt.';
      }
      return toUserMessage(value);
    }
    final messages = <String>[];
    for (var index = 0; index < matches.length; index++) {
      final start = matches[index].start;
      final end = index + 1 < matches.length
          ? matches[index + 1].start
          : value.length;
      final message = toUserMessage(value.substring(start, end).trim());
      if (message.isNotEmpty) messages.add(message);
    }
    return messages.join(' ');
  }
}
