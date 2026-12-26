from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import logging
import secrets

logger = logging.getLogger(__name__)

from fastapi import HTTPException, status
from sqlalchemy import text
from sqlalchemy.orm import Session

from ..core.email_service import (
    EmailDeliveryError,
    EmailValidationError,
    normalize_email,
    send_otp_email,
    validate_email_deliverability,
)
from ..core.security import SECRET_KEY, create_access_token
from ..model.email_otp_model import EmailOtpModel
from ..model.otp_rate_limit_model import OtpRateLimitModel
from ..model.user_model import UserModel
from ..schema.user_schema import UserCreate, UserResponse
from .user_service import password_hash

OTP_EXPIRY_SECONDS = 60
RESEND_COOLDOWN_SECONDS = 60
RATE_LIMIT_WINDOW_MINUTES = 15
MAX_REQUESTS_PER_WINDOW = 5
MAX_IP_REQUESTS_PER_WINDOW = 20
MAX_VERIFY_ATTEMPTS = 5
RESET_TOKEN_EXPIRY_MINUTES = 10

PURPOSE_REGISTRATION = "registration"
PURPOSE_PASSWORD_RESET = "password_reset"


def _ensure_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def _generate_otp() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


def _hash_reset_token(token: str) -> str:
    return hmac.new(
        SECRET_KEY.encode("utf-8"),
        token.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()


def _hash_otp(email: str, purpose: str, otp: str) -> str:
    msg = f"{purpose}:{email}:{otp}".encode("utf-8")
    return hmac.new(
        SECRET_KEY.encode("utf-8"),
        msg,
        hashlib.sha256,
    ).hexdigest()


def _verify_otp_hash(
    email: str, purpose: str, provided_otp: str, stored_hash: str
) -> bool:
    cleaned = provided_otp.strip()
    if stored_hash.startswith("$argon2"):
        return password_hash.verify(cleaned, stored_hash)
    expected = _hash_otp(email, purpose, cleaned)
    return hmac.compare_digest(expected, stored_hash)


def _acquire_xact_locks(db: Session, lock_keys: list[str]) -> None:
    """Acquire deterministic PostgreSQL transaction-scoped advisory locks."""
    if db.bind is None or db.bind.dialect.name != "postgresql":
        return
    for key in sorted(set(lock_keys)):
        db.execute(
            text("SELECT pg_advisory_xact_lock(hashtext(:key))"),
            {"key": key},
        )


def _check_and_record_rate_limit(
    purpose: str,
    email: str,
    ip_address: str | None,
    db: Session,
) -> None:
    lock_keys = [f"otp:{purpose}:{email}"]
    if ip_address:
        lock_keys.append(f"otp_ip:{ip_address}")
    _acquire_xact_locks(db, lock_keys)

    now = datetime.now(timezone.utc)
    window_start = now - timedelta(minutes=RATE_LIMIT_WINDOW_MINUTES)

    # Prune stale rate-limit records periodically to avoid write churn on every request
    if secrets.randbelow(20) == 0:
        db.query(OtpRateLimitModel).filter(
            OtpRateLimitModel.created_at < now - timedelta(hours=24)
        ).delete(synchronize_session=False)

    recent_email_rows = (
        db.query(OtpRateLimitModel)
        .filter(
            OtpRateLimitModel.email == email,
            OtpRateLimitModel.purpose == purpose,
            OtpRateLimitModel.created_at > window_start,
        )
        .order_by(OtpRateLimitModel.created_at.desc(), OtpRateLimitModel.id.desc())
        .all()
    )

    if recent_email_rows:
        latest_ts = _ensure_utc(recent_email_rows[0].created_at)
        elapsed = (now - latest_ts).total_seconds()
        if elapsed < RESEND_COOLDOWN_SECONDS:
            wait_sec = max(1, int(RESEND_COOLDOWN_SECONDS - elapsed))
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Please wait {wait_sec} seconds before requesting a new code.",
            )

    if len(recent_email_rows) >= MAX_REQUESTS_PER_WINDOW:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many verification requests. Please try again later.",
        )

    if ip_address:
        ip_count = (
            db.query(OtpRateLimitModel)
            .filter(
                OtpRateLimitModel.ip_address == ip_address,
                OtpRateLimitModel.created_at > window_start,
            )
            .count()
        )
        if ip_count >= MAX_IP_REQUESTS_PER_WINDOW:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Too many verification requests from this network. Please try again later.",
            )

    db.add(
        OtpRateLimitModel(
            email=email,
            purpose=purpose,
            ip_address=ip_address,
            created_at=now,
        )
    )
    db.flush()


def _invalidate_active_otps(email: str, purpose: str, db: Session) -> None:
    (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.email == email,
            EmailOtpModel.purpose == purpose,
            EmailOtpModel.is_used.is_(False),
        )
        .update({"is_used": True}, synchronize_session=False)
    )


def _invalidate_password_reset_sessions(email: str, db: Session) -> None:
    """Invalidate all active password-reset OTPs and unused reset tokens for an email."""
    (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.email == email,
            EmailOtpModel.purpose == PURPOSE_PASSWORD_RESET,
            (
                EmailOtpModel.is_used.is_(False)
                | EmailOtpModel.reset_token_used.is_(False)
            ),
        )
        .update(
            {"is_used": True, "reset_token_used": True},
            synchronize_session=False,
        )
    )


def _validate_otp_record(
    email: str,
    otp: str,
    purpose: str,
    db: Session,
    hide_existence: bool = False,
) -> EmailOtpModel:
    now = datetime.now(timezone.utc)
    record = (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.email == email,
            EmailOtpModel.purpose == purpose,
            EmailOtpModel.is_used.is_(False),
        )
        .order_by(EmailOtpModel.id.desc())
        .with_for_update()
        .first()
    )
    if record is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired verification code.",
        )

    if _ensure_utc(record.expires_at) <= now:
        record.is_used = True
        db.commit()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Verification code has expired. Please request a new one.",
        )

    if record.attempts >= MAX_VERIFY_ATTEMPTS:
        record.is_used = True
        db.commit()
        if hide_existence:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid or expired verification code.",
            )
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Maximum verification attempts exceeded. Please request a new code.",
        )

    if not _verify_otp_hash(email, purpose, otp, record.otp_hash):
        record.attempts += 1
        remaining = MAX_VERIFY_ATTEMPTS - record.attempts
        if remaining <= 0:
            record.is_used = True
            db.commit()
            if hide_existence:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Invalid or expired verification code.",
                )
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Maximum verification attempts exceeded. Please request a new code.",
            )
        db.commit()
        detail_msg = (
            "Invalid or expired verification code."
            if hide_existence
            else f"Invalid verification code. {remaining} attempt(s) remaining."
        )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=detail_msg,
        )

    return record


def _validate_registration_email(raw_email: str) -> tuple[str, bool]:
    """Validate format, domain typos, disposable list, DNS/MX, and optional API verifier."""
    try:
        return validate_email_deliverability(raw_email, check_mx=True)
    except EmailValidationError as exc:
        headers = (
            {"X-Suggested-Email": exc.suggested_email}
            if exc.suggested_email
            else None
        )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=exc.detail,
            headers=headers,
        ) from exc
    except EmailDeliveryError as exc:
        raise HTTPException(
            status_code=exc.status_code,
            detail=exc.detail,
        ) from exc


def request_registration_otp(
    user: UserCreate, db: Session, ip_address: str | None = None
) -> dict:
    normalized_email, mailbox_verified = _validate_registration_email(
        user.email
    )
    existing_user = (
        db.query(UserModel)
        .filter(UserModel.email == normalized_email)
        .first()
    )
    if existing_user is not None and existing_user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email already registered",
        )

    try:
        _check_and_record_rate_limit(
            PURPOSE_REGISTRATION, normalized_email, ip_address, db
        )

        otp = _generate_otp()
        expires_at = datetime.now(timezone.utc) + timedelta(
            seconds=OTP_EXPIRY_SECONDS
        )
        _invalidate_active_otps(normalized_email, PURPOSE_REGISTRATION, db)

        otp_record = EmailOtpModel(
            email=normalized_email,
            otp_hash=_hash_otp(normalized_email, PURPOSE_REGISTRATION, otp),
            purpose=PURPOSE_REGISTRATION,
            pending_full_name=user.full_name.strip(),
            pending_password_hash=password_hash.hash(user.password),
            expires_at=expires_at,
            attempts=0,
            is_used=False,
        )
        db.add(otp_record)
        db.flush()
        send_otp_email(normalized_email, otp, PURPOSE_REGISTRATION)
        db.commit()
    except EmailDeliveryError as exc:
        db.rollback()
        raise HTTPException(
            status_code=exc.status_code,
            detail=exc.detail,
        ) from exc
    except HTTPException:
        db.rollback()
        raise
    except Exception:
        db.rollback()
        raise

    return {
        "message": (
            f"Verification request accepted for {normalized_email}. "
            "Check your inbox and enter the 6-digit code if this email address can receive mail."
        ),
        "email": normalized_email,
        "expires_in_seconds": OTP_EXPIRY_SECONDS,
        "resend_cooldown_seconds": RESEND_COOLDOWN_SECONDS,
        "smtp_accepted": True,
        "mailbox_verified": mailbox_verified,
    }


def resend_registration_otp(
    email: str, db: Session, ip_address: str | None = None
) -> dict:
    normalized_email, mailbox_verified = _validate_registration_email(email)
    existing_user = (
        db.query(UserModel)
        .filter(UserModel.email == normalized_email)
        .first()
    )
    if existing_user is not None and existing_user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email already registered",
        )

    try:
        _check_and_record_rate_limit(
            PURPOSE_REGISTRATION, normalized_email, ip_address, db
        )

        latest_pending = (
            db.query(EmailOtpModel)
            .filter(
                EmailOtpModel.email == normalized_email,
                EmailOtpModel.purpose == PURPOSE_REGISTRATION,
                EmailOtpModel.pending_full_name.isnot(None),
                EmailOtpModel.pending_password_hash.isnot(None),
            )
            .order_by(EmailOtpModel.id.desc())
            .first()
        )
        if latest_pending is None:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="No pending registration found for this email. Please sign up again.",
            )

        otp = _generate_otp()
        expires_at = datetime.now(timezone.utc) + timedelta(
            seconds=OTP_EXPIRY_SECONDS
        )
        _invalidate_active_otps(normalized_email, PURPOSE_REGISTRATION, db)

        otp_record = EmailOtpModel(
            email=normalized_email,
            otp_hash=_hash_otp(normalized_email, PURPOSE_REGISTRATION, otp),
            purpose=PURPOSE_REGISTRATION,
            pending_full_name=latest_pending.pending_full_name,
            pending_password_hash=latest_pending.pending_password_hash,
            expires_at=expires_at,
            attempts=0,
            is_used=False,
        )
        db.add(otp_record)
        db.flush()
        send_otp_email(normalized_email, otp, PURPOSE_REGISTRATION)
        db.commit()
    except EmailDeliveryError as exc:
        db.rollback()
        raise HTTPException(
            status_code=exc.status_code,
            detail=exc.detail,
        ) from exc
    except HTTPException:
        db.rollback()
        raise
    except Exception:
        db.rollback()
        raise

    return {
        "message": (
            f"New verification request accepted for {normalized_email}. "
            "Check your inbox if this email address can receive mail."
        ),
        "email": normalized_email,
        "expires_in_seconds": OTP_EXPIRY_SECONDS,
        "resend_cooldown_seconds": RESEND_COOLDOWN_SECONDS,
        "smtp_accepted": True,
        "mailbox_verified": mailbox_verified,
    }


def verify_registration_otp(email: str, otp: str, db: Session) -> dict:
    normalized_email = email.strip().lower()
    _acquire_xact_locks(db, [f"otp:{PURPOSE_REGISTRATION}:{normalized_email}"])

    existing_user = (
        db.query(UserModel)
        .filter(UserModel.email == normalized_email)
        .first()
    )
    if existing_user is not None and existing_user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email already registered",
        )

    record = _validate_otp_record(
        normalized_email, otp, PURPOSE_REGISTRATION, db
    )
    if not record.pending_full_name or not record.pending_password_hash:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Registration data missing. Please sign up again.",
        )

    claimed = (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.id == record.id,
            EmailOtpModel.is_used.is_(False),
        )
        .update({"is_used": True}, synchronize_session=False)
    )
    if claimed != 1:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired verification code.",
        )

    if existing_user is not None:
        existing_user.full_name = record.pending_full_name
        existing_user.hashed_password = record.pending_password_hash
        existing_user.is_verified = True
        user = existing_user
    else:
        user = UserModel(
            full_name=record.pending_full_name,
            email=normalized_email,
            hashed_password=record.pending_password_hash,
            about="Available",
            is_verified=True,
        )
        db.add(user)

    db.commit()
    db.refresh(user)

    token = create_access_token(user.id)
    return {
        "access_token": token,
        "token_type": "bearer",
        "user": UserResponse.model_validate(user),
    }


def request_password_reset_otp(
    email: str, db: Session, ip_address: str | None = None
) -> dict:
    normalized_email = email.strip().lower()

    user = (
        db.query(UserModel)
        .filter(UserModel.email == normalized_email)
        .first()
    )
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="No account found with this email address.",
        )
    if not user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email address before resetting your password.",
        )

    try:
        _check_and_record_rate_limit(
            PURPOSE_PASSWORD_RESET, normalized_email, ip_address, db
        )

        # Always invalidate any previously active reset OTPs AND unused reset tokens
        _invalidate_password_reset_sessions(normalized_email, db)

        otp = _generate_otp()
        expires_at = datetime.now(timezone.utc) + timedelta(
            seconds=OTP_EXPIRY_SECONDS
        )

        otp_record = EmailOtpModel(
            email=normalized_email,
            otp_hash=_hash_otp(normalized_email, PURPOSE_PASSWORD_RESET, otp),
            purpose=PURPOSE_PASSWORD_RESET,
            expires_at=expires_at,
            attempts=0,
            is_used=False,
            reset_token_used=True,
        )
        db.add(otp_record)
        db.flush()
        send_otp_email(normalized_email, otp, PURPOSE_PASSWORD_RESET)

        db.commit()
    except EmailDeliveryError as exc:
        db.rollback()
        raise HTTPException(
            status_code=exc.status_code,
            detail=exc.detail,
        ) from exc
    except HTTPException:
        db.rollback()
        raise
    except Exception:
        db.rollback()
        raise

    return {
        "message": (
            f"Verification code queued for {normalized_email}. "
            "Check your inbox if this address can receive mail."
        ),
        "expires_in_seconds": OTP_EXPIRY_SECONDS,
        "resend_cooldown_seconds": RESEND_COOLDOWN_SECONDS,
    }


HARD_BOUNCE_EVENTS = frozenset(
    {"hard_bounce", "hardbounce", "invalid_email", "invalidemail", "blocked", "error"}
)


def handle_brevo_bounce_events(events: list[dict], db: Session) -> dict:
    """Process Brevo bounce webhooks by invalidating pending OTPs for hard-bounced emails."""
    invalidated_emails: list[str] = []
    for item in events:
        if not isinstance(item, dict):
            continue
        event_name = str(item.get("event") or "").strip().lower()
        raw_email = item.get("email")
        if not raw_email or not isinstance(raw_email, str):
            continue
        normalized_email = normalize_email(raw_email)

        if event_name in HARD_BOUNCE_EVENTS:
            _acquire_xact_locks(
                db, [f"otp:{PURPOSE_REGISTRATION}:{normalized_email}"]
            )
            updated = (
                db.query(EmailOtpModel)
                .filter(
                    EmailOtpModel.email == normalized_email,
                    EmailOtpModel.purpose == PURPOSE_REGISTRATION,
                    (
                        EmailOtpModel.is_used.is_(False)
                        | EmailOtpModel.pending_password_hash.isnot(None)
                    ),
                )
                .update(
                    {
                        "is_used": True,
                        "pending_full_name": None,
                        "pending_password_hash": None,
                    },
                    synchronize_session=False,
                )
            )
            _invalidate_password_reset_sessions(normalized_email, db)
            logger.warning(
                "Invalidated active OTP sessions due to Brevo bounce event=%s",
                event_name,
            )
            if updated:
                invalidated_emails.append(normalized_email)
        elif event_name in {"soft_bounce", "softbounce", "deferred"}:
            logger.warning(
                "Received transient Brevo delivery event=%s", event_name
            )

    db.commit()
    return {
        "processed": len(events),
        "invalidated_count": len(invalidated_emails),
    }


def verify_password_reset_otp(email: str, otp: str, db: Session) -> dict:
    normalized_email = email.strip().lower()
    _acquire_xact_locks(db, [f"otp:{PURPOSE_PASSWORD_RESET}:{normalized_email}"])

    record = _validate_otp_record(
        normalized_email,
        otp,
        PURPOSE_PASSWORD_RESET,
        db,
        hide_existence=True,
    )

    reset_token = secrets.token_urlsafe(32)
    reset_expires = datetime.now(timezone.utc) + timedelta(
        minutes=RESET_TOKEN_EXPIRY_MINUTES
    )

    # Invalidate any older unconsumed reset tokens for this email first
    (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.email == normalized_email,
            EmailOtpModel.purpose == PURPOSE_PASSWORD_RESET,
            EmailOtpModel.id != record.id,
            EmailOtpModel.reset_token_used.is_(False),
        )
        .update({"reset_token_used": True}, synchronize_session=False)
    )

    claimed = (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.id == record.id,
            EmailOtpModel.is_used.is_(False),
        )
        .update(
            {
                "is_used": True,
                "reset_token_hash": _hash_reset_token(reset_token),
                "reset_token_expires_at": reset_expires,
                "reset_token_used": False,
            },
            synchronize_session=False,
        )
    )
    if claimed != 1:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired verification code.",
        )

    db.commit()

    return {
        "message": "Verification code verified.",
        "reset_token": reset_token,
    }


def reset_password(
    email: str, reset_token: str, new_password: str, db: Session
) -> dict:
    normalized_email = email.strip().lower()
    _acquire_xact_locks(db, [f"otp:{PURPOSE_PASSWORD_RESET}:{normalized_email}"])
    now = datetime.now(timezone.utc)

    record = (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.email == normalized_email,
            EmailOtpModel.purpose == PURPOSE_PASSWORD_RESET,
            EmailOtpModel.is_used.is_(True),
            EmailOtpModel.reset_token_used.is_(False),
            EmailOtpModel.reset_token_hash.isnot(None),
        )
        .order_by(EmailOtpModel.id.desc())
        .with_for_update()
        .first()
    )
    if (
        record is None
        or record.reset_token_expires_at is None
        or _ensure_utc(record.reset_token_expires_at) <= now
    ):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired password reset session. Please request a new code.",
        )

    provided_hash = _hash_reset_token(reset_token.strip())
    if not hmac.compare_digest(provided_hash, record.reset_token_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired password reset session.",
        )

    claimed = (
        db.query(EmailOtpModel)
        .filter(
            EmailOtpModel.id == record.id,
            EmailOtpModel.reset_token_used.is_(False),
        )
        .update({"reset_token_used": True}, synchronize_session=False)
    )
    if claimed != 1:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid or expired password reset session.",
        )

    user = (
        db.query(UserModel)
        .filter(
            UserModel.email == normalized_email,
            UserModel.is_verified.is_(True),
        )
        .with_for_update()
        .first()
    )
    if user is None:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Unable to reset password for this account.",
        )

    user.hashed_password = password_hash.hash(new_password)
    _invalidate_password_reset_sessions(normalized_email, db)
    db.commit()

    return {"message": "Password reset successfully. Please log in."}
