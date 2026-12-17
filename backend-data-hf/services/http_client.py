import asyncio
from contextlib import asynccontextmanager
from typing import AsyncIterator, Optional

import httpx

_DEFAULT_LIMITS = httpx.Limits(max_connections=100, max_keepalive_connections=20)

_shared_client: Optional[httpx.AsyncClient] = None
_shared_loop: Optional[asyncio.AbstractEventLoop] = None


async def init_shared_http_client() -> httpx.AsyncClient:
    """Initializes the process-wide pooled httpx.AsyncClient for the active event loop."""
    global _shared_client, _shared_loop
    loop = asyncio.get_running_loop()
    if _shared_client is not None and not _shared_client.is_closed and _shared_loop is loop:
        return _shared_client
    if _shared_client is not None and not _shared_client.is_closed:
        try:
            await _shared_client.aclose()
        except Exception:
            pass
    _shared_client = httpx.AsyncClient(limits=_DEFAULT_LIMITS, timeout=10.0)
    _shared_loop = loop
    return _shared_client


async def close_shared_http_client() -> None:
    """Closes the shared httpx.AsyncClient on application shutdown."""
    global _shared_client, _shared_loop
    client = _shared_client
    _shared_client = None
    _shared_loop = None
    if client is not None and not client.is_closed:
        await client.aclose()


@asynccontextmanager
async def get_shared_http_client() -> AsyncIterator[httpx.AsyncClient]:
    """
    Yields the lifespan-managed httpx.AsyncClient when running on its bound loop,
    or falls back to a short-lived AsyncClient in isolated unit tests.
    """
    try:
        running_loop = asyncio.get_running_loop()
    except RuntimeError:
        running_loop = None

    if (
        _shared_client is not None
        and not _shared_client.is_closed
        and running_loop is not None
        and _shared_loop is running_loop
    ):
        yield _shared_client
        return

    async with httpx.AsyncClient(limits=_DEFAULT_LIMITS, timeout=10.0) as fallback_client:
        yield fallback_client
