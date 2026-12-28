import asyncio
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from services import search_index_writer as writer  # noqa: E402


class _FakeResp:
    def __init__(self, status_code):
        self.status_code = status_code


def test_headers_omit_bearer_for_new_sb_keys():
    sb_headers = writer._headers("sb_secret_example")
    assert sb_headers["apikey"] == "sb_secret_example"
    assert "Authorization" not in sb_headers
    jwt_headers = writer._headers("eyJhbGciOiJIUzI1NiJ9.legacy")
    assert jwt_headers["Authorization"] == "Bearer eyJhbGciOiJIUzI1NiJ9.legacy"


def test_sanitize_song_row_validates_and_normalizes():
    assert writer.sanitize_song_row({"id": "", "title": "Song"}) is None
    assert writer.sanitize_song_row({"id": "abc", "title": ""}) is None
    row = writer.sanitize_song_row(
        {
            "id": "ta_1",
            "title": "Munbe Vaa",
            "artist": "Shreya Ghoshal",
            "album": "Sillunu Oru Kaadhal",
            "source": "jiosaavn",
            "duration": -10,
            "play_count": 4200,
        },
        default_language="Tamil",
    )
    assert row["source"] == "saavn"
    assert row["duration_sec"] == 0
    assert row["popularity"] == 4200
    assert row["language"] == "tamil"


def test_extract_alias_rows_skips_canonical_duplicate():
    aliases = writer.extract_alias_rows(
        {"alt_spellings": ["munbe vaa", {"text": "முன்பே வா", "script": "tamil"}, "munbae vaa"]},
        canonical_title="Munbe Vaa",
        song_id="ta_1",
    )
    assert aliases == [
        {"song_id": "ta_1", "alias_text": "முன்பே வா", "script": "tamil"},
        {"song_id": "ta_1", "alias_text": "munbae vaa", "script": "latin"},
    ]


def test_upsert_and_mark_played_noop_without_env(monkeypatch):
    monkeypatch.delenv("SUPABASE_URL", raising=False)
    monkeypatch.delenv("SUPABASE_SERVICE_ROLE_KEY", raising=False)
    assert asyncio.run(writer.upsert_songs_index([{"id": "1", "title": "Test"}])) == 0
    assert asyncio.run(writer.mark_played_over_30s("evt_1", "user_1")) is False


def test_upsert_songs_and_aliases_posts_to_supabase(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_SERVICE_ROLE_KEY", "service_secret")
    calls = []

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, headers=None, json=None):
            calls.append((url, json))
            return _FakeResp(201)

        async def patch(self, url, params=None, headers=None, json=None):
            calls.append((url, params, json))
            return _FakeResp(204)

    monkeypatch.setattr(writer.httpx, "AsyncClient", _FakeClient)
    count = asyncio.run(
        writer.upsert_songs_index(
            [{"id": "ta_1", "title": "Munbe Vaa", "source": "saavn", "alt_spellings": [{"text": "முன்பே வா", "script": "tamil"}]}]
        )
    )
    assert count == 1
    assert any("songs_index?on_conflict=id" in c[0] for c in calls)
    assert any("song_aliases?on_conflict=song_id,alias_text" in c[0] for c in calls)

    assert asyncio.run(writer.mark_played_over_30s("evt_123", "")) is False
    assert asyncio.run(writer.mark_played_over_30s("evt_123", "user_abc")) is True
    assert calls[-1][1] == {"event_id": "eq.evt_123", "user_id": "eq.user_abc"}
    assert calls[-1][2] == {"played_over_30s": True}
