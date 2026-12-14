import os
from fastapi import Request
from slowapi import Limiter
from slowapi.util import get_remote_address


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
            try:
                proxy_count = max(1, int(os.getenv("TRUSTED_PROXY_COUNT", "1")))
            except ValueError:
                proxy_count = 1
            return ips[-proxy_count] if len(ips) >= proxy_count else ips[0]

    real_ip = request.headers.get("x-real-ip")
    if real_ip and real_ip.strip():
        return real_ip.strip()

    if getattr(request, "client", None) and getattr(request, "client", None) and getattr(request.client, "host", None):
        return request.client.host

    return get_remote_address(request) or "127.0.0.1"


_redis_url = os.getenv("REDIS_URL", "").strip()
_storage_uri = (
    _redis_url
    if _redis_url.startswith(("redis://", "rediss://")) and "your-redis" not in _redis_url
    else None
)

limiter = Limiter(
    key_func=get_client_ip,
    default_limits=["120/minute"],
    storage_uri=_storage_uri,
    in_memory_fallback_enabled=True,
    swallow_errors=True,
)
