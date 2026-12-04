import json
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query, WebSocket, WebSocketDisconnect, status
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.core.dependencies import get_current_user
from app.database import SessionLocal, get_db
from app.integration.location import get_place_name
from app.models.chat_message import ChatMessage
from app.models.direct_conversation import DirectConversation
from app.models.direct_message import DirectMessage
from app.models.group import Group
from app.models.group_member import GroupMember
from app.models.live_location import LiveLocation
from app.models.sidequest import SideQuest
from app.models.user import User
from app.routers.chat import get_authenticated_user, manager as group_chat_manager
from app.routers.private_chat import private_manager
from app.schemas.live_location import (
    LiveLocationResponse,
    LiveLocationShareRequest,
    LiveLocationStopRequest,
    ReverseGeocodeResponse,
)

router = APIRouter(tags=["Live Location"])


class LocationConnectionManager:
    """Tracks WebSocket subscribers listening to live location streams."""

    def __init__(self):
        self.active_connections: dict[tuple[str, int], list[tuple[int, WebSocket]]] = {}

    async def connect(self, target_type: str, target_id: int, user_id: int, websocket: WebSocket):
        await websocket.accept()
        key = (target_type, target_id)
        self.active_connections.setdefault(key, []).append((user_id, websocket))

    def disconnect(self, target_type: str, target_id: int, websocket: WebSocket):
        key = (target_type, target_id)
        connections = self.active_connections.get(key, [])
        remaining = [
            (uid, conn) for uid, conn in connections if conn is not websocket
        ]
        if remaining:
            self.active_connections[key] = remaining
        else:
            self.active_connections.pop(key, None)

    async def broadcast(self, target_type: str, target_id: int, payload: str):
        key = (target_type, target_id)
        connections = self.active_connections.get(key, []).copy()
        for _uid, conn in connections:
            try:
                await conn.send_text(payload)
            except Exception:
                self.disconnect(target_type, target_id, conn)


location_manager = LocationConnectionManager()


def _ensure_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _serialize_location(loc: LiveLocation, username: str) -> dict:
    return {
        "id": loc.id,
        "user_id": loc.user_id,
        "username": username,
        "sidequest_id": loc.sidequest_id,
        "target_type": loc.target_type,
        "target_id": loc.target_id,
        "latitude": loc.latitude,
        "longitude": loc.longitude,
        "place_name": loc.place_name,
        "is_active": loc.is_active,
        "expires_at": _ensure_utc(loc.expires_at).isoformat(),
        "updated_at": _ensure_utc(loc.updated_at).isoformat(),
    }


def _verify_group_membership(db: Session, group_id: int, user_id: int) -> None:
    group = db.get(Group, group_id)
    if group is None:
        raise HTTPException(status_code=404, detail="Group not found")

    membership = (
        db.query(GroupMember)
        .filter(
            GroupMember.group_id == group_id,
            GroupMember.user_id == user_id,
        )
        .first()
    )
    if membership is None:
        raise HTTPException(status_code=403, detail="You are not a member of this group")


def _verify_conversation_participant(
    db: Session, conversation_id: int, user_id: int
) -> DirectConversation:
    conversation = db.get(DirectConversation, conversation_id)
    if conversation is None:
        raise HTTPException(status_code=404, detail="Private conversation not found")

    if user_id not in (conversation.user1_id, conversation.user2_id):
        raise HTTPException(
            status_code=403,
            detail="You are not a participant in this conversation",
        )
    return conversation


def _get_or_create_conversation(
    db: Session, current_user_id: int, recipient_user_id: int
) -> DirectConversation:
    if recipient_user_id == current_user_id:
        raise HTTPException(status_code=400, detail="You cannot share location with yourself")

    recipient = db.get(User, recipient_user_id)
    if recipient is None or not recipient.is_active:
        raise HTTPException(status_code=404, detail="Recipient user not found or inactive")

    user1_id, user2_id = sorted((current_user_id, recipient_user_id))
    conversation = (
        db.query(DirectConversation)
        .filter(
            DirectConversation.user1_id == user1_id,
            DirectConversation.user2_id == user2_id,
        )
        .first()
    )
    if conversation is not None:
        return conversation

    conversation = DirectConversation(user1_id=user1_id, user2_id=user2_id)
    db.add(conversation)
    try:
        db.commit()
        db.refresh(conversation)
    except IntegrityError:
        db.rollback()
        conversation = (
            db.query(DirectConversation)
            .filter(
                DirectConversation.user1_id == user1_id,
                DirectConversation.user2_id == user2_id,
            )
            .first()
        )
        if conversation is None:
            raise HTTPException(status_code=500, detail="Could not open conversation")
    return conversation


def _resolve_target(
    db: Session,
    current_user_id: int,
    sidequest_id: int | None,
    group_id: int | None,
    conversation_id: int | None,
    recipient_user_id: int | None,
) -> tuple[str, int, SideQuest | None]:
    sidequest = None
    if sidequest_id is not None:
        sidequest = db.get(SideQuest, sidequest_id)
        if sidequest is None:
            raise HTTPException(status_code=404, detail="SideQuest not found")
        _verify_group_membership(db, sidequest.group_id, current_user_id)

    if group_id is not None:
        _verify_group_membership(db, group_id, current_user_id)
        if sidequest is not None and sidequest.group_id != group_id:
            raise HTTPException(
                status_code=400,
                detail="The SideQuest does not belong to the selected group",
            )
        return "GROUP", group_id, sidequest

    if conversation_id is not None:
        _verify_conversation_participant(db, conversation_id, current_user_id)
        return "DIRECT", conversation_id, sidequest

    if recipient_user_id is not None:
        conv = _get_or_create_conversation(db, current_user_id, recipient_user_id)
        return "DIRECT", conv.id, sidequest

    if sidequest is not None:
        return "GROUP", sidequest.group_id, sidequest

    raise HTTPException(status_code=400, detail="Could not resolve sharing target")


async def _broadcast_location_event(target_type: str, target_id: int, event: dict) -> None:
    payload = json.dumps(event)
    await location_manager.broadcast(target_type, target_id, payload)
    if target_type == "GROUP":
        await group_chat_manager.broadcast(target_id, payload)
    elif target_type == "DIRECT":
        await private_manager.broadcast(target_id, payload)


def _upsert_live_location(
    db: Session,
    user: User,
    target_type: str,
    target_id: int,
    sidequest_id: int | None,
    latitude: float,
    longitude: float,
    duration_minutes: int,
) -> tuple[LiveLocation, dict | None]:
    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(minutes=duration_minutes)

    record = (
        db.query(LiveLocation)
        .filter(
            LiveLocation.user_id == user.id,
            LiveLocation.target_type == target_type,
            LiveLocation.target_id == target_id,
        )
        .first()
    )

    was_active = (
        record is not None
        and record.is_active
        and _ensure_utc(record.expires_at) > now
    )

    if record is None:
        # Resolve a readable label once when a sharing session is created.
        # Subsequent GPS pings update coordinates without blocking on Nominatim.
        geo = get_place_name(latitude, longitude)
        place_name = geo["place_name"]
        record = LiveLocation(
            user_id=user.id,
            sidequest_id=sidequest_id,
            target_type=target_type,
            target_id=target_id,
            latitude=latitude,
            longitude=longitude,
            place_name=place_name,
            is_active=True,
            expires_at=expires_at,
            updated_at=now,
        )
        db.add(record)
    else:
        # Refresh the place label only when a new/expired sharing session starts.
        # Active-session GPS pings do not make blocking reverse-geocoding calls.
        if was_active:
            place_name = record.place_name
        else:
            place_name = get_place_name(latitude, longitude)["place_name"]
        record.sidequest_id = sidequest_id
        record.latitude = latitude
        record.longitude = longitude
        record.place_name = place_name
        record.is_active = True
        record.expires_at = expires_at
        record.updated_at = now

    chat_notice: dict | None = None
    if not was_active:
        notice_text = f"Started sharing live location: {place_name}"
        if target_type == "GROUP":
            msg = ChatMessage(
                group_id=target_id,
                sender_id=user.id,
                message=notice_text,
            )
            db.add(msg)
            db.flush()
            chat_notice = {
                "id": msg.id,
                "group_id": msg.group_id,
                "sender_id": msg.sender_id,
                "message": msg.message,
                "created_at": _ensure_utc(msg.created_at).isoformat() if msg.created_at else now.isoformat(),
            }
        elif target_type == "DIRECT":
            msg = DirectMessage(
                conversation_id=target_id,
                sender_id=user.id,
                message=notice_text,
            )
            db.add(msg)
            db.flush()
            chat_notice = {
                "id": msg.id,
                "conversation_id": msg.conversation_id,
                "sender_id": msg.sender_id,
                "message": msg.message,
                "created_at": _ensure_utc(msg.created_at).isoformat() if msg.created_at else now.isoformat(),
            }

    db.commit()
    db.refresh(record)
    return record, chat_notice


@router.get("/locations/place-name", response_model=ReverseGeocodeResponse)
def preview_place_name(
    latitude: float = Query(ge=-90, le=90),
    longitude: float = Query(ge=-180, le=180),
):
    """Get a readable place name from latitude and longitude."""
    geo = get_place_name(latitude, longitude)
    return {
        "latitude": latitude,
        "longitude": longitude,
        "place_name": geo["place_name"],
        "city": geo["city"],
        "country": geo["country"],
    }


@router.post(
    "/locations/share",
    response_model=LiveLocationResponse,
    status_code=status.HTTP_200_OK,
)
async def share_or_update_live_location(
    data: LiveLocationShareRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    target_type, target_id, _ = _resolve_target(
        db=db,
        current_user_id=current_user.id,
        sidequest_id=data.sidequest_id,
        group_id=data.group_id,
        conversation_id=data.conversation_id,
        recipient_user_id=data.recipient_user_id,
    )

    try:
        record, chat_notice = _upsert_live_location(
            db=db,
            user=current_user,
            target_type=target_type,
            target_id=target_id,
            sidequest_id=data.sidequest_id,
            latitude=data.latitude,
            longitude=data.longitude,
            duration_minutes=data.duration_minutes,
        )
    except Exception:
        db.rollback()
        raise HTTPException(status_code=500, detail="Could not save live location")

    if chat_notice is not None:
        if target_type == "GROUP":
            await group_chat_manager.broadcast(target_id, json.dumps(chat_notice))
        else:
            await private_manager.broadcast(target_id, json.dumps(chat_notice))

    serialized = _serialize_location(record, current_user.username)
    await _broadcast_location_event(
        target_type,
        target_id,
        {"type": "live_location_updated", **serialized},
    )
    return serialized


@router.post("/locations/stop")
async def stop_live_location(
    data: LiveLocationStopRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    target_type, target_id, _ = _resolve_target(
        db=db,
        current_user_id=current_user.id,
        sidequest_id=data.sidequest_id,
        group_id=data.group_id,
        conversation_id=data.conversation_id,
        recipient_user_id=data.recipient_user_id,
    )

    record = (
        db.query(LiveLocation)
        .filter(
            LiveLocation.user_id == current_user.id,
            LiveLocation.target_type == target_type,
            LiveLocation.target_id == target_id,
        )
        .first()
    )

    if record is None or not record.is_active:
        return {"message": "Live location sharing is already off"}

    record.is_active = False
    record.updated_at = datetime.now(timezone.utc)
    db.commit()

    await _broadcast_location_event(
        target_type,
        target_id,
        {
            "type": "live_location_stopped",
            "user_id": current_user.id,
            "username": current_user.username,
            "target_type": target_type,
            "target_id": target_id,
        },
    )
    return {"message": "Live location sharing stopped"}


def _get_active_locations(
    db: Session, target_type: str, target_id: int
) -> list[dict]:
    now = datetime.now(timezone.utc)
    rows = (
        db.query(LiveLocation, User.username)
        .join(User, User.id == LiveLocation.user_id)
        .filter(
            LiveLocation.target_type == target_type,
            LiveLocation.target_id == target_id,
            LiveLocation.is_active.is_(True),
        )
        .all()
    )
    return [
        _serialize_location(loc, username)
        for loc, username in rows
        if _ensure_utc(loc.expires_at) > now
    ]


@router.get("/locations/groups/{group_id}", response_model=list[LiveLocationResponse])
def get_group_live_locations(
    group_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _verify_group_membership(db, group_id, current_user.id)
    return _get_active_locations(db, "GROUP", group_id)


@router.get("/locations/direct/{conversation_id}", response_model=list[LiveLocationResponse])
def get_direct_live_locations(
    conversation_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _verify_conversation_participant(db, conversation_id, current_user.id)
    return _get_active_locations(db, "DIRECT", conversation_id)


@router.get("/locations/sidequests/{sidequest_id}", response_model=list[LiveLocationResponse])
def get_sidequest_live_locations(
    sidequest_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    sidequest = db.get(SideQuest, sidequest_id)
    if sidequest is None:
        raise HTTPException(status_code=404, detail="SideQuest not found")
    _verify_group_membership(db, sidequest.group_id, current_user.id)

    now = datetime.now(timezone.utc)
    rows = (
        db.query(LiveLocation, User.username)
        .join(User, User.id == LiveLocation.user_id)
        .filter(
            LiveLocation.sidequest_id == sidequest_id,
            LiveLocation.is_active.is_(True),
        )
        .all()
    )
    return [
        _serialize_location(loc, username)
        for loc, username in rows
        if _ensure_utc(loc.expires_at) > now
    ]


@router.websocket("/ws/locations/{target_type}/{target_id}")
async def live_location_websocket(
    websocket: WebSocket,
    target_type: str,
    target_id: int,
    token: str,
):
    normalized_type = target_type.strip().upper()
    if normalized_type not in ("GROUP", "DIRECT"):
        await websocket.close(code=1008, reason="target_type must be GROUP or DIRECT")
        return

    user = get_authenticated_user(token)
    if user is None:
        await websocket.close(code=1008, reason="Invalid authentication")
        return

    db = SessionLocal()
    try:
        try:
            if normalized_type == "GROUP":
                _verify_group_membership(db, target_id, user.id)
            else:
                _verify_conversation_participant(db, target_id, user.id)
        except HTTPException as exc:
            await websocket.close(code=1008, reason=str(exc.detail))
            return
    finally:
        db.close()

    await location_manager.connect(normalized_type, target_id, user.id, websocket)

    try:
        while True:
            raw_text = await websocket.receive_text()
            try:
                payload = json.loads(raw_text)
            except json.JSONDecodeError:
                await websocket.send_json({"error": "Send valid JSON"})
                continue

            if payload.get("action") == "stop":
                db = SessionLocal()
                try:
                    record = (
                        db.query(LiveLocation)
                        .filter(
                            LiveLocation.user_id == user.id,
                            LiveLocation.target_type == normalized_type,
                            LiveLocation.target_id == target_id,
                        )
                        .first()
                    )
                    if record and record.is_active:
                        record.is_active = False
                        record.updated_at = datetime.now(timezone.utc)
                        db.commit()
                finally:
                    db.close()

                await _broadcast_location_event(
                    normalized_type,
                    target_id,
                    {
                        "type": "live_location_stopped",
                        "user_id": user.id,
                        "username": user.username,
                        "target_type": normalized_type,
                        "target_id": target_id,
                    },
                )
                continue

            lat = payload.get("latitude")
            lon = payload.get("longitude")
            if not isinstance(lat, (int, float)) or not isinstance(lon, (int, float)):
                await websocket.send_json({"error": "latitude and longitude must be numbers"})
                continue
            if not (-90 <= lat <= 90) or not (-180 <= lon <= 180):
                await websocket.send_json({"error": "Coordinates out of valid range"})
                continue

            sidequest_id = payload.get("sidequest_id")
            if sidequest_id is not None:
                if normalized_type != "GROUP" or not isinstance(sidequest_id, int):
                    await websocket.send_json({"error": "Invalid SideQuest sharing target"})
                    continue
                db_sidequest = None
                check_db = SessionLocal()
                try:
                    db_sidequest = check_db.get(SideQuest, sidequest_id)
                    if db_sidequest is None or db_sidequest.group_id != target_id:
                        await websocket.send_json({"error": "SideQuest does not belong to this group"})
                        continue
                finally:
                    check_db.close()
            duration_minutes = payload.get("duration_minutes", 60)
            if not isinstance(duration_minutes, int) or not (5 <= duration_minutes <= 480):
                duration_minutes = 60

            db = SessionLocal()
            try:
                record, chat_notice = _upsert_live_location(
                    db=db,
                    user=user,
                    target_type=normalized_type,
                    target_id=target_id,
                    sidequest_id=sidequest_id,
                    latitude=float(lat),
                    longitude=float(lon),
                    duration_minutes=duration_minutes,
                )
                serialized = _serialize_location(record, user.username)
            except Exception:
                db.rollback()
                await websocket.send_json({"error": "Could not save live location"})
                continue
            finally:
                db.close()

            if chat_notice is not None:
                if normalized_type == "GROUP":
                    await group_chat_manager.broadcast(target_id, json.dumps(chat_notice))
                else:
                    await private_manager.broadcast(target_id, json.dumps(chat_notice))

            await _broadcast_location_event(
                normalized_type,
                target_id,
                {"type": "live_location_updated", **serialized},
            )

    except WebSocketDisconnect:
        location_manager.disconnect(normalized_type, target_id, websocket)