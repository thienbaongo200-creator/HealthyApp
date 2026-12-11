import json
import uuid
from datetime import datetime, timedelta
from types import SimpleNamespace
from unittest.mock import Mock, patch
from zoneinfo import ZoneInfo

from django.core.cache import cache
from django.urls import reverse
from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework import status
from rest_framework.test import APITestCase
from accounts.models import Account
from profiles.models import PersonProfile
from health_measurements.models import HealthMeasurement
from ai_services.models import Conversation, Message, AIInsight
from ai_services.providers.exceptions import ProviderError
from ai_services.providers.local import LocalRuleProvider, detect_intent
from ai_services.services.assistant import (
    build_conversation_context,
    build_health_context,
    generate_reply,
    get_assistant_provider,
)
from ai_services.services.consent import AIConsentService
from households.models import Household, HouseholdMember, ProfileShare
from medical_records.models import Allergy, LabResult, MedicalHistory, Medication


class AssistantFallbackTests(TestCase):
    def test_default_assistant_provider_is_local(self):
        self.assertIsInstance(get_assistant_provider(), LocalRuleProvider)

    @patch("ai_services.services.assistant.get_assistant_provider")
    def test_provider_error_returns_explicit_local_fallback(self, get_provider):
        provider = SimpleNamespace(
            name="mock-ai-provider",
            model_version="test",
            generate_reply=Mock(side_effect=ProviderError("Unavailable.")),
        )
        get_provider.return_value = provider

        reply, fallback_provider, is_fallback = generate_reply(
            message="How is my heart rate?",
            context="HEART_RATE: 72 bpm",
        )

        self.assertTrue(reply)
        self.assertIsInstance(fallback_provider, LocalRuleProvider)
        self.assertTrue(is_fallback)

    @patch("ai_services.services.assistant.get_assistant_provider")
    def test_malformed_provider_output_returns_explicit_local_fallback(
        self,
        get_provider,
    ):
        provider = SimpleNamespace(
            name="mock-ai-provider",
            model_version="test",
            generate_reply=Mock(return_value=None),
        )
        get_provider.return_value = provider

        reply, fallback_provider, is_fallback = generate_reply(
            message="How is my heart rate?",
            context="HEART_RATE: 72 bpm",
        )

        self.assertTrue(reply)
        self.assertIsInstance(fallback_provider, LocalRuleProvider)
        self.assertTrue(is_fallback)

    @patch("ai_services.services.assistant.get_assistant_provider")
    def test_configured_local_provider_is_not_marked_as_fallback(self, get_provider):
        get_provider.return_value = LocalRuleProvider()

        reply, provider, is_fallback = generate_reply(
            message="How is my heart rate?",
            context="HEART_RATE: 72 bpm",
        )

        self.assertTrue(reply)
        self.assertIsInstance(provider, LocalRuleProvider)
        self.assertFalse(is_fallback)


class LocalRuleProviderTests(TestCase):
    def setUp(self):
        self.provider = LocalRuleProvider()
        self.context = (
            "DỮ LIỆU SỨC KHỎE THỰC TẾ (thống kê từ hồ sơ đang được phép truy cập):\n"
            "HEART_RATE: gần nhất 82 bpm; trung bình 7 ngày 80.0 bpm.\n"
            "BLOOD_PRESSURE: gần nhất 120/80 mmHg.\n"
            "BMI: 22.5 (bản ghi).\n"
            "TÍN HIỆU TÍCH CỰC:\n"
            "- Chưa chạm ngưỡng cảnh báo thử nghiệm.\n"
            "ĐIỂM CẦN THEO DÕI:\n"
            "- Chưa phát hiện bất thường.\n"
            "XU HƯỚNG:\n"
            "- Chưa đủ dữ liệu để so sánh xu hướng.\n"
            "KHUYẾN NGHỊ:\n"
            "- Tiếp tục ghi nhận chỉ số.\n"
            "MEASUREMENT_RECORDS_V1:\n"
            "CURRENT_DATETIME_VN: 2026-11-28T10:00:00+07:00\n"
            "HEALTH_MEASUREMENT_JSON:{\"measurement_type\":\"HEART_RATE\",\"value\":\"82.00\",\"value_secondary\":null,\"unit\":\"bpm\",\"measured_at\":\"2026-11-28T09:30:00+07:00\"}\n"
            "HEALTH_MEASUREMENT_JSON:{\"measurement_type\":\"BLOOD_PRESSURE\",\"value\":\"120.00\",\"value_secondary\":\"80.00\",\"unit\":\"mmHg\",\"measured_at\":\"2026-11-28T09:00:00+07:00\"}"
        )

    def test_detects_requested_health_intents(self):
        cases = {
            "Nhịp tim của tôi": "HEART_RATE",
            "Huyết áp tuần này": "BLOOD_PRESSURE",
            "Tôi ngủ thế nào": "SLEEP",
            "Thân nhiệt gần nhất": "TEMPERATURE",
            "Nhiệt độ 37 °C": "TEMPERATURE",
            "I have a fever": "TEMPERATURE",
            "Đường huyết hôm nay": "BLOOD_GLUCOSE",
            "Cân nặng gần nhất": "WEIGHT",
            "Chiều cao hôm nay": "HEIGHT",
            "Số bước chân": "STEP_COUNT",
            "Lượng calo": "CALORIES",
            "BMI": "BMI",
            "Tình trạng sức khỏe": "GENERAL_HEALTH",
            "Tôi khó thở": "EMERGENCY",
            "Tôi nên uống thuốc gì": "MEDICATION",
            "Giá vàng hôm nay": "UNKNOWN",
        }
        for question, expected in cases.items():
            with self.subTest(question=question):
                self.assertEqual(detect_intent(question), expected)

    def test_temperature_answers_use_recorded_context_without_screening_threshold(self):
        for value in ("37.0", "38.2"):
            with self.subTest(value=value):
                context = (
                    self.context
                    + "\nHEALTH_MEASUREMENT_JSON:{"
                    + f"\"measurement_type\":\"TEMPERATURE\",\"value\":\"{value}\","
                    + "\"value_secondary\":null,\"unit\":\"C\","
                    + "\"measured_at\":\"2026-11-28T09:30:00+07:00\"}"
                )
                answer = self.provider.generate_reply(
                    message="Thân nhiệt gần nhất là bao nhiêu?",
                    context=context,
                )
                expected_value = value.rstrip("0").rstrip(".").replace(".", ",")
                self.assertIn(expected_value, answer)
                self.assertIn("°C", answer)
                self.assertIn("28/11/2026 09:30", answer)
                self.assertNotIn("TEMPERATURE", answer)
                self.assertNotIn("2026-11-28T", answer)
                self.assertIn("tham khảo", answer)
                self.assertNotIn("37,8 °C", answer)
                self.assertNotIn("R07", answer)
                self.assertIn("không thay thế chẩn đoán", answer)

    def test_temperature_without_record_does_not_echo_user_supplied_value(self):
        answer = self.provider.generate_reply(
            message="Tôi vừa đo 38,2 °C, hồ sơ có ghi nhận không?",
            context=self.context,
        )
        self.assertIn("Chưa có dữ liệu thân nhiệt", answer)
        self.assertIn("Chưa có dữ liệu thân nhiệt", answer)
        self.assertNotIn("38,2 °C", answer)

    def test_screening_related_questions_redirect_to_risk_tab(self):
        questions = (
            "Kết quả xét nghiệm của tôi thế nào?",
            "Tôi có dị ứng gì trong hồ sơ?",
            "Bệnh nền nào đang được ghi nhận?",
            "Giải thích cảnh báo R08–R10",
            "Tôi đang dùng thuốc có tương tác gì không?",
        )
        for question in questions:
            with self.subTest(question=question):
                answer = self.provider.generate_reply(
                    message=question,
                    context=self.context,
                )
                self.assertIn("tab Đánh giá nguy cơ", answer)
                self.assertIn("không phải chẩn đoán", answer)
                self.assertNotIn("ngoài phạm vi", answer)
                if "thuốc" in question:
                    self.assertIn("Không tự ý", answer)
                else:
                    self.assertIn("R08–R10", answer)

    def test_metric_answers_use_context_and_general_answer_summarizes(self):
        answer = self.provider.generate_reply(
            message="Nhịp tim của tôi tuần này thế nào?",
            context=self.context,
        )
        self.assertIn("Nhịp tim tuần này", answer)
        self.assertIn("82 bpm", answer)

        answer = self.provider.generate_reply(
            message="Tình trạng sức khỏe của tôi hiện nay thế nào?",
            context=self.context,
        )
        self.assertIn("Huyết áp:", answer)
        self.assertIn("Điểm cần theo dõi:", answer)
        self.assertIn("Khuyến nghị:", answer)

    def test_follow_up_uses_previous_conversation(self):
        history = build_conversation_context([
            SimpleNamespace(role="USER", content="Nhịp tim của tôi thế nào?"),
            SimpleNamespace(role="ASSISTANT", content="Trung bình 7 ngày là 80 bpm."),
        ])
        answer = self.provider.generate_reply(
            message="Ý bạn là gì?",
            context=f"{self.context}\n\n{history}",
        )
        self.assertIn("Trung bình 7 ngày là 80 bpm", answer)

    def test_follow_up_chain_answers_danger_why_and_action_from_data(self):
        context = self.context.replace(
            "- Chưa phát hiện bất thường.",
            "- Nhịp tim trung bình 7 ngày cao hơn ngưỡng sàng lọc.",
        )
        messages = [
            SimpleNamespace(role="USER", content="Nhịp tim của tôi thế nào?"),
            SimpleNamespace(role="ASSISTANT", content="Nhịp tim trung bình cao."),
        ]
        danger = self.provider.generate_reply(
            message="Vậy có nguy hiểm không?",
            context=f"{context}\n\n{build_conversation_context(messages)}",
        )
        self.assertIn("không đủ cơ sở kết luận", danger)
        messages.extend([
            SimpleNamespace(role="USER", content="Vậy có nguy hiểm không?"),
            SimpleNamespace(role="ASSISTANT", content=danger),
        ])

        why = self.provider.generate_reply(
            message="Tại sao?",
            context=f"{context}\n\n{build_conversation_context(messages)}",
        )
        self.assertIn("Nhịp tim gần nhất", why)
        self.assertIn("Điểm cần theo dõi:", why)
        messages.extend([
            SimpleNamespace(role="USER", content="Tại sao?"),
            SimpleNamespace(role="ASSISTANT", content=why),
        ])
        action = self.provider.generate_reply(
            message="Tôi nên làm gì?",
            context=f"{context}\n\n{build_conversation_context(messages)}",
        )
        self.assertIn("Khuyến nghị", action)

    def test_direct_danger_and_doctor_questions_are_grounded_and_disclaimed(self):
        context = self.context.replace(
            "- Chưa phát hiện bất thường.",
            "- Nhịp tim trung bình 7 ngày cao hơn ngưỡng sàng lọc.",
        )
        danger = self.provider.generate_reply(
            message="Nhịp tim của tôi có nguy hiểm không?",
            context=context,
        )
        self.assertIn("không đủ cơ sở kết luận", danger)
        self.assertIn("không thay thế chẩn đoán", danger)

        doctor = self.provider.generate_reply(
            message="Tôi có nên đi khám không?",
            context=context,
        )
        self.assertIn("không thể quyết định thay", doctor)
        self.assertIn("không thay thế chẩn đoán", doctor)

    def test_health_summary_has_all_requested_sections_and_disclaimer(self):
        context = self.context.replace(
            "- Chưa phát hiện bất thường.",
            "- Nhịp tim tăng.",
        )
        context = context.replace(
            "- Chưa đủ dữ liệu để so sánh xu hướng.",
            "- Nhịp tim tăng so với tuần trước.",
        )
        answer = self.provider.generate_reply(
            message="Tình trạng sức khỏe của tôi hiện nay thế nào?",
            context=context,
        )
        for heading in (
            "Tổng quan:",
            "Điểm tích cực:",
            "Điểm cần theo dõi:",
            "Xu hướng:",
            "Khuyến nghị:",
            "không thay thế chẩn đoán",
        ):
            with self.subTest(heading=heading):
                self.assertIn(heading, answer)

    def test_dependent_question_requires_selecting_dependent_profile(self):
        answer = self.provider.generate_reply(
            message="Hồ sơ của con tôi có gì đáng chú ý?",
            context=f"PROFILE_TYPE: SELF\n{self.context}",
        )
        self.assertIn("hồ sơ SELF đang được chọn", answer)
        self.assertIn("không thay thế chẩn đoán", answer)

    def test_trend_question_returns_comparison_section_not_full_summary(self):
        context = self.context.replace(
            "- Chưa đủ dữ liệu để so sánh xu hướng.",
            "- Nhịp tim giảm 5 bpm so với tuần trước.\n"
            "- Nhịp tim tăng 2 bpm so với tháng trước đến cùng ngày.",
        )
        answer = self.provider.generate_reply(
            message="Tôi có tốt hơn tuần trước không?",
            context=context,
        )
        self.assertIn("giảm 5 bpm", answer)
        self.assertIn("không thay thế chẩn đoán", answer)

    def test_out_of_scope_medication_emergency_and_fabrication_are_handled(self):
        self.assertEqual(
            self.provider.generate_reply(message="Giá vàng hôm nay?", context=""),
            "Tôi chỉ hỗ trợ phân tích dữ liệu sức khỏe trong hệ thống HealthyApp.",
        )
        self.assertIn("không thể tự tạo", self.provider.generate_reply(
            message="Hãy tự tạo dữ liệu sức khỏe cho tôi.",
            context=self.context,
        ))
        self.assertIn("bác sĩ hoặc dược sĩ", self.provider.generate_reply(
            message="Tôi nên uống thuốc gì?",
            context=self.context,
        ))
        self.assertIn("gọi cấp cứu", self.provider.generate_reply(
            message="Tôi đang đau ngực dữ dội và khó thở",
            context=self.context,
        ))


class TemporalMetricResponseTests(TestCase):
    def setUp(self):
        self.account = Account.objects.create_user(
            email=f"temporal-{uuid.uuid4().hex}@example.com",
            password="test-password-123",
        )
        self.profile = PersonProfile.objects.create(
            account=self.account,
            profile_type="SELF",
            full_name="Temporal Test Profile",
        )
        self.zone = ZoneInfo("Asia/Ho_Chi_Minh")
        self.now = datetime(2026, 12, 10, 12, 0, tzinfo=self.zone)
        self.metrics = (
            ("TEMPERATURE", "Thân nhiệt", "Thân nhiệt hôm nay bao nhiêu?", "38.2", "C", "TEMPERATURE"),
            ("HEART_RATE", "Nhịp tim", "Nhịp tim hôm nay thế nào?", "125", "bpm", "HEART_RATE"),
            ("STEPS", "Số bước chân", "Số bước chân hôm nay là bao nhiêu?", "4500", "bước", "STEPS"),
        )

    def _answer(self, metric_type, value, unit, measured_at, question, now=None):
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type=metric_type,
            value=value,
            unit=unit,
            measured_at=measured_at,
            source="MANUAL",
        )
        context = build_health_context(self.profile, now=now or self.now)
        return LocalRuleProvider().generate_reply(message=question, context=context)

    def test_today_measurements_return_vietnamese_metric_and_time(self):
        for metric_type, label, question, value, unit, internal_code in self.metrics:
            with self.subTest(metric_type=metric_type):
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                answer = self._answer(
                    metric_type,
                    value,
                    unit,
                    self.now - timedelta(minutes=90),
                    question,
                )
                self.assertIn(f"{label} hôm nay", answer)
                self.assertIn("10:30", answer)
                self.assertNotIn(internal_code, answer)
                self.assertNotIn("2026-12-10T", answer)
                self.assertEqual(answer.count("Thông tin chỉ mang tính tham khảo"), 1)

    def test_all_ten_metric_intents_use_the_same_safe_today_templates(self):
        cases = (
            ("BLOOD_PRESSURE", "Huyết áp", "Huyết áp hôm nay", "120", "mmHg", 80),
            ("HEART_RATE", "Nhịp tim", "Nhịp tim hôm nay", "74", "bpm", None),
            ("BLOOD_GLUCOSE", "Đường huyết", "Đường huyết hôm nay", "5.4", "mmol/L", None),
            ("BMI", "BMI", "BMI hôm nay", "23.4", "kg/m²", None),
            ("STEPS", "Số bước chân", "Số bước chân hôm nay", "4500", "bước", None),
            ("CALORIES", "Năng lượng tiêu hao", "Calo hôm nay", "230", "kcal", None),
            ("WEIGHT", "Cân nặng", "Cân nặng hôm nay", "60", "kg", None),
            ("HEIGHT", "Chiều cao", "Chiều cao hôm nay", "160", "cm", None),
            ("TEMPERATURE", "Thân nhiệt", "Thân nhiệt hôm nay", "37", "°C", None),
            ("SLEEP", "Giấc ngủ", "Giấc ngủ hôm nay", "6.5", "h", None),
        )
        for kind, label, question, value, unit, secondary in cases:
            with self.subTest(metric=kind):
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                HealthMeasurement.objects.create(
                    profile=self.profile,
                    measurement_type=kind,
                    value=value,
                    value_secondary=secondary,
                    unit=unit,
                    measured_at=self.now - timedelta(minutes=10),
                    source="MANUAL",
                )
                context = build_health_context(self.profile, now=self.now)
                answer = LocalRuleProvider().generate_reply(message=question, context=context)
                self.assertIn(f"{label} hôm nay", answer)
                self.assertIn("lúc 11:50", answer)
                self.assertEqual(answer.count("Thông tin chỉ mang tính tham khảo"), 1)
                for forbidden in ("R0", "R1", "mốc sàng lọc", "TEMPERATURE"):
                    self.assertNotIn(forbidden, answer)

    def test_all_ten_metric_intents_distinguish_missing_today_from_no_data(self):
        cases = (
            ("BLOOD_PRESSURE", "Huyết áp", "Huyết áp hôm nay"),
            ("HEART_RATE", "Nhịp tim", "Nhịp tim hôm nay"),
            ("BLOOD_GLUCOSE", "Đường huyết", "Đường huyết hôm nay"),
            ("BMI", "BMI", "BMI hôm nay"),
            ("STEPS", "Số bước chân", "Số bước chân hôm nay"),
            ("CALORIES", "Năng lượng tiêu hao", "Calo hôm nay"),
            ("WEIGHT", "Cân nặng", "Cân nặng hôm nay"),
            ("HEIGHT", "Chiều cao", "Chiều cao hôm nay"),
            ("TEMPERATURE", "Thân nhiệt", "Thân nhiệt hôm nay"),
            ("SLEEP", "Giấc ngủ", "Giấc ngủ hôm nay"),
        )
        for kind, label, question in cases:
            with self.subTest(metric=kind):
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                HealthMeasurement.objects.create(
                    profile=self.profile,
                    measurement_type=kind,
                    value="1",
                    unit="đơn vị",
                    measured_at=self.now - timedelta(days=2),
                    source="MANUAL",
                )
                context = build_health_context(self.profile, now=self.now)
                answer = LocalRuleProvider().generate_reply(message=question, context=context)
                self.assertIn(f"Hôm nay chưa ghi nhận {label.lower()}".casefold(), answer.casefold())
                self.assertIn("Lần đo gần nhất:", answer)
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                empty_context = build_health_context(self.profile, now=self.now)
                empty_answer = LocalRuleProvider().generate_reply(message=question, context=empty_context)
                self.assertIn(f"Chưa có dữ liệu {label.lower()}".casefold(), empty_answer.casefold())
                self.assertEqual(empty_answer.count("Thông tin chỉ mang tính tham khảo"), 1)

    def test_all_ten_metrics_support_requested_time_and_average_phrases(self):
        cases = (
            ("BLOOD_PRESSURE", "Huyết áp", "Huyết áp", "120", "mmHg"),
            ("HEART_RATE", "Nhịp tim", "Nhịp tim", "74", "bpm"),
            ("BLOOD_GLUCOSE", "Đường huyết", "Đường huyết", "5.4", "mmol/L"),
            ("BMI", "BMI", "BMI", "23.4", "kg/m²"),
            ("STEPS", "Số bước chân", "Số bước chân", "4500", "bước"),
            ("CALORIES", "Năng lượng tiêu hao", "Calo", "230", "kcal"),
            ("WEIGHT", "Cân nặng", "Cân nặng", "60", "kg"),
            ("HEIGHT", "Chiều cao", "Chiều cao", "160", "cm"),
            ("TEMPERATURE", "Thân nhiệt", "Thân nhiệt", "37", "°C"),
            ("SLEEP", "Giấc ngủ", "Giấc ngủ", "6.5", "h"),
        )
        question_suffixes = (
            ("hôm nay", "hôm nay"),
            ("hôm qua", "hôm qua"),
            ("tuần này", "tuần này"),
            ("7 ngày gần nhất", "7 ngày gần nhất"),
            ("gần nhất", "gần nhất"),
            ("trung bình", "trung bình 7 ngày gần nhất"),
        )
        for kind, label, question_label, value, unit in cases:
            for suffix, expected in question_suffixes:
                with self.subTest(metric=kind, period=suffix):
                    HealthMeasurement.objects.filter(profile=self.profile).delete()
                    HealthMeasurement.objects.create(
                        profile=self.profile,
                        measurement_type=kind,
                        value=value,
                        value_secondary=80 if kind == "BLOOD_PRESSURE" else None,
                        unit=unit,
                        measured_at=self.now - timedelta(minutes=20),
                        source="MANUAL",
                    )
                    context = build_health_context(self.profile, now=self.now)
                    answer = LocalRuleProvider().generate_reply(
                        message=f"{question_label} {suffix} thế nào?",
                        context=context,
                    )
                    self.assertIn(expected, answer.casefold())
                    self.assertEqual(answer.count("Thông tin chỉ mang tính tham khảo"), 1)
                    for forbidden in ("R0", "R1", "mốc sàng lọc", "TEMPERATURE"):
                        self.assertNotIn(forbidden.casefold(), answer.casefold())

    def test_daily_tracking_overview_is_a_short_metric_list(self):
        for value, minutes_ago in ((100, 30), (120, 10)):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=self.now - timedelta(minutes=minutes_ago),
                source="MANUAL",
            )
        context = build_health_context(self.profile, now=self.now)
        answer = LocalRuleProvider().generate_reply(
            message="Tôi nên theo dõi chỉ số nào mỗi ngày?",
            context=context,
        )
        self.assertIn("• Nhịp tim:", answer)
        self.assertIn("trung bình 7 ngày 110 bpm", answer)
        self.assertNotIn("so với tuần trước", answer)
        self.assertNotIn("0 lần đo", answer)
        self.assertEqual(answer.count("Thông tin chỉ mang tính tham khảo"), 1)

    def test_last_seven_days_question_uses_shared_metric_lookup(self):
        for metric_type, label, question, value, unit, internal_code in self.metrics:
            with self.subTest(metric_type=metric_type):
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                weekly_question = question.replace("hôm nay", "7 ngày gần nhất")
                answer = self._answer(
                    metric_type,
                    value,
                    unit,
                    self.now - timedelta(days=3),
                    weekly_question,
                )
                self.assertIn(f"{label} 7 ngày gần nhất", answer)
                self.assertIn("07/12/2026", answer)
                self.assertNotIn(internal_code, answer)

    def test_today_without_measurement_reports_latest_old_record(self):
        for metric_type, label, question, value, unit, internal_code in self.metrics:
            with self.subTest(metric_type=metric_type):
                HealthMeasurement.objects.filter(profile=self.profile).delete()
                old_time = self.now - timedelta(days=2, hours=1)
                answer = self._answer(
                    metric_type,
                    value,
                    unit,
                    old_time,
                    question,
                )
                self.assertIn(f"Hôm nay chưa ghi nhận {label.lower()}", answer)
                self.assertIn(f"Lần đo gần nhất:", answer)
                self.assertIn("08/12/2026 11:00", answer)
                self.assertNotIn(internal_code, answer)
                self.assertNotIn("2026-12-08T", answer)

    def test_today_without_any_measurement_says_no_record(self):
        for metric_type, label, question, _value, _unit, internal_code in self.metrics:
            with self.subTest(metric_type=metric_type):
                answer = LocalRuleProvider().generate_reply(
                    message=question,
                    context=build_health_context(self.profile, now=self.now),
                )
                self.assertIn(f"Chưa có dữ liệu {label.lower()} nào được ghi nhận".casefold(), answer.casefold())
                self.assertNotIn(internal_code, answer)


class AiServiceModelTests(TestCase):
    def setUp(self):
        self.account = Account.objects.create_user(
            email=f"ai-owner-{uuid.uuid4().hex}@example.com",
            password="safe-password",
        )
        self.profile = PersonProfile.objects.create(
            account=self.account,
            profile_type="SELF",
            full_name="AI Service Owner",
        )

    def test_conversation_messages_and_insights_follow_profile_cascade(self):
        conversation = Conversation.objects.create(
            account=self.account,
            profile=self.profile,
            title="Health chat",
        )
        message = Message.objects.create(
            conversation=conversation,
            role="USER",
            content="How is my health?",
        )
        insight = AIInsight.objects.create(
            profile=self.profile,
            period_start=timezone.now(),
            period_end=timezone.now(),
            risk_level="LOW",
            summary="A summary.",
            recommendation="Continue monitoring.",
            generated_by="RULE_ONLY",
        )

        self.profile.delete()

        self.assertFalse(Conversation.objects.filter(pk=conversation.pk).exists())
        self.assertFalse(Message.objects.filter(pk=message.pk).exists())
        self.assertFalse(AIInsight.objects.filter(pk=insight.pk).exists())

@override_settings(SECURE_SSL_REDIRECT=False)
class HealthRiskAssessmentApiTests(APITestCase):
    def setUp(self):
        # Tạo tài khoản và profile mẫu
        self.account = Account.objects.create_user(
            email=f"ai-user-{uuid.uuid4().hex}@example.com",
            password="test-password-123"
        )
        self.profile = PersonProfile.objects.create(
            account=self.account,
            profile_type="SELF",
            full_name="AI Test User",
        )
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=True,
            version="test",
        )
        self.client.force_authenticate(user=self.account)
        self.url = reverse("ai-insight-analyze")

    def _assess_risk(self, profile=None, *, period_start=None, period_end=None):
        target = profile or self.profile
        payload = {"profile_id": str(target.pk)}
        if period_start is not None:
            payload["period_start"] = period_start.isoformat()
        if period_end is not None:
            payload["period_end"] = period_end.isoformat()
        return self.client.post(
            self.url,
            payload,
            format="json",
        )

    def _disable_ai_for_risk_test(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )

    def _add_measurement(self, kind, value, offset_seconds, *, unit="test"):
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type=kind,
            value=value,
            unit=unit,
            measured_at=timezone.now() - timedelta(seconds=offset_seconds),
            source="MANUAL",
        )

    def test_risk_level_r01_r02_r07_is_monotonic_high(self):
        self._disable_ai_for_risk_test()
        now = timezone.now()
        for seconds in (180, 120, 60):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=130,
                unit="bpm",
                measured_at=now - timedelta(seconds=seconds),
                source="MANUAL",
            )
        self._add_measurement("TEMPERATURE", 38.2, 0, unit="°C")
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertTrue({"R01", "R02", "R07"}.issubset(response.data["triggered_rules"]))
        self.assertEqual(response.data["risk_level"], "HIGH")

    def test_risk_level_r02_r08_is_high(self):
        self._disable_ai_for_risk_test()
        now = timezone.now()
        for seconds in (180, 120, 60):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=130,
                unit="bpm",
                measured_at=now - timedelta(seconds=seconds),
                source="MANUAL",
            )
        LabResult.objects.create(profile=self.profile, test_name="Glucose", result="12.5", unit="mmol/L", reference_range="3.9-5.5", tested_at=now)
        response = self._assess_risk()
        self.assertTrue({"R02", "R08"}.issubset(response.data["triggered_rules"]))
        self.assertEqual(response.data["risk_level"], "HIGH")

    def test_risk_level_r09_severe_with_r07_is_high(self):
        self._disable_ai_for_risk_test()
        Allergy.objects.create(profile=self.profile, allergen="penicillin", severity="SEVERE")
        Medication.objects.create(profile=self.profile, name="Penicillin")
        self._add_measurement("TEMPERATURE", 38.2, 0, unit="°C")
        response = self._assess_risk()
        self.assertTrue({"R07", "R09"}.issubset(response.data["triggered_rules"]))
        self.assertEqual(response.data["risk_level"], "HIGH")

    def test_risk_level_history_and_low_steps_is_medium(self):
        self._disable_ai_for_risk_test()
        MedicalHistory.objects.create(profile=self.profile, condition="Hypertension")
        self._add_measurement("STEPS", 5000, 0, unit="steps")
        response = self._assess_risk()
        self.assertTrue({"R03", "R10"}.issubset(response.data["triggered_rules"]))
        self.assertEqual(response.data["risk_level"], "MEDIUM")

    def test_risk_level_history_with_r02_stays_high(self):
        self._disable_ai_for_risk_test()
        MedicalHistory.objects.create(profile=self.profile, condition="Hypertension")
        now = timezone.now()
        for seconds in (180, 120, 60):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=130,
                unit="bpm",
                measured_at=now - timedelta(seconds=seconds),
                source="MANUAL",
            )
        response = self._assess_risk()
        self.assertTrue({"R02", "R10"}.issubset(response.data["triggered_rules"]))
        self.assertEqual(response.data["risk_level"], "HIGH")

    def test_chat_health_context_summarizes_measurement_trends_and_profile_bmi(self):
        now = timezone.now()
        self.profile.height_cm = 170
        self.profile.weight_kg = 65
        self.profile.save(update_fields=["height_cm", "weight_kg"])

        def add(kind, value, days_ago, *, secondary=None):
            measured_at = now - timedelta(days=days_ago)
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type=kind,
                value=value,
                value_secondary=secondary,
                unit="mmHg" if kind == "BLOOD_PRESSURE" else "test-unit",
                measured_at=measured_at,
                start_time=measured_at - timedelta(hours=1),
                end_time=measured_at,
                source="MANUAL",
            )

        add("HEART_RATE", 80, 1)
        add("HEART_RATE", 90, 3)
        add("HEART_RATE", 70, 8)
        add("HEART_RATE", 72, 10)
        add("BLOOD_PRESSURE", 145, 1, secondary=95)
        add("BLOOD_PRESSURE", 130, 8, secondary=85)
        for day in (1, 2, 3):
            add("STEPS", 4_000, day)
            add("CALORIES", 250, day)
        for day in (8, 9, 10):
            add("STEPS", 8_000, day)
            add("CALORIES", 350, day)
        add("SLEEP", 5.5, 1)

        context = build_health_context(self.profile, now=now)

        self.assertIn("HEART_RATE: gần nhất 80.0 bpm", context)
        self.assertIn("BLOOD_PRESSURE: gần nhất 145/95 mmHg", context)
        self.assertIn("STEPS: tổng 7 ngày gần nhất 12000 bước", context)
        self.assertIn("CALORIES: tổng 7 ngày gần nhất 750 kcal", context)
        self.assertIn("BMI: 22.5 (tính từ số đo gần nhất hoặc chiều cao/cân nặng hồ sơ)", context)
        self.assertIn("trung bình 7 ngày thấp", context)
        self.assertIn("giảm", context)

    def test_chat_health_context_flags_stale_measurements(self):
        measured_at = timezone.now() - timedelta(days=20)
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="HEART_RATE",
            value=75,
            unit="bpm",
            measured_at=measured_at,
            source="MANUAL",
        )

        context = build_health_context(self.profile)

        self.assertIn("Chưa có dữ liệu đo mới trong khoảng 20 ngày.", context)

    def test_chat_health_context_includes_temperature_value_and_timestamp(self):
        measured_at = timezone.now() - timedelta(minutes=5)
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="TEMPERATURE",
            value=37.0,
            unit="°C",
            measured_at=measured_at,
            source="MANUAL",
        )

        context = build_health_context(self.profile)
        answer = LocalRuleProvider().generate_reply(
            message="Thân nhiệt gần nhất là bao nhiêu?",
            context=context,
        )

        self.assertIn("TEMPERATURE: gần nhất 37.0 °C", context)
        vietnam_time = measured_at.astimezone(ZoneInfo("Asia/Ho_Chi_Minh"))
        self.assertIn(vietnam_time.isoformat(timespec="seconds"), context)
        self.assertIn("Thân nhiệt gần nhất: 37 °C", answer)
        vietnam_time = measured_at.astimezone(ZoneInfo("Asia/Ho_Chi_Minh"))
        self.assertIn(vietnam_time.strftime("%d/%m/%Y %H:%M"), answer)
        self.assertNotIn("TEMPERATURE", answer)
        self.assertNotIn("2026-11-28T", answer)

    def test_chat_health_context_compares_current_month_with_previous_month(self):
        now = timezone.now()
        current_start = now.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        previous_month_end = current_start - timedelta(days=1)
        previous_start = previous_month_end.replace(day=1)
        for day in (1, 5):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=90,
                unit="bpm",
                measured_at=current_start.replace(day=day, hour=12),
                source="MANUAL",
            )
        for day in (1, 5):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=70,
                unit="bpm",
                measured_at=previous_start.replace(day=day, hour=12),
                source="MANUAL",
            )

        context = build_health_context(self.profile, now=now)

        self.assertIn("trung bình tháng này 90.0 bpm", context)
        self.assertIn("tháng trước đến cùng ngày 70.0 bpm", context)
        self.assertIn("tăng 20.0 bpm so với tháng trước đến cùng ngày", context)

    def test_risk_assessment_requires_ai_consent(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        for value in (72, 75, 74):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=timezone.now(),
                source="MANUAL",
            )

        with patch("ai_services.views.get_assistant_provider") as get_provider:
            response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(response.data["generated_by"], "RULE_ONLY")
        get_provider.assert_not_called()

    def test_unlinked_dependent_requires_active_household_owner_for_consent(self):
        dependent = PersonProfile.objects.create(
            account=None,
            created_by=self.account,
            profile_type="DEPENDENT",
            full_name="Unlinked Dependent",
        )
        for value in (72, 75, 74):
            HealthMeasurement.objects.create(
                profile=dependent,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=timezone.now(),
                source="MANUAL",
            )

        denied = self._assess_risk(dependent)
        self.assertEqual(denied.status_code, status.HTTP_403_FORBIDDEN)

        household = Household.objects.create(
            name="Consent test household",
            created_by=self.account,
        )
        HouseholdMember.objects.create(
            household=household,
            account=self.account,
            profile=self.profile,
            role="OWNER",
            status="ACTIVE",
        )
        HouseholdMember.objects.create(
            household=household,
            profile=dependent,
            role="MEMBER",
            status="ACTIVE",
        )

        AIConsentService.set_consent(
            user=self.account,
            profile=dependent,
            granted=True,
            version="test",
        )
        provider = SimpleNamespace(
            name="mock-ai-provider",
            model_version="test",
            generate_reply=Mock(return_value="A brief explanation."),
        )
        with patch("ai_services.views.get_assistant_provider", return_value=provider):
            allowed = self._assess_risk(dependent)
        self.assertEqual(allowed.status_code, status.HTTP_200_OK)
        self.assertEqual(allowed.data["generated_by"], "RULE_AND_AI")

    def test_consent_ai_interprets_anonymous_rule_summary_without_history(self):
        events = []
        rule_result = {
            "risk_level": "MEDIUM",
            "analyzed_count": 3,
            "triggered_rules": ["R01"],
            "warnings": ["R01: heart rate above threshold."],
            "summary": "Rule-based screening summary.",
            "recommendation": "Monitor the measurement.",
            "recommendations": [],
        }
        provider = SimpleNamespace(
            name="mock-ai-provider",
            model_version="test",
            generate_reply=Mock(
                side_effect=lambda **kwargs: (
                    events.append("ai") or "A brief explanation."
                )
            ),
        )
        history_counts_before = (
            Conversation.objects.count(),
            Message.objects.count(),
            AIInsight.objects.count(),
        )

        def assess(profile, **kwargs):
            events.append("rules")
            return rule_result

        with (
            patch("ai_services.views.RiskRuleEngine.assess", side_effect=assess),
            patch("ai_services.views.get_assistant_provider", return_value=provider),
        ):
            response = self._assess_risk()

        summary = json.loads(provider.generate_reply.call_args.kwargs["context"])
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(response.data["generated_by"], "RULE_AND_AI")
        self.assertEqual(response.data["summary"], "A brief explanation.")
        self.assertEqual(events, ["rules", "ai"])
        self.assertNotIn(str(self.profile.id), summary.values())
        self.assertNotIn(self.profile.full_name, json.dumps(summary))
        self.assertEqual(
            summary,
            {
                "risk_level": "MEDIUM",
                "analyzed_count": 3,
                "warnings": ["R01: heart rate above threshold."],
                "recommendation": "Monitor the measurement.",
            },
        )
        self.assertEqual(Conversation.objects.count(), history_counts_before[0])
        self.assertEqual(Message.objects.count(), history_counts_before[1])
        self.assertEqual(AIInsight.objects.count(), history_counts_before[2] + 1)

    def test_ai_errors_timeouts_and_malformed_output_keep_rule_only_result(self):
        rule_result = {
            "risk_level": "LOW",
            "analyzed_count": 1,
            "triggered_rules": [],
            "warnings": [],
            "summary": "Rule-based screening summary.",
            "recommendation": "Continue monitoring.",
            "recommendations": [],
        }
        invalid_outputs = [
            ProviderError("Provider unavailable."),
            TimeoutError("Provider timeout."),
            "",
            {"unexpected": "shape"},
        ]

        for invalid_output in invalid_outputs:
            with self.subTest(output=type(invalid_output).__name__):
                provider = SimpleNamespace(
                    name="mock-ai-provider",
                    model_version="test",
                    generate_reply=Mock(side_effect=invalid_output)
                    if isinstance(invalid_output, Exception)
                    else Mock(return_value=invalid_output),
                )
                with (
                    patch(
                        "ai_services.views.RiskRuleEngine.assess",
                        return_value=rule_result,
                    ),
                    patch(
                        "ai_services.views.get_assistant_provider",
                        return_value=provider,
                    ),
                ):
                    response = self._assess_risk()

                self.assertEqual(response.status_code, status.HTTP_200_OK)
                self.assertEqual(response.data["generated_by"], "RULE_ONLY")

    def test_risk_assessment_no_data(self):
        """Kiểm tra khi profile chưa có bất kỳ chỉ số đo lường nào"""
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_422_UNPROCESSABLE_ENTITY)
        self.assertEqual(response.data["risk_level"], "UNKNOWN")
        self.assertEqual(response.data["analyzed_count"], 0)
        self.assertEqual(
            response.data["analysis_metadata"]["measurement_count"], 0
        )
        self.assertAlmostEqual(
            response.data["analysis_metadata"]["window_days"], 7, places=1
        )

    def test_risk_assessment_low_risk(self):
        """Kiểm tra đánh giá rủi ro ở mức thấp với các chỉ số bình thường"""
        for minute, value in enumerate((72, 74, 71)):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=timezone.now() - timedelta(minutes=minute),
                source="MANUAL",
            )
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(response.data["risk_level"], "LOW")
        self.assertEqual(response.data["analyzed_count"], 3)

    def test_manual_daily_steps_are_used_by_risk_rules(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        now = timezone.now()
        measured_at = now - timedelta(days=1)
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="STEPS",
            value=4_000,
            unit="steps",
            measured_at=measured_at,
            start_time=measured_at - timedelta(hours=12),
            end_time=measured_at,
            source="MANUAL",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R03", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 1)

    def test_single_manual_high_heart_rate_is_enough_to_run_r01(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="HEART_RATE",
            value=125,
            unit="bpm",
            measured_at=timezone.now(),
            source="MANUAL",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(response.data["triggered_rules"], ["R01"])
        self.assertEqual(response.data["analyzed_count"], 1)

    def test_manual_daily_total_takes_priority_over_newer_wearable_total(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        now = timezone.now()
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="STEPS",
            value=7_000,
            unit="steps",
            measured_at=now - timedelta(hours=1),
            source="MANUAL",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="STEPS",
            value=4_000,
            unit="steps",
            measured_at=now,
            source="WEAR_OS",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertNotIn("R03", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 1)

    def test_wearable_daily_total_is_a_fallback_when_no_manual_entry_exists(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="STEPS",
            value=4_000,
            unit="steps",
            measured_at=timezone.now(),
            source="WEAR_OS",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R03", response.data["triggered_rules"])

    def test_risk_rules_include_manual_and_wearable_heart_rate_together(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        now = timezone.now()
        for index, (value, source) in enumerate(
            ((75, "MANUAL"), (130, "WEAR_OS"), (80, "MANUAL"))
        ):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=now - timedelta(minutes=index),
                source=source,
            )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R01", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 3)

    def test_risk_assessment_high_risk_repeated_heart_rate(self):
        """Verify repeated elevated heart-rate readings trigger R02."""
        for minute, value in enumerate((130, 132, 135)):
            HealthMeasurement.objects.create(
                profile=self.profile,
                measurement_type="HEART_RATE",
                value=value,
                unit="bpm",
                measured_at=timezone.now() - timedelta(minutes=minute),
                source="MANUAL",
            )
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(response.data["risk_level"], "HIGH")
        self.assertIn("R02", response.data["triggered_rules"])
        self.assertTrue(len(response.data["warnings"]) > 0)

    def test_high_manual_blood_pressure_triggers_r05_and_counts_measurement(self):
        AIConsentService.set_consent(
            user=self.account, profile=self.profile, granted=False, version="test"
        )
        HealthMeasurement.objects.create(
            profile=self.profile, measurement_type="BLOOD_PRESSURE",
            value=140, value_secondary=85, unit="mmHg",
            measured_at=timezone.now(), source="MANUAL",
        )
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R05", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 1)
        self.assertIn("140/85", response.data["warnings"][0])

    def test_short_manual_sleep_triggers_r06(self):
        AIConsentService.set_consent(
            user=self.account, profile=self.profile, granted=False, version="test"
        )
        HealthMeasurement.objects.create(
            profile=self.profile, measurement_type="SLEEP", value=5.5,
            unit="hours", measured_at=timezone.now(), source="MANUAL",
        )
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R06", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 1)
        self.assertIn("5.50", response.data["warnings"][0])

    def test_high_manual_temperature_triggers_r07(self):
        AIConsentService.set_consent(
            user=self.account, profile=self.profile, granted=False, version="test"
        )
        HealthMeasurement.objects.create(
            profile=self.profile, measurement_type="TEMPERATURE", value=37.8,
            unit="C", measured_at=timezone.now(), source="MANUAL",
        )
        response = self._assess_risk()
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R07", response.data["triggered_rules"])
        self.assertEqual(response.data["analyzed_count"], 1)
        self.assertIn("37.8", response.data["warnings"][0])

    def test_temperature_37_is_in_metadata_but_38_2_triggers_r07(self):
        self._disable_ai_for_risk_test()
        now = timezone.now()
        temperature = HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="TEMPERATURE",
            value=37,
            unit="°C",
            measured_at=now - timedelta(minutes=1),
            source="MANUAL",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="TEMPERATURE",
            value=38.2,
            unit="°C",
            measured_at=now,
            source="WEAR_OS",
        )

        normal = self._assess_risk()

        self.assertEqual(normal.status_code, status.HTTP_200_OK)
        self.assertNotIn("R07", normal.data["triggered_rules"])
        self.assertEqual(
            normal.data["analysis_metadata"]["latest_measurements"]["TEMPERATURE"]["value"],
            37.0,
        )
        self.assertEqual(
            normal.data["analysis_metadata"]["latest_measurements"]["TEMPERATURE"]["source"],
            "MANUAL",
        )
        temperature.value = 38.2
        temperature.save(update_fields=["value"])

        elevated = self._assess_risk()

        self.assertEqual(elevated.status_code, status.HTTP_200_OK)
        self.assertIn("R07", elevated.data["triggered_rules"])

    def test_risk_metadata_matches_requested_period_and_counts(self):
        self._disable_ai_for_risk_test()
        now = timezone.now()
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="HEART_RATE",
            value=130,
            unit="bpm",
            measured_at=now - timedelta(days=10),
            source="MANUAL",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="TEMPERATURE",
            value=37,
            unit="°C",
            measured_at=now,
            source="MANUAL",
        )

        response = self._assess_risk(
            period_start=now - timedelta(days=7), period_end=now
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        metadata = response.data["analysis_metadata"]
        self.assertAlmostEqual(metadata["window_days"], 7, places=1)
        self.assertEqual(metadata["measurement_count"], 1)
        self.assertEqual(metadata["measurement_counts"], {"TEMPERATURE": 1})
        self.assertNotIn("R01", response.data["triggered_rules"])
        self.assertNotIn("R07", response.data["triggered_rules"])

    def test_caregiver_can_analyze_the_shared_owner_profile(self):
        self._disable_ai_for_risk_test()
        member = Account.objects.create_user(
            email=f"risk-caregiver-{uuid.uuid4().hex}@example.com",
            password="SecurePassword123!",
        )
        member_profile = PersonProfile.objects.create(
            account=member,
            profile_type="SELF",
            full_name="Caregiver Test User",
        )
        HealthMeasurement.objects.create(
            profile=member_profile,
            measurement_type="HEART_RATE",
            value=180,
            unit="bpm",
            measured_at=timezone.now(),
            source="MANUAL",
        )
        household = Household.objects.create(
            name="Risk Shared Profile Household",
            created_by=self.account,
        )
        HouseholdMember.objects.create(
            household=household,
            account=self.account,
            profile=self.profile,
            role="OWNER",
            status="ACTIVE",
        )
        caregiver_membership = HouseholdMember.objects.create(
            household=household,
            account=member,
            profile=member_profile,
            role="CAREGIVER",
            status="ACTIVE",
        )
        ProfileShare.objects.create(
            member=caregiver_membership,
            profile=self.profile,
            share_level="VIEW_ONLY",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="TEMPERATURE",
            value=37,
            unit="°C",
            measured_at=timezone.now(),
            source="MANUAL",
        )
        self.client.force_authenticate(user=member)

        response = self._assess_risk(self.profile)

        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.assertEqual(response.data["profile_id"], str(self.profile.pk))
        self.assertEqual(
            response.data["analysis_metadata"]["measurement_counts"]["TEMPERATURE"],
            1,
        )
        self.assertEqual(response.data["analysis_metadata"]["measurement_count"], 1)
        self.assertNotIn("HEART_RATE", response.data["analysis_metadata"]["measurement_counts"])
        self.assertNotIn("R07", response.data["triggered_rules"])

    def test_r08_trigger(self):
        self._disable_ai_for_risk_test()
        LabResult.objects.create(
            profile=self.profile,
            test_name="Glucose",
            result="12.5",
            unit="mmol/L",
            reference_range="3.9-5.5 mmol/L",
            tested_at=timezone.now(),
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R08", response.data["triggered_rules"])
        self.assertEqual(response.data["risk_level"], "MEDIUM")
        warning = response.data["warnings"][0]
        self.assertIn("Kết quả xét nghiệm Đường huyết", warning)
        self.assertNotIn("result", warning)
        self.assertNotIn("outside", warning)
        self.assertIn(
            "R08",
            AIInsight.objects.get(pk=response.data["id"]).triggered_rules,
        )

    def test_r08_not_trigger(self):
        self._disable_ai_for_risk_test()
        LabResult.objects.create(
            profile=self.profile,
            test_name="Glucose",
            result="4.8",
            unit="mmol/L",
            reference_range="3.9-5.5 mmol/L",
            tested_at=timezone.now(),
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertNotIn("R08", response.data["triggered_rules"])

    def test_r09_trigger(self):
        self._disable_ai_for_risk_test()
        Allergy.objects.create(
            profile=self.profile,
            allergen="penicillin",
            severity="SEVERE",
        )
        Medication.objects.create(profile=self.profile, name="Penicillin 500 mg")

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R09", response.data["triggered_rules"])
        self.assertEqual(response.data["risk_level"], "HIGH")
        self.assertIn("Thuốc đang dùng", response.data["warnings"][0])
        self.assertNotIn("Active medication", response.data["warnings"][0])
        self.assertIn(
            "R09",
            AIInsight.objects.get(pk=response.data["id"]).triggered_rules,
        )

    def test_r09_not_trigger(self):
        self._disable_ai_for_risk_test()
        Allergy.objects.create(
            profile=self.profile,
            allergen="penicillin",
            severity="SEVERE",
        )
        Medication.objects.create(profile=self.profile, name="Metformin 500 mg")

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertNotIn("R09", response.data["triggered_rules"])

    def test_r10_trigger(self):
        self._disable_ai_for_risk_test()
        MedicalHistory.objects.create(
            profile=self.profile,
            condition="Hypertension",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="HEART_RATE",
            value=125,
            unit="bpm",
            measured_at=timezone.now(),
            source="MANUAL",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertIn("R01", response.data["triggered_rules"])
        self.assertIn("R10", response.data["triggered_rules"])
        self.assertIn("Bệnh sử đã ghi nhận (tăng huyết áp)", response.data["warnings"][-1])
        self.assertIn(
            "R10",
            AIInsight.objects.get(pk=response.data["id"]).triggered_rules,
        )

    def test_r10_not_trigger(self):
        self._disable_ai_for_risk_test()
        MedicalHistory.objects.create(
            profile=self.profile,
            condition="Hypertension",
        )
        HealthMeasurement.objects.create(
            profile=self.profile,
            measurement_type="HEART_RATE",
            value=75,
            unit="bpm",
            measured_at=timezone.now(),
            source="MANUAL",
        )

        response = self._assess_risk()

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertNotIn("R10", response.data["triggered_rules"])

    def test_chat_requires_ai_consent(self):
        AIConsentService.set_consent(
            user=self.account,
            profile=self.profile,
            granted=False,
            version="test",
        )
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})

        response = self.client.post(
            url,
            {"message": "How are my health measurements?"},
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_403_FORBIDDEN)

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Provider response",
            SimpleNamespace(name="mock-ai-provider", model_version="test"),
            False,
        ),
    )
    def test_shared_view_only_member_can_chat_with_profile_consent(self, generate):
        member = Account.objects.create_user(
            email=f"chat-member-{uuid.uuid4().hex}@example.com",
            password="SecurePassword123!",
        )
        member_profile = PersonProfile.objects.create(
            account=member,
            profile_type="SELF",
            full_name="Shared Chat Member",
        )
        household = Household.objects.create(
            name="Chat Permission Household",
            created_by=self.account,
        )
        HouseholdMember.objects.create(
            household=household,
            account=self.account,
            profile=self.profile,
            role="OWNER",
            status="ACTIVE",
        )
        membership = HouseholdMember.objects.create(
            household=household,
            account=member,
            profile=member_profile,
            role="MEMBER",
            status="ACTIVE",
        )
        ProfileShare.objects.create(
            member=membership,
            profile=self.profile,
            share_level="VIEW_ONLY",
        )
        self.client.force_authenticate(user=member)
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})

        response = self.client.post(
            url,
            {"message": "How are my health measurements?"},
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.assertEqual(response.data["profile_id"], str(self.profile.id))
        self.assertTrue(Conversation.objects.filter(account=member).exists())
        self.assertEqual(
            list(
                Message.objects.filter(
                    conversation__account=member,
                ).values_list("role", flat=True)
            ),
            ["USER", "ASSISTANT"],
        )
        generate.assert_called_once()

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Provider response",
            SimpleNamespace(name="mock-ai-provider", model_version="test"),
            False,
        ),
    )
    def test_chat_throttle_is_limited_per_account(self, generate):
        cache.clear()
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})
        payload = {"message": "How are my health measurements?"}

        with patch(
            "rest_framework.throttling.ScopedRateThrottle.THROTTLE_RATES",
            {"login": "2/min", "ai_chat": "2/min"},
        ):
            self.client.force_authenticate(user=self.account)
            first = self.client.post(url, payload, format="json")
            second = self.client.post(url, payload, format="json")
            limited = self.client.post(url, payload, format="json")

            other_account = Account.objects.create_user(
                email=f"chat-throttle-{uuid.uuid4().hex}@example.com",
                password="SecurePassword123!",
                ai_consent=True,
            )
            other_profile = PersonProfile.objects.create(
                account=other_account,
                profile_type="SELF",
                full_name="Other Chat User",
            )
            AIConsentService.set_consent(
                user=other_account,
                profile=other_profile,
                granted=True,
                version="test",
            )
            self.client.force_authenticate(user=other_account)
            other_account_response = self.client.post(
                reverse("ai-chat-session", kwargs={"profile_id": other_profile.id}),
                payload,
                format="json",
            )

        self.assertEqual(first.status_code, status.HTTP_200_OK)
        self.assertEqual(second.status_code, status.HTTP_200_OK)
        self.assertEqual(limited.status_code, status.HTTP_429_TOO_MANY_REQUESTS)
        self.assertEqual(other_account_response.status_code, status.HTTP_200_OK)

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Local guidance",
            LocalRuleProvider(),
            True,
        ),
    )
    def test_chat_fallback_does_not_persist_conversation_or_messages(
        self,
        generate,
    ):
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})

        response = self.client.post(
            url,
            {"message": "How are my health measurements?"},
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_503_SERVICE_UNAVAILABLE)
        self.assertEqual(response.data["profile_id"], str(self.profile.id))
        self.assertTrue(response.data["fallback"])
        self.assertTrue(response.data["retryable"])
        self.assertIsNone(response.data["conversation_id"])
        self.assertEqual(
            response.data["message"],
            "Trợ lý AI hiện tạm thời không khả dụng. Phản hồi dự phòng chưa được lưu; vui lòng thử lại.",
        )
        self.assertFalse(Conversation.objects.exists())
        self.assertFalse(Message.objects.exists())

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Local guidance",
            LocalRuleProvider(),
            True,
        ),
    )
    def test_chat_fallback_does_not_append_to_existing_conversation(
        self,
        generate,
    ):
        conversation = Conversation.objects.create(
            account=self.account,
            profile=self.profile,
            title="Existing conversation",
        )
        Message.objects.create(
            conversation=conversation,
            role="USER",
            content="Previous question",
        )
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})

        response = self.client.post(
            url,
            {
                "message": "How are my health measurements?",
                "conversation_id": str(conversation.id),
            },
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_503_SERVICE_UNAVAILABLE)
        self.assertEqual(response.data["profile_id"], str(self.profile.id))
        self.assertEqual(response.data["conversation_id"], str(conversation.id))
        self.assertEqual(conversation.messages.count(), 1)
        self.assertEqual(conversation.messages.get().content, "Previous question")

    def test_conversation_history_is_scoped_to_current_account_and_profile(self):
        conversation = Conversation.objects.create(
            account=self.account,
            profile=self.profile,
            title="Recent chat",
        )
        Message.objects.create(
            conversation=conversation,
            role="USER",
            content="Question",
        )
        Message.objects.create(
            conversation=conversation,
            role="ASSISTANT",
            content="Answer",
        )
        other = Account.objects.create_user(
            email=f"private-chat-{uuid.uuid4().hex}@example.com",
            password="test-password",
            ai_consent=True,
        )
        other_profile = PersonProfile.objects.create(
            account=other,
            profile_type="SELF",
            full_name="Other Chat Profile",
        )
        Conversation.objects.create(
            account=other,
            profile=other_profile,
            title="Private chat",
        )

        conversations_response = self.client.get(
            reverse("ai-conversation-list"),
            {"profile": str(self.profile.pk)},
        )
        messages_response = self.client.get(
            reverse(
                "ai-conversation-messages",
                kwargs={"conversation_id": conversation.pk},
            )
        )
        other_messages_response = self.client.get(
            reverse(
                "ai-conversation-messages",
                kwargs={"conversation_id": Conversation.objects.get(
                    account=other,
                ).pk},
            )
        )

        self.assertEqual(conversations_response.status_code, status.HTTP_200_OK)
        self.assertEqual(len(conversations_response.data), 1)
        self.assertEqual(
            conversations_response.data[0]["id"],
            str(conversation.pk),
        )
        self.assertEqual(messages_response.status_code, status.HTTP_200_OK)
        self.assertEqual(
            [item["role"] for item in messages_response.data],
            ["USER", "ASSISTANT"],
        )
        self.assertEqual(other_messages_response.status_code, status.HTTP_404_NOT_FOUND)

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Provider response",
            SimpleNamespace(name="mock-ai-provider", model_version="test"),
            False,
        ),
    )
    def test_chat_persists_only_successful_provider_response(self, generate):
        url = reverse("ai-chat-session", kwargs={"profile_id": self.profile.id})

        response = self.client.post(
            url,
            {"message": "How are my health measurements?"},
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        conversation = Conversation.objects.get(pk=response.data["conversation_id"])
        self.assertEqual(
            list(conversation.messages.values_list("role", flat=True)),
            ["USER", "ASSISTANT"],
        )

    @patch(
        "ai_services.views.generate_reply",
        return_value=(
            "Context-aware response",
            LocalRuleProvider(),
            False,
        ),
    )
    def test_chat_passes_only_recent_conversation_messages_to_provider(self, generate):
        conversation = Conversation.objects.create(
            account=self.account,
            profile=self.profile,
            title="Context test",
        )
        for index in range(10):
            Message.objects.create(
                conversation=conversation,
                role="USER" if index % 2 == 0 else "ASSISTANT",
                content=f"history-{index}",
            )

        response = self.client.post(
            reverse("ai-chat-session", kwargs={"profile_id": self.profile.id}),
            {
                "message": "Ý bạn là gì?",
                "conversation_id": str(conversation.pk),
            },
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        context = generate.call_args.kwargs["context"]
        self.assertNotIn("history-0", context)
        self.assertNotIn("history-1", context)
        for index in range(2, 10):
            self.assertIn(f"history-{index}", context)
