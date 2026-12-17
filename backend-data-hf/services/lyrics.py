import logging
import syncedlyrics
import asyncio
from typing import Optional, Dict, List

from services.http_client import get_shared_http_client

logger = logging.getLogger(__name__)

async def get_synced_lyrics(song_name: str, artist: str) -> Optional[str]:
    """
    Searches for synced lyrics (LRC) for a given song and artist using the syncedlyrics library.
    """
    query = f"{song_name} - {artist}"
    try:
        # syncedlyrics.search is a blocking call, so we run it in a thread
        loop = asyncio.get_event_loop()
        lrc_content = await loop.run_in_executor(None, syncedlyrics.search, query)
        return lrc_content
    except Exception as e:
        logger.warning("Error fetching synced lyrics for %s: %s", query, e)
        return None

async def get_lrclib_lyrics(title: str, artist: str, duration: int = 0) -> Dict:
    """
    Queries LRCLIB /api/search endpoint for lyrics, scoring candidates by
    synced availability, title overlap, and duration proximity.
    """
    url = "https://lrclib.net/api/search"
    params = {"q": f"{artist} {title}".strip()}

    async with get_shared_http_client() as client:
        try:
            response = await client.get(url, params=params, timeout=10.0)
            if response.status_code == 200:
                data = response.json()
                if isinstance(data, list) and len(data) > 0:
                    title_lower = (title or "").lower()

                    def _score(item: Dict) -> tuple:
                        has_synced = 1 if (item.get("syncedLyrics") or "").strip() else 0
                        has_plain = 1 if (item.get("plainLyrics") or "").strip() else 0
                        name_lower = (item.get("trackName") or item.get("name") or "").lower()
                        title_hit = 1 if (title_lower and (title_lower in name_lower or name_lower in title_lower)) else 0
                        item_dur = int(item.get("duration") or 0)
                        dur_penalty = abs(item_dur - duration) if (duration > 0 and item_dur > 0) else 0
                        return (-has_synced, -title_hit, dur_penalty, -has_plain)

                    valid_items = [d for d in data if isinstance(d, dict)]
                    if valid_items:
                        best = min(valid_items, key=_score)
                        synced = best.get("syncedLyrics")
                        plain = best.get("plainLyrics")
                        if synced:
                            return {"syncedLyrics": synced, "plainLyrics": plain}
                        if plain:
                            return {"syncedLyrics": None, "plainLyrics": plain}
        except Exception as e:
            logger.warning("LRCLIB Search Error: %s", e)

    return {"syncedLyrics": None, "plainLyrics": None}


async def search_tracks_by_lyrics(query: str, limit: int = 3) -> List[Dict[str, str]]:
    """Finds candidate tracks from LRCLIB when a user searches by a lyric phrase."""
    clean = (query or "").strip()
    if len(clean.split()) < 3:
        return []
    url = "https://lrclib.net/api/search"
    async with get_shared_http_client() as client:
        try:
            resp = await client.get(url, params={"q": clean}, timeout=2.5)
            if resp.status_code != 200:
                return []
            data = resp.json()
            if not isinstance(data, list):
                return []
            hits: List[Dict[str, str]] = []
            q_lower = clean.lower()
            for item in data[: max(1, limit * 2)]:
                title = (item.get("trackName") or "").strip()
                artist = (item.get("artistName") or "").strip()
                text = (item.get("plainLyrics") or item.get("syncedLyrics") or "").strip()
                if not title:
                    continue
                snippet = ""
                for line in text.splitlines():
                    if q_lower in line.lower():
                        snippet = line.strip()[:120]
                        break
                hits.append({"title": title, "artist": artist, "snippet": snippet})
                if len(hits) >= limit:
                    break
            return hits
        except Exception as e:
            logger.warning("LRCLIB Lyric-to-Song Search Error: %s", e)
            return []

async def get_synced_lyrics_lrclib(title: Optional[str] = None, artist: Optional[str] = None, duration: int = 0) -> Dict:
    """
    Queries LRCLIB /api/get endpoint for specific track details including synced lyrics.
    """
    if not title or not artist:
        return {"syncedLyrics": None, "plainLyrics": "Title and artist are required query parameters."}

    url = "https://lrclib.net/api/get"
    params = {
        "track_name": title,
        "artist_name": artist,
        "duration": duration
    }
    
    async with get_shared_http_client() as client:
        try:
            response = await client.get(url, params=params, timeout=10.0)
            if response.status_code == 200:
                return response.json()
            
            # Fallback for any other status (404, 500, etc)
            return await get_lrclib_lyrics(title, artist, duration=duration)
        except Exception as e:
            logger.warning("LRCLIB Get Error: %s", e)
            return await get_lrclib_lyrics(title, artist, duration=duration)

    # Should not be reachable given the returns above, but for safety:
    return await get_lrclib_lyrics(title if title else "", artist if artist else "", duration=duration)
