import asyncio
from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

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
    before_id: int | None = Query(default=None),
    limit: int | None = Query(default=None, ge=1, le=200),
    updated_since: datetime | None = Query(default=None),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    messages = get_messages(
        conversation_id,
        current_user.id,
        db,
        after_id=after_id,
        before_id=before_id,
        limit=limit,
        updated_since=updated_since,
    )
    if messages is None:
        raise HTTPException(
            status_code=403,
            detail="You are not a member of this conversation",
        )
    return [serialize_message(message) for message in messages]


def _send_message_sync(
    conversation_id: int,
    sender_id: int,
    content: str,
    db: Session,
) -> tuple[dict | None, str | None, list[int], dict[int, int]]:
    message = send_message(conversation_id, sender_id, content, db)
    if message is None:
        return None, "NOT_MEMBER", [], {}
    if isinstance(message, str):
        return None, message, [], {}

    serialized = serialize_message(message)
    member_ids = get_conversation_member_ids(conversation_id, db)
    unread_by_user = {
        uid: (
            0
            if uid == sender_id
            else get_unread_count(conversation_id, uid, db)
        )
        for uid in member_ids
    }
    return serialized, None, member_ids, unread_by_user


@router.post("/{conversation_id}/messages")
async def send_message_api(
    conversation_id: int,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    sender_id = current_user.id
    sender_name = current_user.full_name
    sender_avatar = current_user.avatar_url

    serialized, err, member_ids, unread_by_user = await run_in_threadpool(
        _send_message_sync,
        conversation_id,
        sender_id,
        payload.content,
        db,
    )
    if err == "NOT_MEMBER":
        raise HTTPException(
            status_code=403,
            detail="You are not a member of this conversation",
        )
    if err == "BLOCKED":
        raise HTTPException(
            status_code=403,
            detail="You cannot send messages to this user",
        )
    if err == "EMPTY" or serialized is None:
        raise HTTPException(status_code=400, detail="Message cannot be empty")

    event_payload = {
        "type": "new_message",
        "message": serialized,
        "client_msg_id": payload.client_msg_id,
        "sender_name": sender_name,
        "sender_avatar_url": sender_avatar,
    }
    await asyncio.gather(
        ws_manager.broadcast_to_conversation(conversation_id, event_payload),
        *(
            ws_manager.send_to_user(
                uid,
                {**event_payload, "unread_count": unread_by_user.get(uid, 0)},
            )
            for uid in member_ids
        ),
        return_exceptions=True,
    )

    return serialized


def _update_message_sync(
    conversation_id: int,
    message_id: int,
    sender_id: int,
    content: str,
    db: Session,
) -> tuple[dict | None, str | None, list[int]]:
    updated, err = update_message(
        conversation_id, message_id, sender_id, content, db
    )
    if err or updated is None:
        return None, err, []
    return (
        serialize_message(updated),
        None,
        get_conversation_member_ids(conversation_id, db),
    )


@router.patch("/{conversation_id}/messages/{message_id}")
async def update_message_api(
    conversation_id: int,
    message_id: int,
    payload: MessageUpdate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    serialized, err, member_ids = await run_in_threadpool(
        _update_message_sync,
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
    if err == "EMPTY" or serialized is None:
        raise HTTPException(status_code=400, detail="Message cannot be empty")

    event_payload = {
        "type": "message_updated",
        "message": serialized,
    }
    await asyncio.gather(
        ws_manager.broadcast_to_conversation(conversation_id, event_payload),
        *(ws_manager.send_to_user(uid, event_payload) for uid in member_ids),
        return_exceptions=True,
    )
    return serialized


def _delete_message_sync(
    conversation_id: int,
    message_id: int,
    user_id: int,
    scope: str,
    db: Session,
) -> tuple[dict | None, str | None, list[int]]:
    msg, err = delete_message(
        conversation_id, message_id, user_id, db, scope=scope
    )
    if err or msg is None:
        return None, err, []
    if scope == "me":
        return None, None, []
    return (
        serialize_message(msg),
        None,
        get_conversation_member_ids(conversation_id, db),
    )


@router.delete("/{conversation_id}/messages/{message_id}")
async def delete_message_api(
    conversation_id: int,
    message_id: int,
    scope: str = Query(default="everyone", pattern="^(me|everyone)$"),
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    serialized, err, member_ids = await run_in_threadpool(
        _delete_message_sync,
        conversation_id,
        message_id,
        current_user.id,
        scope,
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
        event_payload = {
            "type": "message_deleted",
            "scope": "everyone",
            "conversation_id": conversation_id,
            "message_id": message_id,
            "message": serialized,
        }
        await asyncio.gather(
            ws_manager.broadcast_to_conversation(
                conversation_id, event_payload
            ),
            *(
                ws_manager.send_to_user(uid, event_payload)
                for uid in member_ids
            ),
            return_exceptions=True,
        )

    return {"deleted": True, "scope": scope, "message_id": message_id}
