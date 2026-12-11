from rest_framework import serializers

from .models import HealthMeasurement


class HealthMeasurementFieldsSerializer(serializers.ModelSerializer):
    """Input contract and broad sanity bounds for one measurement."""

    source = serializers.ChoiceField(
        choices=HealthMeasurement.SOURCE_CHOICES,
        required=False,
        default="MANUAL",
    )
    device = serializers.PrimaryKeyRelatedField(read_only=True)

    VALUE_RANGES = {
        # Broad input sanity bounds; these are not diagnostic/clinical thresholds.
        "HEART_RATE": (30, 220),
        "BMI": (5, 100),
        "STEPS": (0, 200_000),
        "CALORIES": (0, 10_000),
        "WEIGHT": (1, 500),
        "HEIGHT": (30, 300),
        "TEMPERATURE": (25, 45),
        "SLEEP": (0, 24),
    }
    GLUCOSE_RANGES = {
        "mg/dl": (20, 600),
        "mmol/l": (1.1, 33.3),
    }

    class Meta:
        model = HealthMeasurement
        fields = [
            "measurement_type",
            "value",
            "value_secondary",
            "unit",
            "note",
            "measured_at",
            "start_time",
            "end_time",
            "source",
            "device",
            "idempotency_key",
        ]
        extra_kwargs = {
            "device": {"required": False, "allow_null": True},
            "idempotency_key": {"required": False, "allow_null": True},
            "value_secondary": {"required": False, "allow_null": True},
            "start_time": {"required": False, "allow_null": True},
            "end_time": {"required": False, "allow_null": True},
        }

    def validate(self, attrs):
        errors = {}
        if self.initial_data.get("device") not in (None, ""):
            errors["device"] = "Thiết bị được hệ thống gán tự động."
        if errors:
            raise serializers.ValidationError(errors)

        measurement_type = attrs.get(
            "measurement_type",
            getattr(self.instance, "measurement_type", None),
        )
        value = attrs.get("value", getattr(self.instance, "value", None))
        secondary = attrs.get(
            "value_secondary",
            getattr(self.instance, "value_secondary", None),
        )
        unit = attrs.get("unit", getattr(self.instance, "unit", ""))
        start_time = attrs.get(
            "start_time",
            getattr(self.instance, "start_time", None),
        )
        end_time = attrs.get(
            "end_time",
            getattr(self.instance, "end_time", None),
        )
        if measurement_type is None or value is None:
            return attrs
        errors = {}

        if measurement_type == "BLOOD_PRESSURE":
            if secondary is None:
                errors["value_secondary"] = "Vui lòng nhập chỉ số huyết áp tâm trương."
            else:
                if not 40 <= value <= 250:
                    errors["value"] = "Huyết áp tâm thu phải trong khoảng 40 đến 250 mmHg."
                if not 40 <= secondary <= 250:
                    errors["value_secondary"] = "Huyết áp tâm trương phải trong khoảng 40 đến 250 mmHg."
                if value <= secondary:
                    errors["value"] = "Huyết áp tâm thu phải cao hơn huyết áp tâm trương."
        else:
            if secondary is not None:
                errors["value_secondary"] = "Chỉ số phụ chỉ áp dụng cho huyết áp."

            value_range = self.VALUE_RANGES.get(measurement_type)
            if measurement_type == "BLOOD_GLUCOSE":
                unit_key = str(unit).strip().lower()
                value_range = self.GLUCOSE_RANGES.get(unit_key)
                if value_range is None:
                    errors["unit"] = "Đường huyết chỉ hỗ trợ đơn vị mg/dL hoặc mmol/L."

            if value_range is not None and not value_range[0] <= value <= value_range[1]:
                errors["value"] = (
                    f"Giá trị {measurement_type} phải trong khoảng "
                    f"{value_range[0]} đến {value_range[1]}."
                )

            if measurement_type == "STEPS":
                if value != value.to_integral_value():
                    errors["value"] = f"Giá trị {measurement_type} phải là số nguyên."
            if measurement_type in {"STEPS", "CALORIES"}:
                if start_time is None or end_time is None:
                    errors["start_time"] = (
                        "Vui lòng nhập thời điểm bắt đầu và kết thúc cho chỉ số tích lũy."
                    )
                elif end_time <= start_time:
                    errors["end_time"] = "Thời điểm kết thúc phải sau thời điểm bắt đầu."

        if errors:
            raise serializers.ValidationError(errors)
        return attrs


class HealthMeasurementSerializer(HealthMeasurementFieldsSerializer):
    profile_id = serializers.UUIDField(required=False, write_only=True)

    class Meta(HealthMeasurementFieldsSerializer.Meta):
        fields = [*HealthMeasurementFieldsSerializer.Meta.fields, "profile_id"]

    def create(self, validated_data):
        validated_data.pop("profile_id", None)
        return super().create(validated_data)

    def validate(self, attrs):
        if self.instance is not None and "profile_id" in self.initial_data:
            raise serializers.ValidationError(
                {"profile_id": "Không thể chuyển chỉ số sang hồ sơ khác."}
            )
        if self.initial_data.get("source") not in (None, "MANUAL"):
            raise serializers.ValidationError(
                {"source": "Nguồn dữ liệu chỉ số được hệ thống gán tự động."}
            )
        return super().validate(attrs)


class HealthMeasurementBatchSerializer(serializers.Serializer):
    profile_id = serializers.UUIDField(required=False, write_only=True)
    records = serializers.ListField(
        child=serializers.JSONField(allow_null=True),
        allow_empty=False,
        min_length=1,
        max_length=100,
        required=False,
    )
    measurements = serializers.ListField(
        child=serializers.JSONField(allow_null=True),
        allow_empty=False,
        min_length=1,
        max_length=100,
        required=False,
        write_only=True,
    )

    def validate(self, attrs):
        if ("records" in attrs) == ("measurements" in attrs):
            raise serializers.ValidationError(
                {"records": "Chỉ gửi một trong hai trường records hoặc measurements."}
            )
        attrs["records"] = attrs.pop("measurements", attrs.get("records"))
        return attrs
