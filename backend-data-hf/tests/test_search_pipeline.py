import unittest
import sys
import os
import jwt
from unittest.mock import MagicMock, AsyncMock, patch

# Ensure backend-data-hf directory is in Python path
sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

if not os.environ.get("JWT_SECRET"):
    os.environ["JWT_SECRET"] = "test_jwt_secret_for_ci_and_local_testing_minimum_32_chars"
if not os.environ.get("SUPABASE_JWT_SECRET"):
    os.environ["SUPABASE_JWT_SECRET"] = "test_supabase_jwt_secret_for_ci_and_local_testing"

from routers.music import (
    detect_script_language,
    TANGLISH_TRANSLITERATION_MAP,
    score_track_relevance,
    search_canonical_title,
)
from auth_utils import _resolve_user_from_token, SECRET_KEY, SUPABASE_JWT_SECRET


class TestSearchPipelineAndTrust(unittest.IsolatedAsyncioTestCase):

    def test_detect_script_language(self):
        """Test script detection across South Asian and Devanagari scripts."""
        self.assertEqual(detect_script_language("மீசைய முறுக்கு"), "tamil")
        self.assertEqual(detect_script_language("రాములో రాములా"), "telugu")
        self.assertEqual(detect_script_language("പുതുமഴ"), "malayalam")
        self.assertEqual(detect_script_language("ಬಾ ಬೆಳಕೆ"), "kannada")
        self.assertEqual(detect_script_language("केसरिया तेरा"), "hindi")
        self.assertIsNone(detect_script_language("Meesaya Murukku"))

    def test_tanglish_transliteration_dictionary(self):
        """Test real-world Tanglish typo transliterations."""
        self.assertEqual(TANGLISH_TRANSLITERATION_MAP.get("mesaya muruku"), "meesaya murukku")
        self.assertEqual(TANGLISH_TRANSLITERATION_MAP.get("mesaya murukku"), "meesaya murukku")
        self.assertEqual(TANGLISH_TRANSLITERATION_MAP.get("oorum blood"), "aarambam")
        self.assertEqual(TANGLISH_TRANSLITERATION_MAP.get("puthu mazha"), "puthumazha")

    def test_score_track_relevance_confidence_threshold(self):
        """Test exact studio release clears confidence bar (>= 70) and derivative noise is penalized."""
        clean_track = {
            "title": "Meesaya Murukku",
            "artist": "Hiphop Tamizha",
            "duration": 210,
            "is_studio": True,
            "language": "tamil",
        }
        score = score_track_relevance(clean_track, "meesaya murukku", ["tamil"])
        self.assertGreaterEqual(score, 70.0)

        # Derivative noise (slowed + reverb ringtone) receives strong penalties
        noisy_track = {
            "title": "Meesaya Murukku (Slowed + Reverb Whatsapp Status Ringtone)",
            "artist": "Unknown DJ",
            "duration": 40,
            "is_studio": False,
            "language": "tamil",
        }
        noisy_score = score_track_relevance(noisy_track, "meesaya murukku", ["tamil"])
        self.assertLess(noisy_score, 70.0)

    def test_canonical_title_version_preservation(self):
        """Test canonical grouping normalizes noise while preserving semantic version tags."""
        c1 = search_canonical_title("Meesaya Murukku Official Video Song HD 4K", "Hiphop Tamizha")
        c2 = search_canonical_title("Meesaya Murukku (From \"Meesaya Murukku\")", "Hiphop Tamizha")
        self.assertEqual(c1, c2)

        remix = search_canonical_title("Meesaya Murukku Remix", "Hiphop Tamizha")
        self.assertNotEqual(c1, remix)
        self.assertIn("remix", remix)

    async def test_cryptographic_token_verification_success(self):
        """Test cryptographic JWT token verification with valid signature."""
        user_id = 999
        payload = {"sub": str(user_id), "email": "artist@paatupaadava.com", "type": "access"}
        valid_token = jwt.encode(payload, SECRET_KEY, algorithm="HS256")

        mock_db = AsyncMock()
        mock_user = MagicMock(id=user_id, email="artist@paatupaadava.com")
        mock_result = MagicMock()
        mock_scalars = MagicMock()
        mock_scalars.first.return_value = mock_user
        mock_result.scalars.return_value = mock_scalars
        mock_db.execute.return_value = mock_result

        user = await _resolve_user_from_token(valid_token, mock_db)
        self.assertIsNotNone(user)
        self.assertEqual(user.id, user_id)

    async def test_cryptographic_token_verification_rejects_forgery(self):
        """Test that tokens with forged or wrong signatures are cryptographically rejected."""
        user_id = 999
        payload = {"sub": str(user_id), "email": "hacker@evil.com"}
        forged_token = jwt.encode(payload, "wrong-secret-key-minimum-32-characters-123", algorithm="HS256")

        mock_db = AsyncMock()
        user = await _resolve_user_from_token(forged_token, mock_db)
        self.assertIsNone(user)

    async def test_untrusted_client_headers_dropped(self):
        """Verify that _resolve_user_from_token requires Bearer token and rejects empty/None tokens."""
        mock_db = AsyncMock()
        user = await _resolve_user_from_token(None, mock_db)
        self.assertIsNone(user)

    def test_trie_unicode_nfc_normalization(self):
        """Verify Trie normalizes Unicode to NFC so decomposed/composed strings match."""
        import unicodedata
        from trie import Trie

        trie = Trie()
        # Decomposed Tamil string (NFD)
        tamil_word_nfd = unicodedata.normalize("NFD", "மீசைய முறுக்கு")
        trie.insert(tamil_word_nfd, {"title": "Meesaya Murukku", "type": "song"})

        # Search using canonical NFC representation
        tamil_query_nfc = unicodedata.normalize("NFC", "மீசைய")
        results = trie.search_prefix(tamil_query_nfc)
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["title"], "Meesaya Murukku")

        # Mixed script test
        trie.insert("A.R. Rahman - ரோஜா", {"title": "Roja", "type": "song"})
        mixed_results = trie.search_prefix("a.r. rahman - ரோ")
        self.assertEqual(len(mixed_results), 1)
        self.assertEqual(mixed_results[0]["title"], "Roja")

    async def test_auth_refresh_token_generation(self):
        """Verify auth token refresh parses expired token and creates fresh JWT."""
        from auth_utils import create_access_token, SECRET_KEY, ALGORITHM
        from datetime import timedelta

        # Create expired token (negative delta)
        expired_token = create_access_token(data={"sub": "listener@paatupaadava.com"}, expires_delta=timedelta(seconds=-60))
        
        # jose.jwt decode with verify_exp=False allows recovering subject
        payload = jwt.decode(expired_token, SECRET_KEY, algorithms=[ALGORITHM], options={"verify_exp": False})
        self.assertEqual(payload.get("sub"), "listener@paatupaadava.com")

        # Generate fresh token
        refreshed_token = create_access_token(data={"sub": payload.get("sub")})
        fresh_payload = jwt.decode(refreshed_token, SECRET_KEY, algorithms=[ALGORITHM])
        self.assertEqual(fresh_payload.get("sub"), "listener@paatupaadava.com")

    def test_multilingual_saavn_cookie_headers(self):
        """Verify get_saavn_cookie_header encodes all Indian languages and doesn't trap users in Tamil-only."""
        from services.saavn import get_saavn_cookie_header, ALL_INDIAN_LANGUAGES_COOKIE

        # When language is None or 'all', all 16 Indian languages are included
        default_cookie = get_saavn_cookie_header(None)
        self.assertIn("hindi", default_cookie)
        self.assertIn("telugu", default_cookie)
        self.assertIn("tamil", default_cookie)
        self.assertIn("malayalam", default_cookie)
        self.assertIn("kannada", default_cookie)
        self.assertIn("punjabi", default_cookie)

        all_cookie = get_saavn_cookie_header("all")
        self.assertEqual(all_cookie, f"L={ALL_INDIAN_LANGUAGES_COOKIE}; gdpr_acceptance=true; DL=english")

        # Multi-language user preference
        multi_cookie = get_saavn_cookie_header("hindi,tamil,telugu")
        self.assertIn("hindi%2Ctamil%2Ctelugu", multi_cookie)
        self.assertIn("english", multi_cookie)

    def test_multilingual_score_track_relevance(self):
        """Verify track scoring succeeds across Hindi, Telugu, English, Malayalam, and Tamil catalogs."""
        test_cases = [
            {"title": "Kesariya", "artist": "Arijit Singh", "lang": "hindi", "query": "kesariya"},
            {"title": "Samajavaragamana", "artist": "Sid Sriram", "lang": "telugu", "query": "samajavaragamana"},
            {"title": "Shape of You", "artist": "Ed Sheeran", "lang": "english", "query": "shape of you"},
            {"title": "Malare", "artist": "Vijay Yesudas", "lang": "malayalam", "query": "malare"},
            {"title": "Hukum", "artist": "Anirudh Ravichander", "lang": "tamil", "query": "hukum"},
        ]

        for tc in test_cases:
            track = {
                "title": tc["title"],
                "artist": tc["artist"],
                "duration": 220,
                "is_studio": True,
                "language": tc["lang"],
            }
            # Scores for the track's language or multi-language preference
            score = score_track_relevance(track, tc["query"], [tc["lang"], "english"])
            self.assertGreaterEqual(score, 70.0, f"Failed for {tc['title']} ({tc['lang']})")


if __name__ == "__main__":
    unittest.main()

