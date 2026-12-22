import logging
import os
from pathlib import Path
import urllib.error
import urllib.request
import uuid

from fastapi import HTTPException, UploadFile, status
from starlette.concurrency import run_in_threadpool

logger = logging.getLogger(__name__)

UPLOAD_DIR = Path(__file__).resolve().parents[2] / "uploads" / "avatars"
MAX_AVATAR_BYTES = 5 * 1024 * 1024  # 5 MB
ALLOWED_CONTENT_TYPES = {
    "image/jpeg": ".jpg",
    "image/jpg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
}


def _supabase_config() -> tuple[str, str, str] | None:
    url = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
    key = (
        os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()
        or os.getenv("SUPABASE_KEY", "").strip()
    )
    bucket = os.getenv("SUPABASE_AVATAR_BUCKET", "avatars").strip() or "avatars"
    if url and key:
        return url, key, bucket
    return None


def _ensure_supabase_bucket(url: str, key: str, bucket: str) -> None:
    req = urllib.request.Request(
        f"{url}/storage/v1/bucket",
        data=f'{{"id":"{bucket}","name":"{bucket}","public":true}}'.encode(
            "utf-8"
        ),
        headers={
            "Authorization": f"Bearer {key}",
            "apikey": key,
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10):
            pass
    except urllib.error.HTTPError:
        # Bucket already exists or permission handled during object upload
        pass
    except Exception:
        pass


def _save_avatar_sync(
    object_name: str, content_type: str, data: bytes
) -> str:
    supa = _supabase_config()
    if supa is not None:
        url, key, bucket = supa
        upload_url = f"{url}/storage/v1/object/{bucket}/{object_name}"
        headers = {
            "Authorization": f"Bearer {key}",
            "apikey": key,
            "Content-Type": content_type or "image/jpeg",
            "x-upsert": "true",
        }
        try:
            req = urllib.request.Request(
                upload_url, data=data, headers=headers, method="POST"
            )
            with urllib.request.urlopen(req, timeout=20):
                return f"{url}/storage/v1/object/public/{bucket}/{object_name}"
        except urllib.error.HTTPError as exc:
            if exc.code in (400, 404):
                _ensure_supabase_bucket(url, key, bucket)
                try:
                    req2 = urllib.request.Request(
                        upload_url, data=data, headers=headers, method="POST"
                    )
                    with urllib.request.urlopen(req2, timeout=20):
                        return f"{url}/storage/v1/object/public/{bucket}/{object_name}"
                except Exception:
                    logger.exception("Supabase avatar upload retry failed")
            else:
                logger.exception("Supabase avatar upload failed")
        except Exception:
            logger.exception("Supabase avatar upload error; using local fallback")

    UPLOAD_DIR.mkdir(parents=True, exist_ok=True)
    target_path = UPLOAD_DIR / object_name
    target_path.write_bytes(data)
    return f"/uploads/avatars/{object_name}"


async def save_avatar_file(user_id: int, file: UploadFile) -> str:
    content_type = (file.content_type or "").lower()
    ext = ALLOWED_CONTENT_TYPES.get(content_type)
    if ext is None:
        filename = (file.filename or "").lower()
        for candidate in (".jpg", ".jpeg", ".png", ".webp"):
            if filename.endswith(candidate):
                ext = ".jpg" if candidate == ".jpeg" else candidate
                content_type = (
                    "image/jpeg"
                    if ext == ".jpg"
                    else f"image/{ext.lstrip('.')}"
                )
                break
    if ext is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Unsupported image format. Use JPG, PNG, or WebP.",
        )

    data = await file.read()
    if not data:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Empty image file.",
        )
    if len(data) > MAX_AVATAR_BYTES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Profile photo must be 5 MB or smaller.",
        )

    object_name = f"user_{user_id}_{uuid.uuid4().hex}{ext}"
    return await run_in_threadpool(
        _save_avatar_sync, object_name, content_type, data
    )


def delete_avatar_file(avatar_url: str | None) -> None:
    if not avatar_url:
        return
    if avatar_url.startswith("/uploads/avatars/"):
        filename = Path(avatar_url).name
        local_path = UPLOAD_DIR / filename
        if local_path.exists() and local_path.is_file():
            try:
                local_path.unlink()
            except OSError:
                pass
        return

    supa = _supabase_config()
    if supa is not None:
        url, key, bucket = supa
        prefix = f"{url}/storage/v1/object/public/{bucket}/"
        if avatar_url.startswith(prefix):
            object_name = avatar_url[len(prefix) :]
            req = urllib.request.Request(
                f"{url}/storage/v1/object/{bucket}/{object_name}",
                headers={"Authorization": f"Bearer {key}", "apikey": key},
                method="DELETE",
            )
            try:
                with urllib.request.urlopen(req, timeout=10):
                    pass
            except Exception:
                pass
