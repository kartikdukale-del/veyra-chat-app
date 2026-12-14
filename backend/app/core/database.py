import os
from dotenv import load_dotenv
from sqlalchemy import create_engine, text
from sqlalchemy.orm import sessionmaker, declarative_base

load_dotenv()

DATABASE_URL = os.getenv("DATABASE_URL")
if not DATABASE_URL:
    raise RuntimeError("DATABASE_URL environment variable is not set")

# Render / Supabase PostgreSQL URLs may use postgres:// or postgresql://
if DATABASE_URL.startswith("postgres://"):
    DATABASE_URL = DATABASE_URL.replace("postgres://", "postgresql+psycopg://", 1)
elif DATABASE_URL.startswith("postgresql://") and "+psycopg" not in DATABASE_URL:
    DATABASE_URL = DATABASE_URL.replace("postgresql://", "postgresql+psycopg://", 1)

engine = create_engine(
    DATABASE_URL,
    pool_pre_ping=True,
    pool_recycle=300,
)
SessionLocal = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine,
)
Base = declarative_base()


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def run_safe_migrations():
    """Apply non-destructive schema additions and indexes if missing."""
    statements = [
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS about VARCHAR(255) DEFAULT 'Available'",
        # Preserve existing legacy accounts as verified while enforcing FALSE default for new rows
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS is_verified BOOLEAN NOT NULL DEFAULT TRUE",
        "ALTER TABLE users ALTER COLUMN is_verified SET DEFAULT FALSE",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ",
        "CREATE INDEX IF NOT EXISTS idx_messages_conversation_id ON messages (conversation_id)",
        "CREATE INDEX IF NOT EXISTS idx_conv_members_user_id ON conversations_members (user_id)",
        "CREATE INDEX IF NOT EXISTS idx_conv_members_conv_id ON conversations_members (conversation_id)",
        "CREATE INDEX IF NOT EXISTS idx_email_otps_email_purpose ON email_otps (email, purpose)",
        "CREATE INDEX IF NOT EXISTS idx_otp_rate_email_purpose_created ON otp_rate_limits (email, purpose, created_at)",
        "CREATE INDEX IF NOT EXISTS idx_otp_rate_ip_created ON otp_rate_limits (ip_address, created_at)",
    ]
    with engine.begin() as conn:
        for stmt in statements:
            conn.execute(text(stmt))
