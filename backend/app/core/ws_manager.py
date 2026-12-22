import asyncio
from collections import defaultdict
from fastapi import WebSocket

WS_SEND_TIMEOUT_SECONDS = 3.0


class ConnectionManager:
    """Manages active WebSocket connections for conversation rooms and global user presence."""

    def __init__(self) -> None:
        self._rooms: dict[int, dict[int, set[WebSocket]]] = defaultdict(
            lambda: defaultdict(set)
        )
        self._room_socket_counts: dict[int, int] = defaultdict(int)
        self._user_sockets: dict[int, set[WebSocket]] = defaultdict(set)

    async def _send_safe(self, ws: WebSocket, payload: dict) -> bool:
        try:
            await asyncio.wait_for(
                ws.send_json(payload), timeout=WS_SEND_TIMEOUT_SECONDS
            )
            return True
        except Exception:
            return False

    # ---- Room Connections (/ws/conversations/{id}) ----
    async def connect(
        self, conversation_id: int, user_id: int, websocket: WebSocket
    ) -> None:
        await websocket.accept()
        sockets = self._rooms[conversation_id][user_id]
        if websocket not in sockets:
            sockets.add(websocket)
            self._room_socket_counts[user_id] += 1

    def disconnect(
        self, conversation_id: int, user_id: int, websocket: WebSocket
    ) -> bool:
        users_map = self._rooms.get(conversation_id)
        if users_map:
            sockets = users_map.get(user_id)
            if sockets and websocket in sockets:
                sockets.discard(websocket)
                next_count = self._room_socket_counts.get(user_id, 0) - 1
                if next_count > 0:
                    self._room_socket_counts[user_id] = next_count
                else:
                    self._room_socket_counts.pop(user_id, None)
                if not sockets:
                    users_map.pop(user_id, None)
            if not users_map:
                self._rooms.pop(conversation_id, None)
        return not self.is_user_online(user_id)

    async def broadcast_to_conversation(
        self,
        conversation_id: int,
        payload: dict,
        exclude_user_id: int | None = None,
    ) -> None:
        users_map = self._rooms.get(conversation_id)
        if not users_map:
            return

        targets: list[tuple[int, WebSocket]] = [
            (uid, ws)
            for uid, sockets in list(users_map.items())
            if exclude_user_id is None or uid != exclude_user_id
            for ws in list(sockets)
        ]
        if not targets:
            return

        if len(targets) == 1:
            uid, ws = targets[0]
            if not await self._send_safe(ws, payload):
                self.disconnect(conversation_id, uid, ws)
            return

        results = await asyncio.gather(
            *(self._send_safe(ws, payload) for _, ws in targets),
            return_exceptions=True,
        )
        for (uid, ws), ok in zip(targets, results):
            if ok is not True:
                self.disconnect(conversation_id, uid, ws)

    def get_room_user_ids(self, conversation_id: int) -> list[int]:
        users_map = self._rooms.get(conversation_id)
        if not users_map:
            return []
        return list(users_map.keys())

    # ---- Global User Connections (/ws/user) ----
    async def connect_user(self, user_id: int, websocket: WebSocket) -> bool:
        was_online = self.is_user_online(user_id)
        await websocket.accept()
        self._user_sockets[user_id].add(websocket)
        return not was_online

    def disconnect_user(self, user_id: int, websocket: WebSocket) -> bool:
        sockets = self._user_sockets.get(user_id)
        if sockets:
            sockets.discard(websocket)
            if not sockets:
                self._user_sockets.pop(user_id, None)
        return not self.is_user_online(user_id)

    def is_user_online(self, user_id: int) -> bool:
        return bool(self._user_sockets.get(user_id)) or (
            self._room_socket_counts.get(user_id, 0) > 0
        )

    def get_connected_user_ids(self) -> list[int]:
        ids = set(self._user_sockets.keys())
        ids.update(self._room_socket_counts.keys())
        return list(ids)

    async def send_to_user(self, user_id: int, payload: dict) -> None:
        sockets = list(self._user_sockets.get(user_id) or ())
        if not sockets:
            return
        if len(sockets) == 1:
            if not await self._send_safe(sockets[0], payload):
                self.disconnect_user(user_id, sockets[0])
            return

        results = await asyncio.gather(
            *(self._send_safe(ws, payload) for ws in sockets),
            return_exceptions=True,
        )
        for ws, ok in zip(sockets, results):
            if ok is not True:
                self.disconnect_user(user_id, ws)


ws_manager = ConnectionManager()
