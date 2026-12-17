"""
Home feed retrieval, aggregation, and caching service for Paatu Padava.
"""

import asyncio
import json
import logging
from typing import Any, Dict, List, Optional, Tuple

from sqlalchemy.ext.asyncio import AsyncSession
from upstash_redis.asyncio import Redis as UpstashRedis

import models
from services import youtube, saavn
from services.recommender import canonical_title, personal_recommender
from utils.location import get_user_search_languages

logger = logging.getLogger(__name__)


def _resolve_effective_langs(language: Optional[str], user: Optional[models.User]) -> Tuple[str, ...]:
    """Returns a normalized tuple of up to 3 effective languages for cache keys and queries."""
    if language and language.strip():
        return (language.strip().lower(),)
    raw = get_user_search_languages(user) or "tamil"
    langs = []
    for part in raw.split(","):
        clean = part.strip().lower()
        if clean and clean not in langs:
            langs.append(clean)
    if not langs:
        return ("tamil",)
    return tuple(sorted(langs[:3]))


def _interleave_dedup(
    per_lang_lists: List[List[Dict[str, Any]]],
    *,
    limit: int = 20,
    is_album: bool = False,
) -> List[Dict[str, Any]]:
    """Round-robin interleaves items across languages and deduplicates by canonical title."""
    merged: List[Dict[str, Any]] = []
    seen = set()
    max_len = max((len(lst) for lst in per_lang_lists), default=0)

    for idx in range(max_len):
        for lst in per_lang_lists:
            if idx >= len(lst):
                continue
            item = lst[idx]
            if not isinstance(item, dict):
                continue
            title = str(item.get("title") or item.get("name") or "")
            artist = "" if is_album else str(item.get("artist") or "")
            key = canonical_title(title, artist) or str(item.get("id") or "").strip().lower()
            if not key or key in seen:
                continue
            seen.add(key)
            merged.append(item)
            if len(merged) >= limit:
                return merged
    return merged


async def _safe_timed(coro, timeout: float = 5.0):
    try:
        return await asyncio.wait_for(coro, timeout=timeout)
    except Exception:
        return []


async def get_home_feed_data(
    user: Optional[models.User],
    db: AsyncSession,
    redis_client: UpstashRedis,
) -> Dict[str, Any]:
    """
    Fetches the structured YouTube Music home feed keyed by sorted user languages
    (shared across users with the same language set).
    """
    effective_langs = _resolve_effective_langs(None, user)
    lang_key = "_".join(effective_langs)
    cache_key = f"home_feed_yt_v6_{lang_key}"

    try:
        cached_data = await asyncio.wait_for(redis_client.get(cache_key), timeout=1.5)
        if cached_data:
            return json.loads(cached_data)
    except Exception as cache_err:
        logger.warning("Redis Cache Warning (home get): %s", cache_err)

    primary_lang = effective_langs[0].capitalize()
    try:
        feeds = await asyncio.gather(
            *[_safe_timed(youtube.get_home_youtube(limit=15, region=l.capitalize()), timeout=5.0) for l in effective_langs],
            return_exceptions=True,
        )
        valid_feeds = [f for f in feeds if isinstance(f, dict)]
        if valid_feeds:
            rec_lists = [f.get("recommendedForYou") or [] for f in valid_feeds]
            album_lists = [f.get("topAlbums") or [] for f in valid_feeds]
            home_feed = {
                "recommendedForYou": _interleave_dedup(rec_lists, limit=20),
                "topAlbums": _interleave_dedup(album_lists, limit=15, is_album=True),
                "topArtists": youtube.CURATED_TOP_ARTISTS,
                "personalized": False,
            }
            if home_feed["recommendedForYou"] or home_feed["topAlbums"]:
                try:
                    await asyncio.wait_for(redis_client.setex(cache_key, 1800, json.dumps(home_feed)), timeout=1.5)
                except Exception as cache_err:
                    logger.warning("Redis Cache Warning (home set): %s", cache_err)
                return home_feed
    except Exception as e:
        logger.warning("Home Feed YouTube fetch error: %s. Using regional fallback.", e)

    try:
        song_lists = await asyncio.gather(
            *[_safe_timed(saavn.search_saavn_direct(f"{l.capitalize()} Hits", limit=10), timeout=5.0) for l in effective_langs],
        )
        album_lists = await asyncio.gather(
            *[_safe_timed(saavn.search_saavn_albums_direct(f"{l.capitalize()} Hits", limit=10), timeout=5.0) for l in effective_langs],
        )
        return {
            "recommendedForYou": _interleave_dedup([list(s) for s in song_lists], limit=20),
            "topAlbums": _interleave_dedup([list(a) for a in album_lists], limit=15, is_album=True),
            "topArtists": youtube.CURATED_TOP_ARTISTS,
            "personalized": False,
        }
    except Exception as fe:
        logger.error("Emergency home feed fallback failed (%s): %s", primary_lang, fe)
        return {
            "recommendedForYou": [],
            "topAlbums": [],
            "topArtists": youtube.CURATED_TOP_ARTISTS,
            "personalized": False,
        }


async def _get_regional_sections(
    effective_langs: Tuple[str, ...],
    redis_client: UpstashRedis,
) -> Dict[str, Any]:
    """Fetches or loads shared user-independent regional sections under a v6 language key."""
    lang_key = "_".join(effective_langs)
    regional_key = f"home_feed_regional_v6_{lang_key}"
    try:
        cached = await asyncio.wait_for(redis_client.get(regional_key), timeout=1.5)
        if cached:
            return json.loads(cached)
    except Exception as cache_err:
        logger.warning("Redis Cache Warning (regional get): %s", cache_err)

    per_lang_limit = max(6, 18 // len(effective_langs))
    trending_tasks = [
        _safe_timed(youtube.get_trending_youtube(region=l.capitalize()), timeout=5.0)
        for l in effective_langs
    ]
    releases_tasks = [
        _safe_timed(saavn.search_saavn_direct(f"Latest {l.capitalize()} Releases", limit=per_lang_limit), timeout=5.0)
        for l in effective_langs
    ]
    albums_tasks = [
        _safe_timed(saavn.search_saavn_albums_direct(f"{l.capitalize()} Hit Albums", limit=per_lang_limit), timeout=5.0)
        for l in effective_langs
    ]

    all_results = await asyncio.gather(
        *trending_tasks,
        *releases_tasks,
        *albums_tasks,
        return_exceptions=True,
    )
    n = len(effective_langs)
    trending_lists = [r if isinstance(r, list) else [] for r in all_results[:n]]
    releases_lists = [r if isinstance(r, list) else [] for r in all_results[n : 2 * n]]
    albums_lists = [r if isinstance(r, list) else [] for r in all_results[2 * n : 3 * n]]

    trending = _interleave_dedup(trending_lists, limit=20)
    if not trending:
        fallback_trending = await asyncio.gather(
            *[_safe_timed(saavn.search_saavn_direct(f"{l.capitalize()} Trending Hits", limit=per_lang_limit), timeout=5.0) for l in effective_langs]
        )
        trending = _interleave_dedup([list(r) for r in fallback_trending], limit=20)

    new_releases = _interleave_dedup(releases_lists, limit=20)
    raw_albums = _interleave_dedup(albums_lists, limit=16, is_album=True)
    featured_albums = [
        a for a in raw_albums
        if isinstance(a, dict)
        and int(a.get("song_count") or a.get("songs_count") or len(a.get("songs", [])) or 2) > 1
        and "single" not in (a.get("title") or "").lower()
    ]

    regional_payload = {
        "trending": trending,
        "trendingMerged": trending,
        "youtubeTrending": trending,
        "newReleases": new_releases,
        "featuredAlbums": featured_albums,
        "popularArtists": youtube.CURATED_TOP_ARTISTS,
    }

    if trending or new_releases or featured_albums:
        try:
            await asyncio.wait_for(redis_client.setex(regional_key, 1800, json.dumps(regional_payload)), timeout=1.5)
        except Exception as cache_err:
            logger.warning("Redis Cache Warning (regional set): %s", cache_err)

    return regional_payload


async def _get_personal_made_for_you(
    effective_langs: Tuple[str, ...],
    user: Optional[models.User],
    db: AsyncSession,
    redis_client: UpstashRedis,
) -> Tuple[List[Dict[str, Any]], bool]:
    """Computes/caches personalized madeForYou per user ID without leaking across users."""
    langs_csv = ",".join(effective_langs)
    if user:
        personal_key = f"home_feed_personal_v6_{'_'.join(effective_langs)}_{user.id}"
        try:
            cached = await asyncio.wait_for(redis_client.get(personal_key), timeout=1.5)
            if cached:
                return json.loads(cached), True
        except Exception:
            pass

        try:
            made_for_you = await asyncio.wait_for(
                asyncio.to_thread(
                    personal_recommender.get_personal_recommendations,
                    str(user.id),
                    preferred_languages=langs_csv,
                    limit=15,
                ),
                timeout=4.0,
            )
        except Exception:
            made_for_you = []

        if made_for_you:
            try:
                await asyncio.wait_for(redis_client.setex(personal_key, 600, json.dumps(made_for_you)), timeout=1.5)
            except Exception:
                pass
            return made_for_you, True
    else:
        try:
            made_for_you = await asyncio.wait_for(
                personal_recommender.get_cold_start_recommendations(db, None, preferred_languages=langs_csv, limit=15),
                timeout=4.0,
            )
            if made_for_you:
                return made_for_you, False
        except Exception:
            pass

    fallback_lists = await asyncio.gather(
        *[_safe_timed(saavn.search_saavn_direct(f"{l.capitalize()} Melodies Hits", limit=8), timeout=5.0) for l in effective_langs]
    )
    return _interleave_dedup([list(r) for r in fallback_lists], limit=15), False


async def get_consolidated_home_feed_data(
    language: Optional[str],
    user: Optional[models.User],
    db: AsyncSession,
    redis_client: UpstashRedis,
) -> Dict[str, Any]:
    """
    Consolidated single-payload home feed assembling shared regional sections
    and separately cached per-user madeForYou recommendations.
    """
    effective_langs = _resolve_effective_langs(language, user)
    primary_lang = effective_langs[0].capitalize()

    try:
        regional, (made_for_you, is_personalized) = await asyncio.gather(
            _get_regional_sections(effective_langs, redis_client),
            _get_personal_made_for_you(effective_langs, user, db, redis_client),
        )
        return {
            "madeForYou": made_for_you,
            "trending": regional["trending"],
            "trendingMerged": regional["trendingMerged"],
            "youtubeTrending": regional["youtubeTrending"],
            "newReleases": regional["newReleases"],
            "featuredAlbums": regional["featuredAlbums"],
            "popularArtists": regional["popularArtists"],
            "language": primary_lang,
            "languages": list(effective_langs),
            "personalized": is_personalized,
        }
    except Exception as e:
        logger.error("Consolidated Home Feed Error: %s", e)
        return {
            "madeForYou": [],
            "trending": [],
            "trendingMerged": [],
            "youtubeTrending": [],
            "newReleases": [],
            "featuredAlbums": [],
            "popularArtists": youtube.CURATED_TOP_ARTISTS,
            "language": primary_lang,
            "languages": list(effective_langs),
            "personalized": False,
        }
