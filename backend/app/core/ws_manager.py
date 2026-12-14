from collections import defaultdict
from fastapi import WebSocket


class ConnectionManager:
    """Manages active WebSocket connections for conversation rooms and global user presence."""

    def __init__(self) -> None:
        self._rooms: dict[int, dict[int, set[WebSocket]]] = defaultdict(
            lambda: defaultdict(set)
        )
        self._user_sockets: dict[int, set[WebSocket]] = defaultdict(set)

    # ---- Room Connections (/ws/conversations/{id}) ----
    async def connect(
        self, conversation_id: int, user_id: int, websocket: WebSocket
    ) -> None:
        await websocket.accept()
        self._rooms[conversation_id][user_id].add(websocket)

    def disconnect(
        self, conversation_id: int, user_id: int, websocket: WebSocket
    ) -> bool:
        users_map = self._rooms.get(conversation_id)
        if users_map:
            sockets = users_map.get(user_id)
            if sockets:
                sockets.discard(websocket)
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

        dead_sockets: list[tuple[int, WebSocket]] = []
        for uid, sockets in list(users_map.items()):
            if exclude_user_id is not None and uid == exclude_user_id:
                continue
            for ws in list(sockets):
                try:
                    await ws.send_json(payload)
                except Exception:
                    dead_sockets.append((uid, ws))

        for uid, ws in dead_sockets:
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
        if self._user_sockets.get(user_id):
            return True
        for users_map in self._rooms.values():
            if users_map.get(user_id):
                return True
        return False

    def get_connected_user_ids(self) -> list[int]:
        ids = set(self._user_sockets.keys())
        for users_map in self._rooms.values():
            ids.update(users_map.keys())
        return list(ids)

    async def send_to_user(self, user_id: int, payload: dict) -> None:
        sockets = self._user_sockets.get(user_id)
        if not sockets:
            return
        dead: list[WebSocket] = []
        for ws in list(sockets):
            try:
                await ws.send_json(payload)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self.disconnect_user(user_id, ws)


ws_manager = ConnectionManager()
