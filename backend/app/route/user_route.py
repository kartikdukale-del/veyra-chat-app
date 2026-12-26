import hmac
import os
from fastapi import APIRouter, Body, Depends, File, HTTPException, Query, Request, UploadFile, status
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from ..core.database import get_db
from ..core.security import get_current_user
from ..core.storage_service import delete_avatar_file, save_avatar_file
from ..model.user_model import UserModel
from ..schema.login_schema import UserLogin
from ..schema.user_schema import (
    DeviceTokenRequest,
    EmailRequest,
    OtpVerifyRequest,
    PrivacySettingsResponse,
    PrivacySettingsUpdate,
    ResetPasswordRequest,
    UserCreate,
    UserResponse,
    UserUpdate,
)
from ..service.otp_service import (
    handle_brevo_bounce_events,
    request_password_reset_otp,
    request_registration_otp,
    resend_registration_otp,
    reset_password,
    verify_password_reset_otp,
    verify_registration_otp,
)
from ..service.privacy_service import (
    broadcast_presence_change,
    get_or_create_settings,
    serialize_user_public,
)
from ..service.user_service import (
    block_user,
    get_all_users,
    get_blocked_users,
    login_user,
    register_device_token,
    remove_device_token,
    unblock_user,
    update_user_profile,
    update_user_settings,
)

router = APIRouter(prefix="/users", tags=["Users"])


def _get_client_ip(request: Request) -> str | None:
    forwarded_for = request.headers.get("x-forwarded-for")
    if forwarded_for:
        return forwarded_for.split(",")[0].strip()[:64]
    if request.client:
        return request.client.host[:64]
    return None


@router.post("/register/request-otp", status_code=status.HTTP_200_OK)
def register_request_otp(
    user: UserCreate, request: Request, db: Session = Depends(get_db)
):
    return request_registration_otp(user, db, ip_address=_get_client_ip(request))


@router.post("/register/verify-otp", status_code=status.HTTP_201_CREATED)
def register_verify_otp(
    payload: OtpVerifyRequest, db: Session = Depends(get_db)
):
    return verify_registration_otp(payload.email, payload.otp, db)


@router.post("/register/resend-otp", status_code=status.HTTP_200_OK)
def register_resend_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return resend_registration_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post("/signup", status_code=status.HTTP_200_OK)
def signup(user: UserCreate, request: Request, db: Session = Depends(get_db)):
    return request_registration_otp(user, db, ip_address=_get_client_ip(request))


@router.post("/webhooks/brevo", status_code=status.HTTP_200_OK)
def brevo_bounce_webhook(
    request: Request,
    payload: dict | list[dict] = Body(...),
    secret: str | None = Query(default=None),
    db: Session = Depends(get_db),
):
    expected_secret = os.getenv("BREVO_WEBHOOK_SECRET", "").strip()
    if expected_secret:
        provided = (
            request.headers.get("x-brevo-webhook-secret") or secret or ""
        ).strip()
        if not hmac.compare_digest(provided, expected_secret):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Invalid webhook secret",
            )
    events = payload if isinstance(payload, list) else [payload]
    return handle_brevo_bounce_events(events, db)


@router.post("/login")
def login(user: UserLogin, db: Session = Depends(get_db)):
    token, err = login_user(
        email=user.email,
        password=user.password,
        db=db,
    )
    if err == "UNVERIFIED":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email address before logging in.",
        )
    if token is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password",
        )
    return token


@router.post("/forgot-password/request-otp", status_code=status.HTTP_200_OK)
def forgot_password_request_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return request_password_reset_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post("/forgot-password/verify-otp", status_code=status.HTTP_200_OK)
def forgot_password_verify_otp(
    payload: OtpVerifyRequest, db: Session = Depends(get_db)
):
    return verify_password_reset_otp(payload.email, payload.otp, db)


@router.post("/forgot-password/resend-otp", status_code=status.HTTP_200_OK)
def forgot_password_resend_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return request_password_reset_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post("/forgot-password/reset", status_code=status.HTTP_200_OK)
def forgot_password_reset(
    payload: ResetPasswordRequest, db: Session = Depends(get_db)
):
    return reset_password(
        payload.email, payload.reset_token, payload.new_password, db
    )


@router.get("/")
def get_users(
    q: str | None = Query(default=None),
    limit: int | None = Query(default=None, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    return get_all_users(current_user, db, q=q, limit=limit, offset=offset)


@router.get("/me", response_model=UserResponse)
def get_my_profile(
    current_user: UserModel = Depends(get_current_user),
):
    return current_user


@router.patch("/me", response_model=UserResponse)
def update_my_profile(
    payload: UserUpdate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    updated_user, err = update_user_profile(current_user, payload, db)
    if err:
        code = (
            status.HTTP_409_CONFLICT
            if ("already" in err.lower() or "taken" in err.lower())
            else status.HTTP_400_BAD_REQUEST
        )
        raise HTTPException(status_code=code, detail=err)
    return updated_user


def _persist_avatar_sync(
    db: Session, current_user: UserModel, new_url: str
) -> str | None:
    old_url = current_user.avatar_url
    current_user.avatar_url = new_url
    db.commit()
    db.refresh(current_user)
    return old_url


@router.post("/me/avatar", response_model=UserResponse)
async def upload_my_avatar(
    file: UploadFile = File(...),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    new_url = await save_avatar_file(current_user.id, file)
    old_url = await run_in_threadpool(
        _persist_avatar_sync, db, current_user, new_url
    )
    if old_url and old_url != new_url:
        await run_in_threadpool(delete_avatar_file, old_url)
    return current_user


@router.delete("/me/avatar", response_model=UserResponse)
def remove_my_avatar(
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    old_url = current_user.avatar_url
    current_user.avatar_url = None
    db.commit()
    db.refresh(current_user)
    delete_avatar_file(old_url)
    return current_user


@router.get("/settings", response_model=PrivacySettingsResponse)
def get_my_settings(
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    return get_or_create_settings(current_user.id, db)


@router.patch("/settings", response_model=PrivacySettingsResponse)
async def update_my_settings(
    payload: PrivacySettingsUpdate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    updated = await run_in_threadpool(
        update_user_settings, current_user, payload, db
    )
    await broadcast_presence_change(current_user.id)
    return updated


@router.get("/blocked")
def list_blocked_users(
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    return get_blocked_users(current_user, db)


@router.post("/block/{target_user_id}")
async def block_user_api(
    target_user_id: int,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    ok, err = await run_in_threadpool(
        block_user, current_user, target_user_id, db
    )
    if not ok:
        code = (
            status.HTTP_404_NOT_FOUND
            if err == "User not found"
            else status.HTTP_400_BAD_REQUEST
        )
        raise HTTPException(status_code=code, detail=err)
    await broadcast_presence_change(current_user.id)
    return {"blocked": True, "user_id": target_user_id}


@router.delete("/block/{target_user_id}")
async def unblock_user_api(
    target_user_id: int,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    await run_in_threadpool(unblock_user, current_user, target_user_id, db)
    await broadcast_presence_change(current_user.id)
    return {"blocked": False, "user_id": target_user_id}


@router.post("/device-token")
def register_device_token_api(
    payload: DeviceTokenRequest,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    register_device_token(current_user, payload.token, payload.platform, db)
    return {"registered": True}


@router.delete("/device-token")
def remove_device_token_api(
    payload: DeviceTokenRequest,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    remove_device_token(current_user, payload.token, db)
    return {"removed": True}


@router.get("/{user_id}")
def get_user_profile_by_id(
    user_id: int,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    user = (
        db.query(UserModel)
        .filter(UserModel.id == user_id, UserModel.is_verified.is_(True))
        .first()
    )
    if user is None:
        raise HTTPException(status_code=404, detail="User not found")
    return serialize_user_public(user, current_user.id, db)
