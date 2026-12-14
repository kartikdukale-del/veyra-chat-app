from sqlalchemy import desc, text
from sqlalchemy.orm import Session, aliased

from ..model.conversation_member_model import ConversationMemberModel
from ..model.conversation_model import CoversationModel
from ..model.message_deletion_model import MessageDeletionModel
from ..model.message_model import MessageModel
from ..model.user_model import UserModel
from .privacy_service import is_blocked_between, serialize_user_public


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
    my_memberships = (
        db.query(ConversationMemberModel)
        .filter(ConversationMemberModel.user_id == current_user.id)
        .all()
    )
    if not my_memberships:
        return []

    my_membership_by_conv = {m.conversation_id: m for m in my_memberships}
    conv_ids = list(my_membership_by_conv.keys())

    other_rows = (
        db.query(ConversationMemberModel, UserModel)
        .join(UserModel, UserModel.id == ConversationMemberModel.user_id)
        .filter(
            ConversationMemberModel.conversation_id.in_(conv_ids),
            ConversationMemberModel.user_id != current_user.id,
        )
        .all()
    )
    other_member_by_conv = {m.conversation_id: m for m, _ in other_rows}
    other_user_by_conv = {m.conversation_id: u for m, u in other_rows}

    deleted_msg_ids = {
        row[0]
        for row in db.query(MessageDeletionModel.message_id)
        .filter(MessageDeletionModel.user_id == current_user.id)
        .all()
    }

    conversations = (
        db.query(CoversationModel)
        .filter(CoversationModel.id.in_(conv_ids))
        .order_by(desc(CoversationModel.created_at))
        .all()
    )

    results: list[dict] = []
    for conv in conversations:
        other_user = other_user_by_conv.get(conv.id)
        if other_user is None:
            continue
        if (
            other_user.email == "testuser123@example.com"
            or other_user.full_name == "Test User"
        ):
            continue

        msg_query = db.query(MessageModel).filter(
            MessageModel.conversation_id == conv.id
        )
        if deleted_msg_ids:
            msg_query = msg_query.filter(~MessageModel.id.in_(deleted_msg_ids))

        last_msg = (
            msg_query.order_by(
                MessageModel.created_at.desc(), MessageModel.id.desc()
            ).first()
        )
        # Do NOT show empty conversations in the chat list
        if last_msg is None:
            continue

        my_member = my_membership_by_conv[conv.id]
        other_member = other_member_by_conv.get(conv.id)
        last_read_id = my_member.last_read_message_id or 0

        unread_query = db.query(MessageModel).filter(
            MessageModel.conversation_id == conv.id,
            MessageModel.id > last_read_id,
            MessageModel.sender_id != current_user.id,
        )
        if deleted_msg_ids:
            unread_query = unread_query.filter(
                ~MessageModel.id.in_(deleted_msg_ids)
            )
        unread_count = unread_query.count()

        preview = (
            "This message was deleted"
            if last_msg.is_deleted_for_everyone
            else last_msg.content
        )

        results.append(
            {
                "conversation_id": conv.id,
                "other_user": serialize_user_public(
                    other_user, current_user.id, db
                ),
                "last_message": preview,
                "last_message_at": last_msg.created_at.isoformat(),
                "last_message_sender_id": last_msg.sender_id,
                "last_message_is_deleted": bool(
                    last_msg.is_deleted_for_everyone
                ),
                "unread_count": unread_count,
                "other_last_read_message_id": (
                    other_member.last_read_message_id if other_member else None
                ),
                "_sort_ts": last_msg.created_at,
                "_sort_id": last_msg.id,
            }
        )

    results.sort(
        key=lambda item: (item["_sort_ts"], item["_sort_id"]), reverse=True
    )
    for item in results:
        item.pop("_sort_ts", None)
        item.pop("_sort_id", None)

    return results
