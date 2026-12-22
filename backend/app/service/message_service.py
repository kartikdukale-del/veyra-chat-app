from datetime import datetime, timedelta, timezone
from sqlalchemy import exists, or_
from sqlalchemy.orm import Session

from ..model.conversation_member_model import ConversationMemberModel
from ..model.message_deletion_model import MessageDeletionModel
from ..model.message_model import MessageModel
from .privacy_service import get_blocked_sets

DELETE_FOR_EVERYONE_HOURS = 48


def is_conversation_member(
    conversation_id: int, user_id: int, db: Session
) -> bool:
    membership = (
        db.query(ConversationMemberModel)
        .filter(
            ConversationMemberModel.conversation_id == conversation_id,
            ConversationMemberModel.user_id == user_id,
        )
        .first()
    )
    return membership is not None


def _is_conversation_blocked(
    conversation_id: int, user_id: int, db: Session
) -> bool:
    other_ids = [
        other_id
        for (other_id,) in db.query(ConversationMemberModel.user_id)
        .filter(
            ConversationMemberModel.conversation_id == conversation_id,
            ConversationMemberModel.user_id != user_id,
        )
        .all()
    ]
    if not other_ids:
        return False
    blocked_by_me, blocked_me = get_blocked_sets(user_id, other_ids, db)
    return bool(blocked_by_me or blocked_me)


def serialize_message(message: MessageModel) -> dict:
    is_deleted = bool(message.is_deleted_for_everyone)
    return {
        "id": message.id,
        "conversation_id": message.conversation_id,
        "sender_id": message.sender_id,
        "content": "This message was deleted" if is_deleted else message.content,
        "is_deleted_for_everyone": is_deleted,
        "deleted_at": (
            message.deleted_at.isoformat() if message.deleted_at else None
        ),
        "created_at": (
            message.created_at.isoformat() if message.created_at else None
        ),
        "updated_at": (
            message.updated_at.isoformat() if message.updated_at else None
        ),
    }


def get_messages(
    conversation_id: int,
    current_user_id: int,
    db: Session,
    after_id: int | None = None,
    before_id: int | None = None,
    limit: int | None = None,
    updated_since: datetime | None = None,
):
    if not is_conversation_member(conversation_id, current_user_id, db):
        return None

    not_deleted_for_me = ~exists().where(
        (MessageDeletionModel.message_id == MessageModel.id)
        & (MessageDeletionModel.user_id == current_user_id)
    )
    query = db.query(MessageModel).filter(
        MessageModel.conversation_id == conversation_id,
        not_deleted_for_me,
    )

    # Delta sync path: return newly created messages OR edited/deleted messages since timestamp
    if updated_since is not None:
        delta_conditions = [
            MessageModel.updated_at > updated_since,
            MessageModel.deleted_at > updated_since,
        ]
        if after_id is not None:
            delta_conditions.append(MessageModel.id > after_id)
        else:
            delta_conditions.append(MessageModel.created_at > updated_since)
        query = query.filter(or_(*delta_conditions))
        return query.order_by(
            MessageModel.created_at.asc(), MessageModel.id.asc()
        ).all()

    if after_id is not None:
        query = query.filter(MessageModel.id > after_id)
        return query.order_by(
            MessageModel.created_at.asc(), MessageModel.id.asc()
        ).all()

    if before_id is not None:
        query = query.filter(MessageModel.id < before_id)

    if limit is not None:
        rows = (
            query.order_by(
                MessageModel.created_at.desc(), MessageModel.id.desc()
            )
            .limit(limit)
            .all()
        )
        rows.reverse()
        return rows

    return query.order_by(
        MessageModel.created_at.asc(), MessageModel.id.asc()
    ).all()


def send_message(
    conversation_id: int,
    current_user_id: int,
    content: str,
    db: Session,
):
    if not is_conversation_member(conversation_id, current_user_id, db):
        return None

    if _is_conversation_blocked(conversation_id, current_user_id, db):
        return "BLOCKED"

    cleaned = content.strip()
    if not cleaned:
        return "EMPTY"

    new_message = MessageModel(
        conversation_id=conversation_id,
        sender_id=current_user_id,
        content=cleaned,
    )
    db.add(new_message)
    db.flush()

    (
        db.query(ConversationMemberModel)
        .filter(
            ConversationMemberModel.conversation_id == conversation_id,
            ConversationMemberModel.user_id == current_user_id,
        )
        .update({"last_read_message_id": new_message.id}, synchronize_session=False)
    )

    db.commit()
    db.refresh(new_message)
    return new_message


def update_message(
    conversation_id: int,
    message_id: int,
    current_user_id: int,
    content: str,
    db: Session,
):
    if not is_conversation_member(conversation_id, current_user_id, db):
        return None, "NOT_MEMBER"

    msg = (
        db.query(MessageModel)
        .filter(
            MessageModel.id == message_id,
            MessageModel.conversation_id == conversation_id,
        )
        .first()
    )
    if msg is None:
        return None, "NOT_FOUND"
    if msg.sender_id != current_user_id:
        return None, "NOT_OWNER"
    if msg.is_deleted_for_everyone:
        return None, "DELETED"

    cleaned = content.strip()
    if not cleaned:
        return None, "EMPTY"

    msg.content = cleaned
    msg.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(msg)
    return msg, None


def delete_message(
    conversation_id: int,
    message_id: int,
    current_user_id: int,
    db: Session,
    scope: str = "everyone",
) -> tuple[MessageModel | None, str | None]:
    if not is_conversation_member(conversation_id, current_user_id, db):
        return None, "NOT_MEMBER"

    msg = (
        db.query(MessageModel)
        .filter(
            MessageModel.id == message_id,
            MessageModel.conversation_id == conversation_id,
        )
        .first()
    )
    if msg is None:
        return None, "NOT_FOUND"

    if scope == "me":
        existing = (
            db.query(MessageDeletionModel)
            .filter(
                MessageDeletionModel.message_id == message_id,
                MessageDeletionModel.user_id == current_user_id,
            )
            .first()
        )
        if existing is None:
            db.add(
                MessageDeletionModel(
                    message_id=message_id,
                    user_id=current_user_id,
                )
            )
            db.commit()
        return msg, None

    if scope != "everyone":
        return None, "INVALID_SCOPE"

    if msg.sender_id != current_user_id:
        return None, "NOT_OWNER"

    now = datetime.now(timezone.utc)
    created_at = (
        msg.created_at.replace(tzinfo=timezone.utc)
        if msg.created_at.tzinfo is None
        else msg.created_at
    )
    if now - created_at > timedelta(hours=DELETE_FOR_EVERYONE_HOURS):
        return None, "TIME_EXPIRED"

    msg.is_deleted_for_everyone = True
    msg.content = "This message was deleted"
    msg.deleted_at = now
    db.commit()
    db.refresh(msg)
    return msg, None
