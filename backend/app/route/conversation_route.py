import asyncio
from fastapi import APIRouter, Body, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from ..core.database import get_db
from ..core.security import get_current_user
from ..core.ws_manager import ws_manager
from ..model.conversation_member_model import ConversationMemberModel
from ..model.user_model import UserModel
from ..service.conversation_service import (
    create_or_get_conversation,
    find_existing_conversation,
    get_unread_count,
    get_user_conversations,
    mark_conversation_read,
    send_first_message,
)
from ..service.message_service import serialize_message
from ..service.privacy_service import serialize_user_public

router = APIRouter(prefix="/conversations", tags=["Conversations"])


class FirstMessageRequest(BaseModel):
    target_user_id: int
    content: str = Field(min_length=1, max_length=5000)
    client_msg_id: str | None = None


@router.get("/")
def list_conversations_api(
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    return get_user_conversations(current_user, db)


@router.get("/with/{target_user_id}")
def get_conversation_with_user(
    target_user_id: int,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    target_user = (
        db.query(UserModel)
        .filter(UserModel.id == target_user_id, UserModel.is_verified.is_(True))
        .first()
    )
    if target_user is None:
        raise HTTPException(status_code=404, detail="User not found")

    conv = find_existing_conversation(target_user_id, current_user.id, db)
    other_last_read = None
    if conv is not None:
        other_member = (
            db.query(ConversationMemberModel)
            .filter(
                ConversationMemberModel.conversation_id == conv.id,
                ConversationMemberModel.user_id == target_user_id,
            )
            .first()
        )
        other_last_read = (
            other_member.last_read_message_id if other_member else None
        )

    return {
        "conversation_id": conv.id if conv else None,
        "other_user": serialize_user_public(target_user, current_user.id, db),
        "other_last_read_message_id": other_last_read,
    }


@router.post("/")
def create_conversation_api(
    target_user_id: int,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    conversation, err = create_or_get_conversation(
        target_user_id,
        current_user,
        db,
    )
    if err == "BLOCKED":
        raise HTTPException(
            status_code=403,
            detail="You cannot start a conversation with this user",
        )
    if conversation is None:
        raise HTTPException(
            status_code=404,
            detail="User not found or invalid user",
        )
    return {
        "message": "Conversation created successfully",
        "conversation_id": conversation.id,
    }


def _send_first_sync(
    target_user_id: int,
    current_user: UserModel,
    content: str,
    db: Session,
) -> tuple[int | None, dict | None, int | None, str | None]:
    conv, msg, err = send_first_message(
        target_user_id,
        current_user,
        content,
        db,
    )
    if err or conv is None or msg is None:
        return None, None, None, err
    serialized = serialize_message(msg)
    target_unread = get_unread_count(conv.id, target_user_id, db)
    return conv.id, serialized, target_unread, None


@router.post("/send-first")
async def send_first_message_api(
    payload: FirstMessageRequest,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    sender_id = current_user.id
    sender_name = current_user.full_name
    sender_avatar = current_user.avatar_url

    conv_id, serialized, target_unread, err = await run_in_threadpool(
        _send_first_sync,
        payload.target_user_id,
        current_user,
        payload.content,
        db,
    )
    if err == "BLOCKED":
        raise HTTPException(
            status_code=403,
            detail="You cannot send messages to this user",
        )
    if err == "EMPTY":
        raise HTTPException(status_code=400, detail="Message cannot be empty")
    if conv_id is None or serialized is None:
        raise HTTPException(status_code=404, detail="User not found")

    event_payload = {
        "type": "new_message",
        "message": serialized,
        "client_msg_id": payload.client_msg_id,
        "sender_name": sender_name,
        "sender_avatar_url": sender_avatar,
    }

    await asyncio.gather(
        ws_manager.broadcast_to_conversation(conv_id, event_payload),
        ws_manager.send_to_user(
            sender_id, {**event_payload, "unread_count": 0}
        ),
        ws_manager.send_to_user(
            payload.target_user_id,
            {**event_payload, "unread_count": target_unread or 0},
        ),
        return_exceptions=True,
    )

    return {
        "conversation_id": conv_id,
        "message": serialized,
    }


def _mark_read_sync(
    conversation_id: int,
    user_id: int,
    last_message_id: int | None,
    db: Session,
) -> tuple[bool, int | None, list[int]]:
    read_id, other_ids = mark_conversation_read(
        conversation_id, user_id, last_message_id, db
    )
    if not other_ids and read_id is None:
        is_member = (
            db.query(ConversationMemberModel)
            .filter(
                ConversationMemberModel.conversation_id == conversation_id,
                ConversationMemberModel.user_id == user_id,
            )
            .first()
        )
        if is_member is None:
            return False, None, []
    return True, read_id, other_ids


@router.post("/{conversation_id}/read")
async def mark_conversation_read_api(
    conversation_id: int,
    last_message_id: int | None = Body(default=None, embed=True),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    is_member, read_id, other_ids = await run_in_threadpool(
        _mark_read_sync, conversation_id, current_user.id, last_message_id, db
    )
    if not is_member:
        raise HTTPException(
            status_code=403,
            detail="You are not a member of this conversation",
        )

    read_event = {
        "type": "messages_read",
        "conversation_id": conversation_id,
        "reader_id": current_user.id,
        "last_read_message_id": read_id,
    }
    await asyncio.gather(
        ws_manager.send_to_user(
            current_user.id,
            {
                "type": "unread_update",
                "conversation_id": conversation_id,
                "unread_count": 0,
            },
        ),
        ws_manager.broadcast_to_conversation(
            conversation_id, read_event, exclude_user_id=current_user.id
        ),
        *(ws_manager.send_to_user(uid, read_event) for uid in other_ids),
        return_exceptions=True,
    )

    return {
        "conversation_id": conversation_id,
        "last_read_message_id": read_id,
    }
