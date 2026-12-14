from sqlalchemy import Column, DateTime, ForeignKey, Integer, UniqueConstraint, func
from ..core.database import Base


class MessageDeletionModel(Base):
    __tablename__ = "message_deletions"
    __table_args__ = (
        UniqueConstraint(
            "message_id", "user_id", name="uq_message_deletion_user"
        ),
    )

    id = Column(Integer, primary_key=True, index=True)
    message_id = Column(
        Integer, ForeignKey("messages.id", ondelete="CASCADE"), index=True, nullable=False
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False
    )
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
