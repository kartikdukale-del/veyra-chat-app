from fastapi import APIRouter, Query, WebSocket, WebSocketDisconnect
from ..core.database import SessionLocal
from ..core.security import decode_access_token
from ..core.ws_manager import ws_manager
from ..service.conversation_service import (
    get_conversation_member_ids,
    get_unread_count,
    mark_conversation_read,
)
from ..service.message_service import (
    _is_conversation_blocked,
    is_conversation_member,
    send_message,
    serialize_message,
)
from ..service.privacy_service import (
    broadcast_presence_change,
    update_user_last_seen,
)

router = APIRouter(tags=["WebSocket"])


def _extract_ws_token(websocket: WebSocket, query_token: str | None) -> str | None:
    if query_token:
        return query_token
    auth_header = websocket.headers.get("authorization")
    if auth_header and auth_header.lower().startswith("bearer "):
        return auth_header.split(" ", 1)[1].strip()
    return None


@router.websocket("/ws/user")
async def user_websocket(
    websocket: WebSocket,
    token: str | None = Query(default=None),
):
    auth_token = _extract_ws_token(websocket, token)
    if not auth_token:
        await websocket.close(code=4001, reason="Missing authentication token")
        return

    db = SessionLocal()
    try:
        user = decode_access_token(auth_token, db)
        if user is None or not user.is_verified:
            await websocket.close(code=4001, reason="Invalid or expired token")
            return
        user_id = user.id
    finally:
        db.close()

    became_online = await ws_manager.connect_user(user_id, websocket)
    if became_online:
        await broadcast_presence_change(user_id)

    try:
        while True:
            data = await websocket.receive_json()
            if data.get("type") == "ping":
                await websocket.send_json({"type": "pong"})
    except WebSocketDisconnect:
        went_offline = ws_manager.disconnect_user(user_id, websocket)
        if went_offline:
            update_user_last_seen(user_id)
            await broadcast_presence_change(user_id)
    except Exception:
        went_offline = ws_manager.disconnect_user(user_id, websocket)
        if went_offline:
            update_user_last_seen(user_id)
            await broadcast_presence_change(user_id)


@router.websocket("/ws/conversations/{conversation_id}")
async def conversation_websocket(
    websocket: WebSocket,
    conversation_id: int,
    token: str | None = Query(default=None),
):
    auth_token = _extract_ws_token(websocket, token)
    if not auth_token:
        await websocket.close(code=4001, reason="Missing authentication token")
        return

    db = SessionLocal()
    try:
        user = decode_access_token(auth_token, db)
        if user is None or not user.is_verified:
            await websocket.close(code=4001, reason="Invalid or expired token")
            return

        if not is_conversation_member(conversation_id, user.id, db):
            await websocket.close(
                code=4003, reason="Not a member of this conversation"
            )
            return

        user_id = user.id
        user_full_name = user.full_name
        user_avatar_url = user.avatar_url
    finally:
        db.close()

    was_online = ws_manager.is_user_online(user_id)
    await ws_manager.connect(conversation_id, user_id, websocket)
    if not was_online:
        await broadcast_presence_change(user_id)

    try:
        while True:
            data = await websocket.receive_json()
            event_type = data.get("type")

            if event_type == "ping":
                await websocket.send_json({"type": "pong"})
            elif event_type in ("typing_start", "typing_stop"):
                is_typing = event_type == "typing_start"
                chk_db = SessionLocal()
                try:
                    blocked = _is_conversation_blocked(
                        conversation_id, user_id, chk_db
                    )
                    member_ids = (
                        get_conversation_member_ids(conversation_id, chk_db)
                        if not blocked
                        else []
                    )
                finally:
                    chk_db.close()

                if not blocked:
                    typing_payload = {
                        "type": "typing",
                        "conversation_id": conversation_id,
                        "user_id": user_id,
                        "is_typing": is_typing,
                    }
                    await ws_manager.broadcast_to_conversation(
                        conversation_id,
                        typing_payload,
                        exclude_user_id=user_id,
                    )
                    for uid in member_ids:
                        if uid != user_id:
                            await ws_manager.send_to_user(uid, typing_payload)
            elif event_type == "mark_read":
                last_message_id = data.get("last_message_id")
                r_db = SessionLocal()
                try:
                    read_id, other_ids = mark_conversation_read(
                        conversation_id, user_id, last_message_id, r_db
                    )
                finally:
                    r_db.close()

                await ws_manager.send_to_user(
                    user_id,
                    {
                        "type": "unread_update",
                        "conversation_id": conversation_id,
                        "unread_count": 0,
                    },
                )
                read_event = {
                    "type": "messages_read",
                    "conversation_id": conversation_id,
                    "reader_id": user_id,
                    "last_read_message_id": read_id,
                }
                await ws_manager.broadcast_to_conversation(
                    conversation_id, read_event, exclude_user_id=user_id
                )
                for uid in other_ids:
                    await ws_manager.send_to_user(uid, read_event)
            elif event_type == "send_message":
                content = str(data.get("content", ""))
                client_msg_id = data.get("client_msg_id")

                msg_db = SessionLocal()
                try:
                    msg = send_message(conversation_id, user_id, content, msg_db)
                    if msg is None or msg in ("EMPTY", "BLOCKED"):
                        detail = (
                            "You cannot send messages to this user"
                            if msg == "BLOCKED"
                            else "Unable to send message"
                        )
                        await websocket.send_json(
                            {
                                "type": "error",
                                "detail": detail,
                                "client_msg_id": client_msg_id,
                            }
                        )
                        continue
                    serialized = serialize_message(msg)
                    member_ids = get_conversation_member_ids(
                        conversation_id, msg_db
                    )
                    unread_by_user = {
                        uid: get_unread_count(conversation_id, uid, msg_db)
                        for uid in member_ids
                    }
                finally:
                    msg_db.close()

                event_payload = {
                    "type": "new_message",
                    "message": serialized,
                    "client_msg_id": client_msg_id,
                    "sender_name": user_full_name,
                    "sender_avatar_url": user_avatar_url,
                }
                await ws_manager.broadcast_to_conversation(
                    conversation_id, event_payload
                )
                for uid in member_ids:
                    await ws_manager.send_to_user(
                        uid,
                        {
                            **event_payload,
                            "unread_count": unread_by_user.get(uid, 0),
                        },
                    )
    except WebSocketDisconnect:
        went_offline = ws_manager.disconnect(conversation_id, user_id, websocket)
        if went_offline:
            update_user_last_seen(user_id)
            await broadcast_presence_change(user_id)
    except Exception:
        went_offline = ws_manager.disconnect(conversation_id, user_id, websocket)
        if went_offline:
            update_user_last_seen(user_id)
            await broadcast_presence_change(user_id)
