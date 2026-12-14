from fastapi import APIRouter, HTTPException, Request, status, Depends
from typing import Optional, List, Dict, Any
from pydantic import BaseModel, Field
from sqlalchemy.ext.asyncio import AsyncSession
import logging
import uuid
import models
from connection import get_db
from auth_utils import get_current_user, get_current_user_optional
from limiter_config import limiter
from repositories.playlist_repo import PlaylistRepository
from services.spotify_import import (
    parse_spotify_playlist_id,
    fetch_spotify_playlist_metadata,
    resolve_spotify_tracks_batch,
)

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/playlists", tags=["playlists"])

class CreatePlaylistRequest(BaseModel):
    title: str = Field(..., min_length=1, max_length=255)
    description: Optional[str] = Field("", max_length=1000)
    is_public: Optional[bool] = False
    cover_url: Optional[str] = Field("", max_length=2048)

class UpdatePlaylistRequest(BaseModel):
    title: Optional[str] = Field(None, min_length=1, max_length=255)
    description: Optional[str] = Field(None, max_length=1000)
    is_public: Optional[bool] = None
    cover_url: Optional[str] = Field(None, max_length=2048)

class AddSongRequest(BaseModel):
    id: str = Field(..., min_length=1, max_length=100)
    title: str = Field(..., min_length=1, max_length=255)
    artist: str = Field(..., min_length=1, max_length=255)
    album: Optional[str] = Field("", max_length=255)
    coverUrl: Optional[str] = Field("", max_length=2048)
    streamUrl: Optional[str] = Field("", max_length=2048)
    source: Optional[str] = Field("saavn", max_length=50)
    duration: Optional[int] = Field(0, ge=0, le=86400)

class SpotifyPreviewRequest(BaseModel):
    url: str = Field(..., min_length=10, max_length=500)

class SpotifyImportRequest(BaseModel):
    url: str = Field(..., min_length=10, max_length=500)
    custom_title: Optional[str] = Field(None, max_length=255)

@router.get("/")
async def get_user_playlists(
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    playlists = await PlaylistRepository.get_user_playlists(db, user.id)
    return [
        {
            "id": str(p.id),
            "title": p.title,
            "description": p.description,
            "cover_url": p.cover_url,
            "is_public": p.is_public,
            "created_at": p.created_at.isoformat() if p.created_at else None,
            "track_count": len(p.tracks),
            "tracks": [
                {
                    "id": t.track_id,
                    "title": t.title,
                    "artist": t.artist,
                    "album": t.album,
                    "coverUrl": t.artwork_url,
                    "streamUrl": t.stream_url,
                    "source": t.source_type,
                    "duration": t.duration,
                    "position": t.position,
                }
                for t in p.tracks
            ],
        }
        for p in playlists
    ]

@router.post("/")
async def create_user_playlist(
    data: CreatePlaylistRequest,
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    clean_title = data.title.strip() if data.title else "My Playlist"
    if not clean_title:
        clean_title = "My Playlist"

    # Idempotency check: reuse existing playlist with same title if present
    existing = await PlaylistRepository.find_by_title(db, user.id, clean_title)

    if existing:
        return {
            "id": str(existing.id),
            "title": existing.title,
            "description": existing.description,
            "cover_url": existing.cover_url,
            "is_public": existing.is_public,
            "track_count": len(existing.tracks),
            "reused": True,
        }

    playlist = await PlaylistRepository.create_playlist(
        db=db,
        user_id=user.id,
        title=clean_title,
        description=data.description or "",
        cover_url=data.cover_url or "",
        is_public=data.is_public or False,
    )

    return {
        "id": str(playlist.id),
        "title": playlist.title,
        "description": playlist.description,
        "cover_url": playlist.cover_url,
        "is_public": playlist.is_public,
        "track_count": 0,
        "reused": False,
    }

@router.get("/{playlist_id}")
async def get_playlist_by_id(
    playlist_id: str,
    user: Optional[models.User] = Depends(get_current_user_optional),
    db: AsyncSession = Depends(get_db)
):
    try:
        pl_uuid = uuid.UUID(playlist_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid playlist UUID format")

    playlist = await PlaylistRepository.get_by_id(db, pl_uuid, load_tracks=True)

    if not playlist:
        raise HTTPException(status_code=404, detail="Playlist not found")

    if not playlist.is_public:
        if not user:
            raise HTTPException(status_code=401, detail="Authentication required to view private playlist")
        if user.id != playlist.user_id:
            raise HTTPException(status_code=403, detail="You do not have permission to view this playlist")

    return {
        "id": str(playlist.id),
        "title": playlist.title,
        "description": playlist.description,
        "cover_url": playlist.cover_url,
        "is_public": playlist.is_public,
        "created_at": playlist.created_at.isoformat() if playlist.created_at else None,
        "tracks": [
            {
                "id": t.track_id,
                "title": t.title,
                "artist": t.artist,
                "album": t.album,
                "coverUrl": t.artwork_url,
                "streamUrl": t.stream_url,
                "source": t.source_type,
                "duration": t.duration,
                "position": t.position,
            }
            for t in playlist.tracks
        ],
    }

@router.patch("/{playlist_id}")
async def update_playlist(
    playlist_id: str,
    data: UpdatePlaylistRequest,
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    try:
        pl_uuid = uuid.UUID(playlist_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid playlist UUID format")

    playlist = await PlaylistRepository.get_by_id(db, pl_uuid, load_tracks=False)

    if not playlist:
        raise HTTPException(status_code=404, detail="Playlist not found")
    if playlist.user_id != user.id:
        raise HTTPException(status_code=403, detail="You do not have permission to modify this playlist")

    updated = await PlaylistRepository.update_playlist(
        db=db,
        playlist=playlist,
        title=data.title,
        description=data.description,
        cover_url=data.cover_url,
        is_public=data.is_public,
    )
    return {"success": True, "id": str(updated.id), "title": updated.title}

@router.delete("/{playlist_id}")
async def delete_playlist(
    playlist_id: str,
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    try:
        pl_uuid = uuid.UUID(playlist_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid playlist UUID format")

    playlist = await PlaylistRepository.get_by_id(db, pl_uuid, load_tracks=False)

    if not playlist:
        raise HTTPException(status_code=404, detail="Playlist not found")
    if playlist.user_id != user.id:
        raise HTTPException(status_code=403, detail="You do not have permission to modify this playlist")

    await PlaylistRepository.delete_playlist(db, playlist)
    return {"success": True, "message": "Playlist deleted successfully"}

@router.post("/{playlist_id}/songs")
async def add_song_to_playlist(
    playlist_id: str,
    data: AddSongRequest,
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    try:
        pl_uuid = uuid.UUID(playlist_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid playlist UUID format")

    playlist = await PlaylistRepository.get_by_id(db, pl_uuid, load_tracks=True)

    if not playlist:
        raise HTTPException(status_code=404, detail="Playlist not found")
    if playlist.user_id != user.id:
        raise HTTPException(status_code=403, detail="You do not have permission to modify this playlist")

    added = await PlaylistRepository.add_track(
        db=db,
        playlist=playlist,
        track_id=data.id,
        title=data.title,
        artist=data.artist,
        album=data.album or "",
        cover_url=data.coverUrl or "",
        stream_url=data.streamUrl or "",
        source=data.source or "saavn",
        duration=data.duration or 0,
    )

    if not added:
        return {"success": False, "message": "Song already exists in playlist"}

    return {"success": True, "message": "Song added to playlist"}

@router.delete("/{playlist_id}/songs/{song_id}")
async def remove_song_from_playlist(
    playlist_id: str,
    song_id: str,
    user: models.User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    try:
        pl_uuid = uuid.UUID(playlist_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid playlist UUID format")

    playlist = await PlaylistRepository.get_by_id(db, pl_uuid, load_tracks=False)

    if not playlist:
        raise HTTPException(status_code=404, detail="Playlist not found")
    if playlist.user_id != user.id:
        raise HTTPException(status_code=403, detail="You do not have permission to modify this playlist")

    await PlaylistRepository.remove_track(db, playlist.id, song_id)
    return {"success": True, "message": "Song removed from playlist"}

@router.post("/preview-spotify")
@limiter.limit("10/minute")
async def preview_spotify_playlist(request: Request, data: SpotifyPreviewRequest):
    """
    Extracts metadata, cover image, and track count from a Spotify playlist link.
    Works for both logged in users and guests.
    """
    spotify_id = await parse_spotify_playlist_id(data.url)
    if not spotify_id:
        raise HTTPException(
            status_code=400,
            detail="Invalid Spotify link. Format: https://open.spotify.com/playlist/{id} or /album/{id}",
        )

    try:
        metadata = await fetch_spotify_playlist_metadata(spotify_id, raw_url=data.url)
        return {
            "spotify_id": metadata["spotify_id"],
            "title": metadata["title"],
            "description": metadata["description"],
            "cover_url": metadata["cover_url"],
            "thumbnail": metadata["cover_url"],
            "total_tracks": metadata["total_tracks"],
            "track_count": metadata["total_tracks"],
            "sample_tracks": metadata["tracks"][:6],
            "tracks": metadata["tracks"],
        }
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        raise HTTPException(status_code=500, detail="Failed to fetch Spotify playlist")

@router.post("/import-spotify")
@limiter.limit("5/minute")
async def import_spotify_playlist(request: Request, data: SpotifyImportRequest):
    """
    Imports a Spotify playlist by resolving tracks to the Paatu Padava catalog (via Saavn/YouTube).
    Returns complete list of resolved playable tracks for immediate client playback and Supabase cloud saving.
    """
    spotify_id = await parse_spotify_playlist_id(data.url)
    if not spotify_id:
        raise HTTPException(status_code=400, detail="Invalid Spotify playlist or album link")

    try:
        metadata = await fetch_spotify_playlist_metadata(spotify_id, raw_url=data.url)
        tracks_to_import = metadata.get("tracks", [])
        if not tracks_to_import:
            raise HTTPException(status_code=400, detail="The Spotify playlist contains no tracks.")

        # Asynchronously resolve tracks
        resolved_tracks = await resolve_spotify_tracks_batch(tracks_to_import, max_tracks=75)
        playlist_title = (data.custom_title or metadata.get("title") or "Imported Spotify Playlist").strip()

        return {
            "success": True,
            "title": playlist_title,
            "cover_url": metadata.get("cover_url"),
            "imported_count": len(resolved_tracks),
            "total_spotify_tracks": metadata.get("total_tracks", 0),
            "tracks": resolved_tracks,
            "songs": resolved_tracks,
        }

    except HTTPException:
        raise
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        logger.error("Spotify import failed: %s", e)
        raise HTTPException(status_code=500, detail="Import failed")
