import hashlib
import hmac
import json
import logging
import mimetypes
import re
import smtplib
import uuid
from base64 import b64encode
from datetime import date, timedelta
from decimal import Decimal, InvalidOperation
from urllib import error as urlerror
from urllib import request as urlrequest
from urllib.parse import urlencode

from django.conf import settings
from django.contrib.auth import authenticate
from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError
from django.core.files.images import get_image_dimensions
from django.core.mail import send_mail
from django.core.validators import URLValidator
from django.core.validators import validate_email as validate_email_value
from django.db import IntegrityError, transaction
from django.db import connection
from django.db.models import Count, Exists, IntegerField, OuterRef, Prefetch, Q, Subquery, Value
from django.db.models.functions import Coalesce
from django.http import FileResponse, JsonResponse
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.dateparse import parse_date, parse_datetime
from django.utils.crypto import get_random_string
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_http_methods

from .models import (
    AIAnalysis,
    Application,
    CallSession,
    Commission,
    Conversation,
    DisputeReport,
    EmailVerificationOTP,
    JobApplication,
    JobPosting,
    MediaAsset,
    NeighborhoodProfile,
    Message,
    MessageReceipt,
    PendingRegistrationOTP,
    PropertyHold,
    PropertyLike,
    PhoneVerificationOTP,
    Property,
    PropertyComparison,
    PropertySearchSession,
    PropertyComment,
    PropertyPhoto,
    PropertyVideo,
    Review,
    SavedProperty,
    SavedSearch,
    SavedSearchMatch,
    SecurityAuditEvent,
    ServiceListing,
    ServiceRequest,
    SupplierFollow,
    Notification,
    UserPresenceSession,
    VerificationRequest,
    Viewing,
)
from .ai import as_decimal, parse_search_intent, property_insights, rank_property_candidates, review_listing_payload, score_application_payload, search_explanation
from .auth import issue_token_pair, user_from_authorization_header, user_from_token
from .chat_services import (
    audit_event,
    block_chat_user,
    broadcast_to_admins,
    broadcast_to_conversation,
    broadcast_to_public,
    broadcast_to_user,
    create_call,
    create_chat_message,
    default_attachment_body,
    delete_chat_message,
    edit_chat_message,
    list_conversations_for_user,
    mark_conversation_delivered,
    mark_conversation_read,
    open_listing_conversation,
    register_push_device,
    report_chat_message,
    user_is_online,
)
from .google_auth import GoogleAuthError, verify_google_id_token
from .identity_verification import get_identity_verification_provider
from .media_services import (
    CHAT_MIME_TYPES,
    DOCUMENT_MIME_TYPES,
    IMAGE_MIME_TYPES,
    MAX_CHAT_ATTACHMENT_BYTES,
    MAX_DOCUMENT_BYTES,
    MAX_IMAGE_BYTES,
    MAX_VIDEO_BYTES,
    MediaValidationError,
    VIDEO_MIME_TYPES,
    delete_file,
    optimize_image_upload,
    register_media_asset,
    serialize_media_asset,
    signed_media_url,
    soft_delete_media_asset,
    validate_upload,
)
from .gemini_service import (
    GeminiConfigurationError,
    GeminiService,
    GeminiServiceError,
)
from .property_search import (
    InvalidSearchRequirements,
    normalize_search_requirements,
    rank_property_search,
)
from .notification_services import send_call_push, send_chat_message_push, send_push_to_users
from .object_storage import object_storage_status
from .services import record_property_view


User = get_user_model()
logger = logging.getLogger(__name__)

PUBLIC_ACCOUNT_ROLES = {User.Roles.TENANT, User.Roles.LANDLORD}
VERIFICATION_REQUIRED_ROLES = {User.Roles.TENANT, User.Roles.LANDLORD, User.Roles.AGENT}
VERIFICATION_ALLOWED_PATH_SUFFIXES = ("/auth/me/", "/auth/profile/", "/verifications/", "/verifications/email-otp/", "/verifications/email-otp/verify/", "/verifications/id-extract/")
PASSWORD_MIN_LENGTH = 15
PASSWORD_MAX_LENGTH = 128
USERNAME_MAX_LENGTH = 150
EMAIL_MAX_LENGTH = 254
NAME_MAX_LENGTH = 160
PHONE_MAX_LENGTH = 16
CONTROL_CHAR_RE = re.compile(r"[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]")
ZIMBABWE_PHONE_RE = re.compile(r"^\+263(?:7[178]\d{7}|2[09]\d{7})$")
ACCEPTED_ID_DOCUMENT_TYPES = {"identity_document"}
IDENTITY_IMAGE_MAX_BYTES = 8 * 1024 * 1024
IDENTITY_IMAGE_MIN_WIDTH = 500
IDENTITY_IMAGE_MIN_HEIGHT = 300
IDENTITY_IMAGE_CONTENT_TYPES = {"image/jpeg", "image/png", "image/webp"}
IDENTITY_ACTIVE_STATUSES = {"pending", "processing", "ocr_complete", "validation", "verified", "manual_review", "submitted", "reviewing", "approved"}
GENERIC_DOCUMENT_NUMBER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 /-]{4,63}$")
MAX_PROPERTY_PHOTOS = 10

ROLE_CAPABILITIES = {
    User.Roles.TENANT: [
        "search_properties",
        "save_properties",
        "submit_tenant_verification",
        "apply_for_rentals",
        "message_landlord_or_agent",
    ],
    User.Roles.LANDLORD: [
        "add_properties",
        "upload_property_media",
        "submit_landlord_verification",
        "approve_tenants",
        "view_landlord_reports",
        "message_tenants",
    ],
    User.Roles.AGENT: [
        "list_properties",
        "submit_agent_verification",
        "schedule_viewings",
        "manage_landlords",
        "track_applications",
        "track_commissions",
        "message_clients",
    ],
    User.Roles.ADMIN: [
        "view_user_counts",
        "disable_user_accounts",
        "review_failed_landlord_verifications",
    ],
}

ROLE_VISIBLE_SECTIONS = {
    User.Roles.TENANT: ["search", "applications", "inbox", "profile", "verification"],
    User.Roles.LANDLORD: ["properties", "applications", "analytics", "inbox", "profile", "verification"],
    User.Roles.AGENT: ["properties", "viewings", "applications", "commissions", "inbox", "verification"],
    User.Roles.ADMIN: ["dashboard", "users", "verifications", "profile"],
}

ROLE_ONBOARDING_REQUIREMENTS = {
    User.Roles.TENANT: ["email_verification"],
    User.Roles.LANDLORD: ["email_verification"],
    User.Roles.AGENT: ["email_verification"],
    User.Roles.ADMIN: [],
}
MARKETPLACE_CAPABILITIES = {"list_properties"}


def validated_marketplace_capabilities(value):
    if not isinstance(value, list) or any(not isinstance(item, str) for item in value):
        raise ValueError("marketplace_capabilities must be a list of supported capabilities")
    requested = set(value)
    if requested - MARKETPLACE_CAPABILITIES:
        raise ValueError("One or more marketplace capabilities are not supported")
    return sorted(requested)


def health_check(request):
    database = {"status": "ok"}
    try:
        with connection.cursor() as cursor:
            cursor.execute("SELECT 1")
            cursor.fetchone()
    except Exception as exc:
        database = {"status": "error", "detail": str(exc)}

    storage = object_storage_status()
    status = "ok" if database["status"] == "ok" and storage["status"] in {"ok", "disabled"} else "degraded"
    return JsonResponse(
        {
            "status": status,
            "service": "property24-rentals-api",
            "database": database,
            "object_storage": storage,
            "ai": {"provider": settings.AI_PROVIDER, "model": settings.AI_MODEL, "assisted_review": settings.AI_ASSISTED_REVIEW_ENABLED},
            "maps": {"provider": settings.MAP_PROVIDER},
        }
    )


def health_live(request):
    return JsonResponse({"status": "ok", "service": "property24-rentals-api"})


def health_ready(request):
    checks = {}
    try:
        with connection.cursor() as cursor:
            cursor.execute("SELECT 1")
            cursor.fetchone()
        checks["database"] = {"status": "ok"}
    except Exception as exc:
        checks["database"] = {"status": "error", "detail": str(exc)[:300]}
    checks["object_storage"] = object_storage_status()
    if getattr(settings, "REDIS_URL", ""):
        try:
            import redis
            redis.Redis.from_url(settings.REDIS_URL, socket_connect_timeout=2, socket_timeout=2).ping()
            checks["realtime"] = {"status": "ok", "provider": "redis"}
        except Exception as exc:
            checks["realtime"] = {"status": "error", "detail": str(exc)[:300]}
    else:
        checks["realtime"] = {"status": "degraded", "provider": "in-memory"}
    ready = all(
        item.get("status") == "ok" or (
            not getattr(settings, "IS_PRODUCTION", False) and item.get("status") == "degraded"
        )
        for item in checks.values()
    )
    return JsonResponse(
        {"status": "ok" if ready else "error", "service": "property24-rentals-api", "checks": checks},
        status=200 if ready else 503,
    )


@require_http_methods(["GET"])
def location_search(request):
    query = str(request.GET.get("q") or "").strip()
    if len(query) < 3:
        return JsonResponse({"results": []})
    params = urlencode(
        {
            "q": query,
            "format": "jsonv2",
            "addressdetails": "1",
            "limit": "6",
            "countrycodes": "zw",
        }
    )
    upstream_request = urlrequest.Request(
        f"https://nominatim.openstreetmap.org/search?{params}",
        headers={"User-Agent": "Property24 Zimbabwe/1.0 (location search)"},
    )
    try:
        with urlrequest.urlopen(upstream_request, timeout=5) as response:
            places = json.loads(response.read().decode("utf-8"))
    except (OSError, ValueError, urlerror.URLError):
        logger.warning("Location search provider unavailable", exc_info=True)
        return JsonResponse(
            {"results": [], "message": "Location search is temporarily unavailable."},
            status=503,
        )
    results = []
    for place in places:
        try:
            latitude = float(place["lat"])
            longitude = float(place["lon"])
        except (KeyError, TypeError, ValueError):
            continue
        address = place.get("address") or {}
        results.append(
            {
                "display_name": str(place.get("display_name") or "")[:240],
                "latitude": latitude,
                "longitude": longitude,
                "city": str(
                    address.get("city")
                    or address.get("town")
                    or address.get("municipality")
                    or address.get("village")
                    or ""
                )[:80],
                "suburb": str(
                    address.get("suburb")
                    or address.get("neighbourhood")
                    or address.get("city_district")
                    or ""
                )[:80],
            }
        )
    return JsonResponse({"results": results})


def current_user(request):
    user, error = user_from_authorization_header(request.headers.get("Authorization", ""))
    if user and not error:
        now = timezone.now()
        if not user.last_seen_at or (now - user.last_seen_at).total_seconds() > 20:
            user.last_seen_at = now
            user.save(update_fields=["last_seen_at"])
    return user, error


def verification_access_allowed(request):
    path = request.path.rstrip("/") + "/"
    return any(path.endswith(suffix) for suffix in VERIFICATION_ALLOWED_PATH_SUFFIXES)


def require_authenticated(request):
    user, error = current_user(request)
    if error:
        return None, json_error(error, status=401)
    if user.role == User.Roles.ADMIN and request.method != "OPTIONS":
        allowed_admin_access = {
            ("admin_dashboard_summary", "GET"),
            ("users_collection", "GET"),
            ("user_detail", "DELETE"),
            ("user_detail", "PATCH"),
            ("verifications_collection", "GET"),
            ("verification_review", "POST"),
            ("verification_document_preview", "GET"),
        }
        endpoint = getattr(request.resolver_match, "url_name", None)
        if (endpoint, request.method) not in allowed_admin_access:
            return None, forbidden()
    return user, None


def require_roles(request, roles):
    user, response = require_authenticated(request)
    if response:
        return None, response
    if user.role not in set(roles):
        return None, json_error("You do not have permission to perform this action", status=403)
    return user, None


def is_admin(user):
    return bool(user) and user.role == User.Roles.ADMIN


def can_manage_property(user, prop):
    if is_admin(user) or prop.owner_id == user.id:
        return True
    return (
        prop.agent_id == user.id
        and user.role == User.Roles.AGENT
        and getattr(user, "agent_is_active", True)
        and agent_has_permission(user, "list_properties")
    )


def account_capabilities(user):
    capabilities = set(ROLE_CAPABILITIES.get(user.role, []))
    capabilities.update(getattr(user, "marketplace_capabilities", []) or [])
    return capabilities


def can_list_properties(user):
    capabilities = account_capabilities(user) if user else set()
    return bool(user and (is_admin(user) or {"list_properties", "add_properties"} & capabilities))


def allowed_conversation_participant_ids(user, prop, requested_ids):
    if is_admin(user):
        ids = {int(value) for value in requested_ids if str(value).isdigit()}
        return ids or {prop.agent_id or prop.owner_id}

    if can_manage_property(user, prop):
        requested = {int(value) for value in requested_ids if str(value).isdigit()}
        allowed_tenants = set(Application.objects.filter(property=prop).values_list("tenant_id", flat=True))
        allowed_tenants.update(Viewing.objects.filter(property=prop).values_list("tenant_id", flat=True))
        if not requested or not requested.issubset(allowed_tenants):
            if is_publicly_contactable_listing(prop):
                return {prop.agent_id or prop.owner_id}
            return None
        return requested

    return None


def is_publicly_contactable_listing(prop):
    return (
        prop.availability_status == Property.AvailabilityStatus.AVAILABLE
        and prop.is_verified
        and prop.owner.is_verified
        and (prop.agent_id is None or prop.agent.is_verified)
    )


def public_listings(properties):
    return properties.filter(
        is_active=True,
        availability_status=Property.AvailabilityStatus.AVAILABLE,
    )


def user_properties(user):
    if is_admin(user):
        return Property.objects.all()
    if user.role == User.Roles.AGENT:
        landlord_id = getattr(user, "parent_landlord_id", None)
        if not landlord_id or not getattr(user, "agent_is_active", True):
            return Property.objects.none()
        return Property.objects.filter(owner_id=landlord_id, agent=user)
    if user.role == User.Roles.LANDLORD or can_list_properties(user):
        return Property.objects.filter(owner=user)
    return Property.objects.none()


def agent_has_permission(agent, permission):
    if not agent or agent.role != User.Roles.AGENT:
        return False
    if not getattr(agent, "agent_is_active", True) or not getattr(agent, "parent_landlord_id", None):
        return False
    permissions = getattr(agent, "agent_permissions", None) or []
    return permission in permissions or "manage_listings" in permissions


def assigned_agent_for_landlord(landlord, agent_id):
    if not agent_id:
        return None
    return User.objects.filter(
        pk=agent_id,
        role=User.Roles.AGENT,
        parent_landlord=landlord,
        agent_is_active=True,
    ).first()


def has_completed_viewing(tenant, prop):
    return Viewing.objects.filter(tenant=tenant, property=prop, status=Viewing.Status.COMPLETED).exists()


def has_approved_application(tenant, prop):
    return Application.objects.filter(tenant=tenant, property=prop, status=Application.Status.APPROVED).exists()


def application_lifecycle_errors(tenant, prop):
    if has_completed_viewing(tenant, prop):
        return []
    return ["Physical viewing must be completed before a tenant can apply for this property"]


def forbidden():
    return json_error("You do not have permission to perform this action", status=403)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_login(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    username = data.get("username") or data.get("email")
    password = data.get("password")
    if not username or not password:
        return json_error("Login details are required")

    user = authenticate(request, username=username, password=password)
    if user is None:
        candidate_query = Q(email__iexact=username)
        normalized_phone = normalize_phone(username)
        if normalized_phone:
            candidate_query |= phone_identity_query(normalized_phone)
        candidate = User.objects.filter(candidate_query).first()
        if candidate and candidate.check_password(password):
            user = candidate
    if user is None or not user.is_active:
        return json_error("Login details are incorrect", status=401)

    requested_role = data.get("account_type") or data.get("role")
    if requested_role:
        requested_role = normalise_choice(requested_role, User.Roles, requested_role)
        if requested_role not in PUBLIC_ACCOUNT_ROLES | {User.Roles.ADMIN}:
            return json_error("This account type cannot sign in here", status=400)
        if user.role != requested_role:
            return json_error("These credentials do not belong to a matching account type", status=403)

    return JsonResponse({
        "user": serialize_user(user),
        "account": serialize_account_context(user),
        "tokens": issue_token_pair(user),
    })


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_refresh(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    user, error = user_from_token(data.get("refresh", ""), expected_type="refresh")
    if error:
        return json_error(error, status=401)
    return JsonResponse({
        "user": serialize_user(user),
        "account": serialize_account_context(user),
        "tokens": issue_token_pair(user),
    })


@require_http_methods(["GET", "OPTIONS"])
def auth_me(request):
    user, error = user_from_authorization_header(request.headers.get("Authorization", ""))
    if error:
        return json_error(error, status=401)
    return JsonResponse({"user": serialize_user(user), "account": serialize_account_context(user)})


@csrf_exempt
@require_http_methods(["POST", "PATCH", "OPTIONS"])
def auth_profile(request):
    user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")

    changed_fields = []
    if "marketplace_capabilities" in data:
        try:
            capabilities = validated_marketplace_capabilities(data["marketplace_capabilities"])
        except ValueError as exc:
            return json_error(str(exc), status=400)
        if user.role in {User.Roles.AGENT, User.Roles.ADMIN} and capabilities:
            return json_error("This account cannot change property-listing capabilities", status=400)
        if user.marketplace_capabilities != capabilities:
            user.marketplace_capabilities = capabilities
            changed_fields.append("marketplace_capabilities")
    username = data.get("username")
    if username is not None:
        username = str(username).strip()
        username_error = validate_text_field(username, "Username", USERNAME_MAX_LENGTH, required=True)
        if username_error:
            return json_error(username_error)
        if User.objects.exclude(pk=user.pk).filter(username__iexact=username).exists():
            return json_error("An account with this username already exists")
        if user.username != username:
            user.username = username
            changed_fields.append("username")

    profile_picture_url = data.get("profile_picture_url") or data.get("profile_picture")
    if profile_picture_url is not None:
        profile_picture_url = str(profile_picture_url).strip()
        if profile_picture_url:
            try:
                URLValidator(schemes=["http", "https"])(profile_picture_url)
            except ValidationError:
                return json_error("Profile image must be a valid HTTP or HTTPS URL")
    text_updates = {
        "full_name": data.get("name") or data.get("full_name"),
        "bio": data.get("bio"),
        "profile_picture_url": profile_picture_url,
        "cover_photo_url": data.get("cover_photo_url") or data.get("cover_photo"),
    }
    phone = normalize_phone(data.get("phone")) if data.get("phone") is not None else None
    if phone is not None:
        current_phone = normalize_phone(user.phone)
        if current_phone != phone:
            phone_error = validate_phone_field(phone, required=True)
            if phone_error:
                return json_error(phone_error)
            phone_lock_error = phone_change_error(user, phone)
            if phone_lock_error:
                return json_error(phone_lock_error)
            if User.objects.exclude(pk=user.pk).filter(phone_identity_query(phone)).exists():
                return json_error("An account with this phone number already exists")
            user.phone = phone
            user.phone_verified = False
            changed_fields.extend(["phone", "phone_verified"])
    for field, value in text_updates.items():
        if value is not None and getattr(user, field) != value:
            setattr(user, field, value)
            changed_fields.append(field)

    if to_bool(data.get("remove_profile_picture")):
        remove_media_assets("user", user.id, "profile_picture")
        if user.profile_picture:
            delete_file(user.profile_picture)
        user.profile_picture = ""
        user.profile_picture_url = ""
        changed_fields.extend(["profile_picture", "profile_picture_url"])
    if to_bool(data.get("remove_cover_photo")):
        remove_media_assets("user", user.id, "cover_photo")
        if user.cover_photo:
            delete_file(user.cover_photo)
        user.cover_photo = ""
        user.cover_photo_url = ""
        changed_fields.extend(["cover_photo", "cover_photo_url"])

    files = request.FILES if hasattr(request, "FILES") else {}
    try:
        if files.get("profile_picture"):
            upload = validate_upload(files["profile_picture"], allowed_types=IMAGE_MIME_TYPES, max_bytes=MAX_IMAGE_BYTES, label="Profile photo")
            remove_media_assets("user", user.id, "profile_picture")
            if user.profile_picture:
                delete_file(user.profile_picture)
            user.profile_picture = optimize_image_upload(upload)
            user.profile_picture.name = f"profile-{uuid.uuid4().hex}.jpg"
            user.profile_picture_url = ""
            changed_fields.extend(["profile_picture", "profile_picture_url"])
        if files.get("cover_photo"):
            upload = validate_upload(files["cover_photo"], allowed_types=IMAGE_MIME_TYPES, max_bytes=MAX_IMAGE_BYTES, label="Cover photo")
            remove_media_assets("user", user.id, "cover_photo")
            if user.cover_photo:
                delete_file(user.cover_photo)
            user.cover_photo = optimize_image_upload(upload)
            user.cover_photo_url = ""
            changed_fields.extend(["cover_photo", "cover_photo_url"])
    except MediaValidationError as exc:
        return json_error(str(exc))

    if changed_fields:
        user.save(update_fields=sorted(set(changed_fields)))
        if "profile_picture" in changed_fields and user.profile_picture:
            register_media_asset(user, user.profile_picture, scope=MediaAsset.Scope.PROFILE, source_model="user", source_id=user.id, original_name="profile_picture", mime_type="image/jpeg", metadata={"slot": "profile_picture"})
        if "cover_photo" in changed_fields and user.cover_photo:
            register_media_asset(user, user.cover_photo, scope=MediaAsset.Scope.PROFILE, source_model="user", source_id=user.id, original_name="cover_photo", mime_type="image/jpeg", metadata={"slot": "cover_photo"})
        broadcast_to_user(user.id, "account.changed", {})
        broadcast_to_admins("admin.data.changed", {})
    return JsonResponse({"user": serialize_user(user), "account": serialize_account_context(user)})


@csrf_exempt
@require_http_methods(["GET", "DELETE", "OPTIONS"])
def notifications_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if request.method == "GET":
        notifications = Notification.objects.filter(user=acting_user).order_by("-created_at")[:100]
        return JsonResponse({"results": [serialize_notification(item) for item in notifications]})
    deleted_count, _ = Notification.objects.filter(user=acting_user).delete()
    broadcast_to_user(acting_user.id, "notifications.cleared", {})
    return JsonResponse({"cleared": True, "deleted_count": deleted_count})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def notifications_mark_all_read(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    updated_count = Notification.objects.filter(user=acting_user, is_read=False).update(is_read=True)
    broadcast_to_user(acting_user.id, "notifications.read_all", {})
    return JsonResponse({"marked_read": True, "updated_count": updated_count})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def notification_mark_read(request, notification_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    notification = get_object_or_404(Notification, pk=notification_id, user=acting_user)
    if not notification.is_read:
        notification.is_read = True
        notification.save(update_fields=["is_read"])
    broadcast_to_user(
        acting_user.id,
        "notification.updated",
        serialize_notification(notification),
    )
    return JsonResponse(serialize_notification(notification))


@csrf_exempt
@require_http_methods(["DELETE", "OPTIONS"])
def notification_detail(request, notification_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    notification = get_object_or_404(Notification, pk=notification_id, user=acting_user)
    notification.delete()
    broadcast_to_user(
        acting_user.id,
        "notification.deleted",
        {"id": str(notification_id)},
    )
    return JsonResponse({"deleted": True, "notification_id": str(notification_id)})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_register(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    challenge, _, error = create_registration_otp_challenge(data)
    if error:
        return json_error(error)

    return JsonResponse(
        {
            "challenge_id": str(challenge.id),
            "email": mask_email(challenge.email),
            "otp_required": True,
            "expires_in_minutes": settings.REGISTRATION_OTP_TTL_MINUTES,
            "requires_sign_in": True,
        },
        status=201,
    )


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_register_verify(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    challenge_id = data.get("challenge_id") or data.get("registration_id")
    code = re.sub(r"[\s-]+", "", str(data.get("otp") or data.get("code") or "").strip())
    if not challenge_id or not code:
        return json_error("challenge_id and otp are required")

    challenge = PendingRegistrationOTP.objects.filter(pk=challenge_id, status=PendingRegistrationOTP.Status.PENDING).first()
    if challenge is None:
        return json_error("OTP challenge was not found or has already been used", status=404)
    if challenge.is_expired:
        challenge.status = PendingRegistrationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error("OTP has expired. Create the account again to receive a new code")
    if challenge.attempts >= 5:
        challenge.status = PendingRegistrationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error("Too many OTP attempts. Create the account again to receive a new code")
    if challenge.code_hash != hash_otp(code):
        challenge.attempts += 1
        challenge.save(update_fields=["attempts", "updated_at"])
        return json_error("Invalid OTP code")

    user, error = create_public_account_from_otp(challenge)
    if error:
        return json_error(error)

    challenge.status = PendingRegistrationOTP.Status.CONSUMED
    challenge.consumed_at = timezone.now()
    challenge.save(update_fields=["status", "consumed_at", "updated_at"])
    return JsonResponse({"user": serialize_user(user), "account": serialize_account_context(user), "tokens": issue_token_pair(user)}, status=201)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_register_resend(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    challenge_id = data.get("challenge_id")
    challenge = PendingRegistrationOTP.objects.filter(
        pk=challenge_id,
        status=PendingRegistrationOTP.Status.PENDING,
    ).first()
    if challenge is None:
        return json_error("Registration challenge was not found or has expired", status=404)
    if (timezone.now() - challenge.updated_at).total_seconds() < 60:
        retry_after_seconds = max(1, 60 - int((timezone.now() - challenge.updated_at).total_seconds()))
        return json_error(f"Please wait {retry_after_seconds} seconds before requesting another code", status=429)

    PendingRegistrationOTP.objects.filter(
        email=challenge.email,
        status=PendingRegistrationOTP.Status.PENDING,
    ).exclude(pk=challenge.pk).update(status=PendingRegistrationOTP.Status.EXPIRED)
    otp_code = get_random_string(6, allowed_chars="0123456789")
    try:
        send_registration_otp(challenge.email, otp_code)
    except ValueError as exc:
        return json_error(str(exc), status=503)
    challenge.code_hash = hash_otp(otp_code)
    challenge.attempts = 0
    challenge.expires_at = timezone.now() + timedelta(minutes=settings.REGISTRATION_OTP_TTL_MINUTES)
    challenge.save(update_fields=["code_hash", "attempts", "expires_at", "updated_at"])
    return JsonResponse({
        "challenge_id": str(challenge.id),
        "email": mask_email(challenge.email),
        "otp_required": True,
        "expires_in_minutes": settings.REGISTRATION_OTP_TTL_MINUTES,
    }, status=201)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def auth_google(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    token = data.get("id_token") or data.get("credential")
    if not token:
        return json_error("Google id_token is required")

    try:
        claims = verify_google_id_token(token)
    except GoogleAuthError as exc:
        logger.warning("Google sign-in token rejected: %s", exc)
        return json_error(str(exc), status=401)

    user, error = create_google_account(claims, data)
    if error:
        logger.warning("Google account creation rejected: %s", error)
        return json_error(error)
    return JsonResponse({"user": serialize_user(user), "account": serialize_account_context(user), "tokens": issue_token_pair(user)})


@require_http_methods(["GET", "OPTIONS"])
def auth_google_config(request):
    if not settings.GOOGLE_SIGN_IN_ENABLED or not settings.GOOGLE_CLIENT_IDS:
        return json_error("Google sign-in is not configured", status=503)
    return JsonResponse({"client_id": settings.GOOGLE_CLIENT_IDS[0]})



@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def landlord_agents_collection(request):
    acting_user, auth_response = require_roles(request, {User.Roles.LANDLORD})
    if auth_response:
        return auth_response
    if not acting_user.is_verified:
        return json_error("Landlord verification is required before creating agents", status=403)

    if request.method == "GET":
        agents = User.objects.filter(
            role=User.Roles.AGENT,
            parent_landlord=acting_user,
        ).order_by("full_name", "email")
        return JsonResponse({"results": [serialize_user(agent) for agent in agents]})

    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")

    email = normalize_email(data.get("email"))
    username = str(data.get("username") or email).strip()
    full_name = str(data.get("name") or data.get("full_name") or "").strip()
    phone = normalize_phone(data.get("phone"))
    password = data.get("password") or get_random_string(24)
    for error in (
        validate_text_field(username, "Username", USERNAME_MAX_LENGTH, required=True),
        validate_email_field(email, required=True),
        validate_text_field(full_name, "Full name", NAME_MAX_LENGTH, required=True),
        validate_phone_field(phone, required=False),
        validate_account_password(password),
    ):
        if error:
            return json_error(error)
    if User.objects.filter(Q(email__iexact=email) | Q(username__iexact=username) | Q(phone__in=phone_lookup_values(phone))).exists():
        return json_error("An account with these details already exists")

    try:
        agent = User.objects.create_user(
            username=username,
            email=email,
            password=password,
            full_name=full_name,
            phone=phone,
            role=User.Roles.AGENT,
            is_verified=False,
            parent_landlord=acting_user,
            agent_permissions=normalise_agent_permissions(data.get("permissions")),
            agent_is_active=True,
        )
    except IntegrityError:
        return json_error("An account with these details already exists")
    broadcast_to_admins("admin.data.changed", {})
    return JsonResponse({"user": serialize_user(agent), "temporary_password_created": not bool(data.get("password"))}, status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "DELETE", "OPTIONS"])
def landlord_agent_detail(request, agent_id):
    acting_user, auth_response = require_roles(request, {User.Roles.LANDLORD})
    if auth_response:
        return auth_response
    agent = get_object_or_404(
        User,
        pk=agent_id,
        role=User.Roles.AGENT,
        parent_landlord=acting_user,
    )
    if request.method == "GET":
        return JsonResponse(serialize_user(agent))
    if request.method == "DELETE":
        agent.agent_is_active = False
        agent.is_active = False
        agent.save(update_fields=["agent_is_active", "is_active"])
        Property.objects.filter(agent=agent).update(agent=None)
        broadcast_to_admins("admin.data.changed", {})
        return JsonResponse({"removed": True, "user": serialize_user(agent)})

    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    changed_fields = []
    if data.get("permissions") is not None:
        agent.agent_permissions = normalise_agent_permissions(data.get("permissions"))
        changed_fields.append("agent_permissions")
    if data.get("agent_is_active") is not None or data.get("active") is not None:
        active = to_bool(data.get("agent_is_active") if data.get("agent_is_active") is not None else data.get("active"))
        agent.agent_is_active = active
        agent.is_active = active
        changed_fields.extend(["agent_is_active", "is_active"])
        if not active:
            Property.objects.filter(agent=agent).update(agent=None)
    if data.get("name") is not None or data.get("full_name") is not None:
        agent.full_name = str(data.get("name") or data.get("full_name") or "").strip()
        changed_fields.append("full_name")
    if data.get("phone") is not None:
        phone = normalize_phone(data.get("phone"))
        phone_error = validate_phone_field(phone, required=False)
        if phone_error:
            return json_error(phone_error)
        phone_lock_error = phone_change_error(agent, phone)
        if phone_lock_error:
            return json_error(phone_lock_error)
        if normalize_phone(agent.phone) != phone:
            agent.phone = phone
            changed_fields.append("phone")
    if changed_fields:
        agent.save(update_fields=sorted(set(changed_fields)))
        broadcast_to_admins("admin.data.changed", {})
    return JsonResponse(serialize_user(agent))

@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def users_collection(request):
    acting_user, auth_response = require_roles(request, {User.Roles.ADMIN})
    if auth_response:
        return auth_response

    if request.method == "GET":
        role = request.GET.get("role")
        users = User.objects.exclude(role=User.Roles.ADMIN).order_by("id")
        if role:
            users = users.filter(role=role)
        return JsonResponse({"results": [serialize_user(user) for user in users]})
    return JsonResponse({})

@csrf_exempt
@require_http_methods(["GET", "PATCH", "DELETE", "OPTIONS"])
def user_detail(request, user_id):
    acting_user, auth_response = require_roles(request, {User.Roles.ADMIN})
    if auth_response:
        return auth_response
    user = get_object_or_404(User.objects.exclude(role=User.Roles.ADMIN), pk=user_id)
    if request.method == "GET":
        return JsonResponse(serialize_user(user))
    if request.method == "DELETE":
        user.is_active = False
        user.save(update_fields=["is_active"])
        broadcast_to_admins("admin.data.changed", {})
        return JsonResponse({"deactivated": True, "user": serialize_user(user)})
    if request.method == "PATCH":
        data = request_json(request)
        if data is None:
            return json_error("Invalid JSON body")
        if type(data.get("active")) is not bool:
            return json_error("The active field must be true or false")
        user.is_active = data["active"]
        user.save(update_fields=["is_active"])
        broadcast_to_admins("admin.data.changed", {})
        return JsonResponse(serialize_user(user))

    return JsonResponse({})


def failed_landlord_verifications():
    return VerificationRequest.objects.filter(
        role=User.Roles.LANDLORD,
        status__in=[
            VerificationRequest.Status.FAILED,
            VerificationRequest.Status.REJECTED,
        ],
        reviewed_at__isnull=True,
    )


@require_http_methods(["GET", "OPTIONS"])
def admin_dashboard_summary(request):
    acting_user, auth_response = require_roles(request, {User.Roles.ADMIN})
    if auth_response:
        return auth_response
    customer_users = User.objects.exclude(role=User.Roles.ADMIN)
    return JsonResponse(
        {
            "users": {
                "total": customer_users.count(),
                "active": customer_users.filter(is_active=True).count(),
                "deactivated": customer_users.filter(is_active=False).count(),
                "tenants": customer_users.filter(role=User.Roles.TENANT).count(),
                "landlords": customer_users.filter(role=User.Roles.LANDLORD).count(),
                "agents": customer_users.filter(role=User.Roles.AGENT).count(),
            },
            "failed_landlord_verifications": failed_landlord_verifications().count(),
        }
    )


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def properties_collection(request):
    if request.method == "GET":
        properties = Property.objects.select_related("owner", "agent").prefetch_related("photos", "videos")
        acting_user = None
        if request.headers.get("Authorization"):
            acting_user, _ = current_user(request)
        if acting_user is not None and can_list_properties(acting_user) and not to_bool(request.GET.get("public_only")):
            owned_properties = user_properties(acting_user)
            available_public_properties = public_listings(properties)
            properties = properties.filter(
                Q(pk__in=owned_properties.values("pk"))
                | Q(pk__in=available_public_properties.values("pk"))
            )
        else:
            properties = public_listings(properties)
        properties = apply_property_filters(properties, request.GET)
        resolved_reports = DisputeReport.objects.filter(
            property_id=OuterRef("pk"),
            status=DisputeReport.Status.RESOLVED,
        )
        active_reports = DisputeReport.objects.filter(
            property_id=OuterRef("pk"),
            status__in=[DisputeReport.Status.OPEN, DisputeReport.Status.REVIEWING],
        )
        latest_verified = VerificationRequest.objects.filter(
            user_id=OuterRef("owner_id"),
            status__in=[VerificationRequest.Status.VERIFIED, VerificationRequest.Status.APPROVED],
        ).order_by("-reviewed_at", "-submitted_at")
        properties = properties.annotate(
            saved_total=_related_count_subquery(SavedProperty),
            likes_total=_related_count_subquery(PropertyLike),
            application_total=_related_count_subquery(Application),
            comment_total=_related_count_subquery(PropertyComment),
            insight_latest_verification_location=Subquery(
                latest_verified.values("address_gps_confirmed")[:1]
            ),
            insight_resolved_report_count=Subquery(
                resolved_reports.order_by()
                .values("property_id")
                .annotate(total=Count("pk"))
                .values("total")[:1],
                output_field=IntegerField(),
            ),
            insight_scam_report=Exists(
                resolved_reports.filter(
                    Q(subject__icontains="scam")
                    | Q(subject__icontains="fraud")
                    | Q(description__icontains="scam")
                    | Q(description__icontains="fraud")
                )
            ),
            insight_false_listing_report=Exists(
                resolved_reports.filter(
                    Q(subject__icontains="false property")
                    | Q(subject__icontains="misrepresentation")
                    | Q(description__icontains="false property")
                    | Q(description__icontains="misrepresentation")
                )
            ),
            insight_admin_review_required=Exists(active_reports),
            insight_has_photos=Exists(PropertyPhoto.objects.filter(property_id=OuterRef("pk"))),
        )
        page, page_error = _cursor_page(request, properties)
        if page_error:
            return page_error

        page_items = page["results"]
        neighbourhood_keys = {
            (item.city.strip().casefold(), item.suburb.strip().casefold())
            for item in page_items
        }
        neighbourhood_query = Q()
        for city, suburb in neighbourhood_keys:
            neighbourhood_query |= Q(city__iexact=city, suburb__iexact=suburb)
        neighbourhoods = (
            NeighborhoodProfile.objects.filter(neighbourhood_query)
            if neighbourhood_keys
            else NeighborhoodProfile.objects.none()
        )
        neighbourhood_by_key = {
            (item.city.strip().casefold(), item.suburb.strip().casefold()): item
            for item in neighbourhoods
        }
        for item in page_items:
            item._prefetched_neighbourhood_profile = neighbourhood_by_key.get(
                (item.city.strip().casefold(), item.suburb.strip().casefold())
            )

        page["results"] = [serialize_property(item) for item in page_items]
        return JsonResponse(page)

    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")

    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    contact_error = require_verified_contact(acting_user)
    if contact_error:
        return contact_error
    if not can_list_properties(acting_user):
        return json_error("Enable property listings in your account before creating a listing", status=403)
    if not acting_user.identity_documents_submitted and not is_admin(acting_user):
        return json_error("Upload both sides of your ID before creating a listing", status=403)

    if acting_user.role in {User.Roles.LANDLORD, User.Roles.TENANT}:
        owner = acting_user
        agent = assigned_agent_for_landlord(acting_user, data.get("agent_id"))
        if data.get("agent_id") and agent is None:
            return json_error("agent_id must belong to an active agent created by this landlord")
    elif acting_user.role == User.Roles.AGENT:
        if not agent_has_permission(acting_user, "list_properties"):
            return json_error("This agent account cannot create landlord listings", status=403)
        owner = acting_user.parent_landlord
        agent = acting_user
    else:
        owner = get_object_or_404(User, pk=data.get("owner_id"))
        agent = assigned_agent_for_landlord(owner, data.get("agent_id"))
    if len(data.get("photos") or []) > MAX_PROPERTY_PHOTOS:
        return json_error(f"A property can have a maximum of {MAX_PROPERTY_PHOTOS} photos", status=400)

    listing_status = data.get("listing_status", Property.ListingStatus.PENDING_VERIFICATION) if is_admin(acting_user) else Property.ListingStatus.PENDING_VERIFICATION
    validation_error = validate_listing_participants(owner, agent, listing_status)
    if validation_error:
        return json_error(validation_error)

    ai_review = review_listing_payload(data, owner) if settings.AI_ASSISTED_REVIEW_ENABLED else None
    if ai_review and listing_status == Property.ListingStatus.VERIFIED and ai_review["score"] >= 70:
        return json_error("AI listing review flagged this listing for administrator review before verification")

    latitude, longitude = parse_coordinates(data)
    listing_intent = normalise_choice(data.get("listing_intent") or data.get("intent"), Property.ListingIntent, Property.ListingIntent.RENT)
    property_type = normalise_choice(data.get("property_type") or data.get("type"), Property.PropertyType, Property.PropertyType.HOUSE)
    if property_type == Property.PropertyType.LAND and listing_intent != Property.ListingIntent.SALE:
        return json_error("Land and stands must be listed for sale", status=400)
    accommodation_institution = str(data.get("accommodation_institution") or "").strip()
    if (
        property_type == Property.PropertyType.STUDENT
        and not accommodation_institution
    ):
        return json_error(
            "Choose the university, college, or polytechnic this accommodation serves.",
            status=400,
        )
    land_size = parse_decimal(data.get("land_size"), "land_size") if data.get("land_size") not in (None, "") else None
    try:
        listing_categories = normalize_listing_categories(data.get("listing_categories"))
        listing_details = normalize_listing_details(data.get("listing_details"))
    except ValueError as exc:
        return json_error(str(exc), status=400)
    if (
        {"stays", "venues"} & set(listing_categories)
        and listing_intent != Property.ListingIntent.RENT
    ):
        return json_error("Stays and venues must be listed for rent", status=400)

    prop = Property.objects.create(
        owner=owner,
        agent=agent,
        title=data.get("title", ""),
        description=data.get("description", ""),
        address=data.get("address", ""),
        city=data.get("city", ""),
        suburb=data.get("suburb", ""),
        latitude=latitude,
        longitude=longitude,
        show_exact_location=to_bool(data.get("show_exact_location")),
        listing_categories=listing_categories,
        listing_details=listing_details,
        listing_intent=listing_intent,
        availability_status=normalise_choice(data.get("availability_status"), Property.AvailabilityStatus, Property.AvailabilityStatus.AVAILABLE),
        monthly_rent=parse_decimal(data.get("monthly_rent") or data.get("price"), "monthly_rent"),
        deposit_required=parse_decimal(data.get("deposit_required") or data.get("deposit"), "deposit_required"),
        property_type=property_type,
        accommodation_institution=accommodation_institution,
        shared_room=to_bool(data.get("shared_room")),
        bedrooms=int(data.get("bedrooms", 0)),
        stand_reference=data.get("stand_reference", ""),
        stands_available=max(1, int(data.get("stands_available", 1))),
        land_size=land_size,
        land_size_unit=data.get("land_size_unit") or "sqm",
        title_deed_status=data.get("title_deed_status") or "not_provided",
        servicing_status=data.get("servicing_status") or "not_serviced",
        zoning=data.get("zoning", ""),
        road_access=data.get("road_access", ""),
        electricity_available=to_bool(data.get("electricity_available")),
        land_water_available=to_bool(data.get("land_water_available")),
        bathrooms=parse_decimal(data.get("bathrooms", 1), "bathrooms"),
        furnished=to_bool(data.get("furnished")),
        water_availability=data.get("water_availability") or data.get("water", ""),
        solar_power=to_bool(data.get("solar_power") or data.get("solarPower")),
        borehole=to_bool(data.get("borehole")),
        parking=data.get("parking", ""),
        pet_friendly=to_bool(data.get("pet_friendly") or data.get("petFriendly")),
        has_360_tour=to_bool(data.get("has_360_tour") or data.get("tourAvailable")),
        listing_status=listing_status,
    )

    create_property_media(prop, data)
    payload = serialize_property(prop)
    if ai_review:
        analysis = record_ai_analysis(ai_review, "property", prop.id)
        payload["ai_review"] = serialize_ai_analysis(analysis)
    broadcast_property_change(prop, "created")
    if _is_live_public_listing(prop):
        _notify_tenants_about_property_event(
            prop,
            "property.new_listing",
            f"New property listed: {prop.title}",
        )
    return JsonResponse(payload, status=201)


def marketplace_authenticated_user(request):
    user, error = current_user(request)
    if error:
        return None, json_error(error, status=401)
    return user, None


def require_verified_contact(user):
    if is_admin(user):
        return None
    if not user.email_verified:
        return json_error("Verify your email before creating marketplace content", status=403)
    return None


def marketplace_payload(request):
    data = request_json(request)
    if not isinstance(data, dict):
        return None, json_error("Invalid JSON body")
    return data, None


def marketplace_text(data, field, max_length, required=True, current_value=""):
    if field not in data:
        return (None, json_error(f"{field} is required")) if required else (current_value, None)
    value = data[field]
    if value is None and not required:
        return "", None
    if not isinstance(value, str):
        return None, json_error(f"{field} must be text")
    value = value.strip()
    if required and not value:
        return None, json_error(f"{field} is required")
    if len(value) > max_length:
        return None, json_error(f"{field} must be {max_length} characters or fewer")
    return value, None


def marketplace_service_data(data, service=None, partial=False):
    values = {}
    for field, max_length in (("title", 180), ("category", 80), ("description", 4000), ("location", 160)):
        value, error = marketplace_text(
            data,
            field,
            max_length,
            required=not partial or service is None,
            current_value=getattr(service, field, ""),
        )
        if error:
            return None, error
        if field in data:
            values[field] = value

    if "price" in data:
        raw_price = data["price"]
        if raw_price in (None, ""):
            values["price"] = None
        else:
            try:
                price = Decimal(str(raw_price))
            except (InvalidOperation, ValueError):
                return None, json_error("price must be a valid non-negative number")
            if not price.is_finite() or price < 0 or price >= Decimal("10000000000"):
                return None, json_error("price must be a valid non-negative number")
            values["price"] = price
    elif service is None or not partial:
        values["price"] = None

    if "price_type" in data:
        price_type = data["price_type"]
        if not isinstance(price_type, str):
            return None, json_error("price_type must be text")
        price_type = price_type.strip()
        if price_type and price_type not in ServiceListing.PriceType.values:
            return None, json_error("price_type must be one of: " + ", ".join(ServiceListing.PriceType.values))
        values["price_type"] = price_type
    elif service is None or not partial:
        values["price_type"] = ""
    return values, None


def marketplace_job_data(data, job=None, partial=False):
    values = {}
    for field, max_length in (("title", 180), ("category", 80), ("description", 4000), ("location", 160)):
        value, error = marketplace_text(
            data,
            field,
            max_length,
            required=not partial or job is None,
            current_value=getattr(job, field, ""),
        )
        if error:
            return None, error
        if field in data:
            values[field] = value

    if "employment_type" in data:
        employment_type = data["employment_type"]
        if not isinstance(employment_type, str) or employment_type not in JobPosting.EmploymentType.values:
            return None, json_error("employment_type must be one of: " + ", ".join(JobPosting.EmploymentType.values))
        values["employment_type"] = employment_type
    elif job is None:
        return None, json_error("employment_type is required")

    compensation, error = marketplace_text(
        data,
        "compensation",
        160,
        required=False,
        current_value=getattr(job, "compensation", ""),
    )
    if error:
        return None, error
    if "compensation" in data or job is None or not partial:
        values["compensation"] = compensation
    return values, None


def submit_service_request(service, requester, message):
    if not service.is_active:
        return None, json_error("This service is closed", status=409)
    if service.owner_id == requester.id:
        return None, json_error("You cannot request your own service")
    if ServiceRequest.objects.filter(service=service, requester=requester).exists():
        return None, json_error("You have already requested this service", status=409)
    try:
        with transaction.atomic():
            result = ServiceRequest.objects.create(service=service, requester=requester, message=message)
            result.status_history = [marketplace_status_event(result.status, requester)]
            result.save(update_fields=["status_history"])
            notify_marketplace_status(
                service.owner,
                "service_request_status",
                result.status,
                result.id,
                service.title,
            )
    except IntegrityError:
        return None, json_error("You have already requested this service", status=409)
    return result, None


def submit_job_application(job, applicant, cover_message):
    if not job.is_active:
        return None, json_error("This job is closed", status=409)
    if job.owner_id == applicant.id:
        return None, json_error("You cannot apply to your own job")
    if JobApplication.objects.filter(job=job, applicant=applicant).exists():
        return None, json_error("You have already applied to this job", status=409)
    try:
        with transaction.atomic():
            job = JobPosting.objects.select_for_update().get(pk=job.pk)
            if not job.is_active:
                return None, json_error("This job is closed", status=409)
            result = JobApplication.objects.create(
                job=job,
                applicant=applicant,
                cover_message=cover_message,
            )
            result.status_history = [marketplace_status_event(result.status, applicant)]
            result.save(update_fields=["status_history"])
            notify_marketplace_status(
                job.owner,
                "job_application_status",
                result.status,
                result.id,
                job.title,
            )
    except IntegrityError:
        return None, json_error("You have already applied to this job", status=409)
    return result, None


def marketplace_status_event(status, actor):
    return {
        "status": status,
        "changed_by_id": actor.id,
        "created_at": timezone.now().isoformat(),
    }


def record_marketplace_status(instance, status, actor):
    history = list(instance.status_history or [])
    if not history:
        history.append(
            {
                "status": instance.status,
                "changed_by_id": None,
                "created_at": instance.created_at.isoformat(),
            }
        )
    instance.status = status
    history.append(marketplace_status_event(status, actor))
    instance.status_history = history
    instance.save(update_fields=["status", "status_history"])


def notify_marketplace_status(user, kind, status, item_id, title):
    status_label = status.replace("_", " ")
    broadcast_to_user(
        user.id,
        "notification.created",
        {
            "kind": kind,
            "message": f"{title}: {status_label}",
            "status": status,
            "item_id": str(item_id),
        },
    )


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def services_collection(request):
    if request.method == "GET":
        services = ServiceListing.objects.select_related("owner")
        acting_user = current_user(request)[0] if request.headers.get("Authorization") else None
        services = services.filter(Q(is_active=True) | Q(owner=acting_user)) if acting_user else services.filter(is_active=True)
        page, page_error = _cursor_page(request, services)
        if page_error:
            return page_error
        page["results"] = [serialize_service_listing(item) for item in page["results"]]
        return JsonResponse(page)

    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    contact_error = require_verified_contact(acting_user)
    if contact_error:
        return contact_error
    data, error = marketplace_payload(request)
    if error:
        return error
    values, error = marketplace_service_data(data)
    if error:
        return error
    service = ServiceListing.objects.create(owner=acting_user, **values)
    broadcast_to_public(
        "marketplace.changed",
        {"entity": "service", "action": "created", "id": str(service.id), "item": serialize_service_listing(service)},
    )
    return JsonResponse(serialize_service_listing(service), status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "PUT", "DELETE", "OPTIONS"])
def service_detail(request, service_id):
    service = get_object_or_404(ServiceListing.objects.select_related("owner"), pk=service_id)
    if request.method == "GET":
        acting_user = current_user(request)[0] if request.headers.get("Authorization") else None
        if not service.is_active and (not acting_user or acting_user.id != service.owner_id):
            return json_error("Service listing was not found", status=404)
        return JsonResponse(serialize_service_listing(service))

    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    if service.owner_id != acting_user.id:
        return forbidden()
    if request.method == "DELETE":
        service.is_active = False
        service.save(update_fields=["is_active", "updated_at"])
        broadcast_to_public(
            "marketplace.changed",
            {"entity": "service", "action": "archived", "id": str(service.id)},
        )
        return JsonResponse(serialize_service_listing(service))
    data, error = marketplace_payload(request)
    if error:
        return error
    values, error = marketplace_service_data(data, service=service, partial=request.method == "PATCH")
    if error:
        return error
    for field, value in values.items():
        setattr(service, field, value)
    service.save()
    broadcast_to_public(
        "marketplace.changed",
        {"entity": "service", "action": "updated", "id": str(service.id), "item": serialize_service_listing(service)},
    )
    return JsonResponse(serialize_service_listing(service))


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def service_requests_collection(request):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    if request.method == "GET":
        requests = ServiceRequest.objects.select_related("service", "service__owner", "requester").filter(
            Q(requester=acting_user) | Q(service__owner=acting_user)
        )
        return JsonResponse({"results": [serialize_service_request(item) for item in requests]})
    data, error = marketplace_payload(request)
    if error:
        return error
    try:
        service = ServiceListing.objects.get(pk=int(data.get("service_id")))
    except (ServiceListing.DoesNotExist, TypeError, ValueError):
        return json_error("Service listing was not found", status=404)
    message, error = marketplace_text(data, "message", 2000)
    if error:
        return error
    result, error = submit_service_request(service, acting_user, message)
    if error:
        return error
    return JsonResponse(serialize_service_request(result), status=201)


@csrf_exempt
@require_http_methods(["PATCH", "OPTIONS"])
def service_request_detail(request, request_id):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    service_request = get_object_or_404(
        ServiceRequest.objects.select_related("service", "service__owner", "requester"),
        pk=request_id,
    )
    data, error = marketplace_payload(request)
    if error:
        return error
    status = data.get("status")
    if not isinstance(status, str) or status not in ServiceRequest.Status.values:
        return json_error("status must be one of: " + ", ".join(ServiceRequest.Status.values))
    if service_request.service.owner_id == acting_user.id:
        transitions = {
            ServiceRequest.Status.PENDING: {
                ServiceRequest.Status.ACCEPTED,
                ServiceRequest.Status.DECLINED,
            },
            ServiceRequest.Status.ACCEPTED: {ServiceRequest.Status.IN_PROGRESS},
            ServiceRequest.Status.IN_PROGRESS: {ServiceRequest.Status.COMPLETED},
        }
        recipient = service_request.requester
        allowed_statuses = {
            status for statuses in transitions.values() for status in statuses
        }
    elif service_request.requester_id == acting_user.id:
        transitions = {
            ServiceRequest.Status.PENDING: {ServiceRequest.Status.CANCELLED},
        }
        recipient = service_request.service.owner
        allowed_statuses = {ServiceRequest.Status.CANCELLED}
    else:
        return forbidden()
    if status not in allowed_statuses:
        return forbidden()
    if status not in transitions.get(service_request.status, set()):
        return json_error("This status transition is not allowed", status=409)
    with transaction.atomic():
        service_request = ServiceRequest.objects.select_for_update().select_related(
            "service", "service__owner", "requester"
        ).get(pk=request_id)
        if status not in transitions.get(service_request.status, set()):
            return json_error("This status transition is not allowed", status=409)
        record_marketplace_status(service_request, status, acting_user)
        notify_marketplace_status(
            recipient,
            "service_request_status",
            status,
            service_request.id,
            service_request.service.title,
        )
    return JsonResponse(serialize_service_request(service_request))


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def service_request_create(request, service_id):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    service = get_object_or_404(ServiceListing, pk=service_id)
    data, error = marketplace_payload(request)
    if error:
        return error
    message, error = marketplace_text(data, "message", 2000)
    if error:
        return error
    result, error = submit_service_request(service, acting_user, message)
    if error:
        return error
    return JsonResponse(serialize_service_request(result), status=201)


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def jobs_collection(request):
    if request.method == "GET":
        jobs = JobPosting.objects.select_related("owner")
        acting_user = current_user(request)[0] if request.headers.get("Authorization") else None
        jobs = jobs.filter(Q(is_active=True) | Q(owner=acting_user)) if acting_user else jobs.filter(is_active=True)
        page, page_error = _cursor_page(request, jobs)
        if page_error:
            return page_error
        page["results"] = [serialize_job_posting(item) for item in page["results"]]
        return JsonResponse(page)
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    contact_error = require_verified_contact(acting_user)
    if contact_error:
        return contact_error
    data, error = marketplace_payload(request)
    if error:
        return error
    values, error = marketplace_job_data(data)
    if error:
        return error
    job = JobPosting.objects.create(owner=acting_user, **values)
    broadcast_to_public(
        "marketplace.changed",
        {"entity": "job", "action": "created", "id": str(job.id), "item": serialize_job_posting(job)},
    )
    return JsonResponse(serialize_job_posting(job), status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "PUT", "DELETE", "OPTIONS"])
def job_detail(request, job_id):
    job = get_object_or_404(JobPosting.objects.select_related("owner"), pk=job_id)
    if request.method == "GET":
        acting_user = current_user(request)[0] if request.headers.get("Authorization") else None
        if not job.is_active and (not acting_user or acting_user.id != job.owner_id):
            return json_error("Job posting was not found", status=404)
        return JsonResponse(serialize_job_posting(job))
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    if job.owner_id != acting_user.id:
        return forbidden()
    if request.method == "DELETE":
        job.is_active = False
        job.save(update_fields=["is_active", "updated_at"])
        broadcast_to_public(
            "marketplace.changed",
            {"entity": "job", "action": "archived", "id": str(job.id)},
        )
        return JsonResponse(serialize_job_posting(job))
    data, error = marketplace_payload(request)
    if error:
        return error
    values, error = marketplace_job_data(data, job=job, partial=request.method == "PATCH")
    if error:
        return error
    for field, value in values.items():
        setattr(job, field, value)
    job.save()
    broadcast_to_public(
        "marketplace.changed",
        {"entity": "job", "action": "updated", "id": str(job.id), "item": serialize_job_posting(job)},
    )
    return JsonResponse(serialize_job_posting(job))


@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def job_applications_collection(request):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    applications = JobApplication.objects.select_related("job", "job__owner", "applicant").filter(
        Q(applicant=acting_user) | Q(job__owner=acting_user)
    )
    return JsonResponse({"results": [serialize_job_application(item) for item in applications]})


@csrf_exempt
@require_http_methods(["PATCH", "OPTIONS"])
def job_application_detail(request, application_id):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    application = get_object_or_404(
        JobApplication.objects.select_related("job", "job__owner", "applicant"),
        pk=application_id,
    )
    data, error = marketplace_payload(request)
    if error:
        return error
    status = data.get("status")
    if not isinstance(status, str) or status not in JobApplication.Status.values:
        return json_error("status must be one of: " + ", ".join(JobApplication.Status.values))
    if application.job.owner_id == acting_user.id:
        transitions = {
            JobApplication.Status.PENDING: {
                JobApplication.Status.REVIEWING,
                JobApplication.Status.DECLINED,
            },
            JobApplication.Status.REVIEWING: {
                JobApplication.Status.SHORTLISTED,
                JobApplication.Status.DECLINED,
            },
            JobApplication.Status.SHORTLISTED: {
                JobApplication.Status.INTERVIEW,
                JobApplication.Status.DECLINED,
            },
            JobApplication.Status.INTERVIEW: {
                JobApplication.Status.OFFER,
                JobApplication.Status.DECLINED,
            },
            JobApplication.Status.OFFER: {
                JobApplication.Status.HIRED,
                JobApplication.Status.DECLINED,
            },
        }
        recipient = application.applicant
        allowed_statuses = {
            status for statuses in transitions.values() for status in statuses
        }
    elif application.applicant_id == acting_user.id:
        transitions = {
            JobApplication.Status.PENDING: {JobApplication.Status.WITHDRAWN},
        }
        recipient = application.job.owner
        allowed_statuses = {JobApplication.Status.WITHDRAWN}
    else:
        return forbidden()
    if status not in allowed_statuses:
        return forbidden()
    if status not in transitions.get(application.status, set()):
        return json_error("This status transition is not allowed", status=409)
    with transaction.atomic():
        application = JobApplication.objects.select_for_update().select_related(
            "job", "job__owner", "applicant"
        ).get(pk=application_id)
        job = JobPosting.objects.select_for_update().get(pk=application.job_id)
        if status not in transitions.get(application.status, set()):
            return json_error("This status transition is not allowed", status=409)
        if status == JobApplication.Status.HIRED and JobApplication.objects.filter(
            job=job,
            status=JobApplication.Status.HIRED,
        ).exclude(pk=application.id).exists():
            return json_error("This job has already been filled", status=409)
        record_marketplace_status(application, status, acting_user)
        if status == JobApplication.Status.HIRED:
            job.is_active = False
            job.save(update_fields=["is_active", "updated_at"])
            other_applications = JobApplication.objects.select_for_update().select_related(
                "applicant"
            ).filter(job=job).exclude(pk=application.id).exclude(
                status__in=[
                    JobApplication.Status.DECLINED,
                    JobApplication.Status.WITHDRAWN,
                    JobApplication.Status.JOB_TAKEN,
                ]
            )
            for other_application in other_applications:
                record_marketplace_status(
                    other_application,
                    JobApplication.Status.JOB_TAKEN,
                    acting_user,
                )
                notify_marketplace_status(
                    other_application.applicant,
                    "job_application_status",
                    JobApplication.Status.JOB_TAKEN,
                    other_application.id,
                    job.title,
                )
        notify_marketplace_status(
            recipient,
            "job_application_status",
            status,
            application.id,
            job.title,
        )
    return JsonResponse(serialize_job_application(application))


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def job_application_create(request, job_id):
    acting_user, auth_response = marketplace_authenticated_user(request)
    if auth_response:
        return auth_response
    job = get_object_or_404(JobPosting, pk=job_id)
    data, error = marketplace_payload(request)
    if error:
        return error
    cover_message, error = marketplace_text(data, "cover_message", 2000)
    if error:
        return error
    result, error = submit_job_application(job, acting_user, cover_message)
    if error:
        return error
    return JsonResponse(serialize_job_application(result), status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "DELETE", "OPTIONS"])
def property_detail(request, property_id):
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=property_id)
    if request.method == "GET":
        return JsonResponse(serialize_property(prop))

    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not can_manage_property(acting_user, prop):
        return forbidden()

    if request.method == "DELETE":
        prop.is_active = False
        prop.listing_status = Property.ListingStatus.ARCHIVED
        prop.save(update_fields=["is_active", "listing_status", "updated_at"])
        broadcast_property_change(prop, "archived")
        return JsonResponse(serialize_property(prop))

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    owner = prop.owner
    agent = prop.agent
    if data.get("owner_id") and is_admin(acting_user):
        owner = get_object_or_404(User, pk=data["owner_id"])
    if data.get("agent_id") is not None:
        if is_admin(acting_user) or acting_user.id == owner.id:
            agent = assigned_agent_for_landlord(owner, data.get("agent_id")) if data.get("agent_id") else None
            if data.get("agent_id") and agent is None:
                return json_error("agent_id must belong to an active agent created by this landlord")
        else:
            return forbidden()

    listing_status = data.get("listing_status", prop.listing_status) if is_admin(acting_user) else prop.listing_status
    validation_error = validate_listing_participants(owner, agent, listing_status)
    if validation_error:
        return json_error(validation_error)

    previous_state = {
        "availability_status": prop.availability_status,
        "monthly_rent": prop.monthly_rent,
        "is_live": _is_live_public_listing(prop),
    }
    try:
        apply_property_updates(prop, data, owner, agent, acting_user)
    except ValueError as exc:
        return json_error(str(exc), status=400)
    if (
        prop.property_type == Property.PropertyType.STUDENT
        and not prop.accommodation_institution.strip()
        and (
            "property_type" in data
            or "accommodation_institution" in data
        )
    ):
        return json_error(
            "Choose the university, college, or polytechnic this accommodation serves.",
            status=400,
        )
    if (
        {"stays", "venues"} & set(prop.listing_categories)
        and prop.listing_intent != Property.ListingIntent.RENT
    ):
        return json_error("Stays and venues must be listed for rent", status=400)
    prop.save()
    payload = serialize_property(prop)
    if settings.AI_ASSISTED_REVIEW_ENABLED:
        ai_review = review_listing_payload(
            {
                "title": prop.title,
                "description": prop.description,
                "address": prop.address,
                "city": prop.city,
                "suburb": prop.suburb,
                "monthly_rent": prop.monthly_rent,
                "deposit_required": prop.deposit_required,
                "latitude": prop.latitude,
                "longitude": prop.longitude,
                "photos": list(prop.photos.values_list("id", flat=True)),
            },
            owner,
        )
        payload["ai_review"] = serialize_ai_analysis(record_ai_analysis(ai_review, "property", prop.id))
    _notify_property_lifecycle_events(prop, previous_state)
    broadcast_property_change(prop, "updated")
    return JsonResponse(payload)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_view(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    return JsonResponse({"views_count": record_property_view(prop)})


@csrf_exempt
@require_http_methods(["GET", "POST", "DELETE", "OPTIONS"])
def property_like(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if request.method == "GET":
        return JsonResponse({
            "property_id": prop.id,
            "liked": PropertyLike.objects.filter(property=prop, user=acting_user).exists(),
            "likes_count": prop.likes.count(),
        })
    if request.method == "DELETE":
        PropertyLike.objects.filter(property=prop, user=acting_user).delete()
        liked = False
    else:
        PropertyLike.objects.get_or_create(property=prop, user=acting_user)
        liked = True
    broadcast_property_engagement(prop, "like_updated")
    return JsonResponse({
        "property_id": prop.id,
        "liked": liked,
        "likes_count": prop.likes.count(),
    }, status=201 if request.method == "POST" else 200)


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def property_comments_collection(request, property_id):
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not (is_publicly_contactable_listing(prop) or can_manage_property(acting_user, prop)):
        return forbidden()

    if request.method == "GET":
        comments = PropertyComment.objects.filter(property=prop).select_related("author").order_by("-created_at")[:200]
        return JsonResponse({"results": [serialize_property_comment(comment) for comment in comments]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    body = str(data.get("body") or "").strip()
    if not body:
        return json_error("Comment body is required")
    if len(body) > 1200:
        return json_error("Comment body must be 1200 characters or fewer")

    parent = None
    parent_id = data.get("parent_id")
    if parent_id:
        parent = get_object_or_404(PropertyComment, pk=parent_id, property=prop)

    comment = PropertyComment.objects.create(
        property=prop,
        author=acting_user,
        parent=parent,
        body=body,
        media_url=str(data.get("media_url") or data.get("mediaUri") or "").strip()[:500],
    )
    broadcast_property_engagement(prop, "comment_created")
    return JsonResponse(serialize_property_comment(comment), status=201)


@csrf_exempt
@require_http_methods(["PATCH", "DELETE", "OPTIONS"])
def property_comment_detail(request, property_id, comment_id):
    prop = get_object_or_404(Property, pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    comment = get_object_or_404(PropertyComment, pk=comment_id, property=prop)
    can_manage = can_manage_property(acting_user, prop)
    if comment.author_id != acting_user.id and not can_manage and not is_admin(acting_user):
        return forbidden()
    if request.method == "DELETE":
        comment.delete()
        broadcast_property_engagement(prop, "comment_deleted")
        return JsonResponse({"deleted": True, "comment_id": comment_id})
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    body = str(data.get("body") or "").strip()
    if not body:
        return json_error("Comment body is required")
    if len(body) > 1200:
        return json_error("Comment body must be 1200 characters or fewer")
    comment.body = body
    comment.save(update_fields=["body", "updated_at"])
    broadcast_property_engagement(prop, "comment_updated")
    return JsonResponse(serialize_property_comment(comment))


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_photos_collection(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not can_manage_property(acting_user, prop):
        return forbidden()
    data = request_data(request)
    if prop.photos.count() >= MAX_PROPERTY_PHOTOS:
        return json_error(f"A property can have a maximum of {MAX_PROPERTY_PHOTOS} photos", status=400)
    image_file = request.FILES.get("image") if hasattr(request, "FILES") else None
    try:
        image_file = optimize_image_upload(validate_upload(image_file, allowed_types=IMAGE_MIME_TYPES, max_bytes=MAX_IMAGE_BYTES, label="Property photo")) if image_file else None
    except MediaValidationError as exc:
        return json_error(str(exc))
    photo = PropertyPhoto.objects.create(
        property=prop,
        image=image_file,
        caption=data.get("caption", ""),
        sort_order=int(data.get("sort_order", prop.photos.count())),
    )
    asset = register_media_asset(acting_user, photo.image, scope=MediaAsset.Scope.PROPERTY, source_model="property_photo", source_id=photo.id, access=MediaAsset.Access.PUBLIC, original_name=data.get("caption") or "property_photo", mime_type="image/jpeg") if photo.image else None
    payload = serialize_property_photo(photo)
    if asset:
        payload["media_asset"] = serialize_media_asset(asset, include_private_url=True)
    broadcast_property_change(prop, "media_updated")
    return JsonResponse(payload, status=201)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_videos_collection(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not can_manage_property(acting_user, prop):
        return forbidden()
    data = request_data(request)
    video_file = request.FILES.get("video") if hasattr(request, "FILES") else None
    try:
        validate_upload(video_file, allowed_types=VIDEO_MIME_TYPES, max_bytes=MAX_VIDEO_BYTES, label="Property video") if video_file else None
    except MediaValidationError as exc:
        return json_error(str(exc))
    video = PropertyVideo.objects.create(
        property=prop,
        video=video_file,
        external_url=data.get("external_url", ""),
        caption=data.get("caption", ""),
    )
    asset = register_media_asset(acting_user, video.video, scope=MediaAsset.Scope.PROPERTY, source_model="property_video", source_id=video.id, access=MediaAsset.Access.PUBLIC, original_name=data.get("caption") or "property_video", mime_type=getattr(video_file, "content_type", "")) if video.video else None
    payload = serialize_property_video(video)
    if asset:
        payload["media_asset"] = serialize_media_asset(asset, include_private_url=True)
    broadcast_property_change(prop, "media_updated")
    return JsonResponse(payload, status=201)


@csrf_exempt
@require_http_methods(["GET", "POST", "DELETE", "OPTIONS"])
def saved_properties_collection(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    saved = SavedProperty.objects.filter(property=prop, tenant=acting_user).first()
    if request.method == "GET":
        return JsonResponse({"saved": saved is not None, "property_id": prop.id, "saved_count": prop.saved_by.count()})
    if request.method == "DELETE":
        if saved:
            saved.delete()
        prop.saved_count = prop.saved_by.count()
        prop.save(update_fields=["saved_count"])
        broadcast_property_change(prop, "saved_updated")
        return JsonResponse({"saved": False, "property_id": prop.id, "saved_count": prop.saved_count})
    saved, _ = SavedProperty.objects.get_or_create(property=prop, tenant=acting_user)
    prop.saved_count = prop.saved_by.count()
    prop.save(update_fields=["saved_count"])
    broadcast_property_change(prop, "saved_updated")
    return JsonResponse({"id": saved.id, "property_id": prop.id, "tenant_id": acting_user.id, "saved_count": prop.saved_count}, status=201)

@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def saved_reserved_properties_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    now = timezone.now()
    PropertyHold.objects.filter(
        tenant=acting_user,
        released_at__isnull=True,
        expires_at__lte=now,
    ).update(released_at=now)
    saved_ids = set(SavedProperty.objects.filter(tenant=acting_user).values_list("property_id", flat=True))
    held_ids = set(PropertyHold.objects.filter(
        tenant=acting_user,
        released_at__isnull=True,
        expires_at__gt=now,
    ).values_list("property_id", flat=True))
    properties = Property.objects.filter(
        Q(id__in=saved_ids) | Q(id__in=held_ids),
    ).select_related("owner", "agent").prefetch_related("photos", "videos")
    results = []
    for prop in properties.order_by("-updated_at"):
        payload = serialize_property(prop)
        payload["saved"] = prop.id in saved_ids
        payload["reserved"] = prop.id in held_ids
        results.append(payload)
    return JsonResponse({"results": results})


def _require_tenant(request):
    return require_authenticated(request)


def _is_live_public_listing(prop):
    return (
        prop.is_active
        and prop.listing_status == Property.ListingStatus.VERIFIED
        and prop.owner.is_verified
        and prop.availability_status == Property.AvailabilityStatus.AVAILABLE
        and (prop.agent_id is None or prop.agent.is_verified)
    )


def _notify_tenants_about_property_event(prop, kind, message):
    tenant_ids = list(
        User.objects.filter(role=User.Roles.TENANT, is_active=True)
        .exclude(pk=prop.owner_id)
        .values_list("id", flat=True)
    )
    if not tenant_ids:
        return
    payload = {
        "kind": kind,
        "property_id": str(prop.id),
        "title": prop.title,
        "monthly_rent": str(prop.monthly_rent),
        "message": message,
    }
    for tenant_id in tenant_ids:
        broadcast_to_user(tenant_id, "notification.created", payload)
    send_push_to_users(
        tenant_ids,
        title="Property24",
        body=message,
        data={"kind": kind, "property_id": str(prop.id)},
        actor=prop.owner,
        event_type="push_property_notification_sent",
    )


def _notify_property_lifecycle_events(prop, previous_state):
    if not _is_live_public_listing(prop):
        return
    returned_to_market = (
        previous_state["availability_status"] != Property.AvailabilityStatus.AVAILABLE
        and prop.availability_status == Property.AvailabilityStatus.AVAILABLE
    )
    if returned_to_market:
        _notify_tenants_about_property_event(
            prop,
            "property.back_on_market",
            f"Back on the market: {prop.title}",
        )
    elif not previous_state["is_live"]:
        _notify_tenants_about_property_event(
            prop,
            "property.new_listing",
            f"New property listed: {prop.title}",
        )
    if (
        previous_state["is_live"]
        and prop.monthly_rent < previous_state["monthly_rent"]
    ):
        _notify_price_drop(
            prop,
            previous_state["monthly_rent"],
        )


def _notify_price_drop(prop, previous_price):
    saved_tenant_ids = set(
        SavedProperty.objects.filter(property=prop, tenant__is_active=True)
        .values_list("tenant_id", flat=True)
        .distinct()
    )
    matched_searches = []
    for search in SavedSearch.objects.filter(
        tenant__role=User.Roles.TENANT,
        tenant__is_active=True,
        is_active=True,
    ).select_related("tenant"):
        match, _ = _record_saved_search_match(search, prop)
        if match is not None:
            matched_searches.append(search)
    search_names_by_tenant = {}
    for search in matched_searches:
        search_names_by_tenant.setdefault(search.tenant_id, []).append(search.name)
    tenant_ids = sorted(saved_tenant_ids | set(search_names_by_tenant))
    if not tenant_ids:
        return
    old_price = _format_property_price(previous_price)
    new_price = _format_property_price(prop.monthly_rent)
    for tenant_id in tenant_ids:
        if tenant_id in saved_tenant_ids:
            message = (
                f"Price dropped! {prop.title} you saved has dropped "
                f"from ${old_price} to ${new_price}."
            )
        else:
            search_name = search_names_by_tenant[tenant_id][0]
            message = (
                f"Price dropped! {prop.title} now matches your saved search "
                f"“{search_name}” at ${new_price} (was ${old_price})."
            )
        broadcast_to_user(
            tenant_id,
            "notification.created",
            {
                "kind": "property.price_reduced",
                "property_id": str(prop.id),
                "title": prop.title,
                "old_price": old_price,
                "new_price": new_price,
                "message": message,
            },
        )
    send_push_to_users(
        tenant_ids,
        title="Price dropped!",
        body=f"{prop.title}: ${old_price} → ${new_price}",
        data={
            "kind": "property.price_reduced",
            "property_id": str(prop.id),
            "old_price": old_price,
            "new_price": new_price,
        },
        actor=prop.owner,
        event_type="push_property_price_drop",
    )


def _format_property_price(value):
    return f"{value:.2f}".rstrip("0").rstrip(".")


def _serialize_neighborhood(profile):
    if profile is None:
        return {
            "available": False,
            "status": "not_available",
            "message": "No reviewed neighbourhood data is available yet.",
        }
    now = timezone.now()
    current = bool(
        profile.verified_at
        and (profile.expires_at is None or profile.expires_at >= now)
        and profile.source_name
    )
    return {
        "available": current,
        "status": "current" if current else "needs_refresh",
        "water_reliability": profile.water_reliability,
        "safety_score": profile.safety_score,
        "commute_to_cbd_minutes": profile.commute_to_cbd_minutes,
        "amenities": profile.amenities,
        "source_name": profile.source_name,
        "source_url": profile.source_url,
        "verified_at": profile.verified_at.isoformat() if profile.verified_at else None,
        "expires_at": profile.expires_at.isoformat() if profile.expires_at else None,
    }


def _neighborhood_for_property(prop):
    if hasattr(prop, "_prefetched_neighbourhood_profile"):
        return prop._prefetched_neighbourhood_profile
    return NeighborhoodProfile.objects.filter(
        city__iexact=prop.city.strip(),
        suburb__iexact=prop.suburb.strip(),
    ).first()


def _search_matches_property(query, prop):
    """Use the same non-negotiable facts as AI search before generating an alert."""
    intent = parse_search_intent(query)
    if not _is_live_public_listing(prop):
        return None
    if prop.listing_intent != intent["intent"]:
        return None
    if intent.get("city") and prop.city.lower() != intent["city"].lower():
        return None
    if intent.get("property_type") and prop.property_type != intent["property_type"]:
        return None
    if intent.get("bedrooms_min") and prop.bedrooms < intent["bedrooms_min"]:
        return None
    if intent.get("budget_max"):
        budget = as_decimal(intent["budget_max"])
        if budget is not None and prop.monthly_rent > budget:
            return None
    intent, ranked = rank_property_candidates(query, [prop], limit=1)
    if not ranked:
        return None
    candidate = ranked[0]
    return candidate if candidate["score"] >= 55 else None


def _saved_search_matches_property(saved_search, prop):
    criteria = saved_search.criteria or {}
    if criteria.get("mode") != "structured":
        return _search_matches_property(saved_search.query, prop)
    if not _is_live_public_listing(prop):
        return None
    if prop.listing_intent != criteria.get(
        "intent",
        criteria.get("listing_intent", Property.ListingIntent.RENT),
    ):
        return None
    locations = criteria.get("locations") or []
    location = str(criteria.get("location") or "").strip()
    if location and location not in locations:
        locations = [*locations, location]
    locations = {str(value).strip().casefold() for value in locations if str(value).strip()}
    if (
        locations
        and not criteria.get("flexibility", {}).get("location", False)
        and prop.city.strip().casefold() not in locations
        and prop.suburb.strip().casefold() not in locations
    ):
        return None
    bedrooms_min = criteria.get("min_bedrooms", criteria.get("bedrooms_min"))
    bedrooms_max = criteria.get("max_bedrooms")
    if not criteria.get("flexibility", {}).get("bedrooms", False):
        if bedrooms_min is not None and prop.bedrooms < bedrooms_min:
            return None
        if bedrooms_max is not None and prop.bedrooms > bedrooms_max:
            return None
    rent_min = as_decimal(criteria.get("min_price", criteria.get("rent_min")))
    if (
        rent_min is not None
        and not criteria.get("flexibility", {}).get("budget", False)
        and prop.monthly_rent < rent_min
    ):
        return None
    rent_max = as_decimal(criteria.get("max_price", criteria.get("rent_max")))
    if (
        rent_max is not None
        and not criteria.get("flexibility", {}).get("budget", False)
        and prop.monthly_rent > rent_max
    ):
        return None
    property_type = criteria.get("property_type")
    if (
        property_type
        and not criteria.get("flexibility", {}).get("property_type", False)
        and prop.property_type != property_type
    ):
        return None
    from .property_search import _amenity_present

    if any(
        not _amenity_present(prop, amenity)
        for amenity in criteria.get("required_amenities", [])
    ):
        return None
    listing_text = " ".join(
        [prop.title, prop.description, prop.address, prop.city, prop.suburb]
    ).casefold()
    if any(
        str(keyword).casefold() not in listing_text
        for keyword in criteria.get("required_keywords", [])
    ):
        return None
    if criteria.get("move_in_date") and prop.available_from:
        year, month = (
            int(value) for value in criteria["move_in_date"].split("-")
        )
        if (prop.available_from.year, prop.available_from.month) > (year, month):
            return None
    return {"score": 100}


def _record_saved_search_match(saved_search, prop):
    candidate = _saved_search_matches_property(saved_search, prop)
    if candidate is None:
        return None, False
    match, created = SavedSearchMatch.objects.get_or_create(
        saved_search=saved_search,
        property=prop,
        defaults={"match_score": candidate["score"]},
    )
    if not created and match.match_score != candidate["score"]:
        match.match_score = candidate["score"]
        match.save(update_fields=["match_score", "last_matched_at"])
    return match, created


def _notify_saved_search_matches(prop):
    if not _is_live_public_listing(prop):
        return
    searches = SavedSearch.objects.filter(
        tenant__role=User.Roles.TENANT,
        is_active=True,
    ).select_related("tenant")
    for saved_search in searches.iterator():
        match, created = _record_saved_search_match(saved_search, prop)
        if created:
            message = f"New property matching your search “{saved_search.name}”: {prop.title}"
            broadcast_to_user(
                saved_search.tenant_id,
                "notification.created",
                {
                    "kind": "saved_search.match",
                    "saved_search_id": str(saved_search.id),
                    "property_id": str(prop.id),
                    "match_score": match.match_score,
                    "title": prop.title,
                    "monthly_rent": str(prop.monthly_rent),
                    "message": message,
                },
            )
            send_push_to_users(
                [saved_search.tenant_id],
                title="New property matching your search",
                body=f"{prop.title} · ${_format_property_price(prop.monthly_rent)}",
                data={
                    "kind": "saved_search.match",
                    "saved_search_id": str(saved_search.id),
                    "property_id": str(prop.id),
                },
                actor=prop.owner,
                event_type="push_saved_search_match",
            )


def _comparison_suggestions(properties, excluded_ids, limit=3):
    if not properties:
        return []
    selected = list(properties)
    anchor = selected[-1]
    candidates = Property.objects.select_related("owner", "agent").prefetch_related("photos", "videos").filter(
        is_active=True,
        listing_status=Property.ListingStatus.VERIFIED,
        owner__is_verified=True,
        availability_status=Property.AvailabilityStatus.AVAILABLE,
    ).filter(Q(agent__isnull=True) | Q(agent__is_verified=True)).exclude(pk__in=excluded_ids)
    suggestions = []
    for candidate in candidates.order_by("-updated_at")[:250]:
        score = 0
        reasons = []
        if candidate.city.lower() == anchor.city.lower():
            score += 28
            reasons.append("same city")
        if candidate.suburb.lower() == anchor.suburb.lower():
            score += 18
            reasons.append("same suburb")
        if candidate.property_type == anchor.property_type:
            score += 20
            reasons.append("same property type")
        if abs(candidate.bedrooms - anchor.bedrooms) <= 1:
            score += 14
            reasons.append("similar bedroom count")
        anchor_rent = float(anchor.monthly_rent or 0)
        candidate_rent = float(candidate.monthly_rent or 0)
        if anchor_rent and abs(candidate_rent - anchor_rent) / anchor_rent <= 0.15:
            score += 12
            reasons.append("similar price")
        if property_insights(candidate)["trust_score"] >= 75:
            score += 8
            reasons.append("strong trust signals")
        if score >= 35:
            suggestions.append({"property": candidate, "score": min(score, 100), "reasons": reasons[:3]})
    return sorted(suggestions, key=lambda item: (-item["score"], -item["property"].updated_at.timestamp()))[:limit]


def _serialize_saved_search(saved_search):
    latest_match = saved_search.matches.select_related("property").order_by("-last_matched_at").first()
    return {
        "id": str(saved_search.id),
        "name": saved_search.name,
        "query": saved_search.query,
        "criteria": saved_search.criteria,
        "is_active": saved_search.is_active,
        "match_count": saved_search.matches.count(),
        "latest_match_at": latest_match.last_matched_at.isoformat() if latest_match else None,
        "created_at": saved_search.created_at.isoformat(),
        "updated_at": saved_search.updated_at.isoformat(),
    }


@csrf_exempt
@require_http_methods(["GET", "POST", "DELETE", "OPTIONS"])
def property_comparisons_collection(request):
    tenant, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if tenant.role not in PUBLIC_ACCOUNT_ROLES:
        if request.method == "GET":
            return JsonResponse({"results": [], "suggestions": []})
        return forbidden()
    comparisons = PropertyComparison.objects.filter(tenant=tenant).select_related(
        "property__owner", "property__agent"
    ).prefetch_related("property__photos", "property__videos")
    if request.method == "DELETE":
        comparisons.delete()
        broadcast_to_user(tenant.id, "comparison.changed", {"action": "cleared"})
        return JsonResponse({"cleared": True})
    if request.method == "POST":
        data = request_json(request)
        if data is None:
            return json_error("Invalid JSON body")
        prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=data.get("property_id"))
        if not _is_live_public_listing(prop):
            return json_error("Only live, verified listings can be compared", status=409)
        comparison = comparisons.filter(property=prop).first()
        if comparison:
            comparison.delete()
            action = "removed"
        else:
            if comparisons.count() >= 3:
                return json_error("Choose up to three homes to compare", status=409)
            PropertyComparison.objects.create(tenant=tenant, property=prop)
            action = "added"
        broadcast_to_user(
            tenant.id,
            "comparison.changed",
            {"action": action, "property_id": prop.id},
        )
        comparisons = PropertyComparison.objects.filter(tenant=tenant).select_related(
            "property__owner", "property__agent"
        ).prefetch_related("property__photos", "property__videos")
    selected = [entry.property for entry in comparisons]
    suggestions = _comparison_suggestions(selected, {prop.id for prop in selected})
    return JsonResponse({
        "results": [serialize_property(prop) for prop in selected],
        "suggestions": [
            {
                "property": serialize_property(item["property"]),
                "score": item["score"],
                "reasons": item["reasons"],
            }
            for item in suggestions
        ],
    })


def _normalize_saved_search_criteria(criteria):
    if not isinstance(criteria, dict):
        raise ValueError("criteria must be an object")
    normalized = {"mode": "structured"}
    locations = criteria.get("locations") or []
    if not isinstance(locations, list):
        raise ValueError("locations must be a list")
    normalized_locations = list(dict.fromkeys(
        str(value).strip()[:100]
        for value in locations
        if str(value).strip()
    ))[:8]
    location = str(criteria.get("location") or "").strip()
    if len(location) > 100:
        raise ValueError("location must be 100 characters or fewer")
    if location:
        normalized["location"] = location
    if normalized_locations:
        normalized["locations"] = normalized_locations
    bedrooms_min_value = criteria.get("min_bedrooms", criteria.get("bedrooms_min"))
    if bedrooms_min_value not in (None, ""):
        try:
            bedrooms_min = int(bedrooms_min_value)
        except (TypeError, ValueError):
            raise ValueError("bedrooms_min must be a whole number") from None
        if bedrooms_min < 0 or bedrooms_min > 20:
            raise ValueError("bedrooms_min must be between 0 and 20")
        normalized["bedrooms_min"] = bedrooms_min
    bedrooms_max_value = criteria.get("max_bedrooms")
    if bedrooms_max_value not in (None, ""):
        try:
            bedrooms_max = int(bedrooms_max_value)
        except (TypeError, ValueError):
            raise ValueError("bedrooms_max must be a whole number") from None
        if bedrooms_max < 0 or bedrooms_max > 20:
            raise ValueError("bedrooms_max must be between 0 and 20")
        normalized["max_bedrooms"] = bedrooms_max
    for source_key, normalized_key in (
        ("min_price", "rent_min"),
        ("max_price", "rent_max"),
    ):
        value = criteria.get(source_key, criteria.get(normalized_key))
        if value in (None, ""):
            continue
        try:
            amount = Decimal(str(value).replace(",", "").replace("$", "").strip())
        except (InvalidOperation, TypeError, ValueError):
            raise ValueError(f"{normalized_key} must be a valid amount") from None
        if not amount.is_finite() or amount < 0:
            raise ValueError(f"{normalized_key} must be a non-negative amount")
        normalized[normalized_key] = str(amount)
    if (
        normalized.get("rent_min") is not None
        and normalized.get("rent_max") is not None
        and Decimal(normalized["rent_min"]) > Decimal(normalized["rent_max"])
    ):
        raise ValueError("rent_min must not be greater than rent_max")
    property_type = str(criteria.get("property_type") or "").strip().lower()
    if property_type == "apartment":
        property_type = "flat"
    valid_types = {value for value, _ in Property.PropertyType.choices}
    if property_type and property_type not in valid_types:
        raise ValueError("property_type is not supported")
    if property_type:
        normalized["property_type"] = property_type
    intent = str(
        criteria.get("intent", criteria.get("listing_intent"))
        or Property.ListingIntent.RENT
    ).strip().lower()
    if intent not in {value for value, _ in Property.ListingIntent.choices}:
        raise ValueError("intent must be rent or sale")
    normalized["intent"] = intent
    from .property_search import AMENITY_ALIASES

    for key in ("required_amenities", "preferred_amenities"):
        values = criteria.get(key) or []
        if not isinstance(values, list):
            raise ValueError(f"{key} must be a list")
        normalized[key] = list(dict.fromkeys(
            str(value).strip().lower()
            for value in values
            if str(value).strip().lower() in AMENITY_ALIASES
        ))
    required_keywords = criteria.get("required_keywords") or []
    if not isinstance(required_keywords, list):
        raise ValueError("required_keywords must be a list")
    normalized["required_keywords"] = list(dict.fromkeys(
        str(value).strip()[:80]
        for value in required_keywords
        if str(value).strip()
    ))[:10]
    flexibility = criteria.get("flexibility") or {}
    if not isinstance(flexibility, dict):
        raise ValueError("flexibility must be an object")
    normalized["flexibility"] = {
        key: bool(flexibility.get(key, False))
        for key in ("budget", "location", "bedrooms", "property_type")
    }
    if criteria.get("move_in_date"):
        move_in_date = str(criteria["move_in_date"]).strip()
        if not re.fullmatch(r"\d{4}-(?:0[1-9]|1[0-2])", move_in_date):
            raise ValueError("move_in_date must use YYYY-MM")
        normalized["move_in_date"] = move_in_date
    keywords = criteria.get("keywords") or []
    if not isinstance(keywords, list):
        raise ValueError("keywords must be a list")
    normalized["keywords"] = list(dict.fromkeys(
        str(value).strip()[:80]
        for value in keywords
        if str(value).strip()
    ))[:10]
    if (
        normalized.get("bedrooms_min") is not None
        and normalized.get("max_bedrooms") is not None
        and normalized["bedrooms_min"] > normalized["max_bedrooms"]
    ):
        raise ValueError("bedrooms_min must not exceed bedrooms_max")
    has_criteria = any([
        location,
        normalized_locations,
        normalized.get("bedrooms_min") is not None,
        normalized.get("max_bedrooms") is not None,
        normalized.get("rent_min") is not None,
        normalized.get("rent_max") is not None,
        normalized.get("property_type"),
        normalized["required_amenities"],
        normalized["preferred_amenities"],
        normalized["required_keywords"],
        normalized.get("move_in_date"),
        normalized["keywords"],
    ])
    if not has_criteria:
        raise ValueError("At least one search criterion is required")
    return normalized


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def saved_searches_collection(request):
    tenant, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if tenant.role not in PUBLIC_ACCOUNT_ROLES:
        if request.method == "GET":
            return JsonResponse({"results": []})
        return forbidden()
    if request.method == "GET":
        searches = SavedSearch.objects.filter(tenant=tenant).prefetch_related("matches")
        return JsonResponse({"results": [_serialize_saved_search(item) for item in searches]})
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    query = str(data.get("query") or "").strip()
    if not query:
        return json_error("query is required")
    if len(query) > 500:
        return json_error("query must be 500 characters or fewer")
    try:
        criteria = (
            _normalize_saved_search_criteria(data["criteria"])
            if "criteria" in data
            else parse_search_intent(query)
        )
    except ValueError as exc:
        return json_error(str(exc))
    name = str(data.get("name") or query).strip()[:80]
    saved_search, created = SavedSearch.objects.get_or_create(
        tenant=tenant,
        query=query,
        defaults={"name": name, "criteria": criteria},
    )
    if not created:
        saved_search.name = name
        saved_search.criteria = criteria
        saved_search.is_active = True
        saved_search.save(update_fields=["name", "criteria", "is_active", "updated_at"])
    live_properties = Property.objects.select_related("owner", "agent").prefetch_related("photos", "videos").filter(
        is_active=True,
        listing_status=Property.ListingStatus.VERIFIED,
        owner__is_verified=True,
        availability_status=Property.AvailabilityStatus.AVAILABLE,
    ).filter(Q(agent__isnull=True) | Q(agent__is_verified=True))
    for prop in live_properties.iterator(chunk_size=100):
        _record_saved_search_match(saved_search, prop)
    broadcast_to_user(tenant.id, "saved_searches.changed", {})
    return JsonResponse(_serialize_saved_search(saved_search), status=201 if created else 200)


@csrf_exempt
@require_http_methods(["PATCH", "DELETE", "OPTIONS"])
def saved_search_detail(request, search_id):
    tenant, auth_response = _require_tenant(request)
    if auth_response:
        return auth_response
    saved_search = get_object_or_404(SavedSearch, pk=search_id, tenant=tenant)
    if request.method == "DELETE":
        saved_search.delete()
        broadcast_to_user(tenant.id, "saved_searches.changed", {})
        return JsonResponse({"deleted": True, "id": str(search_id)})
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    if "name" in data:
        saved_search.name = str(data["name"] or "").strip()[:80] or saved_search.name
    if "is_active" in data:
        saved_search.is_active = to_bool(data["is_active"])
    if "criteria" in data:
        try:
            saved_search.criteria = _normalize_saved_search_criteria(data["criteria"])
        except ValueError as exc:
            return json_error(str(exc))
    saved_search.save(update_fields=["name", "is_active", "criteria", "updated_at"])
    broadcast_to_user(tenant.id, "saved_searches.changed", {})
    return JsonResponse(_serialize_saved_search(saved_search))


@require_http_methods(["GET", "OPTIONS"])
def property_comparison_suggestions(request, property_id):
    tenant, auth_response = _require_tenant(request)
    if auth_response:
        return auth_response
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=property_id)
    if not _is_live_public_listing(prop):
        return json_error("This listing is not available for comparison", status=409)
    selected_ids = set(
        PropertyComparison.objects.filter(tenant=tenant).values_list("property_id", flat=True)
    )
    selected_ids.add(prop.id)
    suggestions = _comparison_suggestions([prop], selected_ids)
    return JsonResponse({"results": [
        {"property": serialize_property(item["property"]), "score": item["score"], "reasons": item["reasons"]}
        for item in suggestions
    ]})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_affordability(request, property_id):
    tenant, auth_response = _require_tenant(request)
    if auth_response:
        return auth_response
    prop = get_object_or_404(Property, pk=property_id)
    if not _is_live_public_listing(prop):
        return json_error("This listing is no longer available", status=409)
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    monthly_income = parse_decimal(data.get("monthly_income"), "monthly_income")
    monthly_commitments = parse_decimal(data.get("monthly_commitments") or 0, "monthly_commitments")
    savings_available = parse_decimal(data.get("savings_available") or 0, "savings_available")
    if monthly_income <= 0:
        return json_error("monthly_income must be greater than zero")
    if monthly_commitments < 0 or savings_available < 0:
        return json_error("Commitments and savings cannot be negative")
    monthly_housing_cost = prop.monthly_rent
    disposable_income = max(Decimal("0"), monthly_income - monthly_commitments)
    move_in_total = prop.monthly_rent + prop.deposit_required
    rent_to_income = (monthly_housing_cost / monthly_income * 100).quantize(Decimal("0.1"))
    rent_to_disposable = (
        (monthly_housing_cost / disposable_income * 100).quantize(Decimal("0.1"))
        if disposable_income > 0 else None
    )
    savings_shortfall = max(Decimal("0"), move_in_total - savings_available)
    return JsonResponse({
        "property_id": str(prop.id),
        "monthly_rent": str(prop.monthly_rent),
        "deposit_required": str(prop.deposit_required),
        "other_move_in_fees": "0.00",
        "other_move_in_fees_status": "not_provided",
        "move_in_total": str(move_in_total),
        "monthly_income": str(monthly_income),
        "monthly_commitments": str(monthly_commitments),
        "disposable_income": str(disposable_income),
        "rent_to_income_percent": str(rent_to_income),
        "rent_to_disposable_percent": str(rent_to_disposable) if rent_to_disposable is not None else None,
        "savings_shortfall": str(savings_shortfall),
        "assessment": "comfortable" if rent_to_income <= 30 and savings_shortfall == 0 else "stretched" if rent_to_income <= 40 else "high_risk",
    })


@require_http_methods(["GET", "OPTIONS"])
def property_neighborhood(request, property_id):
    prop = get_object_or_404(Property, pk=property_id)
    return JsonResponse({"property_id": str(prop.id), "neighborhood": _serialize_neighborhood(_neighborhood_for_property(prop))})


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def applications_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        applications = Application.objects.select_related("property", "tenant").order_by("-created_at")
        if not is_admin(acting_user):
            applications = applications.filter(
                Q(tenant=acting_user) | Q(property__in=user_properties(acting_user))
            )
        return JsonResponse({"results": [serialize_application(item) for item in applications]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    prop = get_object_or_404(Property, pk=data.get("property_id"))
    tenant = acting_user
    if prop.owner_id == acting_user.id:
        return json_error("You cannot apply to your own listing", status=400)
    active_hold = PropertyHold.objects.filter(
        property=prop,
        released_at__isnull=True,
        expires_at__gt=timezone.now(),
    ).first()
    if active_hold and active_hold.tenant_id != tenant.id:
        return json_error(
            "This property is currently held by another tenant. Please try again later.",
            status=409,
        )
    lifecycle_errors = application_lifecycle_errors(tenant, prop)
    if lifecycle_errors:
        return json_error("Applications unlock after the physical viewing is completed", status=409, errors=lifecycle_errors)
    ai_score = None
    score = data.get("score")
    if score is None and settings.AI_ASSISTED_REVIEW_ENABLED:
        ai_score = score_application_payload({**data, "monthly_rent": prop.monthly_rent}, tenant)
        score = ai_score["score"]
    application, _ = Application.objects.update_or_create(
        property=prop,
        tenant=tenant,
        defaults={
            "status": data.get("status", Application.Status.SUBMITTED),
            "score": int(score or 0),
            "message": data.get("message", ""),
        },
    )
    payload = serialize_application(application)
    for recipient_id in {tenant.id, prop.owner_id, prop.agent_id} - {None}:
        broadcast_to_user(recipient_id, "notification.created", {"kind": "application", "application_id": application.id, "property_id": prop.id})
    if ai_score:
        payload["ai_score"] = serialize_ai_analysis(record_ai_analysis(ai_score, "application", application.id))
    return JsonResponse(payload, status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "OPTIONS"])
def application_detail(request, application_id):
    application = get_object_or_404(Application.objects.select_related("property", "tenant"), pk=application_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not (is_admin(acting_user) or application.tenant_id == acting_user.id or can_manage_property(acting_user, application.property)):
        return forbidden()

    if request.method == "GET":
        return JsonResponse(serialize_application(application))

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")

    if application.tenant_id == acting_user.id:
        allowed = {"message", "status"}
        if set(data.keys()) - allowed:
            return forbidden()
        if data.get("status") and normalise_choice(data["status"], Application.Status, application.status) != Application.Status.WITHDRAWN:
            return json_error("Tenants can only withdraw their own applications")
    if data.get("status"):
        application.status = normalise_choice(data["status"], Application.Status, application.status)
    if data.get("score") is not None:
        application.score = int(data["score"])
    if data.get("message") is not None:
        application.message = data["message"]
    application.save()
    for recipient_id in [application.tenant_id, application.property.owner_id, application.property.agent_id]:
        if recipient_id:
            broadcast_to_user(recipient_id, "notification.created", {"kind": "application.updated", "application_id": application.id, "property_id": application.property_id})
    return JsonResponse(serialize_application(application))


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def ai_listing_review(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not can_list_properties(acting_user) and not is_admin(acting_user):
        return json_error("Enable property listings before reviewing a listing", status=403)
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    owner = User.objects.filter(pk=data.get("owner_id")).first() if data.get("owner_id") else None
    result = review_listing_payload(data, owner)
    return JsonResponse({"result": result})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def ai_application_score(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    tenant = User.objects.filter(pk=data.get("tenant_id")).first() if data.get("tenant_id") else None
    return JsonResponse({"result": score_application_payload(data, tenant)})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_email_otp(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    email = normalize_email(data.get("email"))
    email_error = validate_email_field(email, required=True)
    if email_error:
        return json_error(email_error)
    if User.objects.exclude(pk=acting_user.pk).filter(email__iexact=email).exists():
        return json_error("An account with this email already exists")
    EmailVerificationOTP.objects.filter(user=acting_user, email=email, status=EmailVerificationOTP.Status.PENDING).update(status=EmailVerificationOTP.Status.EXPIRED)
    otp_code = get_random_string(6, allowed_chars="0123456789")
    challenge = EmailVerificationOTP.objects.create(
        user=acting_user,
        email=email,
        code_hash=hash_otp(otp_code),
        sent_to=email,
        expires_at=timezone.now() + timedelta(minutes=5),
    )
    delivered = send_verification_otp_email(email, otp_code)
    if not delivered:
        challenge.status = EmailVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error("OTP email delivery is not configured", status=503)
    return JsonResponse(
        {
            "otp_required": True,
            "challenge_id": str(challenge.id),
            "email": mask_email(email),
            "delivery_channel": "email",
            "expires_in_seconds": 300,
            "message": "OTP sent to your email",
        },
        status=201,
    )


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_email_otp_verify(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    challenge_id = data.get("challenge_id")
    code = re.sub(r"[\s-]+", "", str(data.get("otp") or data.get("code") or "").strip())
    if not challenge_id or not code:
        return json_error("challenge_id and otp are required")
    challenge = EmailVerificationOTP.objects.filter(pk=challenge_id, user=acting_user, status=EmailVerificationOTP.Status.PENDING).first()
    if not challenge:
        return json_error("OTP challenge was not found or has already been used", status=404)
    if challenge.is_expired:
        challenge.status = EmailVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status"])
        return json_error("OTP has expired")
    if challenge.attempts >= 5:
        challenge.status = EmailVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status"])
        return json_error("Too many OTP attempts")
    if challenge.code_hash != hash_otp(code):
        challenge.attempts += 1
        challenge.save(update_fields=["attempts", "updated_at"])
        return json_error("Invalid OTP")
    challenge.status = EmailVerificationOTP.Status.VERIFIED
    challenge.verified_at = timezone.now()
    challenge.save(update_fields=["status", "verified_at", "updated_at"])
    update_fields = []
    if acting_user.email.lower() != challenge.email.lower():
        acting_user.email = challenge.email
        update_fields.append("email")
    if not acting_user.email_verified:
        acting_user.email_verified = True
        update_fields.append("email_verified")
    if update_fields:
        acting_user.save(update_fields=update_fields)
    return JsonResponse({
        "email_verified": True,
        "email": challenge.email,
        "user": serialize_user(acting_user),
        "account": serialize_account_context(acting_user),
    })


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_phone_otp(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    phone = normalize_phone(data.get("phone"))
    phone_error = validate_phone_field(phone, required=True)
    if phone_error:
        return json_error(phone_error)
    phone_lock_error = phone_change_error(acting_user, phone)
    if phone_lock_error:
        return json_error(phone_lock_error)
    if User.objects.exclude(pk=acting_user.pk).filter(phone_identity_query(phone)).exists():
        return json_error("An account with this phone number already exists")

    PhoneVerificationOTP.objects.filter(user=acting_user, phone=phone, status=PhoneVerificationOTP.Status.PENDING).update(status=PhoneVerificationOTP.Status.EXPIRED)
    otp_code = get_random_string(6, allowed_chars="0123456789")
    challenge = PhoneVerificationOTP.objects.create(
        user=acting_user,
        phone=phone,
        code_hash=hash_otp(otp_code),
        sent_to=phone,
        expires_at=timezone.now() + timedelta(minutes=5),
    )
    delivery_channel = "sms"
    message = "OTP sent to your phone"
    delivered, delivery_error = send_phone_otp(phone, otp_code)
    if not delivered:
        challenge.status = PhoneVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error(
            "Could not send the verification SMS. "
            f"{delivery_error or 'Check the SMS provider configuration.'} "
            "Confirm the number includes its country code and, for a Twilio trial, "
            "that the recipient is verified in Twilio Console.",
            status=503,
        )
    return JsonResponse(
        {
            "otp_required": True,
            "challenge_id": str(challenge.id),
            "phone": phone,
            "delivery_channel": delivery_channel,
            "expires_in_seconds": 300,
            "message": message,
        },
        status=201,
    )

@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_phone_otp_verify(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    challenge_id = data.get("challenge_id")
    code = re.sub(r"[\s-]+", "", str(data.get("otp") or data.get("code") or "").strip())
    if not challenge_id or not code:
        return json_error("challenge_id and otp are required")
    challenge = PhoneVerificationOTP.objects.filter(pk=challenge_id, user=acting_user, status=PhoneVerificationOTP.Status.PENDING).first()
    if not challenge:
        return json_error("OTP challenge was not found or has already been used", status=404)
    if challenge.is_expired:
        challenge.status = PhoneVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status"])
        return json_error("OTP has expired")
    if challenge.attempts >= 5:
        challenge.status = PhoneVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status"])
        return json_error("Too many OTP attempts")
    verify_service_sid = str(
        getattr(settings, "TWILIO_VERIFY_SERVICE_SID", "") or ""
    ).strip()
    code_is_valid = (
        verify_twilio_phone_otp(challenge.phone, code)
        if verify_service_sid
        else challenge.code_hash == hash_otp(code)
    )
    if not code_is_valid:
        challenge.attempts += 1
        challenge.save(update_fields=["attempts"])
        return json_error("Invalid OTP")
    phone_lock_error = phone_change_error(acting_user, challenge.phone)
    if phone_lock_error:
        challenge.status = PhoneVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error(phone_lock_error)
    if User.objects.exclude(pk=acting_user.pk).filter(phone_identity_query(challenge.phone)).exists():
        challenge.status = PhoneVerificationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return json_error("An account with this phone number already exists")
    challenge.status = PhoneVerificationOTP.Status.VERIFIED
    challenge.verified_at = timezone.now()
    challenge.save(update_fields=["status", "verified_at"])
    update_fields = []
    if not normalize_phone(acting_user.phone):
        acting_user.phone = challenge.phone
        update_fields.append("phone")
    if not acting_user.phone_verified:
        acting_user.phone_verified = True
        update_fields.append("phone_verified")
    if update_fields:
        acting_user.save(update_fields=update_fields)
    return JsonResponse({"phone_verified": True, "phone": challenge.phone, "user": serialize_user(acting_user), "account": serialize_account_context(acting_user)})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_id_extract(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    files = request.FILES if hasattr(request, "FILES") else {}
    if not files.get("id_front_document"):
        return json_error("ID front image is required")
    if not files.get("id_back_document"):
        return json_error("ID back image is required")
    upload_errors = validate_identity_document_uploads(files, require_back=True)
    if upload_errors:
        audit_identity_event("identity_document_upload_rejected", acting_user, metadata={"reason": "upload_validation_failed"})
        return json_error("We couldn't read the document images", errors=upload_errors)
    provider = get_identity_verification_provider()
    extraction = provider.extract_document_data(files=files, data=data)
    audit_identity_event("identity_document_ocr_completed", acting_user, metadata={"provider": provider.provider_name, "confidence": extraction.confidence})
    return JsonResponse({
        "extracted_national_id_number": extraction.document_number,
        "confidence": extraction.confidence,
        "extracted_fields": extraction.extracted_fields,
        "requires_confirmation": True,
    })


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def verifications_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        verifications = VerificationRequest.objects.select_related("user", "reviewed_by").order_by("-submitted_at")
        if is_admin(acting_user):
            verifications = verifications.filter(
                pk__in=failed_landlord_verifications().values("pk")
            )
        else:
            verifications = verifications.filter(user=acting_user)
        return JsonResponse({"results": [serialize_verification(item, acting_user=acting_user) for item in verifications]})

    data = request_data(request)
    if data is None:
        return json_error("Invalid request body")
    user = acting_user if not is_admin(acting_user) else get_object_or_404(User, pk=data.get("user_id"))
    requested_role = data.get("role", user.role)
    if not is_admin(acting_user) and requested_role != user.role:
        return forbidden()
    verification_errors = validate_verification_submission(request, data, requested_role, user)
    if verification_errors:
        return json_error("Verification submission is incomplete", errors=verification_errors)
    profile_updates = []
    full_name = str(data.get("name") or data.get("full_name") or "").strip()
    phone = normalize_phone(data.get("phone"))
    if full_name and user.full_name != full_name:
        user.full_name = full_name
        profile_updates.append("full_name")
    if phone and normalize_phone(user.phone) != phone:
        phone_lock_error = phone_change_error(user, phone)
        if phone_lock_error:
            return json_error(phone_lock_error)
        if User.objects.exclude(pk=user.pk).filter(phone_identity_query(phone)).exists():
            return json_error("An account with this phone number already exists")
        user.phone = phone
        user.phone_verified = False
        profile_updates.extend(["phone", "phone_verified"])
    if profile_updates:
        user.save(update_fields=profile_updates)
    files = request.FILES if hasattr(request, "FILES") else {}
    provider_result = run_identity_verification_provider(data, files)
    confirmed_document_number = str(data.get("national_id_number") or "").strip()
    id_number_hash = hash_identity_number(confirmed_document_number)
    document_fingerprint = fingerprint_identity_documents(files)
    duplicate_document = bool(
        document_fingerprint
        and VerificationRequest.objects.exclude(user=user).filter(
            document_fingerprint=document_fingerprint,
            status__in=IDENTITY_ACTIVE_STATUSES,
        ).exists()
    )
    verification_status = provider_result_to_status(provider_result)
    extracted_fields = provider_result.extracted_fields or {}
    checks = list(provider_result.checks or [])
    registered_tokens = set(normalize_person_name(user.full_name).split())
    extracted_tokens = set(normalize_person_name(extracted_fields.get("raw_name_hint", "")).split())
    registered_name_match = False
    if registered_tokens and extracted_tokens:
        overlap = len(registered_tokens & extracted_tokens) / len(registered_tokens)
        registered_name_match = overlap >= 0.5
        checks.append({
            "type": "registered_name_match",
            "result": "pass" if registered_name_match else "review",
            "details": "OCR text is consistent with the registered name" if registered_name_match else "Registered name requires manual comparison",
        })
    else:
        checks.append({"type": "registered_name_match", "result": "review", "details": "Name comparison requires manual review"})
    checks.append({
        "type": "duplicate_document",
        "result": "review" if duplicate_document else "pass",
        "details": "The same document image was submitted by another account" if duplicate_document else "No matching document image found",
    })
    if duplicate_document:
        verification_status = VerificationRequest.Status.MANUAL_REVIEW
    if verification_status == VerificationRequest.Status.VERIFIED and not registered_name_match:
        verification_status = VerificationRequest.Status.MANUAL_REVIEW
    verification = VerificationRequest.objects.create(
        user=user,
        role=requested_role,
        national_id_number=mask_identity_number(confirmed_document_number),
        id_number_hash=id_number_hash,
        document_fingerprint=document_fingerprint,
        verification_method="local_ocr",
        verification_provider=provider_result.provider,
        provider_reference=provider_result.provider_reference,
        verification_score=provider_result.score,
        failure_reason=provider_result.failure_reason,
        document_retention_until=timezone.now() + timedelta(days=int(getattr(settings, "IDENTITY_DOCUMENT_RETENTION_DAYS", 30))),
        phone_verified=user.phone_verified,
        email_verified=email_otp_verified(user),
        country_of_residence="",
        privacy_notice_accepted=to_bool(data.get("privacy_notice_accepted")),
        document_issue_country="",
        document_type=data.get("document_type", "identity_document") or "identity_document",
        residential_address=data.get("residential_address", ""),
        address_gps_confirmed=to_bool(data.get("address_gps_confirmed")),
        proof_of_address_document=request.FILES.get("proof_of_address_document") if hasattr(request, "FILES") else None,
        proof_of_address_confirmed=to_bool(data.get("proof_of_address_confirmed")),
        politically_exposed_person=to_bool(data.get("politically_exposed_person")),
        declaration_accepted=to_bool(data.get("declaration_accepted")),
        id_front_document=files.get("id_front_document"),
        id_back_document=files.get("id_back_document"),
        extracted_national_id_number=mask_identity_number(provider_result.extracted_document_number or extracted_fields.get("document_number") or data.get("extracted_national_id_number", "")),
        extracted_full_name=str(extracted_fields.get("raw_name_hint", ""))[:160],
        extracted_date_of_birth=str(extracted_fields.get("date_of_birth", ""))[:32],
        ocr_confidence=str(data.get("ocr_confidence") or ("available" if extracted_fields else "manual_review_required")),
        identity_confirmed=to_bool(data.get("identity_confirmed")),
        liveness_document=files.get("liveness_document"),
        selfie_document=files.get("selfie_document"),
        ownership_or_authorization_document=files.get("ownership_or_authorization_document"),
        estate_agency_registration=data.get("estate_agency_registration", ""),
        agency_name=data.get("agency_name", ""),
        contact_details=data.get("contact_details", ""),
        checks=default_checks_for_role(data.get("role", user.role)) + checks,
        status=verification_status,
    )
    user.identity_documents_submitted = True
    fields_to_update = ["identity_documents_submitted"]
    if verification.status == VerificationRequest.Status.VERIFIED:
        user.is_verified = True
        fields_to_update.append("is_verified")
        audit_identity_event("identity_verification_completed", user, verification=verification)
    elif verification.status == VerificationRequest.Status.REJECTED:
        audit_identity_event("identity_verification_failed", user, verification=verification, metadata={"reason": provider_result.failure_reason})
    else:
        audit_identity_event("identity_verification_manual_review", user, verification=verification, metadata={"provider": provider_result.provider})
    user.save(update_fields=fields_to_update)
    notify_identity_status(user, verification)
    return JsonResponse(serialize_verification(verification, acting_user=acting_user), status=201)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def verification_review(request, verification_id):
    acting_user, auth_response = require_roles(request, {User.Roles.ADMIN})
    if auth_response:
        return auth_response
    verification = get_verification_for_review(verification_id)
    if (
        verification.role != User.Roles.LANDLORD
        or verification.status
        not in {VerificationRequest.Status.FAILED, VerificationRequest.Status.REJECTED}
        or verification.reviewed_at is not None
    ):
        return json_error("Only failed automated landlord verifications can be reviewed", status=404)
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    reviewer = acting_user
    status = data.get("status")
    if status in {VerificationRequest.Status.APPROVED, VerificationRequest.Status.VERIFIED}:
        verification.approve(reviewer)
        audit_identity_event("identity_verification_admin_approved", verification.user, verification=verification, actor=reviewer)
    elif status in {VerificationRequest.Status.REJECTED, VerificationRequest.Status.FAILED}:
        verification.status = VerificationRequest.Status.REJECTED
        verification.reviewed_by = reviewer
        verification.notes = data.get("notes", verification.notes)
        verification.reviewed_at = timezone.now()
        verification.save()
    else:
        return json_error("Choose approved or rejected", status=400)
    notify_identity_status(verification.user, verification, actor=reviewer)
    return JsonResponse(serialize_verification(verification, acting_user=acting_user))


@require_http_methods(["GET", "OPTIONS"])
def verification_document_preview(request, verification_id, document_type):
    acting_user, auth_response = require_roles(request, {User.Roles.ADMIN})
    if auth_response:
        return auth_response
    verification = get_verification_for_review(verification_id)
    if (
        verification.role != User.Roles.LANDLORD
        or verification.status
        not in {VerificationRequest.Status.FAILED, VerificationRequest.Status.REJECTED}
        or verification.reviewed_at is not None
    ):
        return json_error("Only failed automated landlord verification documents are available", status=404)

    field_name = {
        "id-front": "id_front_document",
        "id-back": "id_back_document",
    }.get(document_type)
    if field_name is None:
        return json_error("Unknown verification document", status=404)
    document = getattr(verification, field_name)
    if not document:
        return json_error("Verification document not found", status=404)

    audit_identity_event(
        "identity_document_admin_previewed",
        verification.user,
        verification=verification,
        actor=acting_user,
        metadata={"document_type": document_type},
    )
    content_type = mimetypes.guess_type(document.name)[0] or "application/octet-stream"
    response = FileResponse(document.open("rb"), content_type=content_type)
    response["Content-Disposition"] = "inline"
    response["Cache-Control"] = "private, no-store"
    response["X-Content-Type-Options"] = "nosniff"
    return response


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def viewings_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        viewings = Viewing.objects.select_related("property", "tenant", "agent").order_by("-scheduled_for")
        if not is_admin(acting_user):
            viewings = viewings.filter(
                Q(tenant=acting_user) | Q(property__in=user_properties(acting_user))
            )
        return JsonResponse({"results": [serialize_viewing(item) for item in viewings]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=data.get("property_id"))
    if prop.owner_id == acting_user.id:
        return json_error("You cannot request a viewing for your own listing", status=400)
    if not _is_live_public_listing(prop):
        return json_error("This property is not available for viewing requests", status=409)
    scheduled_for = parse_datetime(str(data.get("scheduled_for") or ""))
    if scheduled_for is None:
        return json_error("scheduled_for must be a valid date and time", status=400)
    if timezone.is_naive(scheduled_for):
        return json_error("scheduled_for must include a timezone", status=400)
    scheduled_for = scheduled_for.astimezone(timezone.get_current_timezone())
    if scheduled_for <= timezone.now():
        return json_error("Choose a viewing time in the future", status=400)
    if prop.available_from and scheduled_for.date() < prop.available_from:
        return json_error("Choose a viewing on or after the property's available date", status=400)
    if data.get("agent_id") not in (None, "", prop.agent_id):
        return json_error("agent_id must match the property's assigned agent", status=400)
    if Viewing.objects.filter(
        property=prop,
        tenant=acting_user,
        status=Viewing.Status.PENDING,
    ).exists():
        return json_error("You already have a pending viewing request for this property", status=409)

    try:
        with transaction.atomic():
            viewing = Viewing.objects.create(
                property=prop,
                tenant=acting_user,
                agent=prop.agent,
                scheduled_for=scheduled_for,
                status=Viewing.Status.PENDING,
                notes=str(data.get("notes") or "").strip()[:2000],
            )
            conversation, conversation_created = open_listing_conversation(
                acting_user,
                prop,
                {prop.owner_id},
            )
            local_scheduled_for = timezone.localtime(viewing.scheduled_for)
            time_label = local_scheduled_for.strftime("%I:%M %p").lstrip("0")
            message = create_chat_message(
                conversation,
                acting_user,
                (
                    f"Viewing request for {prop.title}: "
                    f"{local_scheduled_for.strftime('%A')} {local_scheduled_for.day} "
                    f"{local_scheduled_for.strftime('%B')} at {time_label}. "
                    "Please accept or reject this request."
                ),
            )
    except ValueError as exc:
        return json_error(str(exc), status=409)
    if conversation_created:
        for participant_id in conversation.participants.values_list("id", flat=True):
            broadcast_to_user(
                participant_id,
                "notification.created",
                {"kind": "conversation.created", "conversation_id": conversation.id, "property_id": prop.id},
            )
    broadcast_to_conversation(conversation.id, "message.created", serialize_message(message))
    send_chat_message_push(message)
    for recipient_id in {acting_user.id, prop.owner_id, prop.agent_id} - {None}:
        broadcast_to_user(
            recipient_id,
            "notification.created",
            {"kind": "viewing", "viewing_id": viewing.id, "property_id": viewing.property_id},
        )
    return JsonResponse(serialize_viewing(viewing, conversation_id=conversation.id), status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "OPTIONS"])
def viewing_detail(request, viewing_id):
    viewing = get_object_or_404(Viewing.objects.select_related("property", "tenant", "agent"), pk=viewing_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not (is_admin(acting_user) or viewing.tenant_id == acting_user.id or can_manage_property(acting_user, viewing.property)):
        return forbidden()

    conversation = Conversation.objects.filter(
        property=viewing.property,
        participants=viewing.tenant,
    ).filter(participants__id=viewing.property.owner_id).distinct().first()

    if request.method == "GET":
        return JsonResponse(
            serialize_viewing(viewing, conversation_id=conversation.id if conversation else None)
        )

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    status = str(data.get("status") or "").strip().lower()
    if can_manage_property(acting_user, viewing.property) or is_admin(acting_user):
        if viewing.status != Viewing.Status.PENDING:
            return json_error("Only pending viewing requests can be accepted or rejected", status=409)
        if status not in {Viewing.Status.CONFIRMED, Viewing.Status.REJECTED}:
            return json_error("Choose accepted or rejected", status=400)
        viewing.status = status
    elif acting_user.id == viewing.tenant_id:
        if status != Viewing.Status.CANCELLED:
            return json_error("Tenants can only cancel their own viewing requests", status=403)
        if viewing.status not in {Viewing.Status.PENDING, Viewing.Status.CONFIRMED}:
            return json_error("This viewing request can no longer be cancelled", status=409)
        viewing.status = status
    else:
        return forbidden()
    message_actor = (
        viewing.property.owner
        if acting_user.role in {User.Roles.AGENT, User.Roles.ADMIN}
        else acting_user
    )
    try:
        with transaction.atomic():
            viewing.save(update_fields=["status"])
            decision = viewing.get_status_display()
            decision_conversation = conversation or open_listing_conversation(
                message_actor,
                viewing.property,
                {
                    viewing.tenant_id
                    if acting_user.id != viewing.tenant_id
                    else viewing.property.owner_id
                },
            )[0]
            decision_message = create_chat_message(
                decision_conversation,
                message_actor,
                f"{message_actor} {decision.lower()} the viewing request for {viewing.property.title}.",
            )
    except ValueError as exc:
        return json_error(str(exc), status=409)
    broadcast_to_conversation(
        decision_message.conversation_id,
        "message.created",
        serialize_message(decision_message),
    )
    send_chat_message_push(decision_message)
    for recipient_id in [viewing.tenant_id, viewing.property.owner_id, viewing.agent_id]:
        if recipient_id:
            broadcast_to_user(recipient_id, "notification.created", {"kind": "viewing.updated", "viewing_id": viewing.id, "property_id": viewing.property_id})
    return JsonResponse(
        serialize_viewing(viewing, conversation_id=decision_message.conversation_id)
    )


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def conversations_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if acting_user.role == User.Roles.ADMIN:
        return forbidden()

    if request.method == "GET":
        conversations = list_conversations_for_user(acting_user)
        return JsonResponse({"results": [serialize_conversation(item, viewer=acting_user) for item in conversations]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    property_id = data.get("property_id")
    if not property_id:
        return json_error("property_id is required so chats stay attached to a real listing")

    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=property_id)
    participant_ids = allowed_conversation_participant_ids(acting_user, prop, data.get("participant_ids", []))
    if participant_ids is None:
        return forbidden()

    conversation, created = open_listing_conversation(acting_user, prop, participant_ids, data.get("title") or "")
    if created:
        for participant_id in conversation.participants.values_list("id", flat=True):
            broadcast_to_user(participant_id, "notification.created", {"kind": "conversation.created", "conversation_id": conversation.id, "property_id": prop.id})
    return JsonResponse(serialize_conversation(conversation, viewer=acting_user), status=201 if created else 200)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_hold(request, property_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    with transaction.atomic():
        prop = get_object_or_404(
            Property.objects.select_for_update(of=("self",)).select_related("owner", "agent"),
            pk=property_id,
        )
        if prop.owner_id == acting_user.id:
            return json_error("You cannot reserve your own listing", status=400)
        now = timezone.now()
        PropertyHold.objects.filter(
            property=prop,
            released_at__isnull=True,
            expires_at__lte=now,
        ).update(released_at=now)
        active_hold = PropertyHold.objects.filter(
            property=prop,
            released_at__isnull=True,
            expires_at__gt=now,
        ).first()
        if active_hold and active_hold.tenant_id != acting_user.id:
            return json_error(
                "This property is currently held by another tenant. Please try again later.",
                status=409,
            )

        hold = active_hold or PropertyHold.objects.create(
            property=prop,
            tenant=acting_user,
            expires_at=now + timedelta(minutes=30),
        )
        participant_ids = [user.id for user in (prop.owner, prop.agent) if user and user.id != acting_user.id]
        conversation, _ = open_listing_conversation(
            acting_user,
            prop,
            participant_ids,
            f"{prop.title} - 30-minute hold",
        )

    for participant_id in conversation.participants.values_list("id", flat=True):
        broadcast_to_user(participant_id, "notification.created", {"kind": "property.hold", "conversation_id": conversation.id, "property_id": prop.id, "hold_id": hold.id})
    return JsonResponse({
        "property_id": prop.id,
        "hold_id": hold.id,
        "held_until": hold.expires_at.isoformat(),
        "conversation": serialize_conversation(conversation, viewer=acting_user),
    }, status=201)
@csrf_exempt
@require_http_methods(["GET", "PATCH", "DELETE", "OPTIONS"])
def conversation_detail(request, conversation_id):
    conversation = get_object_or_404(
        Conversation.objects.prefetch_related("participants"), pk=conversation_id
    )
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    if request.method == "DELETE":
        conversation.hidden_by.add(acting_user)
        return JsonResponse({"hidden": True, "conversation_id": str(conversation.id)})

    if request.method == "GET":
        return JsonResponse(serialize_conversation(conversation, viewer=acting_user))

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    if data.get("title") is not None:
        conversation.title = data["title"]
    if data.get("phone_numbers_revealed") is not None:
        conversation.phone_numbers_revealed = to_bool(data["phone_numbers_revealed"])
    conversation.save()
    payload = serialize_conversation(conversation, viewer=acting_user)
    broadcast_to_conversation(conversation.id, "conversation.updated", payload)
    return JsonResponse(payload)


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def conversation_messages(request, conversation_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    if request.method == "GET":
        try:
            limit = min(max(int(request.GET.get("limit", 50)), 1), 100)
            before_id = request.GET.get("before_id")
            before_id = int(before_id) if before_id else None
            if before_id is not None and before_id < 1:
                raise ValueError
        except (TypeError, ValueError):
            return json_error("limit and before_id must be positive integers")

        messages = conversation.messages.select_related("sender").prefetch_related(
            Prefetch(
                "receipts",
                queryset=MessageReceipt.objects.select_related("user"),
                to_attr="_loaded_receipts",
            )
        ).order_by("-id")
        if before_id is not None:
            messages = messages.filter(id__lt=before_id)
        rows = list(messages[: limit + 1])
        has_more = len(rows) > limit
        rows = rows[:limit]
        rows.reverse()
        if before_id is None:
            message_ids = mark_conversation_read(conversation, acting_user)
            if message_ids:
                broadcast_to_conversation(conversation.id, "messages.read", {
                    "conversation_id": str(conversation.id),
                    "reader_id": str(acting_user.id),
                    "message_ids": [str(item) for item in message_ids],
                })
        return JsonResponse({
            "results": [serialize_message(item) for item in rows],
            "has_more": has_more,
            "next_before_id": str(rows[0].id) if has_more and rows else None,
        })

    if request.content_type and request.content_type.startswith("multipart/form-data"):
        data = request.POST
        files = request.FILES
    else:
        data = request_json(request)
        files = {}
    if data is None:
        return json_error("Invalid JSON body")
    attachment_file = files.get("attachment")
    try:
        validate_upload(attachment_file, allowed_types=CHAT_MIME_TYPES, max_bytes=MAX_CHAT_ATTACHMENT_BYTES, label="Chat attachment") if attachment_file else None
        message = create_chat_message(
            conversation,
            acting_user,
            data.get("body"),
            attachment=attachment_file,
            attachment_url=data.get("attachment_url"),
            attachment_type=data.get("attachment_type"),
            attachment_name=data.get("attachment_name"),
            client_message_id=data.get("client_message_id") or data.get("client_id"),
        )
    except (MediaValidationError, ValueError) as exc:
        return json_error(str(exc))
    if message.attachment:
        register_media_asset(acting_user, message.attachment, scope=MediaAsset.Scope.CHAT, source_model="message", source_id=message.id, original_name=message.attachment_name or getattr(attachment_file, "name", "chat_attachment"), mime_type=getattr(attachment_file, "content_type", ""))
    payload = serialize_message(message)
    audit_event("message_created_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "message_id": message.id})
    broadcast_to_conversation(conversation.id, "message.created", payload)
    send_chat_message_push(message)
    return JsonResponse(payload, status=201)

@csrf_exempt
@require_http_methods(["PATCH", "DELETE", "OPTIONS"])
def conversation_message_detail(request, conversation_id, message_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    try:
        if request.method == "DELETE":
            message = delete_chat_message(conversation, message_id, acting_user)
            payload = serialize_message(message)
            audit_event("message_deleted_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "message_id": message.id})
            broadcast_to_conversation(conversation.id, "message.deleted", payload)
            return JsonResponse(payload)

        data = request_json(request)
        if data is None:
            return json_error("Invalid JSON body")
        if data.get("delete") is True:
            message = delete_chat_message(conversation, message_id, acting_user)
            payload = serialize_message(message)
            audit_event("message_deleted_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "message_id": message.id})
            broadcast_to_conversation(conversation.id, "message.deleted", payload)
            return JsonResponse(payload)
        message = edit_chat_message(conversation, message_id, acting_user, data.get("body"))
    except Message.DoesNotExist:
        return json_error("Message not found", status=404)
    except PermissionError:
        return forbidden()
    except ValueError as exc:
        return json_error(str(exc))

    payload = serialize_message(message)
    audit_event("message_edited_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "message_id": message.id})
    broadcast_to_conversation(conversation.id, "message.edited", payload)
    return JsonResponse(payload)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def conversation_delivered(request, conversation_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    message_ids = mark_conversation_delivered(conversation, acting_user)
    payload = {
        "conversation_id": str(conversation.id),
        "recipient_id": str(acting_user.id),
        "message_ids": [str(item) for item in message_ids],
    }
    if message_ids:
        broadcast_to_conversation(conversation.id, "messages.delivered", payload)
    return JsonResponse(payload)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def conversation_block(request, conversation_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    try:
        block = block_chat_user(conversation, acting_user, data.get("blocked_user_id"))
    except ValueError as exc:
        return json_error(str(exc))
    audit_event("chat_user_blocked", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, severity=SecurityAuditEvent.Severity.MEDIUM, metadata={"conversation_id": conversation.id, "blocked_user_id": block.blocked_id})
    broadcast_to_conversation(conversation.id, "conversation.blocked", {"conversation_id": str(conversation.id), "blocker_id": str(acting_user.id), "blocked_user_id": str(block.blocked_id)})
    return JsonResponse({"blocked_user_id": str(block.blocked_id), "created_at": block.created_at.isoformat()}, status=201)


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def conversation_report(request, conversation_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    try:
        report = report_chat_message(
            conversation,
            acting_user,
            message_id=data.get("message_id"),
            reason=data.get("reason"),
            details=data.get("details"),
        )
    except Message.DoesNotExist:
        return json_error("Message not found", status=404)
    except ValueError as exc:
        return json_error(str(exc))
    audit_event("chat_report_created", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, severity=SecurityAuditEvent.Severity.MEDIUM, metadata={"conversation_id": conversation.id, "report_id": report.id})
    return JsonResponse({"id": str(report.id), "status": report.status, "created_at": report.created_at.isoformat()}, status=201)


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def conversation_calls(request, conversation_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    if request.method == "GET":
        calls = conversation.call_sessions.select_related("initiator").order_by("-created_at")[:20]
        return JsonResponse({"results": [serialize_call_session(call) for call in calls]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    mode = data.get("mode")
    if mode not in {CallSession.Mode.VOICE, CallSession.Mode.VIDEO}:
        return json_error("mode must be voice or video")
    call = create_call(conversation, acting_user, mode)
    payload = serialize_call_session(call)
    audit_event("call_started_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "call_id": call.id, "mode": mode})
    broadcast_to_conversation(conversation.id, "call.started", payload)
    send_call_push(call)
    return JsonResponse(payload, status=201)


@csrf_exempt
@require_http_methods(["PATCH", "OPTIONS"])
def conversation_call_detail(request, conversation_id, call_id):
    conversation = get_object_or_404(Conversation, pk=conversation_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not conversation.participants.filter(id=acting_user.id).exists():
        return forbidden()

    call = get_object_or_404(CallSession, pk=call_id, conversation=conversation)
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    status = data.get("status")
    if status not in {CallSession.Status.ENDED, CallSession.Status.MISSED}:
        return json_error("status must be ended or missed")
    call.status = status
    if call.ended_at is None:
        call.ended_at = timezone.now()
    call.save(update_fields=["status", "ended_at"])
    conversation.save(update_fields=["updated_at"])
    payload = serialize_call_session(call)
    audit_event("call_ended_rest", actor=acting_user, category=SecurityAuditEvent.Category.CHAT, metadata={"conversation_id": conversation.id, "call_id": call.id, "status": status})
    broadcast_to_conversation(conversation.id, "call.ended", payload)
    return JsonResponse(payload)


@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def calls_history(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    calls = (
        CallSession.objects.filter(conversation__participants=acting_user)
        .select_related("conversation__property", "initiator")
        .prefetch_related("conversation__participants")
        .order_by("-created_at")[:100]
    )
    return JsonResponse({"results": [serialize_call_session(call, viewer=acting_user) for call in calls]})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def push_devices_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    try:
        device = register_push_device(acting_user, data.get("token"), data.get("platform"))
    except ValueError as exc:
        return json_error(str(exc))
    audit_event("push_device_registered", actor=acting_user, category=SecurityAuditEvent.Category.AUTHENTICATION, metadata={"platform": device.platform})
    return JsonResponse({
        "id": str(device.id),
        "platform": device.platform,
        "enabled": device.enabled,
        "updated_at": device.updated_at.isoformat(),
    }, status=201)


@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def media_assets_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    assets = media_asset_queryset_for_user(acting_user)
    scope = request.GET.get("scope")
    source_model = request.GET.get("source_model")
    source_id = request.GET.get("source_id")
    property_id = request.GET.get("property_id")
    conversation_id = request.GET.get("conversation_id")
    if scope:
        assets = assets.filter(scope=scope)
    if source_model:
        assets = assets.filter(source_model=source_model)
    if source_id:
        assets = assets.filter(source_id=str(source_id))
    if property_id:
        photo_ids = PropertyPhoto.objects.filter(property_id=property_id).values_list("id", flat=True)
        video_ids = PropertyVideo.objects.filter(property_id=property_id).values_list("id", flat=True)
        assets = assets.filter(Q(source_model="property_photo", source_id__in=[str(item) for item in photo_ids]) | Q(source_model="property_video", source_id__in=[str(item) for item in video_ids]))
    if conversation_id:
        conversation = get_object_or_404(Conversation, pk=conversation_id)
        if not conversation.participants.filter(id=acting_user.id).exists():
            return forbidden()
        message_ids = [str(item) for item in conversation.messages.values_list("id", flat=True)]
        assets = assets.filter(source_model="message", source_id__in=message_ids)
    return JsonResponse({"results": [serialize_media_asset(asset, include_private_url=True) for asset in assets.order_by("-created_at")[:200]]})


@csrf_exempt
@require_http_methods(["GET", "DELETE", "OPTIONS"])
def media_asset_detail(request, media_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    asset = get_object_or_404(MediaAsset, pk=media_id)
    if not can_access_media_asset(acting_user, asset):
        return forbidden()
    if request.method == "GET":
        return JsonResponse(serialize_media_asset(asset, include_private_url=True))
    if not can_delete_media_asset(acting_user, asset):
        return forbidden()
    clear_media_source(asset)
    soft_delete_media_asset(asset)
    audit_event("media_asset_deleted", actor=acting_user, category=SecurityAuditEvent.Category.CHAT if asset.scope == MediaAsset.Scope.CHAT else SecurityAuditEvent.Category.AUTHORIZATION, metadata={"media_id": asset.id, "scope": asset.scope})
    return JsonResponse(serialize_media_asset(asset, include_private_url=False))


@csrf_exempt
@require_http_methods(["GET", "POST", "DELETE", "OPTIONS"])
def supplier_follow(request, supplier_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    supplier = get_object_or_404(User, pk=supplier_id)
    if not (can_list_properties(supplier) or supplier.role == User.Roles.AGENT) or not supplier.is_verified:
        return json_error("Only verified property listers and agents can be followed", status=400)
    if supplier.id == acting_user.id:
        return json_error("You cannot follow your own supplier account", status=400)

    if request.method == "GET":
        return JsonResponse(serialize_supplier_follow(
            supplier,
            SupplierFollow.objects.filter(
                follower=acting_user,
                supplier=supplier,
            ).exists(),
        ))

    if request.method == "DELETE":
        SupplierFollow.objects.filter(follower=acting_user, supplier=supplier).delete()
        broadcast_to_public("supplier.followers.changed", {"supplier_id": str(supplier.id)})
        return JsonResponse(serialize_supplier_follow(supplier, False))

    SupplierFollow.objects.get_or_create(follower=acting_user, supplier=supplier)
    broadcast_to_public("supplier.followers.changed", {"supplier_id": str(supplier.id)})
    return JsonResponse(serialize_supplier_follow(supplier, True), status=201)


@csrf_exempt
@require_http_methods(["GET", "OPTIONS"])
def followed_properties(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    followed_ids = SupplierFollow.objects.filter(
        follower=acting_user,
    ).values_list("supplier_id", flat=True)
    properties = Property.objects.filter(
        Q(owner_id__in=followed_ids) | Q(agent_id__in=followed_ids),
    ).select_related("owner", "agent").prefetch_related("photos", "videos").distinct()
    properties = public_listings(properties)
    return JsonResponse({
        "results": [serialize_property(prop) for prop in properties.order_by("-updated_at")],
    })


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def reviews_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        reviews = Review.objects.select_related("tenant", "landlord").order_by("-created_at")
        if not is_admin(acting_user):
            reviews = reviews.filter(Q(tenant=acting_user) | Q(landlord=acting_user))
        return JsonResponse({"results": [serialize_review(item) for item in reviews]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    review = Review.objects.create(
        tenant=acting_user,
        landlord_id=data.get("landlord_id"),
        rating=int(data.get("rating", 5)),
        comment=data.get("comment", ""),
    )
    return JsonResponse(serialize_review(review), status=201)


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def reports_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        reports = DisputeReport.objects.select_related("reporter", "property", "assigned_admin").order_by("-created_at")
        if is_admin(acting_user):
            pass
        else:
            reports = reports.filter(reporter=acting_user)
        return JsonResponse({"results": [serialize_report(item) for item in reports]})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    report = DisputeReport.objects.create(
        reporter=acting_user,
        property_id=data.get("property_id") or None,
        subject=data.get("subject", ""),
        description=data.get("description", ""),
        status=data.get("status", DisputeReport.Status.OPEN),
    )
    return JsonResponse(serialize_report(report), status=201)


@csrf_exempt
@require_http_methods(["GET", "PATCH", "DELETE", "OPTIONS"])
def report_detail(request, report_id):
    report = get_object_or_404(DisputeReport.objects.select_related("reporter", "property", "assigned_admin"), pk=report_id)
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not (is_admin(acting_user) or report.reporter_id == acting_user.id):
        return forbidden()

    if request.method == "GET":
        return JsonResponse(serialize_report(report))

    if not is_admin(acting_user):
        return forbidden()
    if request.method == "DELETE":
        report.delete()
        return JsonResponse({"deleted": True, "report_id": report_id})

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    if data.get("status"):
        report.status = normalise_choice(data["status"], DisputeReport.Status, report.status)
        if report.status in {DisputeReport.Status.RESOLVED, DisputeReport.Status.DISMISSED}:
            report.resolved_at = timezone.now()
    if data.get("assigned_admin_id") is not None:
        report.assigned_admin_id = data.get("assigned_admin_id") or None
    if data.get("subject") is not None:
        report.subject = data["subject"]
    if data.get("description") is not None:
        report.description = data["description"]
    report.save()
    return JsonResponse(serialize_report(report))


@csrf_exempt
@require_http_methods(["GET", "POST", "OPTIONS"])
def commissions_collection(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response

    if request.method == "GET":
        commissions = Commission.objects.select_related("agent", "property").order_by("-created_at")
        if acting_user.role == User.Roles.AGENT:
            commissions = commissions.filter(agent=acting_user)
        elif is_admin(acting_user):
            pass
        else:
            return forbidden()
        return JsonResponse({"results": [serialize_commission(item) for item in commissions]})

    if acting_user.role not in {User.Roles.AGENT, User.Roles.ADMIN}:
        return forbidden()

    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    agent = get_object_or_404(User, pk=data.get("agent_id")) if is_admin(acting_user) else acting_user
    if agent.role != User.Roles.AGENT:
        return json_error("agent_id must belong to an estate agent")
    commission = Commission.objects.create(
        agent=agent,
        property_id=data.get("property_id"),
        amount=parse_decimal(data.get("amount"), "amount"),
        status=data.get("status", "pending"),
    )
    return JsonResponse(serialize_commission(commission), status=201)


def landlord_analytics(request, user_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    if not (is_admin(acting_user) or acting_user.id == user_id):
        return forbidden()

    properties = Property.objects.filter(owner_id=user_id)
    property_ids = properties.values_list("id", flat=True)
    return JsonResponse(
        {
            "listing_views": sum(item.views_count for item in properties),
            "saved_properties": SavedProperty.objects.filter(property_id__in=property_ids).count(),
            "applications": Application.objects.filter(property_id__in=property_ids).count(),
            "properties": [serialize_property(item) for item in properties.annotate(application_total=Count("applications"))],
        }
    )


def apply_property_filters(properties, params):
    q = params.get("q") or params.get("search")
    if q:
        properties = properties.filter(
            Q(title__icontains=q)
            | Q(description__icontains=q)
            | Q(address__icontains=q)
            | Q(city__icontains=q)
            | Q(suburb__icontains=q)
            | Q(property_type__icontains=q)
            | Q(accommodation_institution__icontains=q)
        )
    if params.get("city"):
        properties = properties.filter(city__iexact=params["city"])
    if params.get("suburb"):
        properties = properties.filter(suburb__iexact=params["suburb"])
    if params.get("institution"):
        properties = properties.filter(
            accommodation_institution__iexact=params["institution"].strip()
        )
    if to_bool(params.get("shared_room")):
        properties = properties.filter(shared_room=True)
    if to_bool(params.get("student_only")):
        properties = properties.filter(
            property_type=Property.PropertyType.STUDENT
        )
    property_type = params.get("property_type") or params.get("type")
    if property_type:
        properties = properties.filter(property_type=normalise_choice(property_type, Property.PropertyType, property_type))
    listing_intent = params.get("listing_intent") or params.get("intent")
    if listing_intent:
        properties = properties.filter(listing_intent=normalise_choice(listing_intent, Property.ListingIntent, listing_intent))
    availability_status = params.get("availability_status")
    if availability_status:
        properties = properties.filter(availability_status=normalise_choice(availability_status, Property.AvailabilityStatus, availability_status))
    if params.get("rent_min"):
        properties = properties.filter(monthly_rent__gte=parse_decimal(params["rent_min"], "rent_min"))
    if params.get("rent_max"):
        properties = properties.filter(monthly_rent__lte=parse_decimal(params["rent_max"], "rent_max"))
    if params.get("bedrooms_min"):
        properties = properties.filter(bedrooms__gte=int(params["bedrooms_min"]))
    if params.get("furnished") is not None:
        properties = properties.filter(furnished=to_bool(params.get("furnished")))
    if params.get("pet_friendly") is not None:
        properties = properties.filter(pet_friendly=to_bool(params.get("pet_friendly")))
    if params.get("solar_power") is not None:
        properties = properties.filter(solar_power=to_bool(params.get("solar_power")))
    if params.get("borehole") is not None:
        properties = properties.filter(borehole=to_bool(params.get("borehole")))
    if params.get("has_360_tour") is not None:
        properties = properties.filter(has_360_tour=to_bool(params.get("has_360_tour")))
    if to_bool(params.get("verified_only")):
        properties = properties.filter(listing_status=Property.ListingStatus.VERIFIED, owner__is_verified=True).filter(Q(agent__isnull=True) | Q(agent__is_verified=True))
    return properties.filter(is_active=True)


def request_json(request):
    try:
        return json.loads(request.body.decode("utf-8") or "{}")
    except json.JSONDecodeError:
        return None


def request_data(request):
    content_type = request.META.get("CONTENT_TYPE", "")
    if content_type.startswith(("multipart/form-data", "application/x-www-form-urlencoded")):
        return request.POST.dict()
    return request_json(request)


def json_error(message, status=400, errors=None):
    payload = {"error": message}
    if errors:
        payload["errors"] = errors
    return JsonResponse(payload, status=status)


def _related_count_subquery(model):
    counts = (
        model.objects.filter(property_id=OuterRef("pk"))
        .order_by()
        .values("property_id")
        .annotate(total=Count("pk"))
        .values("total")[:1]
    )
    return Coalesce(
        Subquery(counts, output_field=IntegerField()),
        Value(0),
        output_field=IntegerField(),
    )


def _cursor_page(request, queryset, *, default_limit=50, max_limit=100):
    try:
        limit = int(request.GET.get("limit", default_limit))
        before_id = request.GET.get("before_id")
        before_id = int(before_id) if before_id else None
    except (TypeError, ValueError):
        return None, json_error("limit and before_id must be positive integers")
    if limit < 1 or limit > max_limit or (before_id is not None and before_id < 1):
        return None, json_error(f"limit must be between 1 and {max_limit}; before_id must be positive")

    if before_id is not None:
        queryset = queryset.filter(pk__lt=before_id)
    rows = list(queryset.order_by("-pk")[: limit + 1])
    has_more = len(rows) > limit
    results = rows[:limit]
    return {
        "results": results,
        "has_more": has_more,
        "next_before_id": str(results[-1].pk) if has_more and results else None,
    }, None


def normalize_listing_categories(value):
    allowed = {"homes", "stays", "venues"}
    if value is None:
        return ["homes"]
    if not isinstance(value, list):
        raise ValueError("listing_categories must be a list")
    categories = list(dict.fromkeys(str(item).strip().lower() for item in value))
    if not categories or any(category not in allowed for category in categories):
        raise ValueError("Choose one or more valid listing categories")
    return categories


def normalize_listing_details(value):
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ValueError("listing_details must be an object")

    allowed_fields = {
        "nightly_rate",
        "event_rate",
        "room_types",
        "amenities",
        "activities",
        "venue_features",
        "max_guests",
        "wedding_capacity",
        "conference_capacity",
        "catering_available",
        "guest_accommodation",
    }
    if set(value) - allowed_fields:
        raise ValueError("listing_details contains unsupported fields")

    details = {}
    for field in ("nightly_rate", "event_rate"):
        raw_rate = value.get(field)
        if raw_rate not in (None, ""):
            try:
                rate = Decimal(str(raw_rate).strip().replace(",", ""))
            except InvalidOperation:
                raise ValueError(f"{field} must be a valid number") from None
            if not rate.is_finite() or rate < 0 or rate > Decimal("9999999999.99"):
                raise ValueError(f"{field} must be between 0 and 9999999999.99")
            details[field] = str(rate)

    for field in ("room_types", "amenities", "activities", "venue_features"):
        values = value.get(field, [])
        if not isinstance(values, list):
            raise ValueError(f"{field} must be a list")
        normalized = []
        for item in values:
            text = str(item).strip()
            if text:
                normalized.append(text[:120])
        details[field] = list(dict.fromkeys(normalized))[:40]

    for field in ("max_guests", "wedding_capacity", "conference_capacity"):
        raw_count = value.get(field)
        if raw_count in (None, ""):
            details[field] = 0
            continue
        try:
            count = int(raw_count)
        except (TypeError, ValueError):
            raise ValueError(f"{field} must be a whole number") from None
        if count < 0 or count > 100000:
            raise ValueError(f"{field} must be between 0 and 100000")
        details[field] = count

    for field in ("catering_available", "guest_accommodation"):
        details[field] = to_bool(value.get(field))
    return details


def parse_decimal(value, field):
    if value is None or value == "":
        return Decimal("0")
    try:
        cleaned = re.sub(r"[^0-9.]", "", str(value))
        return Decimal(cleaned or "0")
    except (InvalidOperation, TypeError):
        raise ValueError(f"{field} must be a number")


def parse_coordinates(data):
    latitude = data.get("latitude")
    longitude = data.get("longitude")
    if latitude is not None and longitude is not None:
        return latitude, longitude
    gps = data.get("gps")
    if gps and "," in gps:
        lat, lng = gps.split(",", 1)
        return lat.strip(), lng.strip()
    return None, None


def validate_listing_participants(owner, agent, listing_status):
    if owner.role not in PUBLIC_ACCOUNT_ROLES | {User.Roles.AGENT}:
        return "Listing owners must have a public marketplace account"
    if agent and agent.role != User.Roles.AGENT:
        return "agent_id must belong to an estate agent"
    if listing_status == Property.ListingStatus.VERIFIED:
        if not owner.is_verified:
            return "owner must be verified before a listing can be marked verified"
        if agent and not agent.is_verified:
            return "agent must be verified before a listing can be marked verified"
    return None


def validate_verification_submission(request, data, role, user):
    errors = []
    files = request.FILES if hasattr(request, "FILES") else {}
    has_selfie = bool(files.get("selfie_document") or data.get("selfie_document_url") or to_bool(data.get("selfie_uploaded")))

    full_name = str(data.get("name") or data.get("full_name") or "").strip()
    phone = normalize_phone(data.get("phone"))
    for error in (
        validate_text_field(full_name, "Full name", NAME_MAX_LENGTH, required=False),
        validate_phone_field(phone, required=False),
    ):
        if error:
            errors.append(error)
    document_type = str(data.get("document_type") or "identity_document").strip()
    national_id_number = str(data.get("national_id_number") or "").strip()
    extracted_id_number = str(data.get("extracted_national_id_number") or "").strip()
    has_id_front = bool(files.get("id_front_document") or data.get("id_front_document_url") or to_bool(data.get("id_front_uploaded")))
    has_id_back = bool(files.get("id_back_document") or data.get("id_back_document_url") or to_bool(data.get("id_back_uploaded")))
    if document_type not in ACCEPTED_ID_DOCUMENT_TYPES:
        errors.append("document_type must be identity_document")
    if national_id_number and not is_valid_generic_document_number(national_id_number):
        errors.append("document number format is invalid")
    if not has_id_front:
        errors.append("id_front_document is required")
    if not has_id_back:
        errors.append("id_back_document is required")
    errors.extend(validate_identity_document_uploads(files, require_back=True))
    document_hash = hash_identity_number(national_id_number)
    if document_hash and VerificationRequest.objects.exclude(user=user).filter(id_number_hash=document_hash, status__in=IDENTITY_ACTIVE_STATUSES).exists():
        errors.append("identity document is already used by another account")
    if extracted_id_number and national_id_number and normalize_identity_number(extracted_id_number) != normalize_identity_number(national_id_number):
        errors.append("confirmed document number must match extracted document number")
    return errors


def apply_property_updates(prop, data, owner, agent, acting_user):
    prop.owner = owner
    prop.agent = agent
    text_fields = ["title", "description", "address", "city", "suburb", "water_availability", "parking"]
    for field in text_fields:
        if data.get(field) is not None:
            setattr(prop, field, data[field])
    if data.get("monthly_rent") is not None:
        prop.monthly_rent = parse_decimal(data["monthly_rent"], "monthly_rent")
    if data.get("deposit_required") is not None:
        prop.deposit_required = parse_decimal(data["deposit_required"], "deposit_required")
    if data.get("stand_reference") is not None:
        prop.stand_reference = data["stand_reference"]
    if data.get("stands_available") is not None:
        prop.stands_available = max(1, int(data["stands_available"]))
    if data.get("land_size") is not None:
        prop.land_size = parse_decimal(data["land_size"], "land_size") if str(data["land_size"]).strip() else None
    for field in ["land_size_unit", "title_deed_status", "servicing_status", "zoning", "road_access"]:
        if data.get(field) is not None:
            setattr(prop, field, data[field])
    if data.get("property_type") is not None:
        prop.property_type = normalise_choice(data["property_type"], Property.PropertyType, prop.property_type)
    if data.get("listing_categories") is not None:
        prop.listing_categories = normalize_listing_categories(data["listing_categories"])
    if data.get("listing_details") is not None:
        prop.listing_details = normalize_listing_details(data["listing_details"])
    if data.get("accommodation_institution") is not None:
        prop.accommodation_institution = str(
            data["accommodation_institution"]
        ).strip()
    if data.get("shared_room") is not None:
        prop.shared_room = to_bool(data["shared_room"])
    if data.get("listing_intent") is not None or data.get("intent") is not None:
        prop.listing_intent = normalise_choice(data.get("listing_intent") or data.get("intent"), Property.ListingIntent, prop.listing_intent)
    if prop.property_type == Property.PropertyType.LAND:
        prop.listing_intent = Property.ListingIntent.SALE
    if data.get("availability_status") is not None:
        if not (is_admin(acting_user) or acting_user.id == owner.id):
            raise PermissionError("Only the landlord or an administrator can change listing availability")
        prop.availability_status = normalise_choice(data["availability_status"], Property.AvailabilityStatus, prop.availability_status)
        if prop.availability_status != Property.AvailabilityStatus.AVAILABLE:
            prop.available_from = None
    if data.get("bedrooms") is not None:
        prop.bedrooms = int(data["bedrooms"])
    if data.get("bathrooms") is not None:
        prop.bathrooms = parse_decimal(data["bathrooms"], "bathrooms")
    for field in ["furnished", "solar_power", "borehole", "pet_friendly", "has_360_tour", "is_active", "show_exact_location", "electricity_available", "land_water_available"]:
        if data.get(field) is not None:
            setattr(prop, field, to_bool(data[field]))
    if data.get("listing_status") is not None and is_admin(acting_user):
        prop.listing_status = normalise_choice(data["listing_status"], Property.ListingStatus, prop.listing_status)
    latitude, longitude = parse_coordinates(data)
    if latitude is not None and longitude is not None:
        prop.latitude = latitude
        prop.longitude = longitude


def create_property_media(prop, data):
    photos = list(data.get("photos") or [])[:MAX_PROPERTY_PHOTOS]
    for index, value in enumerate(photos):
        if isinstance(value, dict):
            PropertyPhoto.objects.create(property=prop, caption=value.get("caption", ""), sort_order=value.get("sort_order", index))
        else:
            PropertyPhoto.objects.create(property=prop, caption=str(value), sort_order=index)
    for value in data.get("videos") or []:
        if isinstance(value, dict):
            PropertyVideo.objects.create(property=prop, external_url=value.get("external_url", ""), caption=value.get("caption", ""))
        elif str(value).startswith(("http://", "https://")):
            PropertyVideo.objects.create(property=prop, external_url=str(value))
        else:
            PropertyVideo.objects.create(property=prop, caption=str(value))


def to_bool(value):
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return str(value).strip().lower() in {"1", "true", "yes", "y", "verified", "furnished"}


def normalise_choice(value, choices, default):
    if not value:
        return default
    normalized = str(value).strip().lower().replace("/", " ").replace("-", " ").replace(" ", "_")
    for choice_value, choice_label in choices.choices:
        if normalized in {choice_value, choice_label.lower().replace(" ", "_")}:
            return choice_value
    return default


def normalise_agent_permissions(value):
    allowed = {
        "list_properties",
        "manage_listings",
        "schedule_viewings",
        "track_applications",
        "message_clients",
    }
    if value is None or value == "":
        return ["list_properties", "schedule_viewings", "message_clients"]
    if isinstance(value, str):
        raw_values = re.split(r"[,\\s]+", value)
    else:
        raw_values = list(value or [])
    return sorted({str(item).strip() for item in raw_values if str(item).strip() in allowed})


def default_checks_for_role(role):
    return ["ID front and back images submitted"]


def notify_identity_status(user, verification, actor=None):
    status = verification.status
    if status == VerificationRequest.Status.VERIFIED:
        title = "Identity verified"
        message = "Your identity document has been verified."
    elif status == VerificationRequest.Status.REJECTED:
        title = "Identity check needs attention"
        message = "The ID information did not match. Check the number and images, then submit again."
    else:
        title = "Identity check in progress"
        message = "Your documents need manual review. We will notify you when the review is complete."

    payload = {
        "kind": "identity_verification",
        "verification_id": str(verification.pk),
        "status": status,
        "message": message,
    }
    broadcast_to_user(user.pk, "notification.created", payload)
    broadcast_to_admins("admin.data.changed", {})
    if status in {VerificationRequest.Status.VERIFIED, VerificationRequest.Status.REJECTED}:
        send_push_to_users(
            [user.pk],
            title=title,
            body=message,
            data=payload,
            actor=actor or user,
            event_type="push_identity_verification",
        )



def email_otp_verified(user):
    email = str(getattr(user, "email", "") or "").strip().lower()
    if not user or not email:
        return False
    return EmailVerificationOTP.objects.filter(user_id=user.id, email=email, status=EmailVerificationOTP.Status.VERIFIED).exists()


def mask_email(email):
    value = str(email or "").strip()
    if "@" not in value:
        return value
    local, domain = value.split("@", 1)
    if len(local) <= 2:
        return f"{local[:1]}***@{domain}"
    return f"{local[:2]}***{local[-1:]}@{domain}"


def phone_otp_verified(user, phone):
    if not user or not phone:
        return False
    return PhoneVerificationOTP.objects.filter(user_id=user.id, phone=phone, status=PhoneVerificationOTP.Status.VERIFIED).exists()


def send_verification_otp_email(email, code):
    email = str(email or "").strip()
    if not email:
        return False
    try:
        validate_email_otp_provider()
        sent = send_mail(
            "Your Property24 verification OTP",
            f"Your Property24 verification OTP is {code}. It expires in 30 seconds.",
            settings.DEFAULT_FROM_EMAIL,
            [email],
            fail_silently=False,
        )
        return sent >= 1
    except Exception:
        return False


def send_phone_otp(phone, code):
    if getattr(settings, "OTP_SMS_PROVIDER", "").lower() == "twilio":
        if str(getattr(settings, "TWILIO_VERIFY_SERVICE_SID", "") or "").strip():
            return send_twilio_verify_otp(phone)
        delivered = send_twilio_phone_otp(phone, code)
        return delivered, None if delivered else "Twilio rejected or could not reach the SMS request."
    webhook_url = getattr(settings, "OTP_SMS_WEBHOOK_URL", "")
    if not webhook_url:
        return False, "No SMS provider is configured."
    payload = json.dumps({"to": phone, "message": f"Your Property24 verification code is {code}", "sender": getattr(settings, "OTP_SMS_SENDER", "Property24")}).encode("utf-8")
    headers = {"Content-Type": "application/json"}
    api_key = getattr(settings, "OTP_SMS_API_KEY", "")
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    try:
        req = urlrequest.Request(webhook_url, data=payload, headers=headers, method="POST")
        with urlrequest.urlopen(req, timeout=8) as response:
            delivered = 200 <= response.status < 300
            return delivered, None if delivered else "The SMS provider rejected the request."
    except (OSError, urlerror.URLError):
        return False, "The SMS provider could not be reached."


def send_twilio_verify_otp(phone):
    account_sid = str(getattr(settings, "TWILIO_ACCOUNT_SID", "") or "").strip()
    auth_token = str(getattr(settings, "TWILIO_AUTH_TOKEN", "") or "").strip()
    service_sid = str(
        getattr(settings, "TWILIO_VERIFY_SERVICE_SID", "") or ""
    ).strip()
    if not account_sid or not auth_token or not service_sid:
        return False, "Twilio Verify credentials or service configuration are missing."

    payload = urlencode({"To": phone, "Channel": "sms"}).encode("utf-8")
    credentials = b64encode(f"{account_sid}:{auth_token}".encode("utf-8")).decode(
        "ascii"
    )
    headers = {
        "Authorization": f"Basic {credentials}",
        "Content-Type": "application/x-www-form-urlencoded",
    }
    url = f"https://verify.twilio.com/v2/Services/{service_sid}/Verifications"
    try:
        req = urlrequest.Request(url, data=payload, headers=headers, method="POST")
        with urlrequest.urlopen(req, timeout=15) as response:
            body = json.loads(response.read().decode("utf-8"))
            delivered = 200 <= response.status < 300 and body.get("status") == "pending"
            if delivered:
                return True, None
            return False, "Twilio did not accept the verification request."
    except urlerror.HTTPError as exc:
        try:
            provider_body = json.loads(exc.read().decode("utf-8"))
        except (OSError, ValueError):
            provider_body = {}
        error_code = provider_body.get("code")
        logger.warning(
            "Twilio Verify rejected phone OTP request (HTTP %s, code %s)",
            exc.code,
            error_code or "unknown",
        )
        detail = f"Twilio error code {error_code}." if error_code else "Twilio rejected the request."
        return False, detail
    except (OSError, urlerror.URLError, ValueError) as exc:
        logger.warning("Twilio Verify phone OTP request failed (%s)", type(exc).__name__)
        return False, "Twilio could not be reached or returned an invalid response."


def verify_twilio_phone_otp(phone, code):
    account_sid = str(getattr(settings, "TWILIO_ACCOUNT_SID", "") or "").strip()
    auth_token = str(getattr(settings, "TWILIO_AUTH_TOKEN", "") or "").strip()
    service_sid = str(
        getattr(settings, "TWILIO_VERIFY_SERVICE_SID", "") or ""
    ).strip()
    if not account_sid or not auth_token or not service_sid:
        return False

    payload = urlencode({"To": phone, "Code": code}).encode("utf-8")
    credentials = b64encode(f"{account_sid}:{auth_token}".encode("utf-8")).decode(
        "ascii"
    )
    headers = {
        "Authorization": f"Basic {credentials}",
        "Content-Type": "application/x-www-form-urlencoded",
    }
    url = f"https://verify.twilio.com/v2/Services/{service_sid}/VerificationCheck"
    try:
        req = urlrequest.Request(url, data=payload, headers=headers, method="POST")
        with urlrequest.urlopen(req, timeout=15) as response:
            body = json.loads(response.read().decode("utf-8"))
            return 200 <= response.status < 300 and body.get("status") == "approved"
    except (OSError, urlerror.URLError, ValueError):
        return False


def send_twilio_phone_otp(phone, code):
    account_sid = str(getattr(settings, "TWILIO_ACCOUNT_SID", "") or "").strip()
    auth_token = str(getattr(settings, "TWILIO_AUTH_TOKEN", "") or "").strip()
    from_number = str(getattr(settings, "TWILIO_FROM_NUMBER", "") or "").strip()
    messaging_service_sid = str(getattr(settings, "TWILIO_MESSAGING_SERVICE_SID", "") or "").strip()
    values = [account_sid, auth_token, messaging_service_sid or from_number]
    if any(not value or value.startswith("replace-me") for value in values):
        return False

    payload = {
        "To": phone,
        "Body": f"Your Property24 verification code is {code}. It expires in 5 minutes.",
    }
    if messaging_service_sid:
        payload["MessagingServiceSid"] = messaging_service_sid
    else:
        payload["From"] = from_number

    encoded = urlencode(payload).encode("utf-8")
    credentials = b64encode(f"{account_sid}:{auth_token}".encode("utf-8")).decode("ascii")
    headers = {
        "Authorization": f"Basic {credentials}",
        "Content-Type": "application/x-www-form-urlencoded",
    }
    url = f"https://api.twilio.com/2010-04-01/Accounts/{account_sid}/Messages.json"
    try:
        req = urlrequest.Request(url, data=encoded, headers=headers, method="POST")
        with urlrequest.urlopen(req, timeout=10) as response:
            return 200 <= response.status < 300
    except (OSError, urlerror.URLError):
        return False


def get_verification_for_review(identifier):
    queryset = VerificationRequest.objects.select_related("user")
    try:
        parsed_uuid = uuid.UUID(str(identifier))
    except (TypeError, ValueError):
        return get_object_or_404(queryset, pk=identifier)
    return get_object_or_404(queryset, public_id=parsed_uuid)


def audit_identity_event(event_type, user, *, verification=None, actor=None, metadata=None):
    clean_metadata = dict(metadata or {})
    if verification:
        clean_metadata["verification_id"] = verification.id
        clean_metadata["status"] = verification.status
    return audit_event(
        event_type,
        actor=actor or user,
        category=SecurityAuditEvent.Category.AUTHORIZATION,
        metadata=clean_metadata,
    )


def hash_identity_number(value):
    normalized = normalize_identity_number(value)
    if not normalized:
        return ""
    key = str(getattr(settings, "IDENTITY_DOCUMENT_HMAC_KEY", "") or settings.SECRET_KEY)
    return hmac.new(key.encode("utf-8"), normalized.encode("utf-8"), hashlib.sha256).hexdigest()


def normalize_person_name(value):
    return re.sub(r"[^a-z0-9 ]", " ", str(value or "").lower()).replace("  ", " ").strip()


def fingerprint_identity_documents(files):
    digest = hashlib.sha256()
    found = False
    for field_name in ("id_front_document", "id_back_document"):
        upload = files.get(field_name)
        if not upload:
            continue
        found = True
        upload.seek(0)
        digest.update(upload.read())
        upload.seek(0)
    return digest.hexdigest() if found else ""


def mask_identity_number(value):
    normalized = normalize_identity_number(value)
    if not normalized:
        return ""
    if len(normalized) <= 6:
        return "*" * len(normalized)
    return f"{normalized[:2]}{'*' * max(len(normalized) - 4, 2)}{normalized[-2:]}"


def provider_result_to_status(result):
    if result.status == "verified" and getattr(settings, "IDENTITY_LOCAL_AUTO_VERIFY", False):
        return VerificationRequest.Status.VERIFIED
    if result.status == "rejected":
        return VerificationRequest.Status.REJECTED
    if result.status == "failed":
        return VerificationRequest.Status.FAILED
    return VerificationRequest.Status.MANUAL_REVIEW


def run_identity_verification_provider(data, files):
    provider = get_identity_verification_provider()
    return provider.verify_document(
        files=files,
        data=data,
        document_type=str(data.get("document_type") or "identity_document").strip(),
        confirmed_document_number=str(data.get("national_id_number") or "").strip(),
    )


def validate_identity_document_uploads(files, *, require_back):
    errors = []
    errors.extend(validate_identity_document_upload(files.get("id_front_document"), "ID front image"))
    if require_back or files.get("id_back_document"):
        errors.extend(validate_identity_document_upload(files.get("id_back_document"), "ID back image"))
    return errors


def validate_identity_document_upload(upload, label):
    if not upload:
        return [f"{label} is required"]
    errors = []
    if getattr(upload, "size", 0) > IDENTITY_IMAGE_MAX_BYTES:
        errors.append(f"{label} is too large")
    content_type = str(getattr(upload, "content_type", "") or "").lower()
    if content_type and content_type not in IDENTITY_IMAGE_CONTENT_TYPES:
        errors.append(f"{label} must be a JPEG, PNG, or WebP image")
    try:
        position = upload.tell()
        header = upload.read(16)
        upload.seek(position)
    except (OSError, AttributeError):
        header = b""
    jpeg_signature = bytes.fromhex("ffd8ff")
    png_signature = bytes.fromhex("89504e470d0a1a0a")
    if header and not (header.startswith(jpeg_signature) or header.startswith(png_signature) or header.startswith(b"RIFF")):
        errors.append(f"{label} file signature is not a supported image")
    try:
        position = upload.tell()
        width, height = get_image_dimensions(upload)
        upload.seek(position)
        if width and height and (width < IDENTITY_IMAGE_MIN_WIDTH or height < IDENTITY_IMAGE_MIN_HEIGHT):
            errors.append(f"{label} resolution is too low")
    except (OSError, AttributeError, TypeError, ValueError):
        errors.append(f"{label} could not be read as an image")
    return errors


def normalize_identity_number(value):
    return re.sub(r"[^A-Z0-9]", "", str(value or "").upper())



def is_valid_generic_document_number(value):
    return bool(GENERIC_DOCUMENT_NUMBER_RE.fullmatch(str(value or "").strip()))


def normalize_phone(value):
    normalized = re.sub(r"[\s().-]", "", str(value or "").strip())
    if normalized.startswith("+2630"):
        return "+263" + normalized[5:]
    if normalized.startswith("2630"):
        return "+263" + normalized[4:]
    if normalized.startswith("0") and normalized[1:].isdigit() and len(normalized) in {9, 10}:
        return "+263" + normalized[1:]
    if normalized.startswith("263"):
        return "+" + normalized
    return normalized


def phone_change_error(user, phone):
    """Phone numbers are account identifiers after the first one is assigned."""
    current_phone = normalize_phone(getattr(user, "phone", ""))
    if current_phone and current_phone != normalize_phone(phone):
        return "Phone number cannot be changed once it has been set"
    return ""


def phone_lookup_values(phone):
    normalized = normalize_phone(phone)
    if not normalized:
        return []
    values = {normalized}
    if normalized.startswith("+"):
        values.add(normalized[1:])
    else:
        values.add(f"+{normalized}")
    if normalized.startswith("+263") and len(normalized) > 4:
        subscriber = normalized[4:]
        values.add(f"0{subscriber}")
        values.add(f"263{subscriber}")
        values.add(f"+2630{subscriber}")
        values.add(f"2630{subscriber}")
    return list(values)


def phone_identity_query(phone):
    values = phone_lookup_values(phone)
    if not values:
        return Q(pk__isnull=True)
    query = Q(phone__in=values)
    for value in values:
        query |= Q(username__iexact=value) | Q(email__iexact=value)
    return query


def normalize_email(value):
    return str(value or "").strip().lower()


def hash_otp(code):
    return hashlib.sha256(f"{settings.SECRET_KEY}:{str(code).strip()}".encode("utf-8")).hexdigest()


def contains_control_chars(value):
    return bool(CONTROL_CHAR_RE.search(str(value or "")))


def validate_text_field(value, field_name, max_length, required=False):
    text_value = str(value or "").strip()
    if required and not text_value:
        return f"{field_name} is required"
    if len(text_value) > max_length:
        return f"{field_name} must be {max_length} characters or fewer"
    if contains_control_chars(text_value):
        return f"{field_name} cannot contain control characters"
    return ""


def validate_email_field(email, required=False):
    error = validate_text_field(email, "Email address", EMAIL_MAX_LENGTH, required=required)
    if error or not email:
        return error
    try:
        validate_email_value(email)
    except ValidationError:
        return "Enter a valid email address"
    return ""


def validate_phone_field(phone, required=False):
    error = validate_text_field(phone, "Phone number", PHONE_MAX_LENGTH, required=required)
    if error or not phone:
        return error
    if not ZIMBABWE_PHONE_RE.fullmatch(phone):
        return "Phone number must be a valid Zimbabwe number, for example +263771234567"
    return ""


def validate_account_password(password):
    raw_password = str(password or "")
    if not raw_password:
        return "Password is required"
    if len(raw_password) < PASSWORD_MIN_LENGTH:
        return f"Password must be at least {PASSWORD_MIN_LENGTH} characters"
    if len(raw_password) > PASSWORD_MAX_LENGTH:
        return f"Password must be {PASSWORD_MAX_LENGTH} characters or fewer"
    if not raw_password.strip():
        return "Password must include at least one non-space character"
    if not raw_password.isprintable():
        return "Password cannot contain control characters"
    try:
        validate_password(raw_password)
    except ValidationError as exc:
        return " ".join(str(message) for message in exc.messages)
    return ""


def mask_phone(phone):
    value = str(phone or "")
    if len(value) <= 4:
        return value
    return f"{'*' * max(len(value) - 4, 0)}{value[-4:]}"


def mask_email(email):
    value = str(email or "")
    if "@" not in value:
        return value
    name, domain = value.split("@", 1)
    if len(name) <= 2:
        masked_name = name[:1] + "*"
    else:
        masked_name = f"{name[:1]}{'*' * (len(name) - 2)}{name[-1:]}"
    return f"{masked_name}@{domain}"


def validate_public_registration_payload(data):
    username = str(data.get("username") or data.get("email") or "").strip()
    email = normalize_email(data.get("email"))
    phone = normalize_phone(data.get("phone")) if data.get("phone") is not None else ""
    password = data.get("password") or ""
    role = data.get("account_type") or data.get("role") or User.Roles.TENANT
    role = normalise_choice(role, User.Roles, role)

    if role not in PUBLIC_ACCOUNT_ROLES:
        return None, "Public registration only supports tenant or landlord accounts"
    try:
        marketplace_capabilities = validated_marketplace_capabilities(
            data.get("marketplace_capabilities", [])
        )
    except ValueError as exc:
        return None, str(exc)
    for error in (
        validate_text_field(username, "Username", USERNAME_MAX_LENGTH, required=True),
        validate_email_field(email, required=True),
        validate_text_field(data.get("name") or data.get("full_name", ""), "Full name", NAME_MAX_LENGTH),
        validate_phone_field(phone, required=False),
    ):
        if error:
            return None, error
    password_error = validate_account_password(password)
    if password_error:
        return None, password_error
    if email and User.objects.filter(email__iexact=email).exists():
        return None, "An account with this email already exists"
    if User.objects.filter(username__iexact=username).exists():
        return None, "An account with this username already exists"
    if validate_phone_field(normalize_phone(username), required=False) == "":
        return None, "Phone numbers cannot be used as usernames"
    if phone and User.objects.filter(phone_identity_query(phone)).exists():
        return None, "An account with this phone number already exists"

    return {
        "username": username,
        "email": email,
        "phone": phone,
        "password": password,
        "full_name": data.get("name") or data.get("full_name", ""),
        "role": role,
        "marketplace_capabilities": marketplace_capabilities,
    }, ""


def create_registration_otp_challenge(data):
    cleaned, error = validate_public_registration_payload(data)
    if error:
        return None, "", error

    pending_match = Q(username__iexact=cleaned["username"])
    if cleaned["email"]:
        pending_match |= Q(email=cleaned["email"])
    PendingRegistrationOTP.objects.filter(status=PendingRegistrationOTP.Status.PENDING).filter(pending_match).update(status=PendingRegistrationOTP.Status.EXPIRED)

    otp_code = get_random_string(6, allowed_chars="0123456789")
    challenge = PendingRegistrationOTP.objects.create(
        username=cleaned["username"],
        email=cleaned["email"],
        phone=cleaned["phone"],
        full_name=cleaned["full_name"],
        role=cleaned["role"],
        marketplace_capabilities=cleaned["marketplace_capabilities"],
        password_hash=make_password(cleaned["password"]),
        code_hash=hash_otp(otp_code),
        sent_to=cleaned["email"],
        expires_at=timezone.now() + timedelta(minutes=settings.REGISTRATION_OTP_TTL_MINUTES),
    )
    try:
        send_registration_otp(challenge.email, otp_code)
    except ValueError as exc:
        challenge.status = PendingRegistrationOTP.Status.EXPIRED
        challenge.save(update_fields=["status", "updated_at"])
        return None, "", str(exc)
    return challenge, otp_code, ""


def send_registration_otp(email, code):
    subject = "Your Property24 account OTP"
    message = f"Your Property24 account OTP is {code}. It expires in {settings.REGISTRATION_OTP_TTL_MINUTES} minutes."
    validate_email_otp_provider()
    try:
        sent = send_mail(subject, message, settings.DEFAULT_FROM_EMAIL, [email], fail_silently=False)
    except smtplib.SMTPAuthenticationError as exc:
        logger.exception("Registration OTP email delivery failed with an SMTP authentication error")
        raise ValueError("Gmail SMTP authentication failed. Update EMAIL_HOST_PASSWORD with a valid Gmail app password") from exc
    except smtplib.SMTPException as exc:
        logger.exception("Registration OTP email delivery failed with an SMTP error")
        raise ValueError("Gmail SMTP could not deliver the verification email") from exc
    except Exception as exc:
        logger.exception("Registration OTP email delivery failed with an unexpected error")
        raise ValueError("OTP email could not be sent. Try again later") from exc
    if sent < 1:
        raise ValueError("OTP email could not be sent. Try again later")


def validate_email_otp_provider():
    backend = settings.EMAIL_BACKEND
    if backend.endswith(("locmem.EmailBackend", "console.EmailBackend")):
        return
    if backend.endswith("smtp.EmailBackend"):
        values = [settings.EMAIL_HOST, settings.EMAIL_HOST_USER, settings.EMAIL_HOST_PASSWORD]
        if any(not str(value or "").strip() or str(value).startswith("replace-me") for value in values):
            raise ValueError("Email OTP provider is not configured")
        return
    # Allow custom email backends provided by the app; if they cannot actually send,
    # the email layer itself will still raise and the view will surface a clear error.


def create_public_account_from_otp(challenge):
    if User.objects.filter(email__iexact=challenge.email).exists() and challenge.email:
        return None, "An account with this email already exists"
    if User.objects.filter(username__iexact=challenge.username).exists():
        return None, "An account with this username already exists"
    if challenge.phone and User.objects.filter(Q(phone=challenge.phone) | Q(username__iexact=challenge.phone) | Q(email__iexact=challenge.phone)).exists():
        return None, "An account with this phone number already exists"


    try:
        user = User(
            username=challenge.username,
            email=challenge.email,
            password=challenge.password_hash,
            full_name=challenge.full_name,
            phone=challenge.phone,
            role=challenge.role,
            marketplace_capabilities=challenge.marketplace_capabilities,
            is_verified=False,
            email_verified=True,
        )
        user.save()
    except IntegrityError:
        return None, "An account with these details already exists"
    broadcast_to_admins("admin.data.changed", {})
    return user, ""

def create_public_account(data, require_password=True):
    username = str(data.get("username") or data.get("email") or data.get("phone") or "").strip()
    if not username:
        return None, "username, email, or phone is required"

    role = data.get("account_type") or data.get("role") or User.Roles.TENANT
    role = normalise_choice(role, User.Roles, role)
    if role not in PUBLIC_ACCOUNT_ROLES:
        return None, "Public registration only supports tenant or landlord accounts"
    try:
        marketplace_capabilities = validated_marketplace_capabilities(
            data.get("marketplace_capabilities", [])
        )
    except ValueError as exc:
        return None, str(exc)

    email = normalize_email(data.get("email"))
    phone = normalize_phone(data.get("phone"))
    full_name = str(data.get("name") or data.get("full_name", "")).strip()
    password = data.get("password") or ""
    for error in (
        validate_text_field(username, "Username", USERNAME_MAX_LENGTH, required=True),
        validate_email_field(email, required=require_password),
        validate_phone_field(phone, required=False),
        validate_text_field(full_name, "Full name", NAME_MAX_LENGTH),
    ):
        if error:
            return None, error
    if require_password:
        password_error = validate_account_password(password)
        if password_error:
            return None, password_error
    elif password and validate_account_password(password):
        return None, validate_account_password(password)
    if email and User.objects.filter(email__iexact=email).exists():
        return None, "An account with this email already exists"
    if User.objects.filter(username__iexact=username).exists():
        return None, "An account with this username already exists"
    if phone and User.objects.filter(phone_identity_query(phone)).exists():
        return None, "An account with this phone number already exists"
    if normalize_phone(username) and User.objects.filter(phone_identity_query(username)).exists():
        return None, "An account with this username or phone number already exists"

    try:
        user = User.objects.create_user(
            username=username,
            email=email,
            password=password or get_random_string(32),
            full_name=full_name,
            phone=phone,
            role=role,
            marketplace_capabilities=marketplace_capabilities,
            is_verified=False,
            profile_picture_url=data.get("profile_picture_url") or data.get("profile_picture", ""),
            cover_photo_url=data.get("cover_photo_url") or data.get("cover_photo", ""),
            bio=data.get("bio", ""),
        )
    except IntegrityError:
        return None, "An account with these details already exists"
    broadcast_to_admins("admin.data.changed", {})
    return user, ""


def create_google_account(claims, data):
    requested_role = data.get("account_type") or data.get("role")
    role = normalise_choice(requested_role, User.Roles, requested_role) if requested_role else None
    if requested_role and role not in PUBLIC_ACCOUNT_ROLES:
        return None, "Google registration only supports tenant or landlord accounts"
    try:
        marketplace_capabilities = validated_marketplace_capabilities(
            data.get("marketplace_capabilities", [])
        )
    except ValueError as exc:
        return None, str(exc)

    subject = claims["sub"]
    email = claims.get("email", "")
    email_verified = bool(claims.get("email_verified"))
    name = data.get("name") or claims.get("name") or email
    picture = claims.get("picture", "")
    phone = normalize_phone(data.get("phone"))

    for error in (
        validate_email_field(email, required=False),
        validate_text_field(name, "Full name", NAME_MAX_LENGTH),
    ):
        if error:
            return None, error

    user = User.objects.filter(google_subject=subject).first()
    if user is None and email:
        user = User.objects.filter(email__iexact=email).first()

    if user is None:
        if not role:
            return None, "Choose an account type before creating a Google account"
        phone_error = validate_phone_field(phone, required=False)
        if phone_error:
            return None, phone_error
        if phone and User.objects.filter(phone_identity_query(phone)).exists():
            return None, "An account with this phone number already exists"
        try:
            user = User.objects.create_user(
                    username=f"google:{subject}",
                    email=email,
                    password=get_random_string(32),
                    full_name=name,
                    phone=phone,
                    role=role or User.Roles.TENANT,
                    marketplace_capabilities=marketplace_capabilities,
                    is_verified=False,
                    auth_provider="google",
                    google_subject=subject,
                    google_email_verified=email_verified,
                    email_verified=email_verified,
                    profile_picture_url=picture,
                    cover_photo_url=data.get("cover_photo_url") or data.get("cover_photo", ""),
                    bio=data.get("bio", ""),
                )
        except IntegrityError:
            return None, "A Google account with these details already exists"
        broadcast_to_admins("admin.data.changed", {})
        return user, ""

    changed_fields = []
    updates = {
        "auth_provider": "google",
        "google_subject": subject,
        "google_email_verified": email_verified,
    }
    if email_verified:
        updates["email_verified"] = True
    if email and not user.email:
        updates["email"] = email
    if name and not user.full_name:
        updates["full_name"] = name
    if picture and not user.profile_picture and not user.profile_picture_url:
        updates["profile_picture_url"] = picture
    for field, value in updates.items():
        if getattr(user, field) != value:
            setattr(user, field, value)
            changed_fields.append(field)
    if changed_fields:
        user.save(update_fields=changed_fields)
    return user, ""


def record_ai_analysis(result, target_type="", target_id=None):
    return AIAnalysis.objects.create(
        analysis_type=result["analysis_type"],
        target_type=target_type,
        target_id=target_id,
        provider=result.get("provider", settings.AI_PROVIDER),
        model=result.get("model", settings.AI_MODEL),
        score=result.get("score", {}),
        confidence=Decimal(str(result.get("confidence", 0))),
        flags=result.get("flags", []),
        recommendation=result.get("recommendation", ""),
        summary=result.get("summary", ""),
        result=result,
    )


def serialize_ai_analysis(analysis):
    return {
        "id": analysis.id,
        "analysis_type": analysis.analysis_type,
        "target_type": analysis.target_type,
        "target_id": analysis.target_id,
        "provider": analysis.provider,
        "model": analysis.model,
        "score": analysis.score,
        "confidence": str(analysis.confidence),
        "flags": analysis.flags,
        "recommendation": analysis.recommendation,
        "summary": analysis.summary,
        "result": analysis.result,
        "created_at": analysis.created_at.isoformat(),
    }


def account_onboarding_complete(user):
    if not user or user.role not in VERIFICATION_REQUIRED_ROLES:
        return True
    return bool(user.email_verified)


def full_verification_required(user):
    return user.role in PUBLIC_ACCOUNT_ROLES and not user.is_verified


def user_greeting():
    hour = timezone.localtime().hour
    if hour < 12:
        return "Good morning"
    if hour < 17:
        return "Good afternoon"
    return "Good evening"
def serialize_user(user):
    online = user_is_online(user)
    last_seen_at = timezone.now() if online else user.last_seen_at
    return {
        "id": user.id,
        "username": user.username,
        "name": str(user),
        "greeting": user_greeting(),
        "server_time": timezone.localtime().isoformat(),
        "email": user.email,
        "phone": user.phone,
        "role": user.role,
        "account_type": user.role,
        "verified": user.is_verified,
        "identity_documents_submitted": user.identity_documents_submitted,
        "email_verified": user.email_verified,
        "phone_verified": user.phone_verified,
        "active": user.is_active,
        "parent_landlord_id": user.parent_landlord_id,
        "account_onboarding_complete": account_onboarding_complete(user),
        "profile_status": "verified" if user.is_verified else "account_ready" if account_onboarding_complete(user) else "onboarding_required",
        "verification_required": full_verification_required(user),
        "auth_provider": user.auth_provider,
        "google_email_verified": user.google_email_verified,
        "profile_picture": account_media_url(user, "profile_picture"),
        "cover_photo": account_media_url(user, "cover_photo"),
        "bio": user.bio,
        "last_seen_at": last_seen_at.isoformat() if last_seen_at else None,
        "online": online,
    }


def serialize_service_listing(service):
    return {
        "id": service.id,
        "owner_id": service.owner_id,
        "owner": serialize_user(service.owner),
        "title": service.title,
        "category": service.category,
        "description": service.description,
        "location": service.location,
        "price": str(service.price) if service.price is not None else None,
        "price_type": service.price_type,
        "active": service.is_active,
        "status": "active" if service.is_active else "closed",
        "created_at": service.created_at.isoformat(),
        "updated_at": service.updated_at.isoformat(),
    }


def serialize_service_request(service_request):
    return {
        "id": service_request.id,
        "service_id": service_request.service_id,
        "service_title": service_request.service.title,
        "owner_id": service_request.service.owner_id,
        "owner": serialize_user(service_request.service.owner),
        "requester_id": service_request.requester_id,
        "requester": serialize_user(service_request.requester),
        "message": service_request.message,
        "status": service_request.status,
        "status_history": serialize_marketplace_status_history(service_request),
        "created_at": service_request.created_at.isoformat(),
    }


def serialize_job_posting(job):
    return {
        "id": job.id,
        "owner_id": job.owner_id,
        "owner": serialize_user(job.owner),
        "title": job.title,
        "category": job.category,
        "description": job.description,
        "location": job.location,
        "employment_type": job.employment_type,
        "compensation": job.compensation,
        "active": job.is_active,
        "status": "active" if job.is_active else "closed",
        "created_at": job.created_at.isoformat(),
        "updated_at": job.updated_at.isoformat(),
    }


def serialize_job_application(application):
    return {
        "id": application.id,
        "job_id": application.job_id,
        "job_title": application.job.title,
        "owner_id": application.job.owner_id,
        "owner": serialize_user(application.job.owner),
        "applicant_id": application.applicant_id,
        "applicant": serialize_user(application.applicant),
        "cover_message": application.cover_message,
        "status": application.status,
        "status_history": serialize_marketplace_status_history(application),
        "created_at": application.created_at.isoformat(),
    }


def serialize_marketplace_status_history(instance):
    history = instance.status_history or []
    if history:
        return history
    return [
        {
            "status": instance.status,
            "changed_by_id": None,
            "created_at": instance.created_at.isoformat(),
        }
    ]


def serialize_notification(notification):
    return {
        "id": str(notification.id),
        "kind": notification.kind,
        "message": notification.message,
        "payload": notification.payload,
        "is_read": notification.is_read,
        "created_at": notification.created_at.isoformat(),
    }


def account_media_url(user, field_name):
    external_url = getattr(user, f"{field_name}_url", "")
    if external_url:
        return external_url
    media_file = getattr(user, field_name, None)
    if media_file:
        try:
            return signed_media_url(media_file)
        except ValueError:
            return ""
    return ""


def serialize_account_context(user):
    capabilities = account_capabilities(user)
    visible_sections = list(ROLE_VISIBLE_SECTIONS.get(user.role, []))
    if can_list_properties(user) and "properties" not in visible_sections:
        visible_sections.append("properties")
    return {
        "account_type": user.role,
        "is_verified": user.is_verified,
        "account_onboarding_complete": account_onboarding_complete(user),
        "email_verified": user.email_verified,
        "phone_verified": user.phone_verified,
        "can_switch_account_type": False,
        "visible_sections": visible_sections,
        "capabilities": sorted(capabilities),
        "hidden_sections": sorted({section for sections in ROLE_VISIBLE_SECTIONS.values() for section in sections} - set(visible_sections)),
        "onboarding": {
            "required": user.role in VERIFICATION_REQUIRED_ROLES and not account_onboarding_complete(user),
            "requirements": [] if account_onboarding_complete(user) else ROLE_ONBOARDING_REQUIREMENTS.get(user.role, []),
            "next_endpoint": "/api/verifications/" if user.role in VERIFICATION_REQUIRED_ROLES and not account_onboarding_complete(user) else "",
            "full_verification_required": full_verification_required(user),
            "full_verification_endpoint": "/api/verifications/" if full_verification_required(user) else "",
        },
    }


def media_asset_queryset_for_user(user):
    assets = MediaAsset.objects.filter(status=MediaAsset.Status.ACTIVE)
    if is_admin(user):
        return assets.exclude(scope=MediaAsset.Scope.CHAT)
    property_ids = [str(item) for item in user_properties(user).values_list("id", flat=True)] if can_list_properties(user) else []
    visible_property_photo_ids = [str(item) for item in PropertyPhoto.objects.filter(property_id__in=property_ids).values_list("id", flat=True)]
    visible_property_video_ids = [str(item) for item in PropertyVideo.objects.filter(property_id__in=property_ids).values_list("id", flat=True)]
    conversation_message_ids = [str(item) for item in Message.objects.filter(conversation__participants=user).values_list("id", flat=True)]
    return assets.filter(
        Q(owner=user)
        | Q(access=MediaAsset.Access.PUBLIC, scope=MediaAsset.Scope.PROPERTY)
        | Q(source_model="message", source_id__in=conversation_message_ids)
        | Q(source_model="property_photo", source_id__in=visible_property_photo_ids)
        | Q(source_model="property_video", source_id__in=visible_property_video_ids)
    ).distinct()


def can_access_media_asset(user, asset):
    if not user or not user.is_authenticated:
        return asset.access == MediaAsset.Access.PUBLIC and asset.scope == MediaAsset.Scope.PROPERTY and asset.status == MediaAsset.Status.ACTIVE
    return media_asset_queryset_for_user(user).filter(pk=asset.pk).exists()


def can_delete_media_asset(user, asset):
    if not user or not user.is_authenticated:
        return False
    if is_admin(user) or asset.owner_id == user.id:
        return True
    if asset.source_model in {"property_photo", "property_video"}:
        prop = property_for_media_asset(asset)
        return bool(prop and can_manage_property(user, prop))
    return False


def property_for_media_asset(asset):
    if asset.source_model == "property_photo":
        item = PropertyPhoto.objects.select_related("property").filter(pk=asset.source_id).first()
        return item.property if item else None
    if asset.source_model == "property_video":
        item = PropertyVideo.objects.select_related("property").filter(pk=asset.source_id).first()
        return item.property if item else None
    return None


def remove_media_assets(source_model, source_id, slot=None):
    assets = MediaAsset.objects.filter(source_model=source_model, source_id=str(source_id), status=MediaAsset.Status.ACTIVE)
    if slot:
        assets = assets.filter(metadata__slot=slot)
    for asset in assets:
        soft_delete_media_asset(asset)


def clear_media_source(asset):
    if asset.source_model == "property_photo":
        PropertyPhoto.objects.filter(pk=asset.source_id).delete()
    elif asset.source_model == "property_video":
        video = PropertyVideo.objects.filter(pk=asset.source_id).first()
        if video:
            video.video = ""
            video.external_url = ""
            video.save(update_fields=["video", "external_url"])
    elif asset.source_model == "message":
        message = Message.objects.filter(pk=asset.source_id).first()
        if message:
            message.attachment = ""
            message.attachment_url = ""
            message.attachment_type = ""
            message.attachment_name = ""
            message.save(update_fields=["attachment", "attachment_url", "attachment_type", "attachment_name"])
    elif asset.source_model == "user":
        user = User.objects.filter(pk=asset.source_id).first()
        if user:
            slot = (asset.metadata or {}).get("slot")
            if slot == "profile_picture":
                user.profile_picture = ""
                user.profile_picture_url = ""
                user.save(update_fields=["profile_picture", "profile_picture_url"])
            elif slot == "cover_photo":
                user.cover_photo = ""
                user.cover_photo_url = ""
                user.save(update_fields=["cover_photo", "cover_photo_url"])


def broadcast_property_change(prop, action):
    payload = {"action": action, "property": serialize_property(prop)}
    broadcast_to_public("property.changed", payload)
    recipient_ids = {prop.owner_id}
    if prop.agent_id:
        recipient_ids.add(prop.agent_id)
    for recipient_id in recipient_ids:
        broadcast_to_user(recipient_id, "property.changed", payload)
    _notify_saved_search_matches(prop)


def broadcast_property_engagement(prop, action):
    broadcast_to_public(
        "property.engagement.changed",
        {"action": action, "property": serialize_property(prop)},
    )

def serialize_property(prop):
    insights = property_insights(prop)
    neighborhood = _serialize_neighborhood(_neighborhood_for_property(prop))
    return {
        "id": prop.id,
        "created_at": prop.created_at.isoformat(),
        "owner": serialize_user(prop.owner),
        "agent": serialize_user(prop.agent) if prop.agent else None,
        "title": prop.title,
        "description": prop.description,
        "address": prop.address,
        "city": prop.city,
        "suburb": prop.suburb,
        "gps": f"{prop.latitude}, {prop.longitude}" if prop.latitude is not None and prop.longitude is not None else "",
        "latitude": str(prop.latitude) if prop.latitude is not None else "",
        "longitude": str(prop.longitude) if prop.longitude is not None else "",
        "show_exact_location": prop.show_exact_location,
        "listing_categories": prop.listing_categories,
        "listing_details": prop.listing_details,
        "listing_intent": prop.listing_intent,
        "availability_status": prop.availability_status,
        "available_from": prop.available_from.isoformat() if prop.available_from else None,
        "monthly_rent": str(prop.monthly_rent),
        "deposit_required": str(prop.deposit_required),
        "property_type": prop.property_type,
        "accommodation_institution": prop.accommodation_institution,
        "shared_room": prop.shared_room,
        "bedrooms": prop.bedrooms,
        "stand_reference": prop.stand_reference,
        "stands_available": prop.stands_available,
        "land_size": str(prop.land_size) if prop.land_size is not None else "",
        "land_size_unit": prop.land_size_unit,
        "title_deed_status": prop.title_deed_status,
        "servicing_status": prop.servicing_status,
        "zoning": prop.zoning,
        "road_access": prop.road_access,
        "electricity_available": prop.electricity_available,
        "land_water_available": prop.land_water_available,
        "bathrooms": str(prop.bathrooms),
        "furnished": prop.furnished,
        "water_availability": prop.water_availability,
        "solar_power": prop.solar_power,
        "borehole": prop.borehole,
        "parking": prop.parking,
        "pet_friendly": prop.pet_friendly,
        "has_360_tour": prop.has_360_tour,
        "verified": prop.is_verified and prop.owner.is_verified,
        "listing_status": prop.listing_status,
        "photos": [signed_media_url(photo.image) if photo.image else photo.caption for photo in prop.photos.all()],
        "videos": [video.external_url or (signed_media_url(video.video) if video.video else video.caption) for video in prop.videos.all()],
        "listing_views": prop.views_count,
        "saved_count": getattr(prop, "saved_total", None) if hasattr(prop, "saved_total") else prop.saved_by.count(),
        "likes_count": getattr(prop, "likes_total", None) if hasattr(prop, "likes_total") else prop.likes.count(),
        "applications_count": getattr(prop, "application_total", None) if hasattr(prop, "application_total") else prop.applications.count(),
        "passport_id": insights["passport_id"],
        "trust_score": insights["trust_score"],
        "trust_breakdown": insights["trust_breakdown"],
        "trust_penalties": insights["trust_penalties"],
        "admin_review_required": insights["admin_review_required"],
        "availability_label": insights["availability_label"],
        "availability_state": insights["availability_state"],
        "available_from": insights["available_from"],
        "last_confirmed_at": insights["last_confirmed_at"],
        "availability_needs_confirmation": insights["availability_needs_confirmation"],
        "availability_temporarily_hidden": insights["availability_temporarily_hidden"],
        "neighborhood": neighborhood,
        "comments_count": getattr(prop, "comment_total", None) if hasattr(prop, "comment_total") else prop.comments.count(),
    }


def serialize_property_photo(photo):
    return {
        "id": photo.id,
        "property_id": photo.property_id,
        "image": signed_media_url(photo.image) if photo.image else "",
        "caption": photo.caption,
        "sort_order": photo.sort_order,
    }


def serialize_property_comment(comment):
    return {
        "id": comment.id,
        "property_id": comment.property_id,
        "author": serialize_user(comment.author),
        "author_id": comment.author_id,
        "parent_id": comment.parent_id,
        "body": comment.body,
        "media_url": comment.media_url,
        "likes_count": comment.likes_count,
        "created_at": comment.created_at.isoformat(),
        "updated_at": comment.updated_at.isoformat(),
    }


def serialize_property_video(video):
    return {
        "id": video.id,
        "property_id": video.property_id,
        "video": signed_media_url(video.video) if video.video else "",
        "external_url": video.external_url,
        "caption": video.caption,
    }


def serialize_application(application):
    return {
        "id": application.id,
        "property_id": application.property_id,
        "property": application.property.title,
        "tenant_id": application.tenant_id,
        "tenant": str(application.tenant),
        "status": application.status,
        "score": application.score,
        "message": application.message,
        "created_at": application.created_at.isoformat(),
    }


def serialize_verification(verification, acting_user=None):
    return {
        "id": str(verification.public_id),
        "user_id": verification.user_id,
        "name": str(verification.user),
        "role": verification.role,
        "checks": verification.checks,
        "phone_verified": verification.phone_verified,
        "email_verified": verification.email_verified,
        "privacy_notice_accepted": verification.privacy_notice_accepted,
        "document_type": verification.document_type,
        "residential_address": verification.residential_address,
        "address_gps_confirmed": verification.address_gps_confirmed,
        "proof_of_address_document_uploaded": bool(verification.proof_of_address_document),
        "proof_of_address_confirmed": verification.proof_of_address_confirmed,
        "politically_exposed_person": verification.politically_exposed_person,
        "declaration_accepted": verification.declaration_accepted,
        "id_front_document_uploaded": bool(verification.id_front_document),
        "id_back_document_uploaded": bool(verification.id_back_document),
        "extracted_national_id_number": verification.extracted_national_id_number,
        "verification_method": verification.verification_method,
        "verification_provider": verification.verification_provider,
        "verification_score": str(verification.verification_score) if verification.verification_score is not None else "",
        "failure_reason": verification.failure_reason if is_admin(acting_user) else "",
        "identity_verified": verification.status in {VerificationRequest.Status.VERIFIED, VerificationRequest.Status.APPROVED},
        "identity_confirmed": verification.identity_confirmed,
        "liveness_document_uploaded": bool(verification.liveness_document),
        "selfie_document_uploaded": bool(verification.selfie_document),
        "ownership_or_authorization_document_uploaded": bool(verification.ownership_or_authorization_document),
        "estate_agency_registration": verification.estate_agency_registration,
        "agency_name": verification.agency_name,
        "contact_details": verification.contact_details,
        "status": verification.status,
        "reviewed_by": str(verification.reviewed_by) if verification.reviewed_by else "",
        "submitted_at": verification.submitted_at.isoformat(),
        "reviewed_at": verification.reviewed_at.isoformat() if verification.reviewed_at else None,
    }


def serialize_viewing(viewing, conversation_id=None):
    if conversation_id is None:
        conversation_id = Conversation.objects.filter(
            property_id=viewing.property_id,
            participants__id=viewing.tenant_id,
        ).filter(
            participants__id=viewing.property.owner_id,
        ).values_list("id", flat=True).first()
    return {
        "id": viewing.id,
        "property_id": viewing.property_id,
        "property": viewing.property.title,
        "tenant_id": viewing.tenant_id,
        "tenant": str(viewing.tenant),
        "agent_id": viewing.agent_id,
        "agent": str(viewing.agent) if viewing.agent else "",
        "scheduled_for": serialize_date(viewing.scheduled_for),
        "status": viewing.status,
        "notes": viewing.notes,
        "conversation_id": conversation_id,
    }


def serialize_conversation(conversation, viewer=None):
    messages = getattr(conversation, "latest_messages", None)
    if messages is None:
        messages = list(
            conversation.messages.select_related("sender").order_by(
                "-created_at", "-id"
            )[:1]
        )
    unread_count = 0
    if viewer and not is_admin(viewer):
        unread_count = MessageReceipt.objects.filter(
            message__conversation_id=conversation.id,
            user_id=viewer.id,
            read_at__isnull=True,
        ).exclude(message__sender_id=viewer.id).count()
    return {
        "id": conversation.id,
        "property_id": conversation.property_id,
        "title": conversation.title,
        "participants": [serialize_user(user) for user in conversation.participants.all()],
        "phone_numbers_revealed": conversation.phone_numbers_revealed,
        "last_message": serialize_message(messages[0]) if messages else None,
        "updated_at": conversation.updated_at.isoformat(),
        "unread_count": unread_count,
    }


def serialize_message(message):
    loaded_receipts = getattr(message, "_loaded_receipts", None)
    if loaded_receipts is None:
        loaded_receipts = message.receipts.select_related("user").all()
    receipts = [serialize_message_receipt(receipt) for receipt in loaded_receipts]
    active_receipts = [receipt for receipt in receipts if str(receipt["user_id"]) != str(message.sender_id)]
    if active_receipts and all(receipt.get("read_at") for receipt in active_receipts):
        delivery_status = "read"
    elif active_receipts and all(receipt.get("delivered_at") for receipt in active_receipts):
        delivery_status = "delivered"
    else:
        delivery_status = "sent"
    is_deleted = bool(message.deleted_at)
    return {
        "id": message.id,
        "conversation_id": message.conversation_id,
        "sender_id": message.sender_id,
        "sender": str(message.sender),
        "body": "This message was deleted" if is_deleted else message.body,
        "client_message_id": message.client_message_id,
        "attachment_url": "" if is_deleted else message_attachment_url(message),
        "attachment_type": "" if is_deleted else message.attachment_type,
        "attachment_name": "" if is_deleted else message.attachment_name,
        "created_at": message.created_at.isoformat(),
        "read_at": message.read_at.isoformat() if message.read_at else None,
        "edited_at": message.edited_at.isoformat() if message.edited_at else None,
        "deleted_at": message.deleted_at.isoformat() if message.deleted_at else None,
        "deleted": is_deleted,
        "delivery_status": delivery_status,
        "receipts": receipts,
    }


def serialize_message_receipt(receipt):
    return {
        "user_id": receipt.user_id,
        "delivered_at": receipt.delivered_at.isoformat() if receipt.delivered_at else None,
        "read_at": receipt.read_at.isoformat() if receipt.read_at else None,
    }


def message_attachment_url(message):
    if message.attachment:
        try:
            return signed_media_url(message.attachment)
        except Exception:
            return ""
    return message.attachment_url


def serialize_call_session(call, viewer=None):
    payload = {
        "id": call.id,
        "conversation_id": call.conversation_id,
        "initiator_id": call.initiator_id,
        "mode": call.mode,
        "status": call.status,
        "created_at": call.created_at.isoformat(),
        "ended_at": call.ended_at.isoformat() if call.ended_at else None,
    }
    if viewer is not None:
        participants = [participant for participant in call.conversation.participants.all() if participant.id != viewer.id]
        contact = participants[0] if participants else call.initiator
        payload.update({
            "contact_id": contact.id if contact else None,
            "contact_name": contact.get_full_name() or contact.username if contact else "",
            "property_title": call.conversation.property.title if call.conversation.property else "",
            "conversation_title": call.conversation.title,
        })
    return payload


def serialize_supplier_follow(supplier, following):
    return {
        "supplier_id": supplier.id,
        "following": following,
        "followers_count": supplier.supplier_followers.count(),
    }


def serialize_review(review):
    return {
        "id": review.id,
        "tenant_id": review.tenant_id,
        "tenant": str(review.tenant),
        "landlord_id": review.landlord_id,
        "landlord": str(review.landlord),
        "rating": review.rating,
        "comment": review.comment,
        "created_at": review.created_at.isoformat(),
    }


def serialize_report(report):
    return {
        "id": report.id,
        "reporter_id": report.reporter_id,
        "reporter": str(report.reporter),
        "property_id": report.property_id,
        "subject": report.subject,
        "description": report.description,
        "status": report.status,
        "assigned_admin_id": report.assigned_admin_id,
        "assigned_admin": str(report.assigned_admin) if report.assigned_admin else "",
        "created_at": report.created_at.isoformat(),
        "resolved_at": report.resolved_at.isoformat() if report.resolved_at else None,
    }


def serialize_commission(commission):
    return {
        "id": commission.id,
        "agent_id": commission.agent_id,
        "agent": str(commission.agent),
        "property_id": commission.property_id,
        "property": commission.property.title,
        "amount": str(commission.amount),
        "status": commission.status,
        "created_at": commission.created_at.isoformat(),
    }


def serialize_date(value):
    return value.isoformat() if hasattr(value, "isoformat") else str(value)

@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def ai_property_search(request):
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    query = str(data.get("query") or "").strip()
    if not query:
        return json_error("query is required")
    if len(query) > 1000:
        return json_error("query must be 1000 characters or fewer")
    scope = str(data.get("scope") or "discover").strip().lower()
    if scope not in {"discover", "listings", "mine"}:
        return json_error("Unsupported search scope")

    acting_user = None
    authorization = request.headers.get("Authorization", "")
    if authorization:
        acting_user, auth_error = user_from_authorization_header(authorization)
        if auth_error:
            return json_error("Invalid authorization", status=401)
    if scope in {"listings", "mine"}:
        if acting_user is None:
            return json_error("Sign in is required for this search scope", status=401)
        if acting_user.role not in {User.Roles.LANDLORD, User.Roles.AGENT, User.Roles.ADMIN}:
            return forbidden()

    search_session = None
    session_id = str(data.get("session_id") or "").strip()
    if session_id:
        try:
            session_uuid = uuid.UUID(session_id)
        except ValueError:
            return json_error("session_id must be a valid search session")
        try:
            search_session = PropertySearchSession.objects.get(
                pk=session_uuid,
                updated_at__gte=timezone.now() - timedelta(days=30),
            )
        except PropertySearchSession.DoesNotExist:
            return json_error("Search session was not found or has expired", status=404)
        if search_session.user_id and (
            acting_user is None or search_session.user_id != acting_user.id
        ):
            return forbidden()
        if search_session.user_id is None and acting_user is not None:
            search_session.user = acting_user

    previous_requirements = search_session.requirements if search_session else None
    parser = "gemini"
    try:
        raw_requirements = GeminiService.parse_property_search(
            query,
            previous_requirements=previous_requirements,
        )
    except GeminiConfigurationError:
        parser = "local"
        raw_requirements = _local_property_search_requirements(
            query,
            previous_requirements,
        )
    except GeminiServiceError:
        return json_error(
            "AI search is temporarily unavailable. Please try again.",
            status=502,
        )
    try:
        requirements = normalize_search_requirements(raw_requirements, query)
    except InvalidSearchRequirements:
        return json_error(
            "Could not safely interpret this search. Please try rephrasing it.",
            status=502,
        )

    if search_session is None:
        search_session = PropertySearchSession.objects.create(
            user=acting_user,
            original_query=query,
            requirements=requirements,
            modifications=[],
        )
    else:
        modifications = search_session.modifications or []
        modifications.append({"query": query, "requirements": requirements})
        search_session.requirements = requirements
        search_session.modifications = modifications[-20:]
        search_session.save(
            update_fields=["user", "requirements", "modifications", "updated_at"]
        )

    base_properties = Property.objects.select_related("owner", "agent").prefetch_related("photos", "videos")
    if scope in {"listings", "mine"}:
        properties = (
            user_properties(acting_user)
            if acting_user.role != User.Roles.ADMIN
            else base_properties
        ).select_related("owner", "agent").prefetch_related("photos", "videos")
    elif scope == "discover":
        properties = public_listings(base_properties)
    else:
        properties = public_listings(base_properties)
    properties = properties.filter(
        is_active=True,
        listing_status=Property.ListingStatus.VERIFIED,
        owner__is_verified=True,
        availability_status=Property.AvailabilityStatus.AVAILABLE,
        listing_intent=requirements["listing_intent"],
    ).filter(Q(agent__isnull=True) | Q(agent__is_verified=True))
    if requirements["move_in_date"]:
        year, month = (int(part) for part in requirements["move_in_date"].split("-"))
        next_month = (
            date(year + 1, 1, 1)
            if month == 12
            else date(year, month + 1, 1)
        )
        properties = properties.filter(
            Q(available_from__isnull=True) | Q(available_from__lt=next_month)
        )
    has_search_criteria = any([
        requirements["property_type"] != "unspecified",
        requirements["locations"],
        requirements["min_bedrooms"] is not None,
        requirements["max_bedrooms"] is not None,
        requirements["min_price"] is not None,
        requirements["max_price"] is not None,
        requirements["required_amenities"],
        requirements["preferred_amenities"],
        requirements["keywords"],
    ])
    if requirements["clarification_question"] and not has_search_criteria:
        return JsonResponse({
            "query": query,
            "session_id": str(search_session.id),
            "parser": parser,
            "interpreted_requirements": requirements,
            "intent": _legacy_intent_from_requirements(requirements),
            "clarification_question": requirements["clarification_question"],
            "total_matches": 0,
            "exact_matches": 0,
            "close_matches": 0,
            "results": [],
            "explanation": requirements["clarification_question"],
        })

    ranked, exact_count, close_count = rank_property_search(
        properties.order_by("-updated_at"),
        requirements,
    )
    results = []
    for item in ranked:
        property_payload = serialize_property(item["property"])
        results.append({
            "property_id": str(item["property"].id),
            "match_score": item["score"],
            "search_score": item["score"],
            "match_type": item["match_type"],
            "match_reasons": item["reasons"],
            "missing_requirements": item["missing_requirements"],
            "missing_preferences": item["missing_preferences"],
            "property": property_payload,
            **property_payload,
        })
    exact_results = [item for item in results if item["match_type"] == "exact"]
    close_results = [item for item in results if item["match_type"] == "close"]
    explanation = (
        f"{exact_count} exact matches and {close_count} close matches."
        if exact_count or close_count
        else "No available listings match these requirements yet."
    )
    return JsonResponse({
        "query": query,
        "session_id": str(search_session.id),
        "parser": parser,
        "interpreted_requirements": requirements,
        "intent": _legacy_intent_from_requirements(requirements),
        "clarification_question": "",
        "total_matches": exact_count + close_count,
        "exact_matches": exact_count,
        "close_matches": close_count,
        "exact_results": exact_results,
        "close_results": close_results,
        "explanation": explanation,
        "results": results,
    })


def _local_property_search_requirements(query, previous_requirements=None):
    from .property_search import _local_requirements

    return _local_requirements(query, previous_requirements)


def _legacy_intent_from_requirements(requirements):
    features = requirements["required_amenities"] + requirements["preferred_amenities"]
    return {
        "intent": requirements["listing_intent"],
        "city": requirements["locations"][0] if requirements["locations"] else None,
        "property_type": requirements["property_type"],
        "bedrooms_min": requirements["min_bedrooms"],
        "budget_max": requirements["max_price"],
        "features": features,
        "parking": "parking" in features,
    }

@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def ai_property_insights(request):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=data.get("property_id"))
    if not (is_publicly_contactable_listing(prop) or can_manage_property(acting_user, prop) or is_admin(acting_user)):
        return forbidden()
    return JsonResponse({"result": property_insights(prop)})


@csrf_exempt
@require_http_methods(["POST", "OPTIONS"])
def property_availability_confirmation(request, property_id):
    acting_user, auth_response = require_authenticated(request)
    if auth_response:
        return auth_response
    prop = get_object_or_404(Property.objects.select_related("owner", "agent"), pk=property_id)
    if not can_manage_property(acting_user, prop):
        return forbidden()
    data = request_json(request)
    if data is None:
        return json_error("Invalid JSON body")
    action = str(data.get("action", "available")).strip().lower()
    allowed = {
        "available": Property.AvailabilityStatus.AVAILABLE,
        "confirm": Property.AvailabilityStatus.AVAILABLE,
        "available_from": Property.AvailabilityStatus.AVAILABLE,
        "reserved": Property.AvailabilityStatus.RESERVED,
        "rented": Property.AvailabilityStatus.RENTED,
        "sold": Property.AvailabilityStatus.SOLD,
    }
    if action not in allowed:
        return json_error("Choose available, available_from, reserved, rented, or sold", status=400)
    available_from = None
    if action == "available_from":
        raw_date = str(data.get("available_from") or "").strip()
        available_from = parse_date(raw_date) if raw_date else None
        if available_from is None:
            return json_error("available_from must be a valid date in YYYY-MM-DD format", status=400)
    previous_state = {
        "availability_status": prop.availability_status,
        "monthly_rent": prop.monthly_rent,
        "is_live": _is_live_public_listing(prop),
    }
    prop.availability_status = allowed[action]
    prop.available_from = available_from
    prop.availability_confirmed_at = timezone.now()
    prop.save(update_fields=["availability_status", "available_from", "availability_confirmed_at", "updated_at"])
    broadcast_property_change(prop, "availability_updated")
    _notify_property_lifecycle_events(prop, previous_state)
    return JsonResponse(serialize_property(prop))
