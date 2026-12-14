import uvicorn
import asyncio
import logging
import os
import socket
from contextlib import asynccontextmanager
from dotenv import load_dotenv
load_dotenv() # Load env vars before importing routers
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
from slowapi import Limiter, _rate_limit_exceeded_handler
from slowapi.util import get_remote_address
from slowapi.errors import RateLimitExceeded
from slowapi.middleware import SlowAPIMiddleware
from limiter_config import limiter

from connection import check_redis_connection, check_db_connection, engine, AsyncSessionLocal, get_redis, get_db
from auth_utils import get_current_user, get_current_user_optional

logger = logging.getLogger(__name__)
from base import Base
from routers import music, music_discovery, music_catalog, auth, playlists, history, users, utils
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

async def populate_artist_trie():
    """Populates artist autocomplete trie from curated regional artists and database history."""
    curated = [
        "A.R. Rahman", "Anirudh Ravichander", "Yuvan Shankar Raja", "Ilaiyaraaja",
        "Harris Jayaraj", "Sid Sriram", "Santhosh Narayanan", "G.V. Prakash Kumar",
        "Vidyasagar", "D. Imman", "Sean Roldan", "Devi Sri Prasad", "Thaman S",
        "Hiphop Tamizha", "Vijay Antony", "S.P. Balasubrahmanyam", "K.J. Yesudas",
        "Shreya Ghoshal", "Chinmayi Sripaada", "Jonita Gandhi", "Pradeep Kumar",
        "Stephen Zechariah", "Sushin Shyam", "Hesham Abdul Wahab", "Deepak Dev",
        "Pritam", "Arijit Singh", "Badshah", "Diljit Dosanjh", "Armaan Malik"
    ]
    for name in curated:
        artist_trie.insert(name)

    try:
        async with AsyncSessionLocal() as session:
            lh_res = await session.execute(text("SELECT DISTINCT artist FROM listening_history WHERE artist IS NOT NULL LIMIT 500"))
            for a in lh_res.scalars().all():
                if a and len(a.strip()) > 1:
                    artist_trie.insert(a.strip())
            liked_res = await session.execute(text("SELECT DISTINCT artist FROM liked_songs WHERE artist IS NOT NULL LIMIT 500"))
            for a in liked_res.scalars().all():
                if a and len(a.strip()) > 1:
                    artist_trie.insert(a.strip())
        print(f"[TRIE] Artist autocomplete trie populated successfully ({len(curated)} curated + DB entries)!")
    except Exception as e:
        print(f"[TRIE] Curated artists populated, DB supplement deferred: {e}")

# Ensure tables are created (Simple approach for development)
async def create_tables():
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
        try:
            # We must alter hashed_password to drop NOT NULL if it existed
            await conn.execute(text("ALTER TABLE users ALTER COLUMN hashed_password DROP NOT NULL"))
        except Exception as e:
            print(f"Migration Note (hashed_password): {e}")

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
            print(f"Migration Note: {e}")

async def load_initial_graph_data():
    """
    Background task to populate the recommendation graph without blocking startup.
    """
    print("[INIT] Populating Music Recommendation Graph in background...")
    # Map for connections
    song_ids = []
    total_added = 0
    
    try:
        print("[GRAPH] Loading trending songs from YouTube Charts")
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
        print(f"[WARNING] Could not pre-load graph data from YouTube: {e}")

    print(f"[GRAPH] Successfully pre-loaded {total_added} songs into the recommendation engine!")

async def recommender_background_worker():
    """
    Background worker that runs an initial build of the PersonalRecommender
    and then periodically rebuilds every 20 minutes (1200 seconds).
    """
    await asyncio.sleep(2) # Give DB connections a moment to settle
    while True:
        try:
            print("[RECOMMENDER] Rebuilding personal recommender model in background...")
            async with AsyncSessionLocal() as session:
                await personal_recommender.rebuild(session)
        except Exception as e:
            print(f"[RECOMMENDER] Background rebuild error: {e}")
        await asyncio.sleep(1200)

@asynccontextmanager
async def lifespan(app: FastAPI):
    # Startup logic
    print("[INIT] Starting Paatu Padava Backend Lifespan...")
    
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
        socket.gethostbyname(target_host)
        print(f"[DNS] {target_host} resolved successfully.")
    except socket.gaierror:
        print(f"[CRITICAL] DNS Resolution failed for {target_host}.")

    # 1. Database & Tables
    try:
        await create_tables()
        await check_db_connection()
    except Exception as e:
        err_msg = str(e)
        print(f"[CRITICAL ERROR] Database initialization failed: {err_msg}")
        if "tenant" in err_msg.lower() or "not found" in err_msg.lower():
            print("\n" + "="*70)
            print(" [SUPABASE NOTICE] Tenant/User Not Found")
            print(" Your Supabase project is currently PAUSED (standard after 7 days of inactivity)")
            print(" or the project reference in DATABASE_URL has changed.")
            print(" -> To restore: Visit https://supabase.com/dashboard and click 'Restore Project'.")
            print(" -> The app will continue running with offline/cold-start search & streaming.")
            print("="*70 + "\n")
        else:
            print("[TIP] The server will continue to start, but DB-dependent features will fail.")

    await check_redis_connection()
    
    # 2. Redis Cache Initialization (fastapi-cache2)
    redis_url = os.getenv("REDIS_URL", "")
    if redis_url:
        print(f"[INIT] Testing Redis Cache URL: {redis_url.split('@')[-1]}")
        try:
            redis = aioredis.from_url(redis_url, socket_connect_timeout=2)
            await redis.ping()
            FastAPICache.init(RedisBackend(redis), prefix="paatu-cache")
            print("[SUCCESS] FastAPICache initialized with Redis!")
        except Exception as e:
            print(f"[WARNING] Redis connection test failed ({e}), falling back to InMemoryBackend...")
            from fastapi_cache.backends.inmemory import InMemoryBackend
            FastAPICache.init(InMemoryBackend(), prefix="paatu-cache")
            print("[FALLBACK] FastAPICache initialized with InMemoryBackend!")
    else:
        from fastapi_cache.backends.inmemory import InMemoryBackend
        FastAPICache.init(InMemoryBackend(), prefix="paatu-cache")
        print("[INIT] FastAPICache initialized with InMemoryBackend (REDIS_URL not configured).")
    
    # 3. Populate Autocomplete Trie (curated regional artists + database history)
    await populate_artist_trie()
    
    # 4. Populate Recommendation Graph (Backgrounded)
    asyncio.create_task(load_initial_graph_data())

    # 5. Populate Personal Recommender (Backgrounded periodic loop)
    asyncio.create_task(recommender_background_worker())
    
    yield
    # Shutdown logic
    print("[INIT] Shutting down Paatu Padava Backend...")

_is_prod = os.getenv("ENV", os.getenv("ENVIRONMENT", "")).lower() == "production"
app = FastAPI(
    title="Paatu Padava Backend",
    lifespan=lifespan,
    docs_url=None if _is_prod else "/docs",
    redoc_url=None if _is_prod else "/redoc",
    openapi_url=None if _is_prod else "/openapi.json",
)
app.state.limiter = limiter
app.add_exception_handler(RateLimitExceeded, _rate_limit_exceeded_handler)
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
async def music_search_alias(
    query: Optional[str] = Query(None),
    q: Optional[str] = Query(None),
    user = Depends(get_current_user_optional),
    db = Depends(get_db)
):
    """
    Direct alias endpoint for /music/search supporting both query and q parameter formats.
    """
    from routers import music as music_router
    effective_q = (query or q or "").strip()
    if not effective_q:
        return []
    return await music_router.search_tracks(query=effective_q, q=effective_q, user=user, db=db)

@app.get("/api/health")
async def health_check():
    db_ok = await check_db_connection()
    redis_ok = await check_redis_connection()
    payload = {
        "status": "ok" if db_ok else "degraded",
        "message": "Backend is awake!",
        "db": "ok" if db_ok else "unavailable",
        "redis": "ok" if redis_ok else "unavailable",
    }
    return JSONResponse(status_code=200 if db_ok else 503, content=payload)

@app.get("/api/search/autocomplete")
async def autocomplete(q: str = ""):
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
