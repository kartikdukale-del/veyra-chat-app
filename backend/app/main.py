from pathlib import Path
from fastapi import Depends, FastAPI, HTTPException, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from sqlalchemy import text
from sqlalchemy.orm import Session
from app.core.database import Base, engine, get_db, run_safe_migrations
from app.model import (  # noqa: F401
    UserModel,
    CoversationModel,
    ConversationMemberModel,
    MessageModel,
    EmailOtpModel,
    OtpRateLimitModel,
    MessageDeletionModel,
    BlockedUserModel,
    UserPrivacySettingsModel,
    DeviceTokenModel,
)
from app.route.user_route import router as user_router
from app.route.conversation_route import router as conversation_router
from app.route.message_route import router as message_router
from app.route.ws_route import router as ws_router

app = FastAPI(
    title="Veyra App",
    version="1.0.0",
)

app.include_router(user_router)
app.include_router(conversation_router)
app.include_router(message_router)
app.include_router(ws_router)

Base.metadata.create_all(bind=engine)
run_safe_migrations()

uploads_dir = Path(__file__).resolve().parents[1] / "uploads"
(uploads_dir / "avatars").mkdir(parents=True, exist_ok=True)
app.mount("/uploads", StaticFiles(directory=str(uploads_dir)), name="uploads")

app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"https?://(localhost|127\.0\.0\.1)(:\d+)?",
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.get("/")
def home():
    return {"message": "Veyra app running"}


@app.get("/health")
def health(db: Session = Depends(get_db)):
    try:
        db.execute(text("SELECT 1"))
        return {"status": "ok"}
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Database unavailable",
        ) from exc
