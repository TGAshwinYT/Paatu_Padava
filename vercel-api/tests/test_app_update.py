import json
import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from api import index  # noqa: E402


SAMPLE_RELEASES = [
    {
        "tag_name": "v3.2.0+15",
        "name": "Paatu Padava 3.2.0",
        "body": "- Faster lyric search\n- Vercel update fallback",
        "draft": False,
        "prerelease": False,
        "published_at": "2026-12-28T10:00:00Z",
        "assets": [
            {"id": 101, "name": "paatu-universal.apk", "size": 52_428_800},
        ],
    }
]


class _FakeResp:
    def __init__(self, status_code, payload=None, headers=None):
        self.status_code = status_code
        self._payload = payload
        self.headers = headers or {}

    def json(self):
        return self._payload


def _patch_github(monkeypatch, get_fn):
    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def get(self, url, headers=None):
            return await get_fn(url, headers)

        async def post(self, url, headers=None, json=None):
            return _FakeResp(503, {})

    monkeypatch.setattr(index.httpx, "AsyncClient", _FakeClient)


def test_missing_token_returns_503_not_false_no_update(monkeypatch):
    monkeypatch.delenv("PRIVATE_RELEASES_TOKEN", raising=False)
    monkeypatch.delenv("UPSTASH_REDIS_REST_URL", raising=False)
    client = TestClient(index.app)
    resp = client.get("/api/app-update?current=3.0.0&build=8&platform=android")
    assert resp.status_code == 503


def test_healthy_check_and_download_redirect(monkeypatch):
    monkeypatch.setenv("PRIVATE_RELEASES_TOKEN", "ghp_fake")
    monkeypatch.delenv("UPSTASH_REDIS_REST_URL", raising=False)

    async def fake_get(url, headers=None):
        if "/releases?" in url:
            return _FakeResp(200, SAMPLE_RELEASES)
        return _FakeResp(302, headers={"location": "https://objects.githubusercontent.com/signed.apk"})

    _patch_github(monkeypatch, fake_get)
    client = TestClient(index.app)

    check = client.get("/api/app-update?current=3.0.0&build=8&platform=android")
    assert check.status_code == 200
    body = check.json()
    assert body["update_available"] is True
    assert body["latest_version"] == "3.2.0"
    assert "v3.2.0%2B15" in body["download_url"]

    dl_path = body["download_url"].split("/api/", 1)[1]
    dl = client.get(f"/api/{dl_path}", follow_redirects=False)
    assert dl.status_code == 302
    assert dl.headers["location"] == "https://objects.githubusercontent.com/signed.apk"


def test_github_failure_serves_stale_backup_from_redis(monkeypatch):
    monkeypatch.setenv("PRIVATE_RELEASES_TOKEN", "ghp_fake")
    monkeypatch.setenv("UPSTASH_REDIS_REST_URL", "https://redis.fake")
    monkeypatch.setenv("UPSTASH_REDIS_REST_TOKEN", "tok")

    async def fake_redis(cmd):
        if cmd[0] == "GET" and "stale" in cmd[1]:
            return json.dumps(SAMPLE_RELEASES)
        return None

    async def fake_get(url, headers=None):
        return _FakeResp(500, {"message": "boom"})

    monkeypatch.setattr(index, "_redis_cmd", fake_redis)
    _patch_github(monkeypatch, fake_get)

    client = TestClient(index.app)
    resp = client.get("/api/app-update?current=3.0.0&build=8&platform=android")
    assert resp.status_code == 200
    assert resp.json()["latest_version"] == "3.2.0"


def test_github_failure_without_backup_returns_503(monkeypatch):
    monkeypatch.setenv("PRIVATE_RELEASES_TOKEN", "ghp_fake")
    monkeypatch.setenv("UPSTASH_REDIS_REST_URL", "https://redis.fake")
    monkeypatch.setenv("UPSTASH_REDIS_REST_TOKEN", "tok")

    async def fake_redis(cmd):
        return None  # Simulates Redis miss or outage

    async def fake_get(url, headers=None):
        return _FakeResp(502, {})

    monkeypatch.setattr(index, "_redis_cmd", fake_redis)
    _patch_github(monkeypatch, fake_get)

    client = TestClient(index.app)
    resp = client.get("/api/app-update?current=3.0.0&build=8&platform=android")
    assert resp.status_code == 503


def test_search_unconfigured_returns_503(monkeypatch):
    monkeypatch.delenv("SUPABASE_URL", raising=False)
    monkeypatch.delenv("SUPABASE_ANON_KEY", raising=False)
    client = TestClient(index.app)
    resp = client.get("/music/search?q=munbe+vaa")
    assert resp.status_code == 503


def test_search_queries_supabase_rpc_readonly(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_ANON_KEY", "anon_key_only")
    monkeypatch.delenv("UPSTASH_REDIS_REST_URL", raising=False)

    captured = {}

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, headers=None, json=None):
            captured["url"] = url
            captured["payload"] = json
            return _FakeResp(200, [{"id": "ta_1", "title": "Munbe Vaa", "source": "saavn"}])

    monkeypatch.setattr(index.httpx, "AsyncClient", _FakeClient)
    client = TestClient(index.app)
    resp = client.get("/music/search?q=munbe+vaa&language=tamil&limit=5")
    assert resp.status_code == 200
    assert resp.json()["songs"][0]["title"] == "Munbe Vaa"
    assert captured["url"].endswith("/rest/v1/rpc/search_songs_index")
    assert captured["payload"] == {"p_query": "munbe vaa", "p_language": "tamil", "p_limit": 5}

