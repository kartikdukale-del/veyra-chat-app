from sqlalchemy import Column, DateTime, Integer, String, func
from ..core.database import Base


class OtpRateLimitModel(Base):
    __tablename__ = "otp_rate_limits"

    id = Column(Integer, primary_key=True, index=True)
    email = Column(String(255), index=True, nullable=False)
    purpose = Column(String(32), nullable=False)
    ip_address = Column(String(64), index=True, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), index=True, nullable=False
    )
