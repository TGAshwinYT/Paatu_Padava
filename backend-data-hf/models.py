from sqlalchemy import Column, String, DateTime, ForeignKey, Table, Integer, UniqueConstraint, Boolean, Index
from sqlalchemy.dialects.postgresql import UUID
from sqlalchemy.orm import relationship
from sqlalchemy.sql import func
import uuid
from base import Base

# 3. User Followed Artists (Mapping Table)
user_followed_artists = Table(
    "user_followed_artists",
    Base.metadata,
    Column("user_id", UUID(as_uuid=True), ForeignKey("users.id"), primary_key=True),
    Column("artist_id", String(100), ForeignKey("artists.id"), primary_key=True),
    Column("followed_at", DateTime(timezone=True), server_default=func.now()),
)

class User(Base):
    __tablename__ = "users"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    username = Column(String(50), unique=True, index=True, nullable=False)
    email = Column(String(255), unique=True, index=True, nullable=False)
    hashed_password = Column(String, nullable=True)
    google_id = Column(String, unique=True, index=True, nullable=True)
    supabase_uid = Column(String(100), unique=True, index=True, nullable=True)
    avatar_url = Column(String, nullable=True)
    is_verified = Column(Boolean, default=False)
    verification_token = Column(String, nullable=True)
    token_version = Column(Integer, default=1, nullable=False, server_default="1")
    favorite_artists = Column(String, default="[]") # JSON string of artist names
    preferred_languages = Column(String, default="[]") # JSON string of language names
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    
    followed_artists = relationship("Artist", secondary=user_followed_artists, back_populates="followers")
    history = relationship("ListeningHistory", back_populates="user", cascade="all, delete-orphan")
    liked_songs = relationship("LikedSong", back_populates="user", cascade="all, delete-orphan")
    search_history = relationship("SearchHistory", back_populates="user", cascade="all, delete-orphan")
    search_click_history = relationship("SearchClickHistory", back_populates="user", cascade="all, delete-orphan")
    playlists = relationship("Playlist", back_populates="user", cascade="all, delete-orphan")

class Artist(Base):
    __tablename__ = "artists"

    id = Column(String(100), primary_key=True) # JioSaavn Artist ID
    name = Column(String(255), nullable=False)
    image_url = Column(String)

    followers = relationship("User", secondary=user_followed_artists, back_populates="followed_artists")

class ListeningHistory(Base):
    __tablename__ = "listening_history"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(UUID(as_uuid=True), ForeignKey("users.id"), index=True)
    yt_video_id = Column(String(100), nullable=False)
    title = Column(String(255))
    artist = Column(String(255))
    cover_url = Column(String)
    audio_url = Column(String)
    language = Column(String(50), nullable=True)
    played_at = Column(DateTime(timezone=True), server_default=func.now(), index=True)

    __table_args__ = (
        Index('ix_user_played_at', 'user_id', 'played_at'),
    )

    user = relationship("User", back_populates="history")

class SearchHistory(Base):
    __tablename__ = "search_history"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(UUID(as_uuid=True), ForeignKey("users.id"))
    query = Column(String(255), nullable=False)
    searched_at = Column(DateTime(timezone=True), server_default=func.now())

    user = relationship("User", back_populates="search_history")

class SearchClickHistory(Base):
    __tablename__ = "search_click_history"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(UUID(as_uuid=True), ForeignKey("users.id"))
    yt_video_id = Column(String(100), nullable=False)
    title = Column(String(255))
    artist = Column(String(255))
    cover_url = Column(String)
    audio_url = Column(String)
    language = Column(String(50), nullable=True)
    clicked_at = Column(DateTime(timezone=True), server_default=func.now())

    user = relationship("User", back_populates="search_click_history")


class CollectiveSearchRewrite(Base):
    __tablename__ = "collective_search_rewrites"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    query_key = Column(String(220), index=True, nullable=False)
    title = Column(String(255), nullable=False)
    click_count = Column(Integer, default=1, nullable=False, server_default="1")
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())

    __table_args__ = (UniqueConstraint("query_key", "title", name="uq_collective_query_title"),)

class LikedSong(Base):
    __tablename__ = "liked_songs"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(UUID(as_uuid=True), ForeignKey("users.id"), nullable=False)
    yt_video_id = Column(String(100), nullable=False) # YouTube Video ID
    title = Column(String(255), nullable=False)
    artist = Column(String(255), nullable=False)
    cover_url = Column(String)
    audio_url = Column(String)
    language = Column(String(50), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    # Ensure a user can only like a song once
    __table_args__ = (UniqueConstraint("user_id", "yt_video_id", name="uq_user_song"),)

    user = relationship("User", back_populates="liked_songs")

class Playlist(Base):
    __tablename__ = "playlists"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    title = Column(String(255), nullable=False)
    description = Column(String, default="")
    cover_url = Column(String, default="")
    external_id = Column(String, nullable=True)
    is_public = Column(Boolean, default=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())

    __table_args__ = (
        UniqueConstraint("user_id", "title", name="uq_user_playlist_title"),
    )

    tracks = relationship("PlaylistTrack", back_populates="playlist", cascade="all, delete-orphan", order_by="PlaylistTrack.position")
    user = relationship("User", back_populates="playlists")

class PlaylistTrack(Base):
    __tablename__ = "playlist_tracks"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    playlist_id = Column(UUID(as_uuid=True), ForeignKey("playlists.id", ondelete="CASCADE"), nullable=False)
    track_id = Column(String(100), nullable=False)
    title = Column(String(255), nullable=False)
    artist = Column(String(255), nullable=False)
    album = Column(String(255), default="")
    artwork_url = Column(String, default="")
    stream_url = Column(String, default="")
    source_type = Column(String(50), default="saavn")
    duration = Column(Integer, default=0)
    position = Column(Integer, default=0)
    added_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        UniqueConstraint("playlist_id", "track_id", name="uq_playlist_track"),
    )

    playlist = relationship("Playlist", back_populates="tracks")

