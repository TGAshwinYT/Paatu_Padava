"""Validated server-side writer for Supabase search index & click-event tables.

Uses SUPABASE_SERVICE_ROLE_KEY (never exposed to clients) because RLS locks
public.songs_index, public.song_aliases, and public.search_click_history writes
exclusively to the server. Performs strict validation before every request and
degrades cleanly to a no-op when Supabase env vars are absent.
"""
import logging
import os
from typing import Any, Dict, List, Optional, Tuple

import httpx

logger = logging.getLogger(__name__)

_ALLOWED_SOURCES = frozenset({"saavn", "youtube", "audius", "spotify"})
_ALLOWED_SCRIPTS = frozenset({"tamil", "hindi", "telugu", "malayalam", "kannada", "tanglish", "latin"})
_TIMEOUT_SECONDS = 3.0
_MAX_BATCH = 50


def _config() -> Optional[Tuple[str, str]]:
    url = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
    key = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()
    return (url, key) if (url and key) else None


def _headers(key: str, prefer: str = "resolution=merge-duplicates,return=minimal") -> Dict[str, str]:
    headers = {
        "apikey": key,
        "Content-Type": "application/json",
        "Prefer": prefer,
    }
    if not key.startswith("sb_"):
        headers["Authorization"] = f"Bearer {key}"
    return headers


def _clean_text(value: Any, max_len: int) -> str:
    return str(value or "").strip()[:max_len]


def _normalize_source(raw: Any) -> str:
    src = str(raw or "").strip().lower()
    if src in _ALLOWED_SOURCES:
        return src
    if "yt" in src or "you" in src:
        return "youtube"
    if "saav" in src:
        return "saavn"
    if "aud" in src:
        return "audius"
    return "saavn"


def sanitize_song_row(song: Dict[str, Any], default_language: str = "") -> Optional[Dict[str, Any]]:
    if not isinstance(song, dict):
        return None
    song_id = _clean_text(song.get("id") or song.get("yt_video_id"), 128)
    title = _clean_text(song.get("title") or song.get("name"), 300)
    if not song_id or not title:
        return None
    try:
        duration = max(0, int(song.get("duration") or song.get("duration_sec") or 0))
    except (TypeError, ValueError):
        duration = 0
    try:
        popularity = max(0, int(song.get("popularity") or song.get("play_count") or 0))
    except (TypeError, ValueError):
        popularity = 0

    return {
        "id": song_id,
        "source": _normalize_source(song.get("source")),
        "title": title,
        "artists": _clean_text(song.get("artist") or song.get("artists"), 300),
        "movie": _clean_text(song.get("album") or song.get("movie"), 200),
        "language": _clean_text(song.get("language") or default_language, 32).lower(),
        "cover_url": _clean_text(song.get("cover_url") or song.get("coverUrl") or song.get("image"), 500),
        "duration_sec": duration,
        "popularity": popularity,
    }


def extract_alias_rows(song: Dict[str, Any], canonical_title: str, song_id: str) -> List[Dict[str, str]]:
    raw_aliases = song.get("alt_spellings") or song.get("aliases") or []
    if not isinstance(raw_aliases, list):
        return []
    canon_lower = canonical_title.strip().lower()
    seen = {canon_lower}
    rows: List[Dict[str, str]] = []
    for item in raw_aliases[:10]:
        if isinstance(item, dict):
            text = _clean_text(item.get("text"), 300)
            script = _clean_text(item.get("script") or "latin", 20).lower()
        else:
            text = _clean_text(item, 300)
            script = "latin"
        low = text.lower()
        if not text or low in seen:
            continue
        if script not in _ALLOWED_SCRIPTS:
            script = "latin"
        seen.add(low)
        rows.append({"song_id": song_id, "alias_text": text, "script": script})
    return rows


async def upsert_songs_index(songs: List[Dict[str, Any]], default_language: str = "") -> int:
    cfg = _config()
    if not cfg or not songs:
        return 0
    url, key = cfg

    song_rows: List[Dict[str, Any]] = []
    alias_rows: List[Dict[str, str]] = []
    seen_ids = set()
    for s in songs[:_MAX_BATCH]:
        row = sanitize_song_row(s, default_language=default_language)
        if not row or row["id"] in seen_ids:
            continue
        seen_ids.add(row["id"])
        song_rows.append(row)
        alias_rows.extend(extract_alias_rows(s, row["title"], row["id"]))

    if not song_rows:
        return 0

    try:
        async with httpx.AsyncClient(timeout=_TIMEOUT_SECONDS) as client:
            resp = await client.post(
                f"{url}/rest/v1/songs_index?on_conflict=id",
                headers=_headers(key),
                json=song_rows,
            )
            if resp.status_code not in (200, 201, 204):
                logger.warning("[SearchIndexWriter] songs_index upsert HTTP %s", resp.status_code)
                return 0
            if alias_rows:
                alias_resp = await client.post(
                    f"{url}/rest/v1/song_aliases?on_conflict=song_id,alias_text",
                    headers=_headers(key),
                    json=alias_rows,
                )
                if alias_resp.status_code not in (200, 201, 204):
                    logger.warning("[SearchIndexWriter] song_aliases upsert HTTP %s", alias_resp.status_code)
        return len(song_rows)
    except Exception as exc:
        logger.debug("[SearchIndexWriter] upsert skipped: %s", exc)
        return 0


async def mark_played_over_30s(event_id: str, user_id: str) -> bool:
    cfg = _config()
    clean_id = _clean_text(event_id, 128)
    clean_user = _clean_text(user_id, 128)
    if not cfg or not clean_id or not clean_user:
        return False
    url, key = cfg
    try:
        async with httpx.AsyncClient(timeout=_TIMEOUT_SECONDS) as client:
            resp = await client.patch(
                f"{url}/rest/v1/search_click_history",
                params={"event_id": f"eq.{clean_id}", "user_id": f"eq.{clean_user}"},
                headers=_headers(key, prefer="return=minimal"),
                json={"played_over_30s": True},
            )
        return resp.status_code in (200, 204)
    except Exception as exc:
        logger.debug("[SearchIndexWriter] mark_played_over_30s skipped: %s", exc)
        return False
