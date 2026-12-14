from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Integer, String, func, text
from ..core.database import Base


class UserPrivacySettingsModel(Base):
    __tablename__ = "user_privacy_settings"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), unique=True, index=True, nullable=False
    )
    last_seen_visibility = Column(
        String(20), nullable=False, server_default="everyone", default="everyone"
    )
    online_visibility = Column(
        String(20), nullable=False, server_default="everyone", default="everyone"
    )
    notifications_enabled = Column(
        Boolean, nullable=False, server_default=text("true"), default=True
    )
    sound_enabled = Column(
        Boolean, nullable=False, server_default=text("true"), default=True
    )
    enter_to_send = Column(
        Boolean, nullable=False, server_default=text("true"), default=True
    )
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now(), nullable=False
    )
