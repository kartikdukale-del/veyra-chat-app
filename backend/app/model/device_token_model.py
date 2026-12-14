from sqlalchemy import Column, DateTime, ForeignKey, Integer, String, UniqueConstraint, func
from ..core.database import Base


class DeviceTokenModel(Base):
    __tablename__ = "device_tokens"
    __table_args__ = (
        UniqueConstraint("user_id", "token", name="uq_user_device_token"),
    )

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False
    )
    token = Column(String(512), nullable=False)
    platform = Column(String(32), nullable=False, default="android")
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now(), nullable=False
    )
