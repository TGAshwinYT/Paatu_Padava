import asyncio
import hashlib
import json
import logging
import time

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse
import httpx
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from auth_utils import get_current_user_optional
from connection import get_db
from graph import recommendation_graph
from limiter_config import limiter
import models
from services import saavn, youtube
from services.recommender import (
    canonical_title,
    extract_language_from_title,
    personal_recommender,
)
from services.search_scoring import get_user_search_languages

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/music", tags=["music-catalog"])
search_router = APIRouter(prefix="/api/search", tags=["search"])


@router.get("/recommendations/{song_id}")
async def get_recommendations(
    song_id: str,
    artist: str = Query(None),
    lang: str = Query(None),
    limit: int = Query(25),
    user: models.User = Depends(get_current_user_optional),
    db: AsyncSession = Depends(get_db),
):
    """
    Get recommended songs based on a song ID.
    Priority 1: Behavioral collaborative filtering from personal_recommender.
    Priority 2: Metadata recommendation_graph.
    Priority 3: YouTube related songs fallback.
    """
    try:
        user_langs = None
        uid = None
        if user and user.preferred_languages:
            user_langs = [l.strip().lower() for l in user.preferred_languages.split(",") if l.strip()]
            uid = str(user.id)
        elif lang:
            user_langs = [lang.strip().lower()]
        else:
            search_langs = get_user_search_languages(user)
            if search_langs:
                user_langs = [l.strip().lower() for l in search_langs.split(",") if l.strip()]

        target_limit = max(limit, 20)
        results = []

        p1 = personal_recommender.get_similar_songs(
            song_id,
            preferred_languages=user_langs,
            user_id=uid,
            limit=target_limit,
        )
        if p1:
            results.extend(p1)

        if len(results) < target_limit:
            primary_lang = user_langs[0] if user_langs else lang
            needed = target_limit - len(results)
            graph_recs = recommendation_graph.get_recommendations(
                song_id, limit=needed + 5, current_language=primary_lang
            )
            if graph_recs:
                results.extend(graph_recs)

        if len(results) < target_limit:
            needed = target_limit - len(results)
            try:
                yt_recs = await asyncio.wait_for(
                    youtube.get_related_songs(song_id, limit=max(needed + 5, 16)),
                    timeout=5.0,
                )
                if yt_recs:
                    results.extend(yt_recs)
            except Exception as yte:
                logger.warning("YouTube related songs fetch warning: %s", yte)

        if user_langs:
            allowed_set = set(user_langs)
            if uid:
                dom_langs = personal_recommender.get_user_dominant_languages(uid)
                allowed_set.update(dom_langs)

            filtered_results = []
            for item in results:
                raw_title = item.get("title", "")
                item_lang = str(item.get("language", "")).lower().strip()
                title_lang = extract_language_from_title(raw_title)

                detected_lang = item_lang or title_lang
                if detected_lang and detected_lang not in allowed_set:
                    continue
                if title_lang and title_lang not in allowed_set:
                    continue
                filtered_results.append(item)
            results = filtered_results

        if results:
            seen_canons = set()
            deduped = []
            for item in results:
                c_title = canonical_title(item.get("title", ""), item.get("artist", ""))
                if c_title and c_title not in seen_canons:
                    seen_canons.add(c_title)
                    deduped.append(item)
            results = deduped

        return results[:target_limit]
    except Exception as e:
        logger.error("Recommendations Error (Router): %s", e)
        return []


@router.get("/related/{song_id}")
async def get_related_songs(
    song_id: str,
    artist: str = Query(None),
    lang: str = Query(None),
    user: models.User = Depends(get_current_user_optional),
    db: AsyncSession = Depends(get_db),
):
    """Alias for recommendations."""
    return await get_recommendations(song_id, artist=artist, lang=lang, user=user, db=db)


@router.get("/artist/{artist_id}")
async def get_artist_details(artist_id: str):
    """Get artist profile and top songs from YouTube."""
    try:
        results = await asyncio.wait_for(
            youtube.get_artist_details_youtube(artist_id),
            timeout=5.0,
        )
        if not results:
            raise HTTPException(
                status_code=404,
                detail={"code": "NOT_FOUND", "message": "Artist not found or unavailable"},
            )
        return results
    except HTTPException:
        raise
    except (httpx.ConnectError, httpx.TimeoutException, asyncio.TimeoutError) as ue:
        logger.warning("Artist Upstream Error: %s", ue)
        raise HTTPException(
            status_code=502,
            detail={"code": "UPSTREAM_UNAVAILABLE", "message": "Artist upstream service is unreachable.", "retry_after": 5},
        )
    except Exception as e:
        logger.error("Artist Error (Router): %s", e)
        raise HTTPException(
            status_code=500,
            detail={"code": "ARTIST_FETCH_FAILED", "message": "Error fetching artist details", "retry_after": None},
        )


@router.get("/albums/{album_id}")
async def get_album_details(album_id: str):
    """Fetch full details and tracklist for a specific album from YouTube."""
    try:
        results = await asyncio.wait_for(
            youtube.get_album_details_youtube(album_id),
            timeout=5.0,
        )
        if not results:
            raise HTTPException(
                status_code=404,
                detail={"code": "NOT_FOUND", "message": "Album not found or unavailable"},
            )
        return results
    except HTTPException:
        raise
    except (httpx.ConnectError, httpx.TimeoutException, asyncio.TimeoutError) as ue:
        logger.warning("Album Upstream Error: %s", ue)
        raise HTTPException(
            status_code=502,
            detail={"code": "UPSTREAM_UNAVAILABLE", "message": "Album upstream service is unreachable.", "retry_after": 5},
        )
    except Exception as e:
        logger.error("Album Error (Router): %s", e)
        raise HTTPException(
            status_code=500,
            detail={"code": "ALBUM_FETCH_FAILED", "message": "Error fetching album details", "retry_after": None},
        )


_VOCAB_CACHE: dict = {"expires_at": 0.0, "cap": 0, "version": "", "entries": []}
_VOCAB_CACHE_TTL_SEC = 1800.0


@search_router.get("/vocabulary")
@limiter.limit("20/minute")
async def get_search_vocabulary(
    request: Request,
    limit: int = Query(50000, ge=100, le=100000),
    db: AsyncSession = Depends(get_db),
):
    """
    Return a compact, weight-sorted vocabulary of song titles, artist names,
    and album/movie names backed by live JioSaavn trending + DB catalog/history + delta, with ETag caching.
    """
    from routers.music import get_catalog_delta

    cap = max(100, min(limit, 100000))
    now = time.monotonic()
    if (
        _VOCAB_CACHE["entries"]
        and _VOCAB_CACHE["cap"] == cap
        and now < _VOCAB_CACHE["expires_at"]
    ):
        digest = _VOCAB_CACHE["version"]
        trimmed = _VOCAB_CACHE["entries"]
    else:
        entries = []
        seen = set()

        def add_entry(eid: str, text: str, etype: str, weight: float, subtitle: str = ""):
            clean = str(text or "").strip()
            if not clean or len(entries) >= cap:
                return
            key = (etype, clean.lower())
            if key in seen:
                return
            seen.add(key)
            item = {"id": eid or f"{etype}:{clean}", "text": clean, "type": etype, "weight": weight}
            if subtitle:
                item["subtitle"] = subtitle
            entries.append(item)

        def add_song_row(sid: str, title: str, artist: str, album: str = "", weight: float = 1.0):
            add_entry(sid, title, "song", weight, artist)
            for art in str(artist or "").split(","):
                art_clean = art.strip()
                if art_clean:
                    add_entry(f"artist:{art_clean}", art_clean, "artist", max(weight, 1.2), "Artist")
            if album:
                add_entry(f"movie:{album}", album, "movie", max(weight, 1.15))

        # 1. Catalog delta seed
        try:
            delta = await get_catalog_delta(since=0)
            for m in delta.get("movies", []):
                title = str(m.get("title", "")).strip()
                composer = str(m.get("composer", "")).strip()
                add_entry(str(m.get("id", "")), title, "movie", 1.25, composer)
                for art in composer.split(","):
                    add_entry(f"artist:{art.strip()}", art.strip(), "artist", 1.3, "Composer")
            for s in delta.get("songs", []):
                add_song_row(
                    str(s.get("id", "")),
                    str(s.get("title", "")),
                    str(s.get("singers") or s.get("composer") or ""),
                    str(s.get("movie_title") or ""),
                    weight=1.15,
                )
        except Exception as e:
            logger.warning("Vocabulary catalog delta notice: %s", e)

        # 2. Live JioSaavn multi-language top-hits catalog seed
        try:
            seed_queries = [
                ("tamil hits", "tamil"),
                ("anirudh", "tamil"),
                ("ar rahman", "tamil"),
                ("ilaiyaraaja", "tamil"),
                ("hindi hits", "hindi"),
                ("arijit singh", "hindi"),
                ("telugu hits", "telugu"),
                ("malayalam hits", "malayalam"),
                ("kannada hits", "kannada"),
                ("english hits", "english"),
            ]
            batches = await asyncio.wait_for(
                asyncio.gather(
                    *(
                        saavn.search_saavn_direct(q, limit=40, language=lang)
                        for q, lang in seed_queries
                    ),
                    return_exceptions=True,
                ),
                timeout=4.0,
            )
            for batch in batches:
                if not isinstance(batch, list):
                    continue
                for s in batch:
                    if not isinstance(s, dict):
                        continue
                    add_song_row(
                        str(s.get("id", "")),
                        str(s.get("title", "")),
                        str(s.get("artist") or s.get("singers") or ""),
                        str(s.get("album") or ""),
                        weight=1.2,
                    )
        except Exception as e:
            logger.debug("Vocabulary live Saavn seed skipped: %s", e)

        # 3. Real persisted DB tables (SearchClickHistory, ListeningHistory, LikedSong, PlaylistTrack, Artist)
        db_queries = [
            (
                select(
                    models.SearchClickHistory.yt_video_id,
                    models.SearchClickHistory.title,
                    models.SearchClickHistory.artist,
                ).limit(min(5000, cap)),
                1.1,
                False,
            ),
            (
                select(
                    models.ListeningHistory.yt_video_id,
                    models.ListeningHistory.title,
                    models.ListeningHistory.artist,
                ).limit(min(5000, cap)),
                1.05,
                False,
            ),
            (
                select(
                    models.LikedSong.yt_video_id,
                    models.LikedSong.title,
                    models.LikedSong.artist,
                ).limit(min(5000, cap)),
                1.15,
                False,
            ),
            (
                select(
                    models.PlaylistTrack.track_id,
                    models.PlaylistTrack.title,
                    models.PlaylistTrack.artist,
                    models.PlaylistTrack.album,
                ).limit(min(5000, cap)),
                1.1,
                True,
            ),
        ]
        for stmt, weight, has_album in db_queries:
            if len(entries) >= cap:
                break
            try:
                rows = (await db.execute(stmt)).all()
                for row in rows:
                    if has_album:
                        sid, title, artist, album = row
                        add_song_row(str(sid or ""), str(title or ""), str(artist or ""), str(album or ""), weight=weight)
                    else:
                        sid, title, artist = row
                        add_song_row(str(sid or ""), str(title or ""), str(artist or ""), weight=weight)
            except Exception as e:
                logger.debug("Vocabulary DB query skipped: %s", e)

        try:
            if len(entries) < cap:
                artist_rows = (
                    await db.execute(select(models.Artist.id, models.Artist.name).limit(min(2000, cap)))
                ).all()
                for aid, name in artist_rows:
                    add_entry(str(aid or ""), str(name or ""), "artist", 1.25, "Artist")
        except Exception as e:
            logger.debug("Vocabulary DB artists skipped: %s", e)

        entries.sort(key=lambda x: (-float(x.get("weight", 1.0)), x.get("text", "").lower()))
        trimmed = entries[:cap]
        digest = hashlib.sha256(json.dumps(trimmed, sort_keys=True).encode("utf-8")).hexdigest()[:16]
        _VOCAB_CACHE.update(
            {
                "expires_at": now + _VOCAB_CACHE_TTL_SEC,
                "cap": cap,
                "version": digest,
                "entries": trimmed,
            }
        )

    etag = f'"{digest}"'
    headers = {"ETag": etag, "Cache-Control": "public, max-age=3600"}

    inm = (request.headers.get("if-none-match") or "").strip()
    if inm and (inm == etag or inm == f"W/{etag}"):
        return Response(status_code=304, headers=headers)

    return JSONResponse(content={"version": digest, "entries": trimmed}, headers=headers)
