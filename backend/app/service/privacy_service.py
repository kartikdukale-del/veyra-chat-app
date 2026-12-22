import asyncio
from datetime import datetime, timezone
from sqlalchemy import exists, or_
from sqlalchemy.orm import Session, aliased
from starlette.concurrency import run_in_threadpool

from ..core.database import SessionLocal
from ..core.ws_manager import ws_manager
from ..model.blocked_user_model import BlockedUserModel
from ..model.conversation_member_model import ConversationMemberModel
from ..model.message_model import MessageModel
from ..model.user_model import UserModel
from ..model.user_privacy_model import UserPrivacySettingsModel


def default_privacy_settings(user_id: int) -> UserPrivacySettingsModel:
    """Return an unsaved privacy settings object with default values."""
    return UserPrivacySettingsModel(
        user_id=user_id,
        last_seen_visibility="everyone",
        online_visibility="everyone",
        notifications_enabled=True,
        sound_enabled=True,
        enter_to_send=True,
    )


def get_privacy_settings_readonly(
    user_id: int, db: Session
) -> UserPrivacySettingsModel:
    """Fetch user privacy settings without writing defaults to the database."""
    settings = (
        db.query(UserPrivacySettingsModel)
        .filter(UserPrivacySettingsModel.user_id == user_id)
        .first()
    )
    return settings if settings is not None else default_privacy_settings(user_id)


def get_or_create_settings(
    user_id: int, db: Session
) -> UserPrivacySettingsModel:
    settings = (
        db.query(UserPrivacySettingsModel)
        .filter(UserPrivacySettingsModel.user_id == user_id)
        .first()
    )
    if settings is None:
        settings = default_privacy_settings(user_id)
        db.add(settings)
        db.commit()
        db.refresh(settings)
    return settings


def get_blocked_sets(
    viewer_id: int, target_ids: list[int], db: Session
) -> tuple[set[int], set[int]]:
    """Return (blocked_by_viewer_ids, blocked_viewer_ids) for target_ids in 1 query."""
    if not target_ids:
        return set(), set()

    rows = (
        db.query(BlockedUserModel.blocker_id, BlockedUserModel.blocked_id)
        .filter(
            or_(
                (BlockedUserModel.blocker_id == viewer_id)
                & (BlockedUserModel.blocked_id.in_(target_ids)),
                (BlockedUserModel.blocked_id == viewer_id)
                & (BlockedUserModel.blocker_id.in_(target_ids)),
            )
        )
        .all()
    )
    blocked_by_viewer = {
        blocked_id for blocker_id, blocked_id in rows if blocker_id == viewer_id
    }
    blocked_viewer = {
        blocker_id for blocker_id, blocked_id in rows if blocked_id == viewer_id
    }
    return blocked_by_viewer, blocked_viewer


def get_privacy_settings_map(
    user_ids: list[int], db: Session
) -> dict[int, UserPrivacySettingsModel]:
    """Fetch existing privacy settings rows for user_ids in 1 query."""
    if not user_ids:
        return {}
    rows = (
        db.query(UserPrivacySettingsModel)
        .filter(UserPrivacySettingsModel.user_id.in_(user_ids))
        .all()
    )
    return {row.user_id: row for row in rows}


def get_contact_ids(
    viewer_id: int, candidate_ids: list[int], db: Session
) -> set[int]:
    """Return subset of candidate_ids sharing a non-empty conversation with viewer_id."""
    if not candidate_ids:
        return set()
    m1 = aliased(ConversationMemberModel)
    m2 = aliased(ConversationMemberModel)
    rows = (
        db.query(m2.user_id)
        .join(m1, m1.conversation_id == m2.conversation_id)
        .filter(
            m1.user_id == viewer_id,
            m2.user_id.in_(candidate_ids),
            exists().where(MessageModel.conversation_id == m1.conversation_id),
        )
        .distinct()
        .all()
    )
    return {uid for (uid,) in rows}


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

    cfg = (
        settings
        if settings is not None
        else get_privacy_settings_readonly(target_user.id, db)
    )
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
    target_user: UserModel,
    viewer_id: int,
    db: Session,
    *,
    settings: UserPrivacySettingsModel | None = None,
    blocked_pair: tuple[bool, bool] | None = None,
    contact_flag: bool | None = None,
) -> dict:
    vis_online, vis_last_seen, blocked_by_me, has_blocked_me = (
        compute_visible_presence(
            target_user,
            viewer_id,
            db,
            settings=settings,
            blocked_pair=blocked_pair,
            contact_flag=contact_flag,
        )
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


def serialize_users_public_bulk(
    target_users: list[UserModel],
    viewer_id: int,
    db: Session,
    *,
    all_are_contacts: bool = False,
) -> list[dict]:
    """Bulk-serialize users with shared block, settings, and contact queries."""
    if not target_users:
        return []

    target_ids = list({u.id for u in target_users if u.id != viewer_id})
    blocked_by_me_ids, has_blocked_me_ids = get_blocked_sets(
        viewer_id, target_ids, db
    )

    unblocked_ids = [
        uid
        for uid in target_ids
        if uid not in blocked_by_me_ids and uid not in has_blocked_me_ids
    ]
    settings_by_user = get_privacy_settings_map(unblocked_ids, db)

    contact_ids: set[int] | None = None
    if not all_are_contacts and unblocked_ids:
        needs_contact_check = [
            uid
            for uid in unblocked_ids
            if (
                (cfg := settings_by_user.get(uid)) is not None
                and (
                    cfg.online_visibility == "contacts"
                    or cfg.last_seen_visibility == "contacts"
                )
            )
        ]
        contact_ids = (
            get_contact_ids(viewer_id, needs_contact_check, db)
            if needs_contact_check
            else set()
        )

    results: list[dict] = []
    for target in target_users:
        blocked_pair = (
            (False, False)
            if target.id == viewer_id
            else (
                target.id in blocked_by_me_ids,
                target.id in has_blocked_me_ids,
            )
        )
        cfg = settings_by_user.get(target.id) or default_privacy_settings(
            target.id
        )
        is_contact = (
            True
            if (target.id == viewer_id or all_are_contacts)
            else (target.id in contact_ids if contact_ids is not None else False)
        )
        results.append(
            serialize_user_public(
                target,
                viewer_id,
                db,
                settings=cfg,
                blocked_pair=blocked_pair,
                contact_flag=is_contact,
            )
        )
    return results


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


def _build_presence_broadcast_targets(
    user_id: int, viewer_ids: list[int]
) -> list[tuple[int, dict]]:
    other_viewers = [vid for vid in viewer_ids if vid != user_id]
    if not other_viewers:
        return []

    db = SessionLocal()
    try:
        target = db.query(UserModel).filter(UserModel.id == user_id).first()
        if target is None:
            return []

        settings = get_privacy_settings_readonly(user_id, db)
        blocked_by_target, target_blocked_by = get_blocked_sets(
            user_id, other_viewers, db
        )

        contact_ids: set[int] = set()
        if (
            settings.online_visibility == "contacts"
            or settings.last_seen_visibility == "contacts"
        ):
            unblocked_viewers = [
                vid
                for vid in other_viewers
                if vid not in blocked_by_target and vid not in target_blocked_by
            ]
            contact_ids = get_contact_ids(user_id, unblocked_viewers, db)

        deliveries: list[tuple[int, dict]] = []
        for vid in other_viewers:
            blocked_pair = (
                vid in target_blocked_by,
                vid in blocked_by_target,
            )
            vis_online, vis_last_seen, _, _ = compute_visible_presence(
                target,
                vid,
                db,
                settings=settings,
                blocked_pair=blocked_pair,
                contact_flag=(vid in contact_ids),
            )
            deliveries.append(
                (
                    vid,
                    {
                        "type": "presence_update",
                        "user_id": user_id,
                        "is_online": vis_online,
                        "last_seen": vis_last_seen,
                    },
                )
            )
        return deliveries
    finally:
        db.close()


async def broadcast_presence_change(user_id: int) -> None:
    viewer_ids = ws_manager.get_connected_user_ids()
    if not viewer_ids:
        return

    deliveries = await run_in_threadpool(
        _build_presence_broadcast_targets, user_id, viewer_ids
    )
    if not deliveries:
        return

    await asyncio.gather(
        *(
            ws_manager.send_to_user(vid, payload)
            for vid, payload in deliveries
        ),
        return_exceptions=True,
    )
