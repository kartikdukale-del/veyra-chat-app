from sqlalchemy import Boolean, Column, Integer, String, DateTime, func, text
from ..core.database import Base


class UserModel(Base):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    full_name = Column(String(100), nullable=False)
    username = Column(String(50), unique=True, index=True, nullable=True)
    email = Column(String(255), unique=True, index=True, nullable=False)
    hashed_password = Column(String(255), nullable=False)
    about = Column(String(255), nullable=True, server_default="Available")
    avatar_url = Column(String(500), nullable=True)
    last_seen = Column(DateTime(timezone=True), nullable=True)
    is_verified = Column(
        Boolean, nullable=False, server_default=text("false"), default=False
    )
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
