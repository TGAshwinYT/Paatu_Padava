import uvicorn
import asyncio
import logging
import os
import re
import socket
from contextlib import asynccontextmanager
from urllib.parse import urlsplit, urlunsplit
from dotenv import load_dotenv
load_dotenv()  # Load env vars before configuring logging/routers

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
for _noisy_logger in ("httpx", "httpx2", "httpcore", "httpcore2", "urllib3", "yt_dlp"):
    logging.getLogger(_noisy_logger).setLevel(logging.WARNING)


class _RedactAccessQueryFilter(logging.Filter):
    """Strips query strings from uvicorn.access log paths so signed URLs/tokens are never logged."""

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.args, tuple) and len(record.args) >= 3 and isinstance(record.args[2], str):
            path = record.args[2]
            q_idx = path.find("?")
            if q_idx != -1:
                args = list(record.args)
                args[2] = path[:q_idx]
                record.args = tuple(args)
        elif isinstance(record.msg, str) and "?" in record.msg:
            record.msg = re.sub(r"\?[^\s\"']+", "", record.msg)
        return True


logging.getLogger("uvicorn.access").addFilter(_RedactAccessQueryFilter())


def _strip_url_query(url_val: str) -> str:
    try:
        parts = urlsplit(url_val)
        return urlunsplit((parts.scheme, parts.netloc, parts.path, "", ""))
    except Exception:
        return url_val.split("?", 1)[0].split("#", 1)[0]


def _sentry_before_send(event: dict, hint: dict) -> dict:
    req = event.get("request")
    if isinstance(req, dict):
        req.pop("query_string", None)
        if isinstance(req.get("url"), str):
            req["url"] = _strip_url_query(req["url"])
        headers = req.get("headers")
        if isinstance(headers, dict):
            for sensitive in ("authorization", "cookie", "set-cookie", "x-api-key", "x-guest-token"):
                for k in list(headers.keys()):
                    if k.lower() == sensitive:
                        headers[k] = "[Filtered]"
    return event


def _sentry_before_breadcrumb(crumb: dict, hint: dict) -> dict:
    data = crumb.get("data")
    if isinstance(data, dict):
        for q_key in ("http.query", "query_string", "http.fragment", "fragment"):
            data.pop(q_key, None)
        for url_key in ("url", "http.url"):
            if isinstance(data.get(url_key), str):
                data[url_key] = _strip_url_query(data[url_key])
    return crumb


def _build_sentry_init_kwargs(dsn: str) -> dict:
    """Builds sentry_sdk.init options for pinned sentry-sdk v2 (and v3 if present)."""
    import sentry_sdk

    opts = {
        "dsn": dsn,
        "max_request_body_size": "never",
        "traces_sample_rate": 0.05,
        "before_send": _sentry_before_send,
        "before_breadcrumb": _sentry_before_breadcrumb,
    }
    if str(getattr(sentry_sdk, "VERSION", "")).startswith("3."):
        opts["data_collection"] = {
            "user_info": False,
            "cookies": {"mode": "off"},
            "url_query_params": {"mode": "off"},
            "http_bodies": [],
            "stack_frame_variables": False,
        }
    else:
        opts["send_default_pii"] = False
        opts["include_local_variables"] = False
    return opts


_sentry_dsn = os.getenv("SENTRY_DSN", "").strip()
if _sentry_dsn:
    try:
        import sentry_sdk

        sentry_sdk.init(**_build_sentry_init_kwargs(_sentry_dsn))
    except ImportError:
        logging.getLogger(__name__).warning("[SENTRY] SENTRY_DSN set but sentry-sdk is not installed.")

from typing import Optional
from fastapi import FastAPI, Depends, HTTPException, Request, Query, Header
from fastapi.responses import JSONResponse
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import text
from redis import asyncio as aioredis
from fastapi_cache import FastAPICache
from fastapi_cache.backends.redis import RedisBackend
from slowapi import Limiter
from slowapi.util import get_remote_address
from slowapi.errors import RateLimitExceeded
from slowapi.middleware import SlowAPIMiddleware
from limiter_config import limiter, get_client_ip, rate_limit_exceeded_handler

from connection import (
    check_redis_connection,
    check_db_connection,
    close_shared_redis,
    engine,
    AsyncSessionLocal,
    get_redis,
    get_db,
)
from auth_utils import get_current_user, get_current_user_optional

logger = logging.getLogger(__name__)
from base import Base
from routers import music, music_discovery, music_catalog, auth, playlists, history, users, utils, app_update
from services.youtube import get_trending_youtube
from services.recommender import personal_recommender
from trie import Trie
from graph import recommendation_graph
import models

# Global Autocomplete Engine
artist_trie = Trie()

# CORS Configuration: Load origins dynamically from env (ALLOWED_ORIGINS / FRONTEND_URL)
from cors_config import get_allowed_origins
allowed_origins = get_allowed_origins()

_CURATED_ARTISTS = [
    "A.R. Rahman", "Anirudh Ravichander", "Yuvan Shankar Raja", "Ilaiyaraaja",
    "Harris Jayaraj", "Sid Sriram", "Santhosh Narayanan", "G.V. Prakash Kumar",
    "Vidyasagar", "D. Imman", "Sean Roldan", "Devi Sri Prasad", "Thaman S",
    "Hiphop Tamizha", "Vijay Antony", "S.P. Balasubrahmanyam", "K.J. Yesudas",
    "Shreya Ghoshal", "Chinmayi Sripaada", "Jonita Gandhi", "Pradeep Kumar",
    "Stephen Zechariah", "Sushin Shyam", "Hesham Abdul Wahab", "Deepak Dev",
    "Pritam", "Arijit Singh", "Badshah", "Diljit Dosanjh", "Armaan Malik",
]


def seed_curated_artist_trie():
    """Seeds curated regional artists into artist_trie synchronously (< 1 ms, zero I/O)."""
    for name in _CURATED_ARTISTS:
        artist_trie.insert(name)


async def populate_artist_trie():
    """Supplements artist autocomplete trie from database listening/liked history."""
    seed_curated_artist_trie()

    try:
        async with AsyncSessionLocal() as session:
            artist_res = await session.execute(
                text(
                    "SELECT artist FROM ("
                    "  SELECT DISTINCT artist FROM listening_history WHERE artist IS NOT NULL LIMIT 500"
                    ") lh "
                    "UNION "
                    "SELECT artist FROM ("
                    "  SELECT DISTINCT artist FROM liked_songs WHERE artist IS NOT NULL LIMIT 500"
                    ") ls"
                )
            )
            for a in artist_res.scalars().all():
                if a and len(a.strip()) > 1:
                    artist_trie.insert(a.strip())
        logger.info("[TRIE] Artist autocomplete trie populated (%d curated + DB entries).", len(_CURATED_ARTISTS))
    except Exception as e:
        logger.warning("[TRIE] Curated artists populated, DB supplement deferred: %s", e)
    finally:
        app.state.trie_ready = True

# Ensure tables are created (Simple approach for development; gate ALTER TABLE with RUN_AUTO_MIGRATIONS)
async def create_tables():
    run_migrations = os.getenv("RUN_AUTO_MIGRATIONS", "true").lower() in ("true", "1", "yes")
    if not run_migrations:
        logger.info("[INIT] Skipping auto-migrations (RUN_AUTO_MIGRATIONS=false).")
        return
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
        try:
            # We must alter hashed_password to drop NOT NULL if it existed
            await conn.execute(text("ALTER TABLE users ALTER COLUMN hashed_password DROP NOT NULL"))
        except Exception as e:
            logger.debug("Migration Note (hashed_password): %s", e)

        try:
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS google_id TEXT UNIQUE"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_url TEXT"))
            await conn.execute(text("ALTER TABLE users DROP COLUMN IF EXISTS is_premium"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS is_verified BOOLEAN DEFAULT FALSE"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS verification_token TEXT"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS favorite_artists TEXT DEFAULT '[]'"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS preferred_languages TEXT DEFAULT '[]'"))
            await conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()"))
            
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS yt_video_id TEXT"))
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS title TEXT"))
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS artist TEXT"))
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS cover_url TEXT"))
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS audio_url TEXT"))
            await conn.execute(text("ALTER TABLE listening_history ADD COLUMN IF NOT EXISTS language TEXT"))
            
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS yt_video_id TEXT"))
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS title TEXT"))
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS artist TEXT"))
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS cover_url TEXT"))
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS audio_url TEXT"))
            await conn.execute(text("ALTER TABLE liked_songs ADD COLUMN IF NOT EXISTS language TEXT"))
            
            await conn.execute(text("""
                CREATE TABLE IF NOT EXISTS search_click_history (
                    id UUID PRIMARY KEY,
                    user_id UUID REFERENCES users(id),
                    yt_video_id TEXT NOT NULL,
                    title TEXT,
                    artist TEXT,
                    cover_url TEXT,
                    audio_url TEXT,
                    language TEXT,
                    clicked_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
                )
            """))
            await conn.execute(text("ALTER TABLE search_click_history ADD COLUMN IF NOT EXISTS language TEXT"))
        except Exception as e:
            logger.debug("Migration Note: %s", e)

async def load_initial_graph_data():
    """
    Background task to populate the recommendation graph without blocking startup.
    """
    logger.info("[INIT] Populating Music Recommendation Graph in background...")
    # Map for connections
    song_ids = []
    total_added = 0
    
    try:
        logger.info("[GRAPH] Loading trending songs from YouTube Charts")
        # Fetch trending data from YouTube
        trending_songs = await get_trending_youtube('ZZ') # 'ZZ' for global
        
        # Step 1: Add Songs as Nodes
        for song in trending_songs:
            recommendation_graph.add_song({
                "id": song["id"],
                "title": song["title"],
                "artist": song["artist"],
                "cover_url": song["coverUrl"],
                "audio_url": "" # Handled JIT in AudioContext
            })
            song_ids.append(song["id"])
            total_added += 1
            
        # Connect every song in this trending batch to each other (Subset Clique)
        # Only connect first 20 to avoid explosion
        limit_ids = song_ids[:20]
        for i in range(len(limit_ids)):
            for j in range(i + 1, len(limit_ids)):
                recommendation_graph.add_connection(limit_ids[i], limit_ids[j])
                
    except Exception as e:
        logger.warning("[GRAPH] Could not pre-load graph data from YouTube: %s", e)

    logger.info("[GRAPH] Pre-loaded %d songs into the recommendation engine.", total_added)

async def recommender_background_worker():
    """
    Background worker that runs an initial build of the PersonalRecommender
    (with fast exponential retry backoff on cold-DB failures) and then
    periodically rebuilds every 20 minutes (1200 seconds) only when data changed.
    """
    await asyncio.sleep(2)  # Give DB connections a moment to settle
    retry_delay = 10
    last_fingerprint = None
    while True:
        try:
            async with AsyncSessionLocal() as session:
                if getattr(app.state, "recommender_ready", False):
                    fp_res = await session.execute(
                        text(
                            "SELECT "
                            "(SELECT COUNT(*) FROM listening_history), "
                            "(SELECT COUNT(*) FROM liked_songs)"
                        )
                    )
                    row = fp_res.first()
                    current_fp = (int(row[0] or 0), int(row[1] or 0)) if row else None
                    if current_fp is not None and current_fp == last_fingerprint:
                        logger.debug("[RECOMMENDER] No new plays/likes; skipping rebuild.")
                        await asyncio.sleep(1200)
                        continue
                logger.info("[RECOMMENDER] Rebuilding personal recommender model in background...")
                await personal_recommender.rebuild(session)
                if getattr(app.state, "recommender_ready", False):
                    last_fingerprint = current_fp
                else:
                    fp_res = await session.execute(
                        text(
                            "SELECT "
                            "(SELECT COUNT(*) FROM listening_history), "
                            "(SELECT COUNT(*) FROM liked_songs)"
                        )
                    )
                    row = fp_res.first()
                    last_fingerprint = (int(row[0] or 0), int(row[1] or 0)) if row else None
            app.state.recommender_ready = True
            retry_delay = 1200
            await asyncio.sleep(1200)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            logger.warning("[RECOMMENDER] Background rebuild error (retrying in %ds): %s", retry_delay, e)
            await asyncio.sleep(retry_delay)
            if not getattr(app.state, "recommender_ready", False):
                retry_delay = min(1200, retry_delay * 3)
            else:
                retry_delay = 1200

@asynccontextmanager
async def lifespan(app: FastAPI):
    from services.http_client import init_shared_http_client, close_shared_http_client

    # Startup logic
    logger.info("[INIT] Starting Paatu Padava Backend Lifespan...")
    app.state.trie_ready = False
    app.state.recommender_ready = False
    await init_shared_http_client()
    seed_curated_artist_trie()
    
    # 0. Diagnostic DNS Check (Derived dynamically from DATABASE_URL / DB_HOST)
    db_raw = os.getenv("DATABASE_URL", "")
    target_host = os.getenv("DB_HOST", "")
    if not target_host and "@" in db_raw:
        try:
            target_host = db_raw.split("@")[1].split(":")[0].split("/")[0]
        except Exception:
            pass
    if not target_host:
        target_host = "aws-1-ap-south-1.pooler.supabase.com"

    try:
        await asyncio.to_thread(socket.gethostbyname, target_host)
        logger.info("[DNS] %s resolved successfully.", target_host)
    except socket.gaierror:
        logger.error("[CRITICAL] DNS Resolution failed for %s.", target_host)

    # 1. Database & Tables
    try:
        await create_tables()
        await check_db_connection()
    except Exception as e:
        err_msg = str(e)
        logger.error("[CRITICAL ERROR] Database initialization failed: %s", err_msg)
        if "tenant" in err_msg.lower() or "not found" in err_msg.lower():
            logger.warning("[SUPABASE NOTICE] Tenant/User Not Found — Supabase project may be PAUSED; running with offline/cold-start fallback.")
        else:
            logger.warning("[TIP] Server continuing startup, but DB-dependent features will fail.")

    await check_redis_connection()
    
    # 2. Redis Cache Initialization (fastapi-cache2)
    cache_redis = None
    redis_url = os.getenv("REDIS_URL", "")
    if redis_url:
        logger.info("[INIT] Testing Redis Cache URL: %s", redis_url.split("@")[-1])
        try:
            cache_redis = aioredis.from_url(redis_url, socket_connect_timeout=2)
            await cache_redis.ping()
            FastAPICache.init(RedisBackend(cache_redis), prefix="paatu-cache")
            logger.info("[SUCCESS] FastAPICache initialized with Redis.")
        except Exception as e:
            if cache_redis is not None:
                try:
                    await cache_redis.aclose()
                except Exception:
                    pass
                cache_redis = None
            logger.warning("[WARNING] Redis connection test failed (%s), falling back to InMemoryBackend.", e)
            from fastapi_cache.backends.inmemory import InMemoryBackend
            FastAPICache.init(InMemoryBackend(), prefix="paatu-cache")
    else:
        from fastapi_cache.backends.inmemory import InMemoryBackend
        FastAPICache.init(InMemoryBackend(), prefix="paatu-cache")
        logger.info("[INIT] FastAPICache initialized with InMemoryBackend (REDIS_URL not configured).")
    
    # 3-5. Track background tasks for clean cancellation on shutdown
    bg_tasks = [
        asyncio.create_task(populate_artist_trie()),
        asyncio.create_task(load_initial_graph_data()),
        asyncio.create_task(recommender_background_worker()),
    ]
    
    yield
    # Shutdown logic
    logger.info("[INIT] Shutting down Paatu Padava Backend...")
    for task in bg_tasks:
        task.cancel()
    await asyncio.gather(*bg_tasks, return_exceptions=True)
    if cache_redis is not None:
        try:
            await cache_redis.aclose()
        except Exception:
            pass
    await close_shared_redis()
    await close_shared_http_client()

_is_prod = os.getenv("ENV", os.getenv("ENVIRONMENT", "")).lower() == "production"
app = FastAPI(
    title="Paatu Padava Backend",
    lifespan=lifespan,
    docs_url=None if _is_prod else "/docs",
    redoc_url=None if _is_prod else "/redoc",
    openapi_url=None if _is_prod else "/openapi.json",
)
app.state.limiter = limiter
app.state.trie_ready = False
app.state.recommender_ready = False
app.add_exception_handler(RateLimitExceeded, rate_limit_exceeded_handler)
app.add_middleware(SlowAPIMiddleware)


@app.middleware("http")
async def add_security_headers(request: Request, call_next):
    response = await call_next(request)
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "DENY")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    if _is_prod:
        response.headers.setdefault("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
    return response

app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["Retry-After", "X-RateLimit-Limit", "X-RateLimit-Remaining", "X-RateLimit-Reset"],
)

app.add_middleware(GZipMiddleware, minimum_size=1000)

app.include_router(music.router)
app.include_router(music_discovery.router)
app.include_router(music_catalog.router)
app.include_router(music_catalog.search_router)
app.include_router(auth.router)
app.include_router(playlists.router)
app.include_router(history.router)
app.include_router(users.router)
app.include_router(utils.router)
app.include_router(app_update.router)

@app.get("/music/spotify/token", include_in_schema=False)
@app.get("/music/spotify-token", include_in_schema=False)
async def music_spotify_token_alias(
    request: Request,
    user=Depends(get_current_user),
    redis_client=Depends(get_redis),
):
    """
    Direct alias endpoint for /music/spotify/token proxying to music_discovery.get_spotify_token.
    """
    return await music_discovery.get_spotify_token(request, user=user, redis_client=redis_client)

@app.get("/music/stream/{song_id}")
async def music_stream_alias(
    request: Request,
    song_id: str,
    title: Optional[str] = Query(None),
    artist: Optional[str] = Query(None),
    st: Optional[str] = Query(None),
    sid: Optional[str] = Query(None),
    x_session_id: Optional[str] = Header(None, alias="X-Session-ID"),
    user = Depends(get_current_user_optional),
    redis_client = Depends(get_redis)
):
    """
    Direct alias endpoint for /music/stream/{song_id} delegating with full
    rate-limit and token/session security enforcement to music.get_stream_url.
    """
    return await music.get_stream_url(
        request=request,
        song_id=song_id,
        title=title,
        artist=artist,
        st=st,
        sid=sid,
        x_session_id=x_session_id,
        user=user,
        redis_client=redis_client,
    )

@app.get("/music/search")
@limiter.limit("45/minute")
@limiter.limit("300/minute", key_func=get_client_ip)
async def music_search_alias(
    request: Request,
    query: Optional[str] = Query(None),
    q: Optional[str] = Query(None),
    user = Depends(get_current_user_optional),
    db = Depends(get_db)
):
    """
    Direct alias endpoint for /music/search supporting both query and q parameter formats.
    """
    effective_q = (query or q or "").strip()
    if not effective_q:
        return []
    return await music_discovery.search_tracks(request=request, query=effective_q, q=effective_q, user=user, db=db)

@app.get("/api/health")
async def health_check():
    """Zero-I/O liveness probe for container HEALTHCHECK and uptime pingers."""
    return {"status": "ok", "message": "Backend is awake!"}


_READY_CACHE: dict = {"ts": 0.0, "status": 503, "payload": None}


@app.get("/api/ready")
@limiter.limit("12/minute")
async def readiness_check(request: Request):
    """Rate-limited readiness probe with a 10s cache to reduce DB/Redis load."""
    import time
    now = time.monotonic()
    if _READY_CACHE["payload"] is not None and (now - _READY_CACHE["ts"]) < 10.0:
        return JSONResponse(status_code=_READY_CACHE["status"], content=_READY_CACHE["payload"])
    db_ok = await check_db_connection()
    redis_ok = await check_redis_connection()
    payload = {
        "status": "ok" if db_ok else "degraded",
        "db": "ok" if db_ok else "unavailable",
        "redis": "ok" if redis_ok else "unavailable",
        "trie_ready": bool(getattr(request.app.state, "trie_ready", False)),
        "recommender_ready": bool(getattr(request.app.state, "recommender_ready", False)),
    }
    status_code = 200 if db_ok else 503
    _READY_CACHE["ts"] = now
    _READY_CACHE["status"] = status_code
    _READY_CACHE["payload"] = payload
    return JSONResponse(status_code=status_code, content=payload)

@app.get("/api/search/autocomplete")
@limiter.limit("100/minute")
@limiter.limit("400/minute", key_func=get_client_ip)
async def autocomplete(request: Request, q: str = ""):
    """
    Instant in-memory artist autocomplete.
    """
    if not q or len(q) < 2:
        return []
        
    results = artist_trie.search_prefix(q)
    return results



@app.get("/")
async def root():
    return {"message": "Paaatu_Padava API is running!"}

if __name__ == "__main__":
    uvicorn.run("main:app", host="0.0.0.0", port=8000, reload=False)
