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

_engine_kwargs: dict = {
    "pool_pre_ping": True,
    "pool_recycle": 300,
}
if not DATABASE_URL.startswith("sqlite"):
    _engine_kwargs.update(
        {
            "pool_size": int(os.getenv("DB_POOL_SIZE", "5")),
            "max_overflow": int(os.getenv("DB_MAX_OVERFLOW", "10")),
            "pool_timeout": int(os.getenv("DB_POOL_TIMEOUT", "15")),
        }
    )

engine = create_engine(DATABASE_URL, **_engine_kwargs)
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
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS username VARCHAR(50)",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_url VARCHAR(500)",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS last_seen TIMESTAMPTZ",
        "CREATE UNIQUE INDEX IF NOT EXISTS ix_users_username ON users (username) WHERE username IS NOT NULL",
        "ALTER TABLE conversations_members ADD COLUMN IF NOT EXISTS last_read_message_id INTEGER",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS is_deleted_for_everyone BOOLEAN NOT NULL DEFAULT FALSE",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ",
        "CREATE INDEX IF NOT EXISTS idx_messages_conversation_id ON messages (conversation_id)",
        "CREATE INDEX IF NOT EXISTS idx_conv_members_user_id ON conversations_members (user_id)",
        "CREATE INDEX IF NOT EXISTS idx_conv_members_conv_id ON conversations_members (conversation_id)",
        "CREATE INDEX IF NOT EXISTS idx_email_otps_email_purpose ON email_otps (email, purpose)",
        "CREATE INDEX IF NOT EXISTS idx_otp_rate_email_purpose_created ON otp_rate_limits (email, purpose, created_at)",
        "CREATE INDEX IF NOT EXISTS idx_otp_rate_ip_created ON otp_rate_limits (ip_address, created_at)",
        "CREATE INDEX IF NOT EXISTS idx_msg_deletions_msg_user ON message_deletions (message_id, user_id)",
        "CREATE INDEX IF NOT EXISTS idx_blocked_users_pair ON blocked_users (blocker_id, blocked_id)",
    ]
    with engine.begin() as conn:
        for stmt in statements:
            conn.execute(text(stmt))
