import re
from datetime import date, datetime, timedelta

from django.db.models import Count
from django.utils import timezone

from health_measurements.models import HealthMeasurement
from medical_records.models import Allergy, LabResult, MedicalHistory, Medication


class RiskRuleEngine:
    """Deterministic R01-R10 screening rules; never calls an AI provider."""

    HEART_RATE_LIMIT = 120
    HEART_RATE_SAMPLES = 50
    STEP_TARGET = 6_000
    CALORIE_TARGET = 300
    HIGH_SYSTOLIC = 140
    HIGH_DIASTOLIC = 90
    SLEEP_MINIMUM_HOURS = 6.0
    HIGH_TEMPERATURE_C = 37.8
    LAB_NUMBER = r"[+-]?(?:\d+(?:\.\d*)?|\.\d+)"
    LAB_REFERENCE_PATTERN = re.compile(
        rf"^\s*(<=|>=|<|>)?\s*({LAB_NUMBER})"
        rf"(?:\s*(?:-|–|—|to)\s*({LAB_NUMBER}))?(?:\s+.*)?\s*$",
        re.IGNORECASE,
    )
    LAB_RESULT_PATTERN = re.compile(rf"^\s*({LAB_NUMBER})(?:\s+.*)?\s*$")
    RISK_LEVEL_ORDER = {"LOW": 0, "MEDIUM": 1, "HIGH": 2}

    @classmethod
    def max_level(cls, current, candidate):
        """Return the higher supported risk level without lowering severity."""
        if current not in cls.RISK_LEVEL_ORDER:
            return candidate
        if candidate not in cls.RISK_LEVEL_ORDER:
            return current
        return max(
            (current, candidate),
            key=cls.RISK_LEVEL_ORDER.__getitem__,
        )

    @classmethod
    def _lab_result_is_out_of_range(cls, result, reference_range):
        result_match = cls.LAB_RESULT_PATTERN.fullmatch(result)
        reference_match = cls.LAB_REFERENCE_PATTERN.fullmatch(reference_range)
        if result_match is None or reference_match is None:
            return False

        value = float(result_match.group(1))
        operator, first_bound, second_bound = reference_match.groups()
        first_bound = float(first_bound)
        if second_bound is not None:
            if operator is not None:
                return False
            lower_bound, upper_bound = sorted((first_bound, float(second_bound)))
            return value < lower_bound or value > upper_bound
        if operator == "<":
            return value >= first_bound
        if operator == "<=":
            return value > first_bound
        if operator == ">":
            return value <= first_bound
        if operator == ">=":
            return value < first_bound
        return False

    @staticmethod
    def _is_active_medication(medication, today):
        return (
            medication.status == "ACTIVE"
            and (medication.start_date is None or medication.start_date <= today)
            and (medication.end_date is None or medication.end_date >= today)
        )

    @staticmethod
    def _allergy_matches_medication(allergen, medication_name):
        allergen = allergen.casefold().strip()
        medication_name = medication_name.casefold().strip()
        return bool(
            allergen
            and medication_name
            and re.search(rf"(?<!\w){re.escape(allergen)}(?!\w)", medication_name)
        )

    @staticmethod
    def _localized_lab_name(name):
        key = " ".join(name.casefold().split())
        return {
            "glucose": "Đường huyết",
            "blood glucose": "Đường huyết",
            "fasting glucose": "Đường huyết lúc đói",
            "blood glucose fasting": "Đường huyết lúc đói",
        }.get(key, name)

    @staticmethod
    def _localized_condition(name):
        key = " ".join(name.casefold().split())
        return {
            "hypertension": "tăng huyết áp",
            "diabetes": "đái tháo đường",
            "type 2 diabetes": "đái tháo đường típ 2",
            "asthma": "hen phế quản",
            "chronic kidney disease": "bệnh thận mạn",
            "copd": "bệnh phổi tắc nghẽn mạn tính",
        }.get(key, name)

    @staticmethod
    def _preferred_latest(recent, measurement_type):
        matching = recent.filter(measurement_type=measurement_type)
        manual = matching.filter(source="MANUAL").order_by("-measured_at").first()
        if manual is not None:
            return manual
        return matching.filter(source="WEAR_OS").order_by("-measured_at").first()

    @classmethod
    def _latest_blood_pressure(cls, recent):
        return cls._preferred_latest(recent, "BLOOD_PRESSURE")

    @classmethod
    def _latest_sleep(cls, recent):
        return cls._preferred_latest(recent, "SLEEP")

    @classmethod
    def _latest_temperature(cls, recent):
        return cls._preferred_latest(recent, "TEMPERATURE")

    def assess(
        self,
        profile,
        *,
        period_start: datetime | None = None,
        period_end: datetime | None = None,
        today: date | None = None,
    ) -> dict:
        today = today or timezone.localdate()
        period_end = period_end or timezone.now()
        period_start = period_start or (period_end - timedelta(days=7))
        if timezone.is_naive(period_start):
            period_start = timezone.make_aware(period_start, timezone.get_current_timezone())
        if timezone.is_naive(period_end):
            period_end = timezone.make_aware(period_end, timezone.get_current_timezone())

        # Manual entries lead the screening. Wear OS supplements heart-rate
        # samples or acts as a fallback for daily totals.
        recent = HealthMeasurement.objects.filter(
            profile=profile,
            measured_at__gte=period_start,
            measured_at__lte=period_end,
            source__in=("MANUAL", "WEAR_OS"),
        )
        lab_results = list(
            LabResult.objects.filter(
                profile=profile,
                tested_at__gte=period_start,
                tested_at__lte=period_end,
            ).order_by("-tested_at")
        )
        allergies = list(
            Allergy.objects.filter(profile=profile, is_active=True).order_by("created_at")
        )
        medications = [
            medication
            for medication in Medication.objects.filter(profile=profile).order_by(
                "created_at"
            )
            if self._is_active_medication(medication, today)
        ]
        medical_histories = list(
            MedicalHistory.objects.filter(profile=profile).order_by("created_at")
        )
        measurement_counts = {
            row["measurement_type"]: row["count"]
            for row in recent.values("measurement_type").annotate(count=Count("id"))
        }
        measurement_count = sum(measurement_counts.values())
        analysis_metadata = {
            "period_start": period_start,
            "period_end": period_end,
            "window_days": round(
                (period_end - period_start).total_seconds() / 86400, 2
            ),
            "measurement_count": measurement_count,
            "measurement_counts": measurement_counts,
            "latest_measurements": {},
            "context_counts": {
                "lab_results": len(lab_results),
                "allergies": len(allergies),
                "active_medications": len(medications),
                "medical_histories": len(medical_histories),
            },
            "data_availability": {
                "heart_rate": measurement_counts.get("HEART_RATE", 0) > 0,
                "blood_pressure": measurement_counts.get("BLOOD_PRESSURE", 0) > 0,
                "sleep": measurement_counts.get("SLEEP", 0) > 0,
                "temperature": measurement_counts.get("TEMPERATURE", 0) > 0,
                "lab_results": bool(lab_results),
                "allergies": bool(allergies),
                "medications": bool(medications),
                "medical_history": bool(medical_histories),
            },
        }
        heart_rate_query = recent.filter(measurement_type="HEART_RATE")
        manual_heart_rates = list(
            heart_rate_query.filter(source="MANUAL")
            .order_by("-measured_at")[: self.HEART_RATE_SAMPLES]
        )
        wearable_limit = self.HEART_RATE_SAMPLES - len(manual_heart_rates)
        wearable_heart_rates = (
            list(
                heart_rate_query.filter(source="WEAR_OS")
                .order_by("-measured_at")[:wearable_limit]
            )
            if wearable_limit > 0
            else []
        )
        heart_rates = sorted(
            [*manual_heart_rates, *wearable_heart_rates],
            key=lambda measurement: measurement.measured_at,
            reverse=True,
        )

        # Use one daily cumulative snapshot (never sum days), preferring the
        # latest manual value and falling back to Wear OS when it is absent.
        def latest_daily_value(measurement_type):
            manual = recent.filter(
                measurement_type=measurement_type,
                source="MANUAL",
            ).order_by("-measured_at").first()
            if manual is not None:
                return manual
            return recent.filter(
                measurement_type=measurement_type,
                source="WEAR_OS",
            ).order_by("-measured_at").first()

        steps = latest_daily_value("STEPS")
        calories = latest_daily_value("CALORIES")
        blood_pressure = self._latest_blood_pressure(recent)
        sleep = self._latest_sleep(recent)
        temperature = self._latest_temperature(recent)

        # Explain the same effective samples the rules evaluate. For types
        # without a preference rule, report the newest sample in the window.
        selected_for_rules = {}
        for measurement in recent.order_by("-measured_at"):
            selected_for_rules.setdefault(measurement.measurement_type, measurement)
        for measurement in (steps, calories, blood_pressure, sleep, temperature):
            if measurement is not None:
                selected_for_rules[measurement.measurement_type] = measurement
        if heart_rates:
            selected_for_rules["HEART_RATE"] = heart_rates[0]
        analysis_metadata["latest_measurements"] = {
            measurement_type: {
                "measured_at": measurement.measured_at.isoformat(),
                "value": float(measurement.value),
                "value_secondary": (
                    float(measurement.value_secondary)
                    if measurement.value_secondary is not None
                    else None
                ),
                "unit": measurement.unit,
                "source": measurement.source,
            }
            for measurement_type, measurement in selected_for_rules.items()
        }

        applicable = bool(heart_rates or steps or calories or blood_pressure or sleep or temperature)
        analyzed_count = len(heart_rates) + int(steps is not None) + int(
            calories is not None
        ) + int(blood_pressure is not None) + int(sleep is not None) + int(temperature is not None)
        analyzed_count += (
            len(lab_results)
            + len(allergies)
            + len(medications)
            + len(medical_histories)
        )
        if not (
            applicable
            or lab_results
            or allergies
            or medications
            or medical_histories
        ):
            return {
                "risk_level": "UNKNOWN",
                "analyzed_count": analyzed_count,
                "analysis_metadata": analysis_metadata,
                "triggered_rules": [],
                "warnings": ["Chưa đủ dữ liệu để đánh giá các chỉ số sức khỏe trong khoảng đã chọn."],
                "summary": "Chưa đủ dữ liệu để tạo nhận định nguy cơ.",
                "recommendation": "Nhập một chỉ số nhịp tim hoặc tổng bước chân/calo trong 7 ngày gần đây để bắt đầu sàng lọc.",
                "recommendations": [
                    "Có thể nhập thủ công một lần đo nhịp tim; không cần thiết bị đeo.",
                    "Có thể nhập tổng bước chân hoặc calo trong một ngày để sàng lọc.",
                ],
            }

        level = "LOW"
        triggered_rules = []
        warnings = []
        if heart_rates:
            values = [float(row.value) for row in reversed(heart_rates)]
            elevated = [value > self.HEART_RATE_LIMIT for value in values]
            if any(elevated):
                triggered_rules.append("R01")
                warnings.append("R01: Nhịp tim có lần đo vượt 120 bpm; cần theo dõi và đo lại.")
                level = self.max_level(level, "MEDIUM")
            if any(
                elevated[index - 2]
                and elevated[index - 1]
                and elevated[index]
                for index in range(2, len(elevated))
            ):
                triggered_rules.append("R02")
                warnings.append("R02: Có ít nhất 3 lần đo nhịp tim liên tiếp vượt 120 bpm.")
                level = self.max_level(level, "HIGH")

        if steps is not None and float(steps.value) < self.STEP_TARGET:
            triggered_rules.append("R03")
            warnings.append(
                f"R03: Tổng số bước trong ngày là {float(steps.value):.0f} bước, thấp hơn mục tiêu 6.000 bước."
            )
        if calories is not None and float(calories.value) < self.CALORIE_TARGET:
            triggered_rules.append("R04")
            warnings.append(
                f"R04: Năng lượng tiêu hao trong ngày là {float(calories.value):.0f} kcal, thấp hơn mục tiêu 300 kcal."
            )

        if blood_pressure is not None and (
            float(blood_pressure.value) >= self.HIGH_SYSTOLIC
            or (
                blood_pressure.value_secondary is not None
                and float(blood_pressure.value_secondary) >= self.HIGH_DIASTOLIC
            )
        ):
            triggered_rules.append("R05")
            diastolic = (
                f"{float(blood_pressure.value_secondary):.0f}"
                if blood_pressure.value_secondary is not None
                else "n/a"
            )
            warnings.append(
                f"R05: Huyết áp ghi nhận {float(blood_pressure.value):.0f}/"
                f"{diastolic} mmHg, cao hơn mốc theo dõi."
            )
            level = self.max_level(level, "MEDIUM")

        if sleep is not None and float(sleep.value) < self.SLEEP_MINIMUM_HOURS:
            triggered_rules.append("R06")
            warnings.append(f"R06: Thời lượng giấc ngủ ghi nhận {float(sleep.value):.2f} giờ, thấp hơn mức theo dõi 6 giờ.")

        if temperature is not None and float(temperature.value) >= self.HIGH_TEMPERATURE_C:
            triggered_rules.append("R07")
            warnings.append(f"R07: Thân nhiệt ghi nhận {float(temperature.value):.1f} °C, đạt mốc cần theo dõi.")
            level = self.max_level(level, "MEDIUM")

        abnormal_labs = [
            lab_result
            for lab_result in lab_results
            if self._lab_result_is_out_of_range(
                lab_result.result,
                lab_result.reference_range,
            )
        ]
        if abnormal_labs:
            triggered_rules.append("R08")
            for lab_result in abnormal_labs:
                measured = f"{lab_result.result} {lab_result.unit}".strip()
                test_name = self._localized_lab_name(lab_result.test_name)
                warnings.append(
                    f"R08: Kết quả xét nghiệm {test_name} ({measured}) nằm ngoài "
                    f"khoảng tham chiếu {lab_result.reference_range}."
                )
            level = self.max_level(level, "MEDIUM")

        allergy_exposures = [
            (allergy, medication)
            for allergy in allergies
            for medication in medications
            if self._allergy_matches_medication(
                allergy.allergen,
                medication.name,
            )
        ]
        if allergy_exposures:
            triggered_rules.append("R09")
            for allergy, medication in allergy_exposures:
                warnings.append(
                    f"R09: Thuốc đang dùng ({medication.name}) trùng với dị ứng đã ghi nhận "
                    f"({allergy.allergen})."
                )
                if allergy.severity == "SEVERE":
                    level = self.max_level(level, "HIGH")
                else:
                    level = self.max_level(level, "MEDIUM")

        if medical_histories and triggered_rules:
            triggered_rules.append("R10")
            conditions = ", ".join(
                sorted({self._localized_condition(history.condition) for history in medical_histories})
            )
            warnings.append(
                f"R10: Bệnh sử đã ghi nhận ({conditions}) đi kèm một hoặc nhiều dấu hiệu "
                "cần theo dõi."
            )
            level = self.max_level(level, "MEDIUM")

        if not warnings:
            warnings.append("Không có cảnh báo nào được kích hoạt trong dữ liệu đã chọn.")
        recommendation = {
            "HIGH": "Có chỉ số cần được theo dõi. Hãy đo lại đúng hướng dẫn và liên hệ nhân viên y tế nếu bất thường kéo dài hoặc có triệu chứng.",
            "MEDIUM": "Theo dõi các chỉ số hoặc dấu hiệu được cảnh báo; liên hệ nhân viên y tế nếu bất thường kéo dài, lặp lại hoặc có triệu chứng.",
            "LOW": "Chưa phát hiện cảnh báo theo các quy tắc thử nghiệm đang bật. Kết quả chỉ mang tính tham khảo, không thay thế chẩn đoán y tế.",
        }[level]
        return {
            "risk_level": level,
            "analyzed_count": analyzed_count,
            "analysis_metadata": analysis_metadata,
            "triggered_rules": triggered_rules,
            "warnings": warnings,
            "summary": " ".join(warnings),
            "recommendation": recommendation,
            "recommendations": [recommendation],
        }
