from datetime import datetime, timezone
from sqlalchemy import exists
from sqlalchemy.orm import Session, aliased

from ..core.database import SessionLocal
from ..core.ws_manager import ws_manager
from ..model.blocked_user_model import BlockedUserModel
from ..model.conversation_member_model import ConversationMemberModel
from ..model.message_model import MessageModel
from ..model.user_model import UserModel
from ..model.user_privacy_model import UserPrivacySettingsModel


def get_or_create_settings(
    user_id: int, db: Session
) -> UserPrivacySettingsModel:
    settings = (
        db.query(UserPrivacySettingsModel)
        .filter(UserPrivacySettingsModel.user_id == user_id)
        .first()
    )
    if settings is None:
        settings = UserPrivacySettingsModel(
            user_id=user_id,
            last_seen_visibility="everyone",
            online_visibility="everyone",
            notifications_enabled=True,
            sound_enabled=True,
            enter_to_send=True,
        )
        db.add(settings)
        db.commit()
        db.refresh(settings)
    return settings


def is_blocked_between(
    user_a: int, user_b: int, db: Session
) -> tuple[bool, bool]:
    """Return (a_blocked_b, b_blocked_a)."""
    rows = (
        db.query(BlockedUserModel)
        .filter(
            (
                (BlockedUserModel.blocker_id == user_a)
                & (BlockedUserModel.blocked_id == user_b)
            )
            | (
                (BlockedUserModel.blocker_id == user_b)
                & (BlockedUserModel.blocked_id == user_a)
            )
        )
        .all()
    )
    a_blocked_b = any(
        r.blocker_id == user_a and r.blocked_id == user_b for r in rows
    )
    b_blocked_a = any(
        r.blocker_id == user_b and r.blocked_id == user_a for r in rows
    )
    return a_blocked_b, b_blocked_a


def are_contacts(user_a: int, user_b: int, db: Session) -> bool:
    if user_a == user_b:
        return True
    m1 = aliased(ConversationMemberModel)
    m2 = aliased(ConversationMemberModel)
    return (
        db.query(
            exists().where(
                (m1.user_id == user_a)
                & (m2.user_id == user_b)
                & (m1.conversation_id == m2.conversation_id)
                & exists().where(MessageModel.conversation_id == m1.conversation_id)
            )
        ).scalar()
        or False
    )


def compute_visible_presence(
    target_user: UserModel,
    viewer_id: int,
    db: Session,
    settings: UserPrivacySettingsModel | None = None,
    blocked_pair: tuple[bool, bool] | None = None,
    contact_flag: bool | None = None,
) -> tuple[bool, str | None, bool, bool]:
    """Return (visible_online, visible_last_seen_iso, viewer_blocked_target, target_blocked_viewer)."""
    raw_online = ws_manager.is_user_online(target_user.id)
    raw_last_seen = (
        target_user.last_seen.isoformat() if target_user.last_seen else None
    )

    if target_user.id == viewer_id:
        return raw_online, raw_last_seen, False, False

    viewer_blocked_target, target_blocked_viewer = (
        blocked_pair
        if blocked_pair is not None
        else is_blocked_between(viewer_id, target_user.id, db)
    )
    if viewer_blocked_target or target_blocked_viewer:
        return False, None, viewer_blocked_target, target_blocked_viewer

    cfg = settings or get_or_create_settings(target_user.id, db)
    is_contact = (
        contact_flag
        if contact_flag is not None
        else are_contacts(viewer_id, target_user.id, db)
    )

    can_see_online = cfg.online_visibility == "everyone" or (
        cfg.online_visibility == "contacts" and is_contact
    )
    can_see_last_seen = cfg.last_seen_visibility == "everyone" or (
        cfg.last_seen_visibility == "contacts" and is_contact
    )

    return (
        raw_online if can_see_online else False,
        raw_last_seen if can_see_last_seen else None,
        viewer_blocked_target,
        target_blocked_viewer,
    )


def serialize_user_public(
    target_user: UserModel, viewer_id: int, db: Session
) -> dict:
    vis_online, vis_last_seen, blocked_by_me, has_blocked_me = (
        compute_visible_presence(target_user, viewer_id, db)
    )
    return {
        "id": target_user.id,
        "full_name": target_user.full_name,
        "username": target_user.username,
        "email": target_user.email,
        "about": target_user.about or "Available",
        "avatar_url": target_user.avatar_url,
        "is_verified": bool(target_user.is_verified),
        "is_online": vis_online,
        "last_seen": vis_last_seen,
        "is_blocked_by_me": blocked_by_me,
        "has_blocked_me": has_blocked_me,
    }


def update_user_last_seen(user_id: int) -> str | None:
    db = SessionLocal()
    try:
        user = db.query(UserModel).filter(UserModel.id == user_id).first()
        if user is None:
            return None
        now = datetime.now(timezone.utc)
        user.last_seen = now
        db.commit()
        return now.isoformat()
    finally:
        db.close()


async def broadcast_presence_change(user_id: int) -> None:
    viewer_ids = ws_manager.get_connected_user_ids()
    if not viewer_ids:
        return

    db = SessionLocal()
    try:
        target = db.query(UserModel).filter(UserModel.id == user_id).first()
        if target is None:
            return
        settings = get_or_create_settings(user_id, db)
        for vid in viewer_ids:
            if vid == user_id:
                continue
            vis_online, vis_last_seen, _, _ = compute_visible_presence(
                target, vid, db, settings=settings
            )
            payload = {
                "type": "presence_update",
                "user_id": user_id,
                "is_online": vis_online,
                "last_seen": vis_last_seen,
            }
            await ws_manager.send_to_user(vid, payload)
    finally:
        db.close()
