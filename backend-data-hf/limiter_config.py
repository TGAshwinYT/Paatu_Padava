import hashlib
import logging
import os
import re
import time
import jwt
from jwt.exceptions import PyJWTError
from fastapi import Request
from slowapi import Limiter, _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from slowapi.util import get_remote_address

from auth_utils import SECRET_KEY, ALGORITHM
from services.stream_security import verify_signed_media_token

logger = logging.getLogger(__name__)
_SESSION_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
_logged_xff_hop_counts: set[int] = set()


def get_client_ip(request: Request) -> str:
    """
    Extracts real client IP from trusted reverse proxy hops (Hugging Face Spaces, Vercel, Nginx).
    Selects the client-facing hop from X-Forwarded-For using TRUSTED_PROXY_COUNT (default 1),
    ignoring untrusted headers like CF-Connecting-IP to prevent header spoofing.
    """
    forwarded = request.headers.get("x-forwarded-for")
    if forwarded:
        ips = [ip.strip() for ip in forwarded.split(",") if ip.strip()]
        if ips:
            hop_count = len(ips)
            if hop_count not in _logged_xff_hop_counts and len(_logged_xff_hop_counts) < 16:
                _logged_xff_hop_counts.add(hop_count)
                logger.info("X-Forwarded-For hops: %d", hop_count)  # TEMP: remove after verifying TRUSTED_PROXY_COUNT
            try:
                proxy_count = max(1, int(os.getenv("TRUSTED_PROXY_COUNT", "1")))
            except ValueError:
                proxy_count = 1
            return ips[-proxy_count] if len(ips) >= proxy_count else ips[0]

    real_ip = request.headers.get("x-real-ip")
    if real_ip and real_ip.strip():
        return real_ip.strip()

    if getattr(request, "client", None) and getattr(request.client, "host", None):
        return request.client.host

    return get_remote_address(request) or "127.0.0.1"


def get_rate_limit_key(request: Request) -> str:
    """
    Returns a PII-free rate-limit bucket key:
    - Verified first-party access JWT -> user:<uid> (or user:<sha256(sub)[:16]>)
    - Verified signed guest token     -> guest:<session_id>
    - Unauthenticated / Supabase JWT  -> ip:<client_ip>
    """
    auth_header = (request.headers.get("authorization") or "").strip()
    if auth_header.lower().startswith("bearer "):
        token = auth_header[7:].strip()
        if token:
            try:
                payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
                if payload.get("type") == "access":
                    uid = payload.get("uid")
                    if uid:
                        return f"user:{uid}"
                    sub = payload.get("sub")
                    if sub:
                        digest = hashlib.sha256(str(sub).encode("utf-8")).hexdigest()[:16]
                        return f"user:{digest}"
            except PyJWTError:
                pass

    raw_sid = (request.headers.get("x-session-id") or "").strip()
    guest_token = (request.headers.get("x-guest-token") or "").strip()
    if raw_sid and guest_token and _SESSION_ID_RE.match(raw_sid):
        if verify_signed_media_token(
            guest_token,
            subject=raw_sid,
            purpose="guest_session",
            session_id=raw_sid,
        ):
            return f"guest:{raw_sid}"

    return f"ip:{get_client_ip(request)}"


def rate_limit_exceeded_handler(request: Request, exc: RateLimitExceeded):
    """Logs route path (without query strings or PII) on 429 and sets Retry-After."""
    logger.warning(
        "Rate limit exceeded (429) on %s: %s",
        request.url.path,
        getattr(exc, "detail", "limit"),
    )
    response = _rate_limit_exceeded_handler(request, exc)
    retry_after = 60
    view_limit = getattr(getattr(request, "state", None), "view_rate_limit", None)
    if view_limit and len(view_limit) >= 2:
        try:
            window_stats = limiter.limiter.get_window_stats(view_limit[0], *view_limit[1])
            reset_in = int(window_stats[0] - time.time()) + 1
            if reset_in > 0:
                retry_after = reset_in
        except Exception:
            pass
    response.headers.setdefault("Retry-After", str(retry_after))
    return response


_redis_url = os.getenv("REDIS_URL", "").strip()
_storage_uri = (
    _redis_url
    if _redis_url.startswith(("redis://", "rediss://")) and "your-redis" not in _redis_url
    else None
)

limiter = Limiter(
    key_func=get_rate_limit_key,
    default_limits=["120/minute"],
    headers_enabled=False,
    storage_uri=_storage_uri,
    in_memory_fallback_enabled=True,
    swallow_errors=True,
)
