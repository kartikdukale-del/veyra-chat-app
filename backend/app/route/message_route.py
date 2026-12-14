from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..core.ws_manager import ws_manager
from ..model.user_model import UserModel
from ..schema.message_schema import MessageCreate, MessageUpdate
from ..service.conversation_service import (
    get_conversation_member_ids,
    get_unread_count,
)
from ..service.message_service import (
    delete_message,
    get_messages,
    send_message,
    serialize_message,
    update_message,
)

router = APIRouter(prefix="/conversations", tags=["Messages"])


@router.get("/{conversation_id}/messages")
def get_messages_api(
    conversation_id: int,
    after_id: int | None = Query(default=None),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    messages = get_messages(
        conversation_id,
        current_user.id,
        db,
        after_id=after_id,
    )
    if messages is None:
        raise HTTPException(
            status_code=403,
            detail="You are not a member of this conversation",
        )
    return [serialize_message(message) for message in messages]


@router.post("/{conversation_id}/messages")
async def send_message_api(
    conversation_id: int,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    message = send_message(
        conversation_id,
        current_user.id,
        payload.content,
        db,
    )
    if message is None:
        raise HTTPException(
            status_code=403,
            detail="You are not a member of this conversation",
        )
    if message == "BLOCKED":
        raise HTTPException(
            status_code=403,
            detail="You cannot send messages to this user",
        )
    if message == "EMPTY":
        raise HTTPException(status_code=400, detail="Message cannot be empty")

    serialized = serialize_message(message)
    event_payload = {
        "type": "new_message",
        "message": serialized,
        "client_msg_id": payload.client_msg_id,
        "sender_name": current_user.full_name,
        "sender_avatar_url": current_user.avatar_url,
    }
    await ws_manager.broadcast_to_conversation(conversation_id, event_payload)

    for uid in get_conversation_member_ids(conversation_id, db):
        unread = get_unread_count(conversation_id, uid, db)
        await ws_manager.send_to_user(
            uid,
            {
                **event_payload,
                "unread_count": unread,
            },
        )

    return serialized


@router.patch("/{conversation_id}/messages/{message_id}")
async def update_message_api(
    conversation_id: int,
    message_id: int,
    payload: MessageUpdate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    updated, err = update_message(
        conversation_id,
        message_id,
        current_user.id,
        payload.content,
        db,
    )
    if err == "NOT_MEMBER":
        raise HTTPException(
            status_code=403, detail="You are not a member of this conversation"
        )
    if err == "NOT_FOUND":
        raise HTTPException(status_code=404, detail="Message not found")
    if err == "NOT_OWNER":
        raise HTTPException(
            status_code=403, detail="You can only edit your own messages"
        )
    if err == "DELETED":
        raise HTTPException(
            status_code=400, detail="Cannot edit a deleted message"
        )
    if err == "EMPTY":
        raise HTTPException(status_code=400, detail="Message cannot be empty")

    serialized = serialize_message(updated)
    event_payload = {
        "type": "message_updated",
        "message": serialized,
    }
    await ws_manager.broadcast_to_conversation(conversation_id, event_payload)
    for uid in get_conversation_member_ids(conversation_id, db):
        await ws_manager.send_to_user(uid, event_payload)
    return serialized


@router.delete("/{conversation_id}/messages/{message_id}")
async def delete_message_api(
    conversation_id: int,
    message_id: int,
    scope: str = Query(default="everyone", pattern="^(me|everyone)$"),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    msg, err = delete_message(
        conversation_id,
        message_id,
        current_user.id,
        db,
        scope=scope,
    )
    if err == "NOT_MEMBER":
        raise HTTPException(
            status_code=403, detail="You are not a member of this conversation"
        )
    if err == "NOT_FOUND":
        raise HTTPException(status_code=404, detail="Message not found")
    if err == "NOT_OWNER":
        raise HTTPException(
            status_code=403,
            detail="You can only delete your own messages for everyone",
        )
    if err == "TIME_EXPIRED":
        raise HTTPException(
            status_code=400,
            detail="Messages older than 48 hours can only be deleted for you",
        )
    if err == "INVALID_SCOPE":
        raise HTTPException(status_code=400, detail="Invalid delete scope")

    if scope == "me":
        await ws_manager.send_to_user(
            current_user.id,
            {
                "type": "message_deleted",
                "scope": "me",
                "conversation_id": conversation_id,
                "message_id": message_id,
            },
        )
    else:
        serialized = serialize_message(msg)
        event_payload = {
            "type": "message_deleted",
            "scope": "everyone",
            "conversation_id": conversation_id,
            "message_id": message_id,
            "message": serialized,
        }
        await ws_manager.broadcast_to_conversation(
            conversation_id, event_payload
        )
        for uid in get_conversation_member_ids(conversation_id, db):
            await ws_manager.send_to_user(uid, event_payload)

    return {"deleted": True, "scope": scope, "message_id": message_id}
