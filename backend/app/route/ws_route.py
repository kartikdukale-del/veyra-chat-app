import asyncio
from fastapi import APIRouter, Query, WebSocket, WebSocketDisconnect
from starlette.concurrency import run_in_threadpool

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

WS_RECV_IDLE_TIMEOUT = 90.0


def _extract_ws_token(websocket: WebSocket, query_token: str | None) -> str | None:
    if query_token:
        return query_token
    auth_header = websocket.headers.get("authorization")
    if auth_header and auth_header.lower().startswith("bearer "):
        return auth_header.split(" ", 1)[1].strip()
    return None


def _authenticate_ws_sync(
    auth_token: str, required_conversation_id: int | None = None
) -> tuple[int, str, str | None, int | None]:
    """Validate token and optional room membership in threadpool; return (uid, name, avatar, close_code)."""
    db = SessionLocal()
    try:
        user = decode_access_token(auth_token, db)
        if user is None or not user.is_verified:
            return 0, "", None, 4001
        if required_conversation_id is not None and not is_conversation_member(
            required_conversation_id, user.id, db
        ):
            return 0, "", None, 4003
        return user.id, user.full_name, user.avatar_url, None
    finally:
        db.close()


def _typing_members_sync(conversation_id: int, user_id: int) -> list[int] | None:
    db = SessionLocal()
    try:
        if not is_conversation_member(conversation_id, user_id, db):
            return None
        if _is_conversation_blocked(conversation_id, user_id, db):
            return None
        return get_conversation_member_ids(conversation_id, db)
    finally:
        db.close()


def _mark_read_sync(
    conversation_id: int, user_id: int, last_message_id: int | None
) -> tuple[bool, int | None, list[int]]:
    db = SessionLocal()
    try:
        if not is_conversation_member(conversation_id, user_id, db):
            return False, None, []
        read_id, other_ids = mark_conversation_read(
            conversation_id, user_id, last_message_id, db
        )
        return True, read_id, other_ids
    finally:
        db.close()


def _send_message_sync(
    conversation_id: int, user_id: int, content: str
) -> tuple[dict | None, str | None, list[int], dict[int, int]]:
    db = SessionLocal()
    try:
        msg = send_message(conversation_id, user_id, content, db)
        if msg is None or isinstance(msg, str):
            return None, msg, [], {}
        serialized = serialize_message(msg)
        member_ids = get_conversation_member_ids(conversation_id, db)
        unread_by_user = {
            uid: (
                0
                if uid == user_id
                else get_unread_count(conversation_id, uid, db)
            )
            for uid in member_ids
        }
        return serialized, None, member_ids, unread_by_user
    finally:
        db.close()


async def _handle_ws_event(
    websocket: WebSocket,
    data: dict,
    user_id: int,
    user_full_name: str,
    user_avatar_url: str | None,
    bound_conversation_id: int | None = None,
) -> None:
    event_type = data.get("type")

    if event_type == "ping":
        await websocket.send_json({"type": "pong"})
        return

    raw_conv_id = (
        bound_conversation_id
        if bound_conversation_id is not None
        else data.get("conversation_id")
    )
    try:
        conversation_id = int(raw_conv_id) if raw_conv_id is not None else None
    except (TypeError, ValueError):
        conversation_id = None

    if conversation_id is None:
        return

    if event_type in ("typing_start", "typing_stop"):
        is_typing = event_type == "typing_start"
        member_ids = await run_in_threadpool(
            _typing_members_sync, conversation_id, user_id
        )
        if not member_ids:
            return
        typing_payload = {
            "type": "typing",
            "conversation_id": conversation_id,
            "user_id": user_id,
            "is_typing": is_typing,
        }
        await asyncio.gather(
            ws_manager.broadcast_to_conversation(
                conversation_id, typing_payload, exclude_user_id=user_id
            ),
            *(
                ws_manager.send_to_user(uid, typing_payload)
                for uid in member_ids
                if uid != user_id
            ),
            return_exceptions=True,
        )
    elif event_type == "mark_read":
        raw_last_id = data.get("last_message_id")
        try:
            last_message_id = (
                int(raw_last_id) if raw_last_id is not None else None
            )
        except (TypeError, ValueError):
            last_message_id = None

        ok, read_id, other_ids = await run_in_threadpool(
            _mark_read_sync, conversation_id, user_id, last_message_id
        )
        if not ok:
            return

        read_event = {
            "type": "messages_read",
            "conversation_id": conversation_id,
            "reader_id": user_id,
            "last_read_message_id": read_id,
        }
        await asyncio.gather(
            ws_manager.send_to_user(
                user_id,
                {
                    "type": "unread_update",
                    "conversation_id": conversation_id,
                    "unread_count": 0,
                },
            ),
            ws_manager.broadcast_to_conversation(
                conversation_id, read_event, exclude_user_id=user_id
            ),
            *(ws_manager.send_to_user(uid, read_event) for uid in other_ids),
            return_exceptions=True,
        )
    elif event_type == "send_message":
        content = str(data.get("content", ""))
        client_msg_id = data.get("client_msg_id")

        serialized, err, member_ids, unread_by_user = await run_in_threadpool(
            _send_message_sync, conversation_id, user_id, content
        )
        if serialized is None:
            detail = (
                "You cannot send messages to this user"
                if err == "BLOCKED"
                else "Unable to send message"
            )
            await websocket.send_json(
                {
                    "type": "error",
                    "detail": detail,
                    "conversation_id": conversation_id,
                    "client_msg_id": client_msg_id,
                }
            )
            return

        event_payload = {
            "type": "new_message",
            "message": serialized,
            "client_msg_id": client_msg_id,
            "sender_name": user_full_name,
            "sender_avatar_url": user_avatar_url,
        }
        await asyncio.gather(
            ws_manager.broadcast_to_conversation(
                conversation_id, event_payload
            ),
            *(
                ws_manager.send_to_user(
                    uid,
                    {
                        **event_payload,
                        "unread_count": unread_by_user.get(uid, 0),
                    },
                )
                for uid in member_ids
            ),
            return_exceptions=True,
        )


@router.websocket("/ws/user")
async def user_websocket(
    websocket: WebSocket,
    token: str | None = Query(default=None),
):
    auth_token = _extract_ws_token(websocket, token)
    if not auth_token:
        await websocket.close(code=4001, reason="Missing authentication token")
        return

    user_id, user_full_name, user_avatar_url, close_code = (
        await run_in_threadpool(_authenticate_ws_sync, auth_token)
    )
    if close_code is not None:
        await websocket.close(code=close_code, reason="Invalid or expired token")
        return

    became_online = await ws_manager.connect_user(user_id, websocket)
    if became_online:
        await broadcast_presence_change(user_id)

    try:
        while True:
            data = await asyncio.wait_for(
                websocket.receive_json(), timeout=WS_RECV_IDLE_TIMEOUT
            )
            if isinstance(data, dict):
                await _handle_ws_event(
                    websocket,
                    data,
                    user_id,
                    user_full_name,
                    user_avatar_url,
                )
    except (WebSocketDisconnect, asyncio.TimeoutError):
        pass
    except Exception:
        pass
    finally:
        went_offline = ws_manager.disconnect_user(user_id, websocket)
        if went_offline:
            await run_in_threadpool(update_user_last_seen, user_id)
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

    user_id, user_full_name, user_avatar_url, close_code = (
        await run_in_threadpool(
            _authenticate_ws_sync, auth_token, conversation_id
        )
    )
    if close_code == 4001:
        await websocket.close(code=4001, reason="Invalid or expired token")
        return
    if close_code == 4003:
        await websocket.close(
            code=4003, reason="Not a member of this conversation"
        )
        return

    was_online = ws_manager.is_user_online(user_id)
    await ws_manager.connect(conversation_id, user_id, websocket)
    if not was_online:
        await broadcast_presence_change(user_id)

    try:
        while True:
            data = await asyncio.wait_for(
                websocket.receive_json(), timeout=WS_RECV_IDLE_TIMEOUT
            )
            if isinstance(data, dict):
                await _handle_ws_event(
                    websocket,
                    data,
                    user_id,
                    user_full_name,
                    user_avatar_url,
                    bound_conversation_id=conversation_id,
                )
    except (WebSocketDisconnect, asyncio.TimeoutError):
        pass
    except Exception:
        pass
    finally:
        went_offline = ws_manager.disconnect(conversation_id, user_id, websocket)
        if went_offline:
            await run_in_threadpool(update_user_last_seen, user_id)
            await broadcast_presence_change(user_id)
