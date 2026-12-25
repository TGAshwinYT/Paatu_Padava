import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from routers.app_update import (
    _build_changelog_since,
    _is_newer,
    _is_trusted_redirect,
    _pick_asset,
    parse_version_tuple,
)


def test_parse_version_tuple():
    assert parse_version_tuple("v3.1.0") == (3, 1, 0, 0)
    assert parse_version_tuple("3.0.0+8") == (3, 0, 0, 8)
    assert parse_version_tuple("build-42") == (0, 0, 0, 42)
    assert parse_version_tuple("") is None


def test_is_newer():
    assert _is_newer((3, 1, 0, 0), (3, 0, 0, 8)) is True
    assert _is_newer((3, 0, 0, 9), (3, 0, 0, 8)) is True
    assert _is_newer((3, 0, 0, 8), (3, 0, 0, 8)) is False
    assert _is_newer((2, 9, 9, 0), (3, 0, 0, 0)) is False


def test_build_changelog_since_merges_multiple_versions():
    releases = [
        {"tag_name": "v3.2.0", "prerelease": False, "body": "- Added in-app updater\n- Fixed crash"},
        {"tag_name": "v3.1.0", "prerelease": False, "body": "- Upgraded youtube_explode_dart"},
        {"tag_name": "v3.0.0", "prerelease": False, "body": "- Initial v3"},
    ]
    lines = _build_changelog_since(releases, releases[0], (3, 0, 0, 0))
    assert "[v3.2.0]" in lines
    assert "Added in-app updater" in lines
    assert "[v3.1.0]" in lines
    assert "Upgraded youtube_explode_dart" in lines
    assert "Initial v3" not in lines


def test_pick_asset_prefers_universal_or_release_apk():
    assets = [
        {"id": 1, "name": "paatu-debug.apk"},
        {"id": 2, "name": "paatu-universal-release.apk"},
        {"id": 3, "name": "paatu-windows.exe"},
    ]
    assert _pick_asset(assets, "android")["id"] == 2
    assert _pick_asset(assets, "windows")["id"] == 3
    assert _pick_asset(assets, "ios") is None


def test_is_trusted_redirect():
    assert _is_trusted_redirect("https://objects.githubusercontent.com/abc?sig=1") is True
    assert _is_trusted_redirect("http://objects.githubusercontent.com/abc") is False
    assert _is_trusted_redirect("https://evil.example.com/app.apk") is False
