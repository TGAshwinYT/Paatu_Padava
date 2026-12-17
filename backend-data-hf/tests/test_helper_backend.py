import asyncio
import json
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

os.environ.setdefault("JWT_SECRET", "ci_testing_jwt_secret_minimum_32_characters_long")
os.environ.setdefault("SUPABASE_JWT_SECRET", "ci_testing_supabase_jwt_secret_minimum_32_characters")
os.environ.setdefault("DATABASE_URL", "postgresql://mock_user:mock_pass@localhost:5432/mock_db")

from fastapi.testclient import TestClient  # noqa: E402
from main import app  # noqa: E402
from services import home_feed  # noqa: E402
from services.http_client import (  # noqa: E402
    close_shared_http_client,
    get_shared_http_client,
    init_shared_http_client,
)


class _FakeRedis:
    def __init__(self):
        self.store = {}

    async def get(self, key):
        return self.store.get(key)

    async def setex(self, key, ttl, value):
        self.store[key] = value


class TestHelperBackendUpgrades(unittest.TestCase):
    def test_shared_http_client_lifecycle_and_fallback(self):
        async def _run():
            # Fallback works cleanly outside lifespan
            async with get_shared_http_client() as fallback:
                self.assertFalse(fallback.is_closed)

            # Inside lifespan init, returns the same pooled client and closes cleanly
            c1 = await init_shared_http_client()
            async with get_shared_http_client() as borrowed:
                self.assertIs(borrowed, c1)
            await close_shared_http_client()
            self.assertTrue(c1.is_closed)

        asyncio.run(_run())

    def test_segmented_home_feed_avoids_user_leak_and_survives_partial_timeout(self):
        async def _run():
            redis = _FakeRedis()
            user_a = SimpleNamespace(id="user_a", preferred_languages="tamil,english")
            user_b = SimpleNamespace(id="user_b", preferred_languages="english,tamil")
            db = AsyncMock()

            async def fake_yt_trending(region="Tamil"):
                if region == "English":
                    raise asyncio.TimeoutError("simulated English timeout")
                return [{"id": "t1", "title": "Arabic Kuthu", "artist": "Anirudh"}]

            with patch("services.home_feed.youtube.get_trending_youtube", side_effect=fake_yt_trending), \
                 patch("services.home_feed.saavn.search_saavn_direct", AsyncMock(return_value=[{"id": "s1", "title": "New Song", "artist": "Artist"}])), \
                 patch("services.home_feed.saavn.search_saavn_albums_direct", AsyncMock(return_value=[])), \
                 patch("services.home_feed.personal_recommender.get_personal_recommendations", side_effect=lambda uid, **kw: [{"id": f"p_{uid}", "title": f"Personal {uid}", "artist": "Artist"}]):
                feed_a = await home_feed.get_consolidated_home_feed_data(None, user_a, db, redis)
                feed_b = await home_feed.get_consolidated_home_feed_data(None, user_b, db, redis)
                feed_hi = await home_feed.get_consolidated_home_feed_data("hindi", user_a, db, redis)

            # Regional cache is shared across user_a & user_b under sorted v6 key,
            # while madeForYou stays isolated per user.
            self.assertIn("home_feed_regional_v6_english_tamil", redis.store)
            self.assertIn("home_feed_regional_v6_hindi", redis.store)
            self.assertEqual(feed_a["madeForYou"][0]["id"], "p_user_a")
            self.assertEqual(feed_b["madeForYou"][0]["id"], "p_user_b")
            self.assertTrue(len(feed_a["trending"]) >= 1)
            self.assertEqual(feed_hi["language"], "Hindi")

        asyncio.run(_run())

    def test_recommendations_skips_youtube_fallback_and_respects_readiness(self):
        client = TestClient(app)
        prev_ready = getattr(app.state, "recommender_ready", True)
        app.state.recommender_ready = False
        try:
            with patch("routers.music_catalog.youtube.get_related_songs", AsyncMock(side_effect=AssertionError("YouTube fallback must not run"))), \
                 patch("routers.music_catalog.recommendation_graph.get_recommendations", return_value=[]):
                res = client.get("/api/music/recommendations/unknown_song_123")
                self.assertEqual(res.status_code, 200)
                self.assertEqual(res.json(), [])

                alias_res = client.get("/api/music/related/unknown_song_123")
                self.assertEqual(alias_res.status_code, 200)
                self.assertEqual(alias_res.json(), [])
        finally:
            app.state.recommender_ready = prev_ready

    def test_ready_endpoint_exposes_warmup_flags(self):
        client = TestClient(app)
        prev_limiter = app.state.limiter.enabled
        app.state.limiter.enabled = False
        try:
            with patch("main.check_db_connection", AsyncMock(return_value=True)), \
                 patch("main.check_redis_connection", AsyncMock(return_value=True)), \
                 patch.object(app.state, "trie_ready", True, create=True), \
                 patch.object(app.state, "recommender_ready", False, create=True):
                res = client.get("/api/ready")
                self.assertEqual(res.status_code, 200)
                body = res.json()
                self.assertTrue(body["trie_ready"])
                self.assertFalse(body["recommender_ready"])
        finally:
            app.state.limiter.enabled = prev_limiter


if __name__ == "__main__":
    unittest.main()
