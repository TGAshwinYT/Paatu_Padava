import asyncio
import jwt
from jwt import PyJWKClient
from jwt.exceptions import PyJWTError as JWTError, PyJWKClientError
from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError, VerificationError, InvalidHashError
from datetime import datetime, timedelta, timezone
import os
import sys
from typing import Optional
from dotenv import load_dotenv

load_dotenv()

# Secret key to sign JWT tokens (Must be configured via JWT_SECRET)
SECRET_KEY = os.getenv("JWT_SECRET")
if not SECRET_KEY:
    raise RuntimeError(
        "FATAL SECURITY ERROR: 'JWT_SECRET' environment variable is not set. "
        "Refusing to start with an insecure fallback secret."
    )
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 30  # 30 minutes short-lived access token
REFRESH_TOKEN_EXPIRE_DAYS = 14    # 14-day rotating refresh token window

_hasher = PasswordHasher()

def verify_password(plain_password: Optional[str], hashed_password: Optional[str]) -> bool:
    if not hashed_password or not plain_password:
        return False
    try:
        return _hasher.verify(hashed_password, plain_password)
    except (VerifyMismatchError, VerificationError, InvalidHashError, TypeError, ValueError):
        return False

def get_password_hash(password: str) -> str:
    return _hasher.hash(password)

def create_access_token(data: dict, expires_delta: Optional[timedelta] = None):
    to_encode = data.copy()
    expire = datetime.now(timezone.utc) + (expires_delta or timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES))
    to_encode.update({"exp": expire, "type": "access"})
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)

def create_refresh_token(subject: str, token_version: int, jti: str, expires_delta: Optional[timedelta] = None) -> str:
    expire = datetime.now(timezone.utc) + (expires_delta or timedelta(days=REFRESH_TOKEN_EXPIRE_DAYS))
    to_encode = {
        "sub": subject,
        "tv": token_version,
        "jti": jti,
        "type": "refresh",
        "exp": expire,
    }
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)

def decode_refresh_token(token: str) -> Optional[dict]:
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        if payload.get("type") != "refresh" or not payload.get("jti") or not payload.get("sub"):
            return None
        return payload
    except JWTError:
        return None

def create_reset_password_token(email: str):
    """
    Creates a JWT token for password reset that expires in 15 minutes.
    """
    to_encode = {"sub": email, "type": "reset_password"}
    expire = datetime.now(timezone.utc) + timedelta(minutes=15)
    to_encode.update({"exp": expire})
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)

import uuid
from fastapi import Depends, HTTPException, status, Header
from fastapi.security import OAuth2PasswordBearer
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.future import select
from connection import get_db
from models import User

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login")
oauth2_scheme_optional = OAuth2PasswordBearer(tokenUrl="/api/auth/login", auto_error=False)

# Distinct Supabase JWT Secret & JWKS URL for mobile token verification
SUPABASE_JWT_SECRET = os.getenv("SUPABASE_JWT_SECRET")
SUPABASE_JWT_AUDIENCE = os.getenv("SUPABASE_JWT_AUDIENCE", "authenticated").strip()
SUPABASE_URL = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
_supabase_jwk_client: Optional[PyJWKClient] = (
    PyJWKClient(f"{SUPABASE_URL}/auth/v1/.well-known/jwks.json", cache_keys=True)
    if SUPABASE_URL
    else None
)

async def _decode_supabase_token(token: str) -> Optional[dict]:
    """Verifies Supabase JWTs signed with asymmetric JWKS (RS256/ES256) or legacy HS256."""
    try:
        header = jwt.get_unverified_header(token)
        alg = str(header.get("alg") or "").upper()
    except JWTError:
        alg = ""

    decode_kwargs = (
        {"audience": SUPABASE_JWT_AUDIENCE}
        if SUPABASE_JWT_AUDIENCE
        else {"options": {"verify_aud": False}}
    )

    if alg.startswith(("RS", "ES")) and _supabase_jwk_client is not None:
        try:
            signing_key = await asyncio.to_thread(
                _supabase_jwk_client.get_signing_key_from_jwt, token
            )
            return jwt.decode(
                token,
                signing_key.key,
                algorithms=["RS256", "ES256"],
                **decode_kwargs,
            )
        except (JWTError, PyJWKClientError, OSError, ValueError):
            return None

    supabase_secret = os.getenv("SUPABASE_JWT_SECRET") or SUPABASE_JWT_SECRET
    if supabase_secret:
        try:
            return jwt.decode(
                token,
                supabase_secret,
                algorithms=["HS256"],
                **decode_kwargs,
            )
        except JWTError:
            return None

    return None

async def _resolve_user_from_token(
    token: Optional[str],
    db: AsyncSession
) -> Optional[User]:
    """
    Unified cryptographic user resolution supporting:
    1. Local custom JWT (FastAPI web client signed with JWT_SECRET)
    2. Supabase Auth JWT (Mobile client token verified via JWKS RS256/ES256 or HS256)
    Untrusted client headers (X-User-ID / X-User-Email) are strictly dropped.
    """
    if not token:
        return None

    sub = None
    email = None
    is_supabase = False
    email_confirmed = False

    token_version = None

    # 1. Attempt verification with application SECRET_KEY
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        if payload.get("type") != "access":
            return None
        email = payload.get("sub") or payload.get("email")
        sub = payload.get("id") or (payload.get("sub") if "@" not in str(payload.get("sub", "")) else None)
        token_version = payload.get("tv")
        email_confirmed = True
    except JWTError:
        # 2. Attempt cryptographic verification with Supabase (JWKS RS256/ES256 or HS256)
        payload = await _decode_supabase_token(token)
        if not payload:
            return None
        email = payload.get("email")
        sub = payload.get("sub")
        is_supabase = True
        user_meta = payload.get("user_metadata") or {}
        email_confirmed = bool(
            payload.get("email_confirmed_at")
            or payload.get("email_verified")
            or (isinstance(user_meta, dict) and user_meta.get("email_verified"))
        )
        if not email_confirmed:
            return None

    # 3. If Supabase token, check matching by supabase_uid first
    if is_supabase and sub:
        result = await db.execute(select(User).where(User.supabase_uid == str(sub)))
        user = result.scalars().first()
        if user:
            return user

    def _is_token_version_valid(target_user: User) -> bool:
        if is_supabase:
            return True
        user_tv = getattr(target_user, "token_version", 1)
        if not isinstance(user_tv, int):
            user_tv = 1
        if token_version is not None:
            return token_version == user_tv
        # If token does not contain 'tv' (legacy token), it is valid only if user version has not been bumped
        return user_tv <= 1

    # 4. Lookup user by verified UUID / sub
    if sub:
        try:
            u_uuid = uuid.UUID(sub)
            result = await db.execute(select(User).where(User.id == u_uuid))
            user = result.scalars().first()
            if user:
                if not _is_token_version_valid(user):
                    return None
                return user
        except Exception:
            pass

    # 5. Lookup user by verified Email
    if email:
        result = await db.execute(select(User).where(User.email == email))
        user = result.scalars().first()
        if user:
            if not _is_token_version_valid(user):
                return None
            # If Supabase login, only link account if Supabase email is confirmed
            if is_supabase:
                if not email_confirmed:
                    # Prevent account takeover via unconfirmed Supabase email
                    return None
                if not user.supabase_uid and sub:
                    user.supabase_uid = str(sub)
                    try:
                        await db.commit()
                        await db.refresh(user)
                    except Exception:
                        await db.rollback()
            return user

    # 6. Auto-provision in public.users if cryptographically verified via Supabase
    if is_supabase and (email or sub):
        try:
            user_id = uuid.UUID(sub) if (sub and len(sub) == 36) else uuid.uuid4()
            user_email = email or f"user_{str(user_id)[:8]}@supabase.user"
            username = email.split('@')[0] if email else f"user_{str(user_id)[:8]}"

            base_username = username
            idx = 1
            while True:
                u_check = await db.execute(select(User).where(User.username == username))
                if not u_check.scalars().first():
                    break
                username = f"{base_username}{idx}"
                idx += 1

            new_user = User(
                id=user_id,
                email=user_email,
                username=username,
                supabase_uid=str(sub) if sub else None,
                is_verified=email_confirmed,
            )
            db.add(new_user)
            await db.commit()
            await db.refresh(new_user)
            return new_user
        except Exception:
            await db.rollback()

    return None

async def get_current_user(
    token: Optional[str] = Depends(oauth2_scheme),
    db: AsyncSession = Depends(get_db)
) -> User:
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )
    user = await _resolve_user_from_token(token, db)
    if user is None:
        raise credentials_exception
    return user

async def get_current_user_optional(
    token: Optional[str] = Depends(oauth2_scheme_optional),
    db: AsyncSession = Depends(get_db)
) -> Optional[User]:
    """
    Optional authentication: returns the User object if a cryptographically verified token is present, 
    otherwise returns None without raising a 401 error.
    """
    return await _resolve_user_from_token(token, db)

