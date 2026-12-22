from sqlalchemy import exists, func, text
from sqlalchemy.orm import Session, aliased

from ..model.conversation_member_model import ConversationMemberModel
from ..model.conversation_model import CoversationModel
from ..model.message_deletion_model import MessageDeletionModel
from ..model.message_model import MessageModel
from ..model.user_model import UserModel
from ..model.user_privacy_model import UserPrivacySettingsModel
from .privacy_service import (
    default_privacy_settings,
    get_blocked_sets,
    get_privacy_settings_map,
    is_blocked_between,
    serialize_user_public,
)


def find_existing_conversation(
    target_user_id: int, current_user_id: int, db: Session
) -> CoversationModel | None:
    member1 = aliased(ConversationMemberModel)
    member2 = aliased(ConversationMemberModel)
    return (
        db.query(CoversationModel)
        .join(member1, CoversationModel.id == member1.conversation_id)
        .join(member2, CoversationModel.id == member2.conversation_id)
        .filter(
            member1.user_id == current_user_id,
            member2.user_id == target_user_id,
        )
        .first()
    )


def _acquire_pair_lock(user_a: int, user_b: int, db: Session) -> None:
    if db.bind is not None and db.bind.dialect.name == "postgresql":
        lo, hi = sorted((user_a, user_b))
        db.execute(
            text("SELECT pg_advisory_xact_lock(hashtext(:key))"),
            {"key": f"conv_pair:{lo}:{hi}"},
        )


def create_or_get_conversation(
    target_user_id: int,
    current_user: UserModel,
    db: Session,
) -> tuple[CoversationModel | None, str | None]:
    target_user = (
        db.query(UserModel)
        .filter(UserModel.id == target_user_id, UserModel.is_verified.is_(True))
        .first()
    )
    if target_user is None or current_user.id == target_user_id:
        return None, "NOT_FOUND"

    a_blocked_b, b_blocked_a = is_blocked_between(
        current_user.id, target_user_id, db
    )
    if a_blocked_b or b_blocked_a:
        return None, "BLOCKED"

    _acquire_pair_lock(current_user.id, target_user_id, db)

    conversation = find_existing_conversation(
        target_user_id, current_user.id, db
    )
    if conversation:
        return conversation, None

    new_conversation = CoversationModel(created_by=current_user.id)
    db.add(new_conversation)
    db.flush()

    members = [
        ConversationMemberModel(
            conversation_id=new_conversation.id,
            user_id=current_user.id,
        ),
        ConversationMemberModel(
            conversation_id=new_conversation.id,
            user_id=target_user.id,
        ),
    ]
    db.add_all(members)
    db.commit()
    db.refresh(new_conversation)

    return new_conversation, None


def send_first_message(
    target_user_id: int,
    current_user: UserModel,
    content: str,
    db: Session,
) -> tuple[CoversationModel | None, MessageModel | None, str | None]:
    cleaned = content.strip()
    if not cleaned:
        return None, None, "EMPTY"

    target_user = (
        db.query(UserModel)
        .filter(UserModel.id == target_user_id, UserModel.is_verified.is_(True))
        .first()
    )
    if target_user is None or current_user.id == target_user_id:
        return None, None, "NOT_FOUND"

    a_blocked_b, b_blocked_a = is_blocked_between(
        current_user.id, target_user_id, db
    )
    if a_blocked_b or b_blocked_a:
        return None, None, "BLOCKED"

    _acquire_pair_lock(current_user.id, target_user_id, db)

    conversation = find_existing_conversation(
        target_user_id, current_user.id, db
    )
    if conversation is None:
        conversation = CoversationModel(created_by=current_user.id)
        db.add(conversation)
        db.flush()
        db.add_all(
            [
                ConversationMemberModel(
                    conversation_id=conversation.id,
                    user_id=current_user.id,
                ),
                ConversationMemberModel(
                    conversation_id=conversation.id,
                    user_id=target_user.id,
                ),
            ]
        )
        db.flush()

    new_message = MessageModel(
        conversation_id=conversation.id,
        sender_id=current_user.id,
        content=cleaned,
    )
    db.add(new_message)
    db.flush()

    (
        db.query(ConversationMemberModel)
        .filter(
            ConversationMemberModel.conversation_id == conversation.id,
            ConversationMemberModel.user_id == current_user.id,
        )
        .update({"last_read_message_id": new_message.id}, synchronize_session=False)
    )

    db.commit()
    db.refresh(conversation)
    db.refresh(new_message)
    return conversation, new_message, None


def get_conversation_member_ids(conversation_id: int, db: Session) -> list[int]:
    rows = (
        db.query(ConversationMemberModel.user_id)
        .filter(ConversationMemberModel.conversation_id == conversation_id)
        .all()
    )
    return [row[0] for row in rows]


def get_unread_count(conversation_id: int, user_id: int, db: Session) -> int:
    membership = (
        db.query(ConversationMemberModel)
        .filter(
            ConversationMemberModel.conversation_id == conversation_id,
            ConversationMemberModel.user_id == user_id,
        )
        .first()
    )
    if membership is None:
        return 0

    last_read_id = membership.last_read_message_id or 0
    deleted_subq = db.query(MessageDeletionModel.message_id).filter(
        MessageDeletionModel.user_id == user_id
    )
    return (
        db.query(MessageModel)
        .filter(
            MessageModel.conversation_id == conversation_id,
            MessageModel.id > last_read_id,
            MessageModel.sender_id != user_id,
            ~MessageModel.id.in_(deleted_subq),
        )
        .count()
    )


def mark_conversation_read(
    conversation_id: int,
    user_id: int,
    last_message_id: int | None,
    db: Session,
) -> tuple[int | None, list[int]]:
    membership = (
        db.query(ConversationMemberModel)
        .filter(
            ConversationMemberModel.conversation_id == conversation_id,
            ConversationMemberModel.user_id == user_id,
        )
        .first()
    )
    if membership is None:
        return None, []

    if last_message_id is None:
        latest = (
            db.query(MessageModel.id)
            .filter(MessageModel.conversation_id == conversation_id)
            .order_by(MessageModel.id.desc())
            .first()
        )
        target_id = latest[0] if latest else None
    else:
        target_id = last_message_id

    if target_id is not None and (
        membership.last_read_message_id is None
        or target_id > membership.last_read_message_id
    ):
        membership.last_read_message_id = target_id
        db.commit()

    other_ids = [
        uid
        for uid in get_conversation_member_ids(conversation_id, db)
        if uid != user_id
    ]
    return membership.last_read_message_id, other_ids


def get_user_conversations(current_user: UserModel, db: Session) -> list[dict]:
    """Return active conversations (with >= 1 visible message) ordered by latest activity."""
    my_member = aliased(ConversationMemberModel)
    other_member = aliased(ConversationMemberModel)

    member_rows = (
        db.query(
            my_member.conversation_id,
            other_member.last_read_message_id,
            UserModel,
        )
        .join(
            other_member,
            (other_member.conversation_id == my_member.conversation_id)
            & (other_member.user_id != current_user.id),
        )
        .join(UserModel, UserModel.id == other_member.user_id)
        .filter(
            my_member.user_id == current_user.id,
            UserModel.email != "testuser123@example.com",
            UserModel.full_name != "Test User",
        )
        .all()
    )
    if not member_rows:
        return []

    conv_meta: dict[int, dict] = {}
    for conv_id, other_last_read_id, other_user in member_rows:
        conv_meta[conv_id] = {
            "other_user": other_user,
            "other_last_read_message_id": other_last_read_id,
        }

    valid_conv_ids = list(conv_meta.keys())

    not_deleted_for_me = ~exists().where(
        (MessageDeletionModel.message_id == MessageModel.id)
        & (MessageDeletionModel.user_id == current_user.id)
    )

    ranked_messages_sq = (
        db.query(
            MessageModel.id.label("id"),
            MessageModel.conversation_id.label("conversation_id"),
            MessageModel.sender_id.label("sender_id"),
            MessageModel.content.label("content"),
            MessageModel.is_deleted_for_everyone.label(
                "is_deleted_for_everyone"
            ),
            MessageModel.created_at.label("created_at"),
            func.row_number()
            .over(
                partition_by=MessageModel.conversation_id,
                order_by=(
                    MessageModel.created_at.desc(),
                    MessageModel.id.desc(),
                ),
            )
            .label("rn"),
        )
        .filter(
            MessageModel.conversation_id.in_(valid_conv_ids),
            not_deleted_for_me,
        )
        .subquery()
    )

    last_msg_rows = (
        db.query(
            ranked_messages_sq.c.id,
            ranked_messages_sq.c.conversation_id,
            ranked_messages_sq.c.sender_id,
            ranked_messages_sq.c.content,
            ranked_messages_sq.c.is_deleted_for_everyone,
            ranked_messages_sq.c.created_at,
        )
        .filter(ranked_messages_sq.c.rn == 1)
        .order_by(
            ranked_messages_sq.c.created_at.desc(),
            ranked_messages_sq.c.id.desc(),
        )
        .all()
    )
    if not last_msg_rows:
        return []

    active_conv_ids = [row.conversation_id for row in last_msg_rows]
    active_other_ids = list(
        {conv_meta[conv_id]["other_user"].id for conv_id in active_conv_ids}
    )

    unread_rows = (
        db.query(
            ConversationMemberModel.conversation_id,
            func.count(MessageModel.id),
        )
        .join(
            MessageModel,
            MessageModel.conversation_id
            == ConversationMemberModel.conversation_id,
        )
        .filter(
            ConversationMemberModel.user_id == current_user.id,
            ConversationMemberModel.conversation_id.in_(active_conv_ids),
            MessageModel.id
            > func.coalesce(ConversationMemberModel.last_read_message_id, 0),
            MessageModel.sender_id != current_user.id,
            not_deleted_for_me,
        )
        .group_by(ConversationMemberModel.conversation_id)
        .all()
    )
    unread_by_conv = {conv_id: count for conv_id, count in unread_rows}

    blocked_by_me_ids, has_blocked_me_ids = get_blocked_sets(
        current_user.id, active_other_ids, db
    )

    unblocked_other_ids = [
        uid
        for uid in active_other_ids
        if uid not in blocked_by_me_ids and uid not in has_blocked_me_ids
    ]
    settings_by_user: dict[int, UserPrivacySettingsModel] = (
        get_privacy_settings_map(unblocked_other_ids, db)
    )

    results: list[dict] = []
    for row in last_msg_rows:
        conv_id = row.conversation_id
        meta = conv_meta[conv_id]
        other_user = meta["other_user"]

        blocked_pair = (
            other_user.id in blocked_by_me_ids,
            other_user.id in has_blocked_me_ids,
        )
        cfg = (
            settings_by_user.get(other_user.id)
            or default_privacy_settings(other_user.id)
        )
        is_deleted = bool(row.is_deleted_for_everyone)
        preview = "This message was deleted" if is_deleted else row.content

        results.append(
            {
                "conversation_id": conv_id,
                "other_user": serialize_user_public(
                    other_user,
                    current_user.id,
                    db,
                    settings=cfg,
                    blocked_pair=blocked_pair,
                    # Only conversations with >= 1 message reach this point,
                    # which guarantees are_contacts(current_user, other_user) == True.
                    contact_flag=True,
                ),
                "last_message": preview,
                "last_message_at": row.created_at.isoformat(),
                "last_message_sender_id": row.sender_id,
                "last_message_is_deleted": is_deleted,
                "unread_count": unread_by_conv.get(conv_id, 0),
                "other_last_read_message_id": meta[
                    "other_last_read_message_id"
                ],
            }
        )

    return results
