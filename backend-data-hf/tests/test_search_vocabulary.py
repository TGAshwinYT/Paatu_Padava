import unittest
import sys
import os
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from main import app  # noqa: E402
from connection import get_db  # noqa: E402
from routers import music_catalog  # noqa: E402


class _FakeResult:
    def __init__(self, rows):
        self._rows = rows

    def all(self):
        return self._rows


class _FakeDb:
    def __init__(self, rows_by_call=None):
        self._rows_by_call = rows_by_call or []
        self._idx = 0

    async def execute(self, *_args, **_kwargs):
        if self._idx < len(self._rows_by_call):
            rows = self._rows_by_call[self._idx]
            self._idx += 1
            return _FakeResult(rows)
        return _FakeResult([])


async def _override_get_db():
    yield _FakeDb()


class TestSearchVocabulary(unittest.TestCase):
    def setUp(self):
        music_catalog._VOCAB_CACHE["expires_at"] = 0.0
        music_catalog._VOCAB_CACHE["entries"] = []
        app.dependency_overrides[get_db] = _override_get_db
        self._prev_limiter = app.state.limiter.enabled
        app.state.limiter.enabled = False
        self.client = TestClient(app)

    def tearDown(self):
        app.dependency_overrides.pop(get_db, None)
        app.state.limiter.enabled = self._prev_limiter

    def test_vocabulary_endpoint_returns_entries_etag_and_304(self):
        resp = self.client.get("/api/search/vocabulary")
        self.assertEqual(resp.status_code, 200)
        data = resp.json()
        self.assertIsInstance(data.get("version"), str)
        self.assertGreaterEqual(len(data["version"]), 8)
        self.assertTrue(len(data.get("entries", [])) > 0)
        first = data["entries"][0]
        self.assertIn("type", first)
        self.assertIn("weight", first)

        etag = resp.headers.get("etag")
        self.assertTrue(etag)
        self.assertIn("max-age=3600", resp.headers.get("cache-control", ""))

        cached_resp = self.client.get("/api/search/vocabulary", headers={"If-None-Match": etag})
        self.assertEqual(cached_resp.status_code, 304)

    def test_vocabulary_rate_limiter_registered(self):
        route_limit_keys = set(app.state.limiter._route_limits.keys())
        self.assertTrue(
            any("get_search_vocabulary" in k for k in route_limit_keys),
            f"Expected rate limiter on get_search_vocabulary, got {route_limit_keys}",
        )

    def test_vocabulary_includes_db_history_and_artists(self):
        async def _db_with_rows():
            yield _FakeDb(
                [
                    [("yt_1", "Rowdy Baby", "Dhanush, Dhee")],
                    [("yt_2", "Why This Kolaveri Di", "Dhanush")],
                    [],
                    [],
                    [("art_1", "Ilaiyaraaja")],
                ]
            )

        app.dependency_overrides[get_db] = _db_with_rows
        resp = self.client.get("/api/search/vocabulary")
        self.assertEqual(resp.status_code, 200)
        texts = {e["text"] for e in resp.json().get("entries", [])}
        self.assertIn("Rowdy Baby", texts)
        self.assertIn("Why This Kolaveri Di", texts)
        self.assertIn("Ilaiyaraaja", texts)


if __name__ == "__main__":
    unittest.main()
