import logging
import os
from dotenv import load_dotenv
from upstash_redis.asyncio import Redis as UpstashRedis
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine, AsyncSession, async_sessionmaker
from sqlalchemy.orm import DeclarativeBase

load_dotenv()
logger = logging.getLogger(__name__)

# Redis Setup (REST API for Firewall Bypass)
REDIS_REST_URL = os.getenv("UPSTASH_REDIS_REST_URL", "")
REDIS_REST_TOKEN = os.getenv("UPSTASH_REDIS_REST_TOKEN", "")

if not REDIS_REST_URL or not REDIS_REST_TOKEN:
    logger.warning("UPSTASH_REDIS_REST credentials not found in environment variables.")


class DummyRedis:
    """Safe fallback dummy client when Redis credentials are not configured."""
    async def get(self, *args, **kwargs):
        return None

    async def set(self, *args, **kwargs):
        return False

    async def setex(self, *args, **kwargs):
        return False

    async def delete(self, *args, **kwargs):
        return 0

    async def incr(self, *args, **kwargs):
        raise RuntimeError("Redis not available")

    async def expire(self, *args, **kwargs):
        return False

    async def ping(self):
        return False

    async def close(self):
        pass


_shared_redis: UpstashRedis | None = None


def get_shared_redis_client():
    """Returns a reusable process-wide UpstashRedis client, or DummyRedis if unconfigured."""
    global _shared_redis
    if not REDIS_REST_URL or not REDIS_REST_TOKEN:
        return DummyRedis()
    if _shared_redis is None:
        _shared_redis = UpstashRedis(url=REDIS_REST_URL, token=REDIS_REST_TOKEN)
    return _shared_redis


async def close_shared_redis():
    """Closes the shared UpstashRedis client on application shutdown."""
    global _shared_redis
    client = _shared_redis
    _shared_redis = None
    if client is not None:
        try:
            await client.close()
        except Exception:
            pass


async def get_redis():
    """
    Yields the reusable Upstash Redis REST client (keeps HTTPS connections pooled).
    Falls back gracefully to DummyRedis if credentials are missing.
    """
    yield get_shared_redis_client()

async def check_redis_connection():
    """Verify Redis connectivity"""
    if not REDIS_REST_URL or not REDIS_REST_TOKEN:
        logger.info("Redis not configured (UPSTASH_REDIS_REST credentials missing), skipping check.")
        return False
    try:
        logger.debug("Checking Redis REST connection: %s", REDIS_REST_URL)
        async for client in get_redis():
            await client.ping()
            logger.info("Redis (REST) connected.")
            return True
    except Exception as e:
        logger.error("Redis connection failed: %s", e)
        if "10061" in str(e):
            logger.warning("Port 6379 may be blocked; verify Upstash REST endpoint configuration.")
        return False

import ssl

# Supabase / PostgreSQL Setup
# Convert postgresql:// to postgresql+asyncpg:// for SQLAlchemy async
DB_URL_RAW = os.getenv("DATABASE_URL", "")
if DB_URL_RAW:
    try:
        from urllib.parse import urlparse
        parsed = urlparse(DB_URL_RAW)
        safe_host = parsed.hostname or "unknown"
        safe_db = parsed.path.lstrip('/') or "unknown"
        logger.info("PostgreSQL target configured: host=%s, database=%s", safe_host, safe_db)
    except Exception:
        logger.info("PostgreSQL DATABASE_URL is configured.")
else:
    logger.error("DATABASE_URL is missing or empty!")

DB_URL = DB_URL_RAW.replace("postgresql://", "postgresql+asyncpg://")

# 1. Create a custom SSL context
ssl_verify = os.getenv("DB_SSL_VERIFY", "false").lower() in ("true", "1")
ctx = ssl.create_default_context()
if ssl_verify:
    ctx.check_hostname = True
    ctx.verify_mode = ssl.CERT_REQUIRED
else:
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

# 2. Inject the custom context into the engine
if not DB_URL or DB_URL == "postgresql+asyncpg://":
    logger.error("DATABASE_URL is missing or empty; DB-dependent routes will fail until configured.")
    # Provide a placeholder to prevent immediate SQLAlchemy crash, 
    # but the app will still fail gracefully during check_db_connection
    DB_URL = "postgresql+asyncpg://missing_db_url_check_hf_secrets"

engine = create_async_engine(
    DB_URL,
    echo=False,
    pool_size=int(os.getenv("DB_POOL_SIZE", "20")),
    max_overflow=int(os.getenv("DB_MAX_OVERFLOW", "10")),  # Bounded overflow prevents connection leaks during rapid track skipping
    pool_timeout=30,                                      # Bound queue wait time
    pool_pre_ping=True,                                   # Verify connection health before use
    pool_recycle=int(os.getenv("DB_POOL_RECYCLE", "1800")), # Recycle connections every 30 mins to prevent remote drops
    pool_use_lifo=True,                                   # Reuse hot connections
    connect_args={
        "ssl": ctx,
        # Supabase Supavisor / PgBouncer Transaction Pooler (Port 6543) Compatibility:
        # Disabling prepared statement caching avoids DuplicatePreparedStatementError under connection pooling
        "prepared_statement_cache_size": 0,
        "statement_cache_size": 0,
    }
)
AsyncSessionLocal = async_sessionmaker(
    bind=engine,
    class_=AsyncSession,
    expire_on_commit=False,
)

# Base class moved to base.py to avoid circular imports

async def get_db():
    """Dependency for providing database sessions"""
    async with AsyncSessionLocal() as session:
        try:
            yield session
        finally:
            await session.close()

async def check_db_connection():
    """Verify Supabase connectivity"""
    try:
        async with engine.connect() as conn:
            # Task 2 Fix: Wrap raw SQL in text() for SQLAlchemy 2.0 compatibility
            await conn.execute(text("SELECT 1"))
            logger.info("PostgreSQL connection healthy.")
        return True
    except Exception as e:
        logger.error("PostgreSQL connection failed: %s", e)
        return False
