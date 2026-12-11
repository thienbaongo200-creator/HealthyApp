import re
import json
import unicodedata
from datetime import datetime, timedelta
from decimal import Decimal, InvalidOperation
from zoneinfo import ZoneInfo


_INTENT_TERMS = {
    "EMERGENCY": (
        "cap cuu", "dau nguc", "kho tho", "ngat", "dot quy",
        "khong tho duoc", "mat y thuc", "chest pain", "stroke",
    ),
    "SCREENING_REVIEW": (
        "ket qua xet nghiem", "xet nghiem", "lab result", "laboratory result",
        "di ung", "allergy", "allergies", "benh nen", "tien su benh",
        "medical history", "r08", "r09", "r10", "r08-r10", "r08 den r10",
        "r08 to r10", "canh bao r08", "canh bao r09", "canh bao r10",
        "tuong tac thuoc",
    ),
    "MEDICATION": (
        "thuoc", "don thuoc", "lieu dung", "uong thuoc", "medication", "medicine",
    ),
    "BLOOD_PRESSURE": ("huyet ap", "blood pressure", "tam thu", "tam truong"),
    "HEART_RATE": ("nhip tim", "tim dap", "mach", "heart rate"),
    "BLOOD_GLUCOSE": ("duong huyet", "glucose", "blood glucose"),
    "TEMPERATURE": (
        "than nhiet", "nhiet do", "do c", "sot", "temperature", "fever",
    ),
    "WEIGHT": ("can nang", "weight"),
    "HEIGHT": ("chieu cao", "height"),
    "SLEEP": ("giac ngu", "ngu", "mat ngu", "sleep"),
    "STEP_COUNT": ("buoc chan", "so buoc", "di bo", "steps", "step count"),
    "CALORIES": ("calo", "kcal", "calories", "nang luong tieu thu"),
    "BMI": ("bmi", "chi so co the"),
    "TREND": (
        "tot hon", "cai thien", "tuan nay so voi", "tuan truoc",
        "thang nay", "thang truoc", "xu huong", "tang hay giam",
        "so sanh thang", "so voi thang",
    ),
    "GENERAL_HEALTH": (
        "suc khoe", "tinh trang", "dang lo", "tong quan", "cai thien",
        "tuan nay", "tuan truoc", "co tot hon", "chi so nao", "health",
        "co nguy co", "dang chu y", "bat thuong", "concerning",
    ),
}

_METRIC_KEYS = {
    "HEART_RATE": ("HEART_RATE:",),
    "BLOOD_PRESSURE": ("BLOOD_PRESSURE:", "Huyết áp:"),
    "SLEEP": ("SLEEP:",),
    "STEP_COUNT": ("STEPS:",),
    "CALORIES": ("CALORIES:",),
    "BMI": ("BMI:",),
    "TEMPERATURE": ("TEMPERATURE:",),
}

_DISCLAIMER = (
    "Thông tin chỉ mang tính tham khảo, không thay thế chẩn đoán hoặc tư vấn "
    "của nhân viên y tế."
)
_OUT_OF_SCOPE = "Tôi chỉ hỗ trợ phân tích dữ liệu sức khỏe trong hệ thống HealthyApp."
_DISPLAY_TIMEZONE = ZoneInfo("Asia/Ho_Chi_Minh")
_MEASUREMENT_INTENTS = {
    "BLOOD_PRESSURE": ("BLOOD_PRESSURE", "Huyết áp", "huyết áp", "mmHg"),
    "HEART_RATE": ("HEART_RATE", "Nhịp tim", "nhịp tim", "bpm"),
    "BLOOD_GLUCOSE": ("BLOOD_GLUCOSE", "Đường huyết", "đường huyết", "mg/dL"),
    "BMI": ("BMI", "BMI", "BMI", "kg/m²"),
    "STEP_COUNT": ("STEPS", "Số bước chân", "số bước chân", "bước"),
    "CALORIES": ("CALORIES", "Năng lượng tiêu hao", "năng lượng tiêu hao", "kcal"),
    "WEIGHT": ("WEIGHT", "Cân nặng", "cân nặng", "kg"),
    "HEIGHT": ("HEIGHT", "Chiều cao", "chiều cao", "cm"),
    "TEMPERATURE": ("TEMPERATURE", "Thân nhiệt", "thân nhiệt", "°C"),
    "SLEEP": ("SLEEP", "Giấc ngủ", "giấc ngủ", "giờ"),
}


def _measurement_records(lines):
    records = []
    for line in lines:
        if not line.startswith("HEALTH_MEASUREMENT_JSON:"):
            continue
        try:
            record = json.loads(line.partition(":")[2])
            record["measured_at"] = datetime.fromisoformat(record["measured_at"])
            if record["measured_at"].tzinfo is None:
                record["measured_at"] = record["measured_at"].replace(
                    tzinfo=_DISPLAY_TIMEZONE
                )
            else:
                record["measured_at"] = record["measured_at"].astimezone(
                    _DISPLAY_TIMEZONE
                )
            records.append(record)
        except (KeyError, TypeError, ValueError, json.JSONDecodeError):
            continue
    return records


def _format_record_value(record, intent):
    value = record.get("value")
    try:
        number = Decimal(str(value))
        value_text = format(number.normalize(), "f")
        if "." in value_text:
            value_text = value_text.rstrip("0").rstrip(".")
        value_text = value_text.replace(".", ",")
    except (InvalidOperation, ValueError):
        value_text = str(value)

    kind, _, _, fallback_unit = _MEASUREMENT_INTENTS[intent]
    unit = record.get("unit") or fallback_unit
    if kind == "SLEEP":
        try:
            total_minutes = round(float(value) * 60)
            hours, minutes = divmod(total_minutes, 60)
            return f"{hours} giờ {minutes} phút"
        except (TypeError, ValueError):
            pass
    if kind == "TEMPERATURE":
        unit = "°C"
    elif kind == "BLOOD_PRESSURE":
        unit = "mmHg"
        secondary = record.get("value_secondary")
        if secondary is not None:
            try:
                secondary_text = format(Decimal(str(secondary)).normalize(), "f")
                if "." in secondary_text:
                    secondary_text = secondary_text.rstrip("0").rstrip(".")
                secondary_text = secondary_text.replace(".", ",")
            except (InvalidOperation, ValueError):
                secondary_text = str(secondary)
            value_text = f"{value_text}/{secondary_text}"
    return f"{value_text} {unit}".strip()


def _metric_period_answer(lines, intent, message):
    if not any(line == "MEASUREMENT_RECORDS_V1:" for line in lines):
        return None
    metric_type, label, missing_label, unit = _MEASUREMENT_INTENTS[intent]
    records = [
        record
        for record in _measurement_records(lines)
        if record.get("measurement_type") == metric_type
    ]
    records.sort(key=lambda record: record["measured_at"], reverse=True)

    reference_line = next(
        (line.partition(":")[2].strip() for line in lines
         if line.startswith("CURRENT_DATETIME_VN:")),
        None,
    )
    try:
        now = datetime.fromisoformat(reference_line)
        if now.tzinfo is None:
            now = now.replace(tzinfo=_DISPLAY_TIMEZONE)
        else:
            now = now.astimezone(_DISPLAY_TIMEZONE)
    except (TypeError, ValueError):
        now = datetime.now(_DISPLAY_TIMEZONE)

    normalized = _normalize(message)
    today = now.date()
    average_requested = _contains_any_term(normalized, ("trung binh", "average", "mean"))
    if _contains_any_term(normalized, ("hom nay", "today")):
        period_name = "Hôm nay"
        target_dates = {today}
        time_only = True
    elif _contains_any_term(normalized, ("hom qua", "yesterday")):
        period_name = "Hôm qua"
        target_dates = {today - timedelta(days=1)}
        time_only = True
    elif _contains_any_term(normalized, ("tuan nay", "this week")):
        period_name = "Tuần này"
        week_start = today - timedelta(days=today.weekday())
        target_dates = {
            week_start + timedelta(days=offset)
            for offset in range((today - week_start).days + 1)
        }
        time_only = False
    elif _contains_any_term(
        normalized,
        ("7 ngay gan nhat", "tuan qua", "last 7 days", "past 7 days", "past week"),
    ):
        period_name = "7 ngày gần nhất"
        week_start = today - timedelta(days=6)
        target_dates = {
            week_start + timedelta(days=offset)
            for offset in range(7)
        }
        time_only = False
    else:
        period_name = None
        target_dates = set()
        time_only = False

    if average_requested and not period_name:
        cutoff = now - timedelta(days=7)
        window = [r for r in records if r["measured_at"] >= cutoff]
        if window:
            values = [Decimal(str(r.get("value"))) for r in window]
            average = sum(values) / len(values)
            average_text = format(average.normalize(), "f")
            if "." in average_text:
                average_text = average_text.rstrip("0").rstrip(".")
            average_text = average_text.replace(".", ",")
            if intent == "SLEEP":
                total_minutes = round(float(average) * 60)
                average_text = f"{total_minutes // 60} giờ {total_minutes % 60} phút"
                unit = ""
            else:
                unit = _MEASUREMENT_INTENTS[intent][3]
            return f"{label} trung bình 7 ngày gần nhất: {average_text} {unit} ({len(window)} lần đo).".replace("  ", " ")

    selected = (
        next((record for record in records if record["measured_at"].date() in target_dates), None)
        if period_name
        else (records[0] if records else None)
    )
    if selected is not None:
        value = _format_record_value(selected, intent)
        measured_at = selected["measured_at"]
        if time_only:
            when = f"lúc {measured_at:%H:%M}"
        else:
            when = f"lúc {measured_at:%d/%m/%Y %H:%M}"
        if period_name:
            selected_count = sum(record["measured_at"].date() in target_dates for record in records)
            if period_name == "Hôm nay" and selected_count > 1:
                return f"{label} hôm nay: {value} lúc {measured_at:%H:%M} ({selected_count} lần đo)."
            return f"{label} {period_name.lower()}: {value} {when}."
        return f"{label} gần nhất: {value} {when}."

    if period_name:
        answer = f"{period_name} chưa ghi nhận {missing_label}."
        if records:
            latest = records[0]
            answer += (
                f" Lần đo gần nhất: {_format_record_value(latest, intent)} "
                f"lúc {latest['measured_at']:%d/%m/%Y %H:%M}."
            )
        else:
            answer = f"Chưa có dữ liệu {missing_label} nào được ghi nhận."
        return answer
    if records:
        latest = records[0]
        return (
            f"{label} gần nhất: {_format_record_value(latest, intent)} "
            f"lúc {latest['measured_at']:%d/%m/%Y %H:%M}."
        )
    return f"Chưa có dữ liệu {missing_label} trong 90 ngày gần nhất."


def _localized_measurement_summary(lines):
    records = _measurement_records(lines)
    if not records:
        return "Chưa có dữ liệu đo trong 90 ngày gần đây."
    latest_by_type = {}
    for record in records:
        kind = record.get("measurement_type")
        if kind not in latest_by_type or (
            record["measured_at"] > latest_by_type[kind]["measured_at"]
        ):
            latest_by_type[kind] = record

    details = []
    missing = []
    now_line = next((line.partition(":")[2].strip() for line in lines if line.startswith("CURRENT_DATETIME_VN:")), None)
    try:
        now = datetime.fromisoformat(now_line)
        if now.tzinfo is None:
            now = now.replace(tzinfo=_DISPLAY_TIMEZONE)
        else:
            now = now.astimezone(_DISPLAY_TIMEZONE)
    except (TypeError, ValueError):
        now = datetime.now(_DISPLAY_TIMEZONE)
    week_start = now - timedelta(days=7)
    for intent, (kind, label, _missing, unit) in _MEASUREMENT_INTENTS.items():
        record = latest_by_type.get(kind)
        if record is None:
            missing.append(label.lower())
            continue
        latest = _format_record_value(record, intent)
        suffix = f"gần nhất {latest} ({record['measured_at']:%d/%m %H:%M})"
        weekly = [r for r in records if r.get("measurement_type") == kind and r["measured_at"] >= week_start]
        if weekly and kind not in {"BLOOD_PRESSURE", "SLEEP"}:
            try:
                average = sum(Decimal(str(r["value"])) for r in weekly) / len(weekly)
                avg_text = format(average.normalize(), "f").replace(".", ",")
                suffix += f"; trung bình 7 ngày {avg_text} {unit}".rstrip()
            except (KeyError, InvalidOperation, TypeError):
                pass
        details.append(f"• {label}: {suffix}")
    if missing:
        details.append("Chưa có dữ liệu: " + ", ".join(missing))
    return "\n".join(details) or "Chưa có dữ liệu đo trong 90 ngày gần đây."


def _normalize(text):
    normalized = unicodedata.normalize("NFD", text.casefold())
    return "".join(char for char in normalized if unicodedata.category(char) != "Mn").replace("đ", "d")


def _contains_term(text, term):
    return re.search(rf"(?<!\w){re.escape(term)}(?!\w)", text) is not None


def _contains_any_term(text, terms):
    return any(_contains_term(text, term) for term in terms)


def detect_intent(message):
    """Return one of the local health-chat intent labels."""
    if re.search(r"\d+(?:[.,]\d+)?\s*°?\s*c\b", message, re.IGNORECASE):
        return "TEMPERATURE"
    text = _normalize(message)
    for intent, terms in _INTENT_TERMS.items():
        if any(_contains_term(text, term) for term in terms):
            return intent
    return "UNKNOWN"


def _conversation_lines(context):
    marker = "LỊCH SỬ HỘI THOẠI GẦN ĐÂY (cũ đến mới):"
    if marker not in context:
        return []
    return [
        line for line in context.split(marker, 1)[1].splitlines()
        if line.startswith(("USER: ", "ASSISTANT: "))
    ]


def _context_lines(context):
    marker = "LỊCH SỬ HỘI THOẠI GẦN ĐÂY (cũ đến mới):"
    return context.split(marker, 1)[0].splitlines()


def _metric_line(lines, intent):
    prefixes = _METRIC_KEYS.get(intent, ())
    return next(
        (line for line in lines if line.startswith(prefixes)),
        None,
    ) if prefixes else None


def _metric_details(lines, intent):
    aliases = {
        "HEART_RATE": ("heart_rate", "nhip tim"),
        "BLOOD_PRESSURE": ("blood_pressure", "huyet ap"),
        "SLEEP": ("sleep", "giac ngu"),
        "STEP_COUNT": ("steps", "buoc"),
        "CALORIES": ("calories", "calo", "kcal"),
        "BMI": ("bmi",),
    }.get(intent, ())
    if not aliases:
        return []
    detail_sections = (
        ("XU HƯỚNG", "xu huong"),
        ("ĐIỂM CẦN THEO DÕI", "diem can theo doi"),
    )
    details = []
    for heading, _ in detail_sections:
        for line in LocalRuleProvider._section(lines, heading).splitlines():
            normalized = _normalize(line)
            if any(_contains_term(normalized, alias) for alias in aliases):
                details.append(line)
    return details


def _follow_up_intent(message, history):
    text = _normalize(message)
    follow_up_kind = None
    if any(_contains_term(text, term) for term in ("neu tiep tuc", "se the nao", "tuong lai", "co tien trien")):
        follow_up_kind = "PROJECTION"
    elif any(_contains_term(text, term) for term in ("nguy hiem", "co sao khong", "co dang lo")):
        follow_up_kind = "DANGER"
    elif any(_contains_term(text, term) for term in ("nen lam gi", "lam gi tiep", "toi nen lam", "nen di kham")):
        follow_up_kind = "ACTION"
    elif any(_contains_term(text, term) for term in ("tai sao", "vi sao", "nguyen nhan")):
        follow_up_kind = "WHY"
    elif any(_contains_term(text, term) for term in (
        "y ban", "noi ro", "giai thich", "con no", "chi so do",
        "ket qua do", "vay thi sao", "what do you mean", "explain",
    )):
        follow_up_kind = "CLARIFY"
    if follow_up_kind is None:
        return None

    prior_intent = None
    for line in reversed(history):
        if not line.startswith("USER: "):
            continue
        prior_message = line[6:]
        intent = detect_intent(prior_message)
        if intent != "UNKNOWN":
            prior_intent = intent
            break
        if _follow_up_intent_kind(prior_message) is not None:
            continue
    if prior_intent is None:
        current_intent = detect_intent(message)
        if current_intent in {
            *_MEASUREMENT_INTENTS.keys(), "GENERAL_HEALTH", "TREND",
        }:
            prior_intent = current_intent
    return (follow_up_kind, prior_intent) if prior_intent else None


def _follow_up_intent_kind(message):
    text = _normalize(message)
    if any(_contains_term(text, term) for term in ("nguy hiem", "co sao khong", "co dang lo")):
        return "DANGER"
    if any(_contains_term(text, term) for term in ("nen lam gi", "lam gi tiep", "toi nen lam", "nen di kham")):
        return "ACTION"
    if any(_contains_term(text, term) for term in ("tai sao", "vi sao", "nguyen nhan")):
        return "WHY"
    if any(_contains_term(text, term) for term in ("neu tiep tuc", "se the nao", "tuong lai", "co tien trien")):
        return "PROJECTION"
    if any(_contains_term(text, term) for term in (
        "y ban", "noi ro", "giai thich", "con no", "chi so do",
        "ket qua do", "vay thi sao", "what do you mean", "explain",
    )):
        return "CLARIFY"
    return None


class LocalRuleProvider:
    name = "local"
    model_version = "rules-v2"

    def generate_reply(self, *, message: str, context: str) -> str:
        normalized_message = _normalize(message)
        if any(_contains_term(normalized_message, term) for term in (
            "tu tao du lieu", "bia du lieu", "tao so do gia", "fake health data",
        )):
            return (
                "Tôi không thể tự tạo hoặc bịa dữ liệu sức khỏe. "
                "Chỉ số cần được ghi nhận từ phép đo thực tế."
            )

        intent = detect_intent(message)
        history = _conversation_lines(context)
        lines = _context_lines(context)
        if intent == "EMERGENCY":
            answer = (
                "Nếu bạn hoặc người bên cạnh đang đau ngực dữ dội, khó thở, ngất "
                "hoặc có dấu hiệu đột quỵ, hãy gọi cấp cứu địa phương hoặc đến cơ sở "
                "cấp cứu ngay; đừng chờ ứng dụng đánh giá."
            )
            return f"{answer}\n\n{_DISCLAIMER}"

        if intent == "SCREENING_REVIEW":
            return (
                "Để xem kết quả sàng lọc xét nghiệm, dị ứng, bệnh nền và các cảnh báo "
                "R08–R10, hãy mở tab Đánh giá nguy cơ của hồ sơ đang chọn. Đối chiếu "
                "kỳ phân tích và dữ liệu được hiển thị tại tab đó; kết quả chỉ mang "
                "tính sàng lọc, không phải chẩn đoán."
                f"\n\n{_DISCLAIMER}"
            )

        dependent_reference = any(_contains_term(normalized_message, term) for term in (
            "con toi", "cua con", "ho so con", "me toi", "bo toi",
            "nguoi than", "vo toi", "chong toi",
        ))
        profile_type = next(
            (line.partition(":")[2].strip() for line in lines if line.startswith("PROFILE_TYPE:")),
            None,
        )
        if dependent_reference and profile_type == "SELF":
            return (
                "Phân tích hiện chỉ dùng hồ sơ SELF đang được chọn. "
                "Hãy chọn đúng hồ sơ người thân trước khi hỏi để tránh nhầm dữ liệu.\n\n"
                f"{_DISCLAIMER}"
            )

        if any(_contains_term(normalized_message, term) for term in (
            "co nen di kham", "co can di kham", "nen gap bac si",
            "should i see a doctor", "should i see a clinician",
        )):
            alerts = self._section(lines, "ĐIỂM CẦN THEO DÕI")
            recommendations = self._section(lines, "KHUYẾN NGHỊ")
            answer = (
                "Tôi không thể quyết định thay nhân viên y tế. "
                f"Điểm cần theo dõi trong dữ liệu: {alerts or 'chưa đủ dữ liệu để nhận xét'} "
                f"Khuyến nghị hiện có: {recommendations or 'ghi nhận thêm dữ liệu và trao đổi với nhân viên y tế nếu bạn lo ngại.'}"
            )
            return f"{answer}\n\n{_DISCLAIMER}"

        follow_up = _follow_up_intent(message, history)
        if follow_up:
            follow_up_kind, previous_intent = follow_up
            metric = (
                _metric_period_answer(lines, previous_intent, message)
                if previous_intent in _MEASUREMENT_INTENTS
                else None
            ) or _metric_line(lines, previous_intent)
            alerts = self._section(lines, "ĐIỂM CẦN THEO DÕI")
            recommendations = self._section(lines, "KHUYẾN NGHỊ")
            trends = self._section(lines, "XU HƯỚNG")
            previous = next(
                (line[11:] for line in reversed(history) if line.startswith("ASSISTANT: ")),
                None,
            )
            if follow_up_kind == "PROJECTION":
                answer = (
                    "Tôi không thể dự đoán tương lai. Dữ liệu hiện có cho thấy:\n"
                    f"{trends or 'Chưa đủ dữ liệu để đánh giá xu hướng.'}"
                )
            elif follow_up_kind == "DANGER":
                has_alert = alerts and not alerts.startswith("Chưa phát hiện bất thường")
                answer = (
                    f"Dữ liệu cần theo dõi: {metric or alerts}. "
                    "Đây là cảnh báo sàng lọc, không đủ cơ sở kết luận mức độ nguy hiểm "
                    "hay chẩn đoán. Nếu có triệu chứng nghiêm trọng, hãy liên hệ cấp cứu."
                    if has_alert else
                    "Chưa thấy cảnh báo theo các quy tắc hiện có, nhưng điều đó không "
                    "chứng minh là an toàn hoặc không có bệnh. Hãy chú ý triệu chứng."
                )
            elif follow_up_kind == "ACTION":
                answer = f"Khuyến nghị dựa trên hồ sơ:\n{recommendations or 'Chưa có đủ dữ liệu để đưa khuyến nghị cá thể hóa.'}"
            elif follow_up_kind == "WHY":
                answer = (
                    f"Dữ liệu liên quan: {metric or 'chưa có chỉ số tương ứng'}\n"
                    f"Điểm cần theo dõi: {alerts or 'chưa có cảnh báo'}"
                )
            else:
                answer = (
                    f"Ý mình ở câu trước là: {previous or 'các chỉ số trong hồ sơ đang chọn.'}"
                    + (f"\nDữ liệu liên quan hiện tại: {metric}" if metric else "")
                )
            return f"{answer}\n\n{_DISCLAIMER}"

        if intent == "UNKNOWN":
            return _OUT_OF_SCOPE

        if intent == "MEDICATION":
            answer = (
                "Phần sàng lọc thuốc và các yếu tố liên quan nằm ở tab Đánh giá nguy cơ "
                "của hồ sơ đang chọn. Tôi không xác minh tương tác thuốc hoặc kê đơn ở "
                "cuộc trò chuyện này; kết quả sàng lọc không phải chẩn đoán. "
                "Không tự ý bắt đầu, ngừng hoặc đổi liều; hãy hỏi "
                "bác sĩ hoặc dược sĩ đang theo dõi bạn."
            )
            return f"{answer}\n\n{_DISCLAIMER}"

        if intent in _MEASUREMENT_INTENTS:
            answer = _metric_period_answer(lines, intent, message)
            if answer is not None:
                return f"{answer}\n\n{_DISCLAIMER}"

        if intent == "TEMPERATURE":
            result = _metric_line(lines, intent)
            if result:
                answer = (
                    f"{result} Đây là thông tin tham khảo theo dữ liệu đã ghi nhận "
                    "trong cửa sổ ngữ cảnh hiện tại (tối đa 90 ngày), không phải chẩn đoán."
                )
            else:
                answer = (
                    "Chưa có dữ liệu thân nhiệt trong hồ sơ đang xem ở cửa sổ ngữ cảnh "
                    "hiện tại (tối đa 90 ngày). Nếu bạn vừa nhập số đo, hãy xác nhận "
                    "đã lưu vào đúng hồ sơ rồi thử lại; tôi không thể xác nhận số đo "
                    "chỉ từ nội dung câu hỏi."
                )
            return f"{answer}\n\n{_DISCLAIMER}"

        if intent == "GENERAL_HEALTH":
            summary = _localized_measurement_summary(lines)
            if _contains_any_term(normalized_message, ("tong quan", "chi so nao", "nen theo doi")):
                answer = f"Tổng quan:\n{summary}"
            else:
                positives = self._section(lines, "TÍN HIỆU TÍCH CỰC")
                alerts = self._section(lines, "ĐIỂM CẦN THEO DÕI")
                trends = self._section(lines, "XU HƯỚNG")
                recommendations = self._section(lines, "KHUYẾN NGHỊ")
                answer = "\n".join(
                    part for part in (
                        "Tổng quan:", summary, "Điểm tích cực:", positives,
                        "Điểm cần theo dõi:", alerts, "Xu hướng:", trends,
                        "Khuyến nghị:", recommendations,
                    ) if part
                )
            return f"{answer}\n\n{_DISCLAIMER}"

        if intent == "TREND":
            trends = self._section(lines, "XU HƯỚNG")
            answer = trends or "Chưa đủ dữ liệu để so sánh xu hướng."
            return f"Xu hướng theo dữ liệu hiện có:\n{answer}\n\n{_DISCLAIMER}"

        if intent == "BMI":
            result = _metric_line(lines, intent)
            answer = result or "Chưa có BMI hoặc đủ chiều cao/cân nặng trong dữ liệu hồ sơ để tính."
        else:
            result = _metric_line(lines, intent)
            if result:
                answer = result
            else:
                label = {
                    "HEART_RATE": "nhịp tim",
                    "BLOOD_PRESSURE": "huyết áp",
                    "SLEEP": "giấc ngủ",
                    "STEP_COUNT": "số bước",
                    "CALORIES": "calo",
                }.get(intent, "chỉ số")
                answer = f"Chưa có dữ liệu {label} trong khoảng phân tích của hồ sơ đang chọn."
        details = _metric_details(lines, intent) if result else []
        if details:
            answer = f"{answer}\n" + "\n".join(details)
        return f"{answer}\n\n{_DISCLAIMER}"

    @staticmethod
    def _section(lines, heading):
        heading_index = next(
            (index for index, line in enumerate(lines) if line.startswith(heading)),
            None,
        )
        if heading_index is None:
            return ""
        result = []
        for line in lines[heading_index + 1:]:
            if line.endswith(":") and line[:-1].isupper():
                break
            if line.strip():
                result.append(line.removeprefix("- ").strip())
        return "\n".join(result)
