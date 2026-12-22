from sqlalchemy import or_
from sqlalchemy.orm import Session
from pwdlib import PasswordHash

from ..core.security import create_access_token
from ..model.blocked_user_model import BlockedUserModel
from ..model.device_token_model import DeviceTokenModel
from ..model.user_model import UserModel
from ..schema.user_schema import PrivacySettingsUpdate, UserUpdate
from .privacy_service import (
    get_or_create_settings,
    serialize_users_public_bulk,
)

password_hash = PasswordHash.recommended()


def login_user(email: str, password: str, db: Session):
    normalized_email = email.strip().lower()
    user = (
        db.query(UserModel)
        .filter(UserModel.email == normalized_email)
        .first()
    )
    if user is None:
        return None, "INVALID"
    is_valid = password_hash.verify(password, user.hashed_password)
    if not is_valid:
        return None, "INVALID"
    if not user.is_verified:
        return None, "UNVERIFIED"
    token = create_access_token(user.id)

    return {
        "access_token": token,
        "token_type": "bearer",
    }, None


def get_all_users(
    current_user: UserModel,
    db: Session,
    q: str | None = None,
    limit: int | None = None,
    offset: int = 0,
) -> list[dict]:
    query = (
        db.query(UserModel)
        .filter(UserModel.id != current_user.id)
        .filter(UserModel.is_verified.is_(True))
        .filter(UserModel.email != "testuser123@example.com")
        .filter(UserModel.full_name != "Test User")
    )
    if q:
        term = f"%{q.strip()}%"
        query = query.filter(
            or_(
                UserModel.full_name.ilike(term),
                UserModel.username.ilike(term),
            )
        )
    query = query.order_by(UserModel.full_name.asc())
    if offset > 0:
        query = query.offset(offset)
    if limit is not None:
        query = query.limit(limit)

    users = query.all()
    return serialize_users_public_bulk(users, current_user.id, db)


def update_user_profile(
    current_user: UserModel, data: UserUpdate, db: Session
) -> tuple[UserModel | None, str | None]:
    if data.email is not None:
        normalized_email = data.email.strip().lower()
        existing = (
            db.query(UserModel)
            .filter(
                UserModel.email == normalized_email,
                UserModel.id != current_user.id,
            )
            .first()
        )
        if existing:
            return None, "Email already registered"
        current_user.email = normalized_email

    if data.username is not None:
        normalized_username = data.username.strip().lower()
        existing_uname = (
            db.query(UserModel)
            .filter(
                UserModel.username == normalized_username,
                UserModel.id != current_user.id,
            )
            .first()
        )
        if existing_uname:
            return None, "Username is already taken"
        current_user.username = normalized_username

    if data.full_name is not None:
        trimmed = data.full_name.strip()
        if len(trimmed) < 2:
            return None, "Name must be at least 2 characters"
        current_user.full_name = trimmed

    if data.about is not None:
        current_user.about = data.about.strip() or "Available"

    db.commit()
    db.refresh(current_user)
    return current_user, None


def update_user_settings(
    current_user: UserModel, payload: PrivacySettingsUpdate, db: Session
):
    settings = get_or_create_settings(current_user.id, db)
    if payload.last_seen_visibility is not None:
        settings.last_seen_visibility = payload.last_seen_visibility
    if payload.online_visibility is not None:
        settings.online_visibility = payload.online_visibility
    if payload.notifications_enabled is not None:
        settings.notifications_enabled = payload.notifications_enabled
    if payload.sound_enabled is not None:
        settings.sound_enabled = payload.sound_enabled
    if payload.enter_to_send is not None:
        settings.enter_to_send = payload.enter_to_send
    db.commit()
    db.refresh(settings)
    return settings


def block_user(
    current_user: UserModel, target_user_id: int, db: Session
) -> tuple[bool, str | None]:
    if target_user_id == current_user.id:
        return False, "You cannot block yourself"
    target = (
        db.query(UserModel)
        .filter(UserModel.id == target_user_id, UserModel.is_verified.is_(True))
        .first()
    )
    if target is None:
        return False, "User not found"

    existing = (
        db.query(BlockedUserModel)
        .filter(
            BlockedUserModel.blocker_id == current_user.id,
            BlockedUserModel.blocked_id == target_user_id,
        )
        .first()
    )
    if existing is None:
        db.add(
            BlockedUserModel(
                blocker_id=current_user.id,
                blocked_id=target_user_id,
            )
        )
        db.commit()
    return True, None


def unblock_user(current_user: UserModel, target_user_id: int, db: Session) -> bool:
    deleted = (
        db.query(BlockedUserModel)
        .filter(
            BlockedUserModel.blocker_id == current_user.id,
            BlockedUserModel.blocked_id == target_user_id,
        )
        .delete(synchronize_session=False)
    )
    db.commit()
    return deleted > 0


def get_blocked_users(current_user: UserModel, db: Session) -> list[dict]:
    rows = (
        db.query(UserModel)
        .join(BlockedUserModel, BlockedUserModel.blocked_id == UserModel.id)
        .filter(BlockedUserModel.blocker_id == current_user.id)
        .order_by(UserModel.full_name.asc())
        .all()
    )
    return serialize_users_public_bulk(
        rows, current_user.id, db, all_are_contacts=True
    )


def register_device_token(
    current_user: UserModel, token: str, platform: str, db: Session
) -> None:
    existing = (
        db.query(DeviceTokenModel)
        .filter(
            DeviceTokenModel.user_id == current_user.id,
            DeviceTokenModel.token == token,
        )
        .first()
    )
    if existing is None:
        db.add(
            DeviceTokenModel(
                user_id=current_user.id,
                token=token,
                platform=platform,
            )
        )
    else:
        existing.platform = platform
    db.commit()


def remove_device_token(
    current_user: UserModel, token: str, db: Session
) -> None:
    (
        db.query(DeviceTokenModel)
        .filter(
            DeviceTokenModel.user_id == current_user.id,
            DeviceTokenModel.token == token,
        )
        .delete(synchronize_session=False)
    )
    db.commit()
