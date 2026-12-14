from sqlalchemy import (
    Boolean,
    Column,
    DateTime,
    ForeignKey,
    Integer,
    String,
    func,
    text,
)
from ..core.database import Base


class MessageModel(Base):
    __tablename__ = "messages"

    id = Column(Integer, primary_key=True, index=True)
    conversation_id = Column(
        Integer, ForeignKey("conversations.id"), index=True, nullable=False
    )
    sender_id = Column(Integer, ForeignKey("users.id"), nullable=False)
    content = Column(String(5000), nullable=False)
    is_deleted_for_everyone = Column(
        Boolean, nullable=False, server_default=text("false"), default=False
    )
    deleted_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    updated_at = Column(DateTime(timezone=True), nullable=True)
