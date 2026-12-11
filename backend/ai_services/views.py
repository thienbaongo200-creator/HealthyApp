import json
import logging

from django.db import transaction
from django.shortcuts import get_object_or_404
from rest_framework import serializers
from rest_framework import status
from rest_framework.exceptions import PermissionDenied, ValidationError
from rest_framework.generics import ListAPIView
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.throttling import ScopedRateThrottle
from rest_framework.views import APIView

from ai_services.models import AIInsight, Conversation, Message
from ai_services.serializers import (
    AIInsightSerializer,
    ConversationSerializer,
    MessageSerializer,
    RiskAnalysisMetadataSerializer,
)
from ai_services.providers.exceptions import ProviderError
from ai_services.providers.local import LocalRuleProvider
from ai_services.services.assistant import (
    CONVERSATION_CONTEXT_LIMIT,
    build_health_context,
    generate_reply,
    get_assistant_provider,
)
from ai_services.services.risk_engine import RiskRuleEngine
from ai_services.services.consent import AIConsentService
from core.permissions import PermissionService
from profiles.models import PersonProfile
from datetime import timedelta
from django.utils import timezone

logger = logging.getLogger(__name__)


def authorized_profile(
    request,
    profile_id,
    *,
    required_permission="view",
    require_ai_consent=True,
):
    if not PermissionService.has_profile_access(
        request.user,
        profile_id,
        required_permission=required_permission,
    ):
        raise PermissionDenied("Bạn không có quyền xem hồ sơ này.")
    profile = get_object_or_404(PersonProfile, id=profile_id, is_archived=False)
    if require_ai_consent and not PermissionService.has_profile_ai_consent(profile):
        raise PermissionDenied("Cần có sự đồng ý sử dụng AI của chủ hồ sơ.")
    return profile


def interpret_risk_result(result):
    try:
        provider = get_assistant_provider()
        if isinstance(provider, LocalRuleProvider):
            return None
        interpretation = provider.generate_reply(
            message=(
                "Hãy giải thích ngắn gọn kết quả sàng lọc theo ngôn ngữ dễ hiểu. "
                "Không chẩn đoán và không đưa ra kết luận vượt quá các quy tắc."
            ),
            context=json.dumps(
                {
                    "risk_level": result["risk_level"],
                    "analyzed_count": result["analyzed_count"],
                    "warnings": result["warnings"],
                    "recommendation": result["recommendation"],
                },
                ensure_ascii=False,
            ),
        )
    except (ProviderError, TimeoutError):
        logger.warning("AI risk interpretation failed; returning rule-only result.")
        return None

    if not isinstance(interpretation, str) or not interpretation.strip():
        logger.warning("AI risk interpretation was malformed; returning rule-only result.")
        return None
    return interpretation.strip()


class HealthRiskAssessmentView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        request_serializer = RiskAnalysisRequestSerializer(data=request.data)
        request_serializer.is_valid(raise_exception=True)
        data = request_serializer.validated_data
        profile = authorized_profile(
            request,
            data["profile_id"],
            require_ai_consent=False,
        )
        period_end = data.get("period_end") or timezone.now()
        period_start = data.get("period_start") or (period_end - timedelta(days=7))
        result = RiskRuleEngine().assess(
            profile,
            period_start=period_start,
            period_end=period_end,
        )
        raw_metadata = result.get("analysis_metadata")
        metadata = (
            RiskAnalysisMetadataSerializer(raw_metadata).data
            if raw_metadata is not None
            else None
        )
        if result["risk_level"] == "UNKNOWN":
            payload = {"profile_id": str(profile.pk), **result}
            if metadata is not None:
                payload["analysis_metadata"] = metadata
            return Response(
                payload,
                status=status.HTTP_422_UNPROCESSABLE_ENTITY,
            )

        has_consent = AIConsentService.has_consent(profile)
        generated_by = "RULE_ONLY"
        summary = result["summary"]
        if has_consent:
            interpretation = interpret_risk_result(result)
            if interpretation:
                generated_by = "RULE_AND_AI"
                summary = interpretation

        insight = AIInsight.objects.create(
            profile=profile,
            period_start=period_start,
            period_end=period_end,
            risk_level=result["risk_level"],
            triggered_rules=result["triggered_rules"],
            summary=summary,
            recommendation=result["recommendation"],
            generated_by=generated_by,
        )
        return Response(
            {
                **AIInsightSerializer(insight).data,
                "analyzed_count": result["analyzed_count"],
                **({"analysis_metadata": metadata} if metadata is not None else {}),
                "warnings": result["warnings"],
                "recommendations": result["recommendations"],
            },
            status=status.HTTP_200_OK,
        )


class RiskAnalysisRequestSerializer(serializers.Serializer):
    profile_id = serializers.UUIDField()
    period_start = serializers.DateTimeField(required=False)
    period_end = serializers.DateTimeField(required=False)
    from_date = serializers.DateTimeField(required=False, source="from")
    to_date = serializers.DateTimeField(required=False, source="to")

    def validate(self, attrs):
        from_value = attrs.pop("from", None)
        to_value = attrs.pop("to", None)
        attrs.setdefault("period_start", from_value)
        attrs.setdefault("period_end", to_value)
        start, end = attrs.get("period_start"), attrs.get("period_end")
        if start and end and start > end:
            raise serializers.ValidationError(
                {"period_start": "Thời điểm bắt đầu phải bằng hoặc trước thời điểm kết thúc."}
            )
        return attrs


class AIInsightListView(ListAPIView):
    permission_classes = [IsAuthenticated]
    serializer_class = AIInsightSerializer

    def get_queryset(self):
        profile_id = self.request.query_params.get("profile_id")
        if not profile_id:
            raise ValidationError({"profile_id": "Tham số hồ sơ là bắt buộc."})
        profile = authorized_profile(
            self.request,
            serializers.UUIDField().run_validation(profile_id),
            require_ai_consent=False,
        )
        return AIInsight.objects.filter(profile=profile).order_by("-created_at")


class AiChatSessionView(APIView):
    permission_classes = [IsAuthenticated]
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "ai_chat"

    def post(self, request, profile_id):
        profile = authorized_profile(
            request,
            profile_id,
            required_permission="view",
            require_ai_consent=False,
        )
        if not AIConsentService.has_consent(profile):
            return Response(
                {
                    "error_code": "AI_CONSENT_REQUIRED",
                    "detail": "Cần có sự đồng ý của chủ hồ sơ để sử dụng Trợ lý AI.",
                },
                status=status.HTTP_403_FORBIDDEN,
            )
        message_text = request.data.get("message", "")
        if not isinstance(message_text, str) or not message_text.strip():
            return Response({"error": "Nội dung tin nhắn là bắt buộc."}, status=status.HTTP_400_BAD_REQUEST)
        message_text = message_text.strip()

        conversation_id = request.data.get("conversation_id")
        conversation = None
        if conversation_id:
            conversation = get_object_or_404(
                Conversation, id=conversation_id, account=request.user, profile=profile
            )
            title = conversation.title
        else:
            title = message_text[:30] + ("..." if len(message_text) > 30 else "")

        recent_messages = []
        if conversation is not None:
            recent_messages = list(
                conversation.messages.order_by("-created_at", "-pk")[
                    :CONVERSATION_CONTEXT_LIMIT
                ]
            )
            recent_messages.reverse()
        context = build_health_context(
            profile,
            conversation_messages=recent_messages,
        )
        reply, provider, is_fallback = generate_reply(
            message=message_text,
            context=context,
        )
        if is_fallback:
            return Response(
                {
                    "profile_id": str(profile.id),
                    "conversation_id": str(conversation.id) if conversation else None,
                    "fallback": True,
                    "retryable": True,
                    "message": (
                        "Trợ lý AI hiện tạm thời không khả dụng. Phản hồi dự phòng "
                        "chưa được lưu; vui lòng thử lại."
                    ),
                    "fallback_reply": reply,
                },
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )

        with transaction.atomic():
            if conversation is None:
                conversation = Conversation.objects.create(
                    account=request.user,
                    profile=profile,
                    title=title,
                )
            Message.objects.create(
                conversation=conversation,
                role="USER",
                content=message_text,
            )
            assistant_message = Message.objects.create(
                conversation=conversation,
                role="ASSISTANT",
                content=reply,
                provider=provider.name,
                model_version=provider.model_version,
            )
            conversation.save(update_fields=["updated_at"])
        return Response({
            "profile_id": str(profile.id),
            "conversation_id": str(conversation.id),
            "title": conversation.title,
            "reply": assistant_message.content,
            "created_at": assistant_message.created_at,
        }, status=status.HTTP_200_OK)


class AiConversationListView(ListAPIView):
    permission_classes = [IsAuthenticated]
    serializer_class = ConversationSerializer

    def get_queryset(self):
        profile_id = self.request.query_params.get("profile")
        if not profile_id:
            raise ValidationError({"profile": "Tham số hồ sơ là bắt buộc."})
        profile_id = serializers.UUIDField().run_validation(profile_id)
        authorized_profile(
            self.request,
            profile_id,
            require_ai_consent=False,
        )
        return Conversation.objects.filter(
            account=self.request.user,
            profile_id=profile_id,
        ).order_by("-updated_at")


class AiConversationMessagesView(ListAPIView):
    permission_classes = [IsAuthenticated]
    serializer_class = MessageSerializer

    def get_queryset(self):
        conversation = get_object_or_404(
            Conversation.objects.select_related("profile").filter(
                account=self.request.user
            ),
            pk=self.kwargs["conversation_id"],
        )
        if not PermissionService.has_profile_access(
            self.request.user,
            conversation.profile_id,
            required_permission="view",
        ):
            raise PermissionDenied(
                "Bạn không có quyền xem cuộc trò chuyện này."
            )
        return Message.objects.filter(conversation=conversation).order_by(
            "created_at", "pk"
        )
