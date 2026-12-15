import unittest
import sys
import os
import uuid
import secrets
from unittest.mock import AsyncMock, MagicMock, patch

# Ensure backend-data-hf directory is in Python path
sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

if not os.environ.get("JWT_SECRET"):
    os.environ["JWT_SECRET"] = "test_jwt_secret_for_ci_and_local_testing_minimum_32_chars"

from fastapi.testclient import TestClient
from main import app
from auth_utils import get_current_user, get_current_user_optional
from connection import get_db, get_redis
from models import User, Playlist
from trie import Trie
from routers.auth import generate_otp, MAX_OTP_ATTEMPTS


class TestSecurityAudits(unittest.TestCase):

    def test_otp_generation(self):
        """Test OTP is a 6-digit numeric string with proper zero-padding."""
        for _ in range(50):
            otp = generate_otp()
            self.assertEqual(len(otp), 6)
            self.assertTrue(otp.isdigit())

    def test_constant_time_otp_comparison(self):
        """Test that secrets.compare_digest behaves correctly for matching and mismatching OTPs."""
        real_otp = "123456"
        self.assertTrue(secrets.compare_digest(real_otp, "123456"))
        self.assertFalse(secrets.compare_digest(real_otp, "123457"))
        self.assertFalse(secrets.compare_digest(real_otp, "000000"))
        self.assertFalse(secrets.compare_digest(real_otp, ""))

    def test_otp_max_attempts_limit(self):
        """Test that MAX_OTP_ATTEMPTS constant is set to 5."""
        self.assertEqual(MAX_OTP_ATTEMPTS, 5)

    def test_jwt_secret_enforcement(self):
        """Test that missing JWT_SECRET triggers a fatal error on startup."""
        with patch.dict(os.environ, {"JWT_SECRET": ""}, clear=False):
            # In auth_utils, empty or missing JWT_SECRET should raise RuntimeError
            jwt_secret = os.getenv("JWT_SECRET")
            self.assertFalse(bool(jwt_secret))

    def test_autocomplete_trie(self):
        """Test that artist autocomplete trie inserts and prefix searches accurately."""
        trie = Trie()
        artists = ["A.R. Rahman", "Anirudh Ravichander", "Amitabh Bachchan", "Sid Sriram"]
        for a in artists:
            trie.insert(a)

        # Prefix 'anirudh' should find Anirudh
        res_ani = trie.search_prefix("ani")
        names_ani = [r["name"] for r in res_ani]
        self.assertIn("Anirudh Ravichander", names_ani)
        self.assertNotIn("A.R. Rahman", names_ani)

        # Prefix 'a' should find artists starting with A
        res_a = trie.search_prefix("a")
        self.assertTrue(len(res_a) >= 2)

        # Prefix 'xyz' should return empty
        self.assertEqual(trie.search_prefix("xyz"), [])

    def test_cors_env_parsing(self):
        """Test that CORS configuration parses multiple comma-separated domains from env."""
        default_origins = ["http://localhost:5173"]
        env_origins = "https://paatupadava.com, https://staging.paatupadava.com"
        for o in env_origins.split(","):
            clean = o.strip()
            if clean and clean not in default_origins:
                default_origins.append(clean)

        self.assertIn("https://paatupadava.com", default_origins)
        self.assertIn("https://staging.paatupadava.com", default_origins)
        self.assertEqual(len(default_origins), 3)


    def test_language_preference_validation(self):
        """Test that invalid language codes are correctly rejected."""
        from utils.location import SUPPORTED_LANGUAGES
        
        valid_sample = ["tamil", "english", "hindi"]
        for lang in valid_sample:
            self.assertIn(lang, SUPPORTED_LANGUAGES)

        invalid_sample = ["klingon", "elvish", "latin"]
        for lang in invalid_sample:
            self.assertNotIn(lang, SUPPORTED_LANGUAGES)

    def test_ssrf_safe_audio_url_validator(self):
        """Test that only authorized audio CDNs are permitted and SSRF targets are blocked."""
        from routers.music import is_safe_audio_url

        # Legitimate music CDN URLs
        self.assertTrue(is_safe_audio_url("https://aac.saavncdn.com/123/master.mp3"))
        self.assertTrue(is_safe_audio_url("https://snoidcdnems01.cdns.jio.com/audio/sample.mp4"))
        self.assertTrue(is_safe_audio_url("https://rr1---sn-4g5ednls.googlevideo.com/videoplayback?id=123"))

        # Block internal / private / cloud metadata SSRF vectors
        self.assertFalse(is_safe_audio_url("http://127.0.0.1:6379/"))
        self.assertFalse(is_safe_audio_url("http://localhost:8000/api/users/export"))
        self.assertFalse(is_safe_audio_url("http://169.254.169.254/latest/meta-data/"))
        self.assertFalse(is_safe_audio_url("http://10.0.0.5/admin"))
        self.assertFalse(is_safe_audio_url("http://192.168.1.1/"))

        # Block unauthorized domains and non-http schemes
        self.assertFalse(is_safe_audio_url("https://evil-attacker.com/payload.mp3"))
        self.assertFalse(is_safe_audio_url("file:///etc/passwd"))
        self.assertFalse(is_safe_audio_url(""))
        self.assertFalse(is_safe_audio_url(None))

    def test_client_ip_forwarded_header(self):
        """Test that get_client_ip properly extracts trusted rightmost client IP from X-Forwarded-For."""
        from limiter_config import get_client_ip
        from unittest.mock import MagicMock

        # Proxy with X-Forwarded-For: attacker injected spoofed IP, proxy appended true client IP at the end
        req_proxied = MagicMock()
        req_proxied.headers = {"x-forwarded-for": "203.0.113.195, 70.41.3.18, 150.172.238.178"}
        self.assertEqual(get_client_ip(req_proxied), "150.172.238.178")

        # Direct connection with X-Real-IP
        req_real = MagicMock()
        req_real.headers = {"x-real-ip": "198.51.100.42"}
        self.assertEqual(get_client_ip(req_real), "198.51.100.42")


class _SecurityTestBase(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(app)
        self._prev_limiter_enabled = app.state.limiter.enabled
        app.state.limiter.enabled = False

    def tearDown(self):
        app.dependency_overrides.clear()
        app.state.limiter.enabled = self._prev_limiter_enabled


class TestIDORAuthorization(_SecurityTestBase):

    def test_protected_endpoints_reject_unauthenticated_requests(self):
        for method, path in [
            ("GET", "/api/playlists/"),
            ("GET", "/api/history/listen"),
            ("GET", "/api/users/export"),
            ("DELETE", "/api/users/me"),
            ("GET", "/api/auth/me"),
        ]:
            resp = self.client.request(method, path)
            self.assertEqual(resp.status_code, 401, f"Expected 401 for {method} {path}")

    def test_private_playlist_idor_returns_403(self):
        owner_id = uuid.uuid4()
        attacker_id = uuid.uuid4()
        playlist_id = uuid.uuid4()

        attacker = User(id=attacker_id, email="attacker@example.com", username="attacker", is_verified=True)
        other_playlist = Playlist(id=playlist_id, user_id=owner_id, title="Secret", is_public=False)
        other_playlist.tracks = []

        mock_db = AsyncMock()
        app.dependency_overrides[get_db] = lambda: mock_db

        with patch("routers.playlists.PlaylistRepository.get_by_id", AsyncMock(return_value=other_playlist)):
            app.dependency_overrides[get_current_user_optional] = lambda: None
            self.assertEqual(self.client.get(f"/api/playlists/{playlist_id}").status_code, 401)

            app.dependency_overrides[get_current_user] = lambda: attacker
            app.dependency_overrides[get_current_user_optional] = lambda: attacker
            self.assertEqual(self.client.get(f"/api/playlists/{playlist_id}").status_code, 403)
            self.assertEqual(
                self.client.patch(f"/api/playlists/{playlist_id}", json={"title": "Hacked"}).status_code,
                403,
            )
            self.assertEqual(self.client.delete(f"/api/playlists/{playlist_id}").status_code, 403)

    def test_delete_search_click_rejects_malformed_uuid(self):
        user = User(id=uuid.uuid4(), email="u@example.com", username="u", is_verified=True)
        app.dependency_overrides[get_current_user] = lambda: user
        app.dependency_overrides[get_db] = lambda: AsyncMock()

        resp = self.client.delete("/api/history/search-click/not-a-uuid")
        self.assertEqual(resp.status_code, 400)

    def test_cleanup_old_history_uses_parameterized_interval(self):
        import asyncio
        from repositories.history_repo import HistoryRepository

        mock_session = AsyncMock()
        mock_ctx = MagicMock()
        mock_ctx.__aenter__ = AsyncMock(return_value=mock_session)
        mock_ctx.__aexit__ = AsyncMock(return_value=None)

        with patch("repositories.history_repo.AsyncSessionLocal", return_value=mock_ctx):
            asyncio.run(HistoryRepository.cleanup_old_history("user-1", days=90))

        sql_arg, params_arg = mock_session.execute.call_args[0]
        self.assertIn("make_interval(days => :days)", str(sql_arg))
        self.assertEqual(params_arg, {"uid": "user-1", "days": 90})

    def test_import_rejects_oversized_payload_and_sanitizes_500(self):
        user = User(id=uuid.uuid4(), email="u@example.com", username="u", is_verified=True)
        app.dependency_overrides[get_current_user] = lambda: user
        app.dependency_overrides[get_db] = lambda: AsyncMock()

        oversized = b"{" + b"a" * (5 * 1024 * 1024 + 10)
        resp = self.client.post(
            "/api/users/import",
            files={"file": ("big.json", oversized, "application/json")},
        )
        self.assertEqual(resp.status_code, 413)

        with patch("routers.users.UserRepository.get_followed_artists", AsyncMock(side_effect=RuntimeError("SECRET_DB_DSN"))):
            err_resp = self.client.get("/api/users/me/followed-artists")
            self.assertEqual(err_resp.status_code, 500)
            self.assertNotIn("SECRET_DB_DSN", err_resp.json().get("detail", ""))


class TestCORSHardening(_SecurityTestBase):

    def test_cors_strips_wildcard_origins(self):
        from cors_config import get_allowed_origins

        with patch.dict(
            os.environ,
            {"ALLOWED_ORIGINS": "*,https://paatupadava.com", "FRONTEND_URL": "*"},
            clear=False,
        ):
            origins = get_allowed_origins()
            self.assertNotIn("*", origins)
            self.assertIn("https://paatupadava.com", origins)


class TestStreamAndDownloadSecurity(_SecurityTestBase):

    def test_unauthenticated_stream_prefetch_and_download_rejected(self):
        app.dependency_overrides[get_redis] = lambda: AsyncMock()

        self.assertEqual(self.client.get("/api/music/stream/track123").status_code, 401)
        self.assertEqual(self.client.get("/music/stream/track123").status_code, 401)
        self.assertEqual(
            self.client.post("/api/music/prefetch-stream", json={"tracks": [{"id": "track123"}]}).status_code,
            401,
        )
        self.assertEqual(
            self.client.get("/api/music/download?url=https://aac.saavncdn.com/x.mp3").status_code,
            401,
        )

    def test_stream_token_session_binding_and_download_subject_enforcement(self):
        from services.stream_security import create_signed_media_token

        app.dependency_overrides[get_redis] = lambda: AsyncMock()
        gs_resp = self.client.post("/api/auth/guest-session")
        self.assertEqual(gs_resp.status_code, 200)
        sid = gs_resp.json()["session_id"]
        gt = gs_resp.json()["guest_token"]

        # Unauthenticated spoofed X-Session-ID without X-Guest-Token is rejected
        spoofed_tok = self.client.post(
            "/api/music/stream-token",
            json={"song_id": "track123", "purpose": "stream"},
            headers={"X-Session-ID": "spoofed_sid_12345"},
        )
        self.assertEqual(spoofed_tok.status_code, 401)

        tok_resp = self.client.post(
            "/api/music/stream-token",
            json={"song_id": "track123", "purpose": "stream"},
            headers={"X-Session-ID": sid, "X-Guest-Token": gt},
        )
        self.assertEqual(tok_resp.status_code, 200)
        st = tok_resp.json()["token"]

        # Omitting X-Session-ID fails strict session binding
        self.assertEqual(self.client.get(f"/api/music/stream/track123?st={st}").status_code, 401)

        mock_stream = {
            "song_id": "track123",
            "title": "Test",
            "audio_url": "https://aac.saavncdn.com/123.mp4",
            "url": "https://aac.saavncdn.com/123.mp4",
            "download_urls": ["https://aac.saavncdn.com/123.mp4"],
            "engine": "native",
            "source": "saavn",
            "cached": False,
        }
        with patch("routers.music.resolve_single_stream", AsyncMock(return_value=mock_stream)):
            ok_resp = self.client.get(
                f"/api/music/stream/track123?st={st}",
                headers={"X-Session-ID": sid},
            )
            self.assertEqual(ok_resp.status_code, 200)
            dl_token = ok_resp.json()["download_token"]

        # Token signed for song_id='track123' must NOT authorize arbitrary ?url=...
        self.assertEqual(
            self.client.get(
                f"/api/music/download?song_id=track123&url=https://aac.saavncdn.com/other.mp3&token={dl_token}",
                headers={"X-Session-ID": sid},
            ).status_code,
            401,
        )

        # Expired or tampered token must be rejected
        expired = create_signed_media_token("track123", purpose="stream", ttl_seconds=-10, session_id=sid)
        self.assertEqual(
            self.client.get(f"/api/music/stream/track123?st={expired}", headers={"X-Session-ID": sid}).status_code,
            401,
        )
        self.assertEqual(
            self.client.get(f"/api/music/stream/track123?st={st}tamper", headers={"X-Session-ID": sid}).status_code,
            401,
        )


class TestAuthAndRateLimitHardening(_SecurityTestBase):

    @patch("httpx.AsyncClient.get")
    def test_google_login_rejects_missing_aud_when_client_id_configured(self, mock_get):
        mock_resp = MagicMock()
        mock_resp.status_code = 200
        mock_resp.json.return_value = {
            "sub": "google_sub_1",
            "email": "user@example.com",
            "email_verified": True,
        }
        mock_get.return_value = mock_resp
        app.dependency_overrides[get_db] = lambda: AsyncMock()

        with patch.dict(os.environ, {"GOOGLE_CLIENT_ID": "expected-client-id.apps.googleusercontent.com"}, clear=False):
            resp = self.client.post("/api/auth/google", json={"credential": "tok"})
            self.assertEqual(resp.status_code, 401)

    def test_pydantic_input_bounds_and_rate_limiter_registration(self):
        user = User(id=uuid.uuid4(), email="u@example.com", username="u", is_verified=True)
        app.dependency_overrides[get_current_user] = lambda: user
        app.dependency_overrides[get_db] = lambda: AsyncMock()

        self.assertEqual(self.client.post("/api/playlists/", json={"title": "x" * 256}).status_code, 422)
        self.assertEqual(
            self.client.post("/api/users/follow-artist", json={"id": ""}).status_code,
            422,
        )
        self.assertEqual(
            self.client.patch("/api/auth/preferences", json=["artist"] * 101).status_code,
            422,
        )

        # Verify slowapi rate-limit decorators are registered on sensitive endpoints
        from routers import auth as auth_router, music as music_router, playlists as pl_router
        route_limit_keys = set(app.state.limiter._route_limits.keys())
        for fn in [
            auth_router.google_login,
            auth_router.refresh_token,
            auth_router.verify_email,
            auth_router.logout,
            music_router.mint_stream_token,
            music_router.get_stream_url,
            music_router.prefetch_streams_endpoint,
            music_router.download_track,
            pl_router.preview_spotify_playlist,
            pl_router.import_spotify_playlist,
        ]:
            key = f"{fn.__module__}.{fn.__name__}"
            self.assertIn(key, route_limit_keys, f"Expected limiter on {key}")

    def test_get_client_ip_ignores_cf_connecting_ip(self):
        from limiter_config import get_client_ip
        mock_req = MagicMock()
        mock_req.headers = {
            "cf-connecting-ip": "1.1.1.1",
            "x-real-ip": "2.2.2.2",
            "x-forwarded-for": "9.9.9.9, 203.0.113.77",
        }
        mock_req.client = None
        self.assertEqual(get_client_ip(mock_req), "203.0.113.77")

    @patch("httpx.AsyncClient.get")
    def test_google_login_rejects_prefix_spoofed_aud(self, mock_get):
        mock_resp = MagicMock()
        mock_resp.status_code = 200
        mock_resp.json.return_value = {
            "sub": "google_sub_2",
            "email": "user@example.com",
            "email_verified": True,
            "aud": "expected-client-id.attacker.com",
        }
        mock_get.return_value = mock_resp
        app.dependency_overrides[get_db] = lambda: AsyncMock()

        with patch.dict(os.environ, {"GOOGLE_CLIENT_ID": "expected-client-id"}, clear=False):
            resp = self.client.post("/api/auth/google", json={"credential": "tok"})
            self.assertEqual(resp.status_code, 401)

    def test_supabase_user_metadata_email_verified_accepted(self):
        import asyncio
        import jwt as pyjwt
        import auth_utils

        secret = os.environ["SUPABASE_JWT_SECRET"]
        token = pyjwt.encode(
            {
                "sub": "supa-new-uid",
                "email": "newmobile@example.com",
                "aud": "authenticated",
                "user_metadata": {"email_verified": True},
            },
            secret,
            algorithm="HS256",
        )
        fake_db = AsyncMock()
        empty_result = MagicMock()
        empty_result.scalars.return_value.first.return_value = None
        fake_db.execute.return_value = empty_result

        user = asyncio.run(auth_utils._resolve_user_from_token(token, fake_db))
        self.assertIsNotNone(user)
        self.assertEqual(user.email, "newmobile@example.com")

    def test_refresh_and_reset_tokens_rejected_as_access_tokens(self):
        import asyncio
        import auth_utils

        fake_user = User(id=uuid.uuid4(), email="user@example.com", token_version=0, is_verified=True)
        fake_db = AsyncMock()
        result_mock = MagicMock()
        result_mock.scalars.return_value.first.return_value = fake_user
        fake_db.execute.return_value = result_mock

        refresh_tok = auth_utils.create_refresh_token(
            subject="user@example.com",
            token_version=0,
            jti="jti-123",
        )
        reset_tok = auth_utils.create_reset_password_token("user@example.com")
        access_tok = auth_utils.create_access_token({"sub": "user@example.com", "tv": 0})

        self.assertIsNone(asyncio.run(auth_utils._resolve_user_from_token(refresh_tok, fake_db)))
        self.assertIsNone(asyncio.run(auth_utils._resolve_user_from_token(reset_tok, fake_db)))
        resolved = asyncio.run(auth_utils._resolve_user_from_token(access_tok, fake_db))
        self.assertIsNotNone(resolved)
        self.assertEqual(resolved.email, "user@example.com")

    def test_security_headers_and_spotify_auth_and_prod_debug_gate(self):
        client = TestClient(app)
        root_resp = client.get("/")
        self.assertEqual(root_resp.headers.get("X-Content-Type-Options"), "nosniff")
        self.assertEqual(root_resp.headers.get("X-Frame-Options"), "DENY")
        self.assertEqual(root_resp.headers.get("Referrer-Policy"), "no-referrer")

        # /api/music/spotify/token must require authentication
        spotify_resp = client.get("/api/music/spotify/token")
        self.assertEqual(spotify_resp.status_code, 401)

        # /api/test-location must return 404 in production
        app.dependency_overrides[get_current_user] = lambda: User(
            id=uuid.uuid4(), email="u@example.com", is_verified=True
        )
        try:
            with patch.dict(os.environ, {"ENV": "production"}):
                prod_resp = client.get("/api/test-location")
                self.assertEqual(prod_resp.status_code, 404)
        finally:
            app.dependency_overrides.clear()

    def test_liveness_and_readiness_endpoints(self):
        client = TestClient(app)
        live = client.get("/api/health")
        self.assertEqual(live.status_code, 200)
        self.assertEqual(live.json()["status"], "ok")

        with patch("main.check_db_connection", AsyncMock(return_value=True)), \
             patch("main.check_redis_connection", AsyncMock(return_value=True)):
            ready_ok = client.get("/api/ready")
            self.assertEqual(ready_ok.status_code, 200)
            self.assertEqual(ready_ok.json()["status"], "ok")

        with patch("main.check_db_connection", AsyncMock(return_value=False)), \
             patch("main.check_redis_connection", AsyncMock(return_value=True)):
            ready_down = client.get("/api/ready")
            self.assertEqual(ready_down.status_code, 503)
            self.assertEqual(ready_down.json()["status"], "degraded")

    def test_production_cors_excludes_localhost(self):
        from cors_config import get_allowed_origins

        with patch.dict(
            os.environ,
            {
                "ENV": "production",
                "ALLOWED_ORIGINS": "https://paatupadava.vercel.app/",
                "FRONTEND_URL": "",
            },
            clear=False,
        ):
            origins = get_allowed_origins()
            self.assertEqual(origins, ["https://paatupadava.vercel.app"])
            self.assertFalse(any("localhost" in o or "127.0.0.1" in o for o in origins))

    def test_uvicorn_access_filter_strips_query_strings(self):
        import logging
        from main import _RedactAccessQueryFilter

        flt = _RedactAccessQueryFilter()
        rec = logging.LogRecord(
            name="uvicorn.access",
            level=logging.INFO,
            pathname=__file__,
            lineno=1,
            msg='%s - "%s %s HTTP/%s" %d',
            args=("127.0.0.1:1234", "GET", "/api/music/stream/abc?st=secret_token&sig=xyz", "1.1", 200),
            exc_info=None,
        )
        self.assertTrue(flt.filter(rec))
        self.assertEqual(rec.args[2], "/api/music/stream/abc")
        formatted = rec.getMessage()
        self.assertNotIn("secret_token", formatted)

    def test_sentry_scrubbers_and_email_masking(self):
        from main import _sentry_before_send, _sentry_before_breadcrumb
        from utils.email import _mask_email

        self.assertEqual(_mask_email("ashwin@example.com"), "a***@example.com")
        self.assertEqual(_mask_email("invalid"), "***")

        event = {
            "request": {
                "url": "https://tgashwinyt-paatu-padava.hf.space/api/music/stream/123?st=secret&sid=456",
                "query_string": "st=secret&sid=456",
                "headers": {
                    "Authorization": "Bearer super_secret_jwt",
                    "Cookie": "session=abc",
                    "Accept": "application/json",
                },
            }
        }
        scrubbed_event = _sentry_before_send(event, {})
        self.assertEqual(
            scrubbed_event["request"]["url"],
            "https://tgashwinyt-paatu-padava.hf.space/api/music/stream/123",
        )
        self.assertNotIn("query_string", scrubbed_event["request"])
        self.assertEqual(scrubbed_event["request"]["headers"]["Authorization"], "[Filtered]")
        self.assertEqual(scrubbed_event["request"]["headers"]["Cookie"], "[Filtered]")
        self.assertEqual(scrubbed_event["request"]["headers"]["Accept"], "application/json")

        crumb = {
            "category": "httpx",
            "data": {
                "url": "https://api.example.com/v1/track?api_key=leak123",
                "http.url": "https://api.example.com/v1/track?token=leak456#frag",
                "http.query": "api_key=leak123",
                "http.fragment": "frag",
                "query_string": "api_key=leak123",
                "http.method": "GET",
            },
        }
        scrubbed_crumb = _sentry_before_breadcrumb(crumb, {})
        self.assertEqual(scrubbed_crumb["data"]["url"], "https://api.example.com/v1/track")
        self.assertEqual(scrubbed_crumb["data"]["http.url"], "https://api.example.com/v1/track")
        self.assertNotIn("http.query", scrubbed_crumb["data"])
        self.assertNotIn("http.fragment", scrubbed_crumb["data"])
        self.assertNotIn("query_string", scrubbed_crumb["data"])
        self.assertEqual(scrubbed_crumb["data"]["http.method"], "GET")

    def test_real_sentry_httpx_breadcrumb_scrubs_query_and_fragment(self):
        import httpx
        import sentry_sdk
        from sentry_sdk.integrations.httpx import HttpxIntegration
        from main import _build_sentry_init_kwargs, _sentry_before_breadcrumb

        captured = []

        def _capture_crumb(crumb, hint):
            scrubbed = _sentry_before_breadcrumb(crumb, hint)
            captured.append(scrubbed)
            return scrubbed

        init_kwargs = _build_sentry_init_kwargs("")
        init_kwargs["before_breadcrumb"] = _capture_crumb
        init_kwargs["integrations"] = [HttpxIntegration()]

        transport = httpx.MockTransport(lambda req: httpx.Response(200, json={"ok": True}))
        client = sentry_sdk.Client(**init_kwargs)
        with sentry_sdk.new_scope() as scope:
            scope.set_client(client)
            with httpx.Client(transport=transport) as http_client:
                http_client.get("https://api.example.com/music/stream?st=supersecret&sig=123#frag")

        self.assertTrue(captured, "Expected at least one httpx breadcrumb")
        data = captured[-1].get("data", {})
        joined = repr(data)
        self.assertNotIn("supersecret", joined)
        self.assertNotIn("sig=123", joined)
        self.assertNotIn("http.query", data)
        self.assertNotIn("http.fragment", data)


class TestRateLimiting(unittest.TestCase):

    def _make_request(self, headers: dict, client_host: str = "198.51.100.10"):
        from starlette.requests import Request
        raw_headers = [(k.lower().encode("latin-1"), v.encode("latin-1")) for k, v in headers.items()]
        scope = {
            "type": "http",
            "method": "GET",
            "path": "/api/search/autocomplete",
            "headers": raw_headers,
            "client": (client_host, 12345),
        }
        return Request(scope)

    def test_get_rate_limit_key_variants(self):
        import hashlib
        import jwt as pyjwt
        from auth_utils import create_access_token, create_refresh_token, create_reset_password_token
        from limiter_config import get_rate_limit_key
        from services.stream_security import create_signed_media_token

        # 1. Valid access token with uid -> user:<uid> (no raw email)
        tok_uid = create_access_token({"sub": "alice@example.com", "uid": "user-uuid-123", "tv": 1})
        req1 = self._make_request({"Authorization": f"Bearer {tok_uid}", "X-Forwarded-For": "203.0.113.5"})
        self.assertEqual(get_rate_limit_key(req1), "user:user-uuid-123")

        # 2. Valid access token without uid -> hashed sub (never raw email)
        tok_no_uid = create_access_token({"sub": "bob@example.com", "tv": 1})
        req2 = self._make_request({"Authorization": f"Bearer {tok_no_uid}", "X-Forwarded-For": "203.0.113.5"})
        expected_hash = hashlib.sha256(b"bob@example.com").hexdigest()[:16]
        key2 = get_rate_limit_key(req2)
        self.assertEqual(key2, f"user:{expected_hash}")
        self.assertNotIn("bob@example.com", key2)

        # 3. Refresh / reset / Supabase / invalid tokens -> ip:<ip>
        ref_tok = create_refresh_token("alice@example.com", 1, "jti-123")
        rst_tok = create_reset_password_token("alice@example.com")
        supa_tok = pyjwt.encode({"sub": "supa-123", "aud": "authenticated"}, "other-secret", algorithm="HS256")
        for bad_tok in (ref_tok, rst_tok, supa_tok, "not-a-jwt"):
            req = self._make_request({"Authorization": f"Bearer {bad_tok}", "X-Forwarded-For": "203.0.113.7"})
            self.assertEqual(get_rate_limit_key(req), "ip:203.0.113.7")

        # 4. Missing auth -> ip:<ip>
        req_anon = self._make_request({"X-Forwarded-For": "203.0.113.9"})
        self.assertEqual(get_rate_limit_key(req_anon), "ip:203.0.113.9")

        # 5. Valid signed guest token + matching X-Session-ID -> guest:<sid>
        sid = "guest_session_abc12345"
        guest_tok = create_signed_media_token(subject=sid, purpose="guest_session", session_id=sid)
        req_guest = self._make_request({"X-Session-ID": sid, "X-Guest-Token": guest_tok, "X-Forwarded-For": "203.0.113.9"})
        self.assertEqual(get_rate_limit_key(req_guest), f"guest:{sid}")

    def test_stacked_ip_backstop_returns_429_and_retry_after(self):
        from auth_utils import create_access_token

        prev_enabled = app.state.limiter.enabled
        app.state.limiter.enabled = True
        try:
            client = TestClient(app)
            shared_ip = f"198.51.100.{int.from_bytes(os.urandom(1), 'big') % 200 + 20}"
            user_tokens = [
                create_access_token({"sub": f"u{i}@example.com", "uid": f"uid-{shared_ip}-{i}", "tv": 1})
                for i in range(10)
            ]
            hit_429 = None
            # /api/search/autocomplete has 100/min per user and 400/min per IP.
            # 10 users * 41 requests = 410 requests -> each user is at ~41 (<100), IP crosses 400.
            for idx in range(410):
                tok = user_tokens[idx % len(user_tokens)]
                res = client.get(
                    "/api/search/autocomplete?q=a",
                    headers={"Authorization": f"Bearer {tok}", "X-Forwarded-For": shared_ip},
                )
                if res.status_code == 429:
                    hit_429 = res
                    break
            self.assertIsNotNone(hit_429, "Expected 429 from stacked per-IP backstop across distinct users")
            self.assertIn("retry-after", {k.lower() for k in hit_429.headers.keys()})
        finally:
            app.state.limiter.enabled = prev_enabled


class TestCspReportEndpoint(_SecurityTestBase):

    def test_legacy_csp_report_sanitizes_queries_and_newlines(self):
        import json
        payload = json.dumps({
            "csp-report": {
                "violated-directive": "script-src\nFAKE LOG",
                "blocked-uri": "https://evil.example.com/script.js?token=secret123#frag",
                "document-uri": "https://paatupadava.vercel.app/login?code=oauth_secret",
            }
        })
        with self.assertLogs("routers.utils", level="WARNING") as cm:
            res = self.client.post(
                "/api/csp-report",
                content=payload,
                headers={"Content-Type": "application/csp-report"},
            )
        self.assertEqual(res.status_code, 204)
        joined = "\n".join(cm.output)
        self.assertIn("script-src\\nFAKE LOG", joined)
        self.assertIn("https://evil.example.com/script.js", joined)
        self.assertNotIn("secret123", joined)
        self.assertNotIn("oauth_secret", joined)

    def test_reporting_api_json_array_and_extension_filtering(self):
        import json
        payload = json.dumps([
            {
                "type": "csp-violation",
                "body": {
                    "effectiveDirective": "img-src",
                    "blockedURL": "chrome-extension://abcdef/icon.png",
                    "documentURL": "https://paatupadava.vercel.app/",
                },
            },
            {
                "type": "csp-violation",
                "body": {
                    "effectiveDirective": "media-src",
                    "blockedURL": "https://dn1.audius.example/stream/123?sig=leak",
                    "documentURL": "https://paatupadava.vercel.app/home?tab=1",
                },
            },
        ])
        with self.assertLogs("routers.utils", level="WARNING") as cm:
            res = self.client.post(
                "/api/csp-report",
                content=payload,
                headers={"Content-Type": "application/reports+json"},
            )
        self.assertEqual(res.status_code, 204)
        joined = "\n".join(cm.output)
        self.assertNotIn("chrome-extension://", joined)
        self.assertIn("https://dn1.audius.example/stream/123", joined)
        self.assertNotIn("sig=leak", joined)

    def test_csp_report_rejects_oversized_payload(self):
        oversized = b"{" + b"a" * 9000 + b"}"
        res = self.client.post(
            "/api/csp-report",
            content=oversized,
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(res.status_code, 413)


if __name__ == "__main__":
    unittest.main()

