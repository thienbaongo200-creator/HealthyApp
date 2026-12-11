import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/risk_message_mapper.dart';

void main() {
  test('maps rule identifiers to Vietnamese user-facing copy', () {
    expect(
      RiskMessageMapper.toUserMessage('R01: elevated heart rate'),
      contains('Nhịp tim'),
    );
    expect(
      RiskMessageMapper.toUserMessage(
        'R03: Total steps below target (4,000 steps).',
      ),
      contains('4,000 bước'),
    );
  });

  test('maps R05-R07 while preserving measured values', () {
    expect(
      RiskMessageMapper.toUserMessage(
        'R05: Blood pressure high (145/92 mmHg).',
      ),
      contains('145/92 mmHg'),
    );
    expect(
      RiskMessageMapper.toUserMessage('R04: Calories below target (250 kcal).'),
      allOf(contains('calo'), contains('250 kcal')),
    );
    expect(
      RiskMessageMapper.toUserMessage(
        'R06: Sleep duration below 6 hours (5.50 hours).',
      ),
      contains('5,50 giờ'),
    );
    expect(
      RiskMessageMapper.toUserMessage('R07: High temperature (38.1 C).'),
      allOf(contains('Thân nhiệt'), contains('38,1 °C')),
    );
  });

  test('does not expose an unknown technical rule identifier', () {
    expect(
      RiskMessageMapper.toUserMessage('R99: Unmapped warning.'),
      'Có cảnh báo sức khỏe cần được theo dõi thêm.',
    );
  });

  test('localizes R08 and R10 details in Vietnamese', () {
    expect(
      RiskMessageMapper.toUserMessage(
        'R08: Glucose result 12.5 mmol/L is outside the reference range 3.9-5.5 mmol/L.',
      ),
      allOf(
        contains('Xét nghiệm'),
        contains('Đường huyết'),
        contains('12,5 mmol/L'),
        contains('3,9–5,5 mmol/L'),
      ),
    );
    expect(
      RiskMessageMapper.toUserMessage(
        'R09: Active medication Penicillin 500 mg matches recorded allergen penicillin.',
      ),
      allOf(
        contains('Thuốc đang dùng'),
        contains('Penicillin 500 mg'),
        contains('penicillin'),
      ),
    );
    expect(
      RiskMessageMapper.toUserMessage(
        'R10: Existing medical history (Hypertension) accompanies one or more triggered health-risk rules.',
      ),
      allOf(contains('Bệnh sử ghi nhận'), contains('tăng huyết áp')),
    );
  });
}
