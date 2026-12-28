import asyncio
import logging
import os
import re
import time
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import quote, urlparse

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import RedirectResponse
import httpx

from limiter_config import limiter

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api", tags=["app-update"])

_CACHE_TTL_SECONDS = 900  # 15 minutes
_STALE_TTL_SECONDS = 86_400  # 24 hours
_GITHUB_TIMEOUT_SECONDS = 4.5
_DEFAULT_REPO = "TGAshwinYT/Paatu_Padava_Build"
_ALLOWED_REDIRECT_SUFFIXES = (
    ".githubusercontent.com",
    ".github.com",
    ".amazonaws.com",
)
_cache_lock = asyncio.Lock()
_cached_releases: List[Dict[str, Any]] = []
_cache_expires_at: float = 0.0
_stale_expires_at: float = 0.0

_SEMVER_RE = re.compile(r"v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?", re.IGNORECASE)
_BUILD_TAG_RE = re.compile(r"build[-_]?(\d+)", re.IGNORECASE)


def parse_version_tuple(raw: Optional[str]) -> Optional[Tuple[int, int, int, int]]:
    """Parses semver tags like 'v3.1.0+12', '3.0.0', or 'build-42' into (major, minor, patch, build)."""
    if not raw:
        return None
    text = raw.strip()
    m = _SEMVER_RE.search(text)
    if m:
        return (
            int(m.group(1)),
            int(m.group(2)),
            int(m.group(3)),
            int(m.group(4)) if m.group(4) else 0,
        )
    b = _BUILD_TAG_RE.search(text)
    if b:
        return (0, 0, 0, int(b.group(1)))
    return None


def _version_from_tag(tag_name: str) -> Tuple[str, int]:
    """Extracts a display version string and build number from a release tag."""
    m = _SEMVER_RE.search(tag_name or "")
    if m:
        return (f"{m.group(1)}.{m.group(2)}.{m.group(3)}", int(m.group(4)) if m.group(4) else 0)
    b = _BUILD_TAG_RE.search(tag_name or "")
    if b:
        return (tag_name, int(b.group(1)))
    return (tag_name or "0.0.0", 0)


def _is_newer(candidate: Tuple[int, int, int, int], current: Tuple[int, int, int, int]) -> bool:
    # Compare major.minor.patch first; compare build only when both specify a build number > 0.
    if candidate[:3] != current[:3]:
        return candidate[:3] > current[:3]
    if candidate[3] > 0 and current[3] > 0:
        return candidate[3] > current[3]
    return False


def _extract_changelog_lines(body: Optional[str], limit: int = 12) -> List[str]:
    if not body:
        return []
    lines: List[str] = []
    for raw in body.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith(("#", "---", "<!--", "```")):
            continue
        cleaned = re.sub(r"^[-*•]\s+", "", line).strip()
        if cleaned:
            lines.append(cleaned[:220])
        if len(lines) >= limit:
            break
    return lines


def _pick_asset(assets: List[Dict[str, Any]], platform: str) -> Optional[Dict[str, Any]]:
    if not assets:
        return None
    plat = (platform or "android").lower().strip()
    if plat == "android":
        apks = [a for a in assets if str(a.get("name", "")).lower().endswith(".apk")]
        if not apks:
            return None
        for preferred in ("universal", "release", "arm64"):
            for a in apks:
                if preferred in str(a.get("name", "")).lower():
                    return a
        return apks[0]
    if plat == "windows":
        for ext in (".exe", ".msix", ".zip"):
            for a in assets:
                name = str(a.get("name", "")).lower()
                if name.endswith(ext) and ("win" in name or ext in (".exe", ".msix")):
                    return a
        return None
    if plat == "ios":
        for a in assets:
            if str(a.get("name", "")).lower().endswith(".ipa"):
                return a
        return None
    return None


def _get_repo_config() -> Tuple[str, str]:
    repo = os.getenv("PRIVATE_RELEASES_REPO", _DEFAULT_REPO).strip() or _DEFAULT_REPO
    token = os.getenv("PRIVATE_RELEASES_TOKEN", "").strip()
    return repo, token


def _github_headers(token: str, accept: str = "application/vnd.github+json") -> Dict[str, str]:
    headers = {
        "Accept": accept,
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "PaatuPadava-Backend-Updater/1.0",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


async def _fetch_releases(force_refresh: bool = False) -> List[Dict[str, Any]]:
    global _cached_releases, _cache_expires_at, _stale_expires_at
    now = time.monotonic()
    if not force_refresh and _cached_releases and now < _cache_expires_at:
        return _cached_releases

    async with _cache_lock:
        now = time.monotonic()
        if not force_refresh and _cached_releases and now < _cache_expires_at:
            return _cached_releases

        repo, token = _get_repo_config()
        if not token:
            logger.warning("[AppUpdate] PRIVATE_RELEASES_TOKEN is not configured.")
            raise HTTPException(status_code=503, detail="Release check service is not configured")

        url = f"https://api.github.com/repos/{repo}/releases?per_page=10"
        try:
            async with httpx.AsyncClient(timeout=_GITHUB_TIMEOUT_SECONDS) as client:
                resp = await client.get(url, headers=_github_headers(token))
            if resp.status_code == 200:
                data = resp.json()
                if isinstance(data, list):
                    releases = [r for r in data if isinstance(r, dict) and not r.get("draft")]
                    _cached_releases = releases
                    _cache_expires_at = time.monotonic() + _CACHE_TTL_SECONDS
                    _stale_expires_at = time.monotonic() + _STALE_TTL_SECONDS
                    return releases
            logger.warning("[AppUpdate] GitHub releases fetch returned HTTP %s", resp.status_code)
        except Exception as exc:
            logger.warning("[AppUpdate] Failed to fetch GitHub releases: %s", exc)

        # Serve up to 24h stale backup if GitHub is temporarily down; otherwise 503.
        if _cached_releases and time.monotonic() < _stale_expires_at:
            return _cached_releases
        raise HTTPException(status_code=503, detail="Unable to reach release service")


def _select_target_release(releases: List[Dict[str, Any]], tag: Optional[str] = None) -> Optional[Dict[str, Any]]:
    if not releases:
        return None
    if tag:
        for r in releases:
            if r.get("tag_name") == tag:
                return r
    # Prefer the latest stable (non-prerelease) release; fall back to newest overall.
    for r in releases:
        if not r.get("prerelease"):
            return r
    return releases[0]


def _build_changelog_since(
    releases: List[Dict[str, Any]],
    latest: Dict[str, Any],
    current_tuple: Optional[Tuple[int, int, int, int]],
) -> List[str]:
    if not current_tuple:
        return _extract_changelog_lines(latest.get("body"), limit=15)

    combined: List[str] = []
    for rel in releases:
        if rel.get("prerelease") and not latest.get("prerelease"):
            continue
        rel_tuple = parse_version_tuple(rel.get("tag_name"))
        if not rel_tuple or not _is_newer(rel_tuple, current_tuple):
            continue
        lines = _extract_changelog_lines(rel.get("body"), limit=8)
        if not lines:
            continue
        tag_label = str(rel.get("tag_name") or "").strip()
        if tag_label:
            combined.append(f"[{tag_label}]")
        combined.extend(lines)
        if len(combined) >= 24:
            break

    if combined:
        return combined[:24]
    return _extract_changelog_lines(latest.get("body"), limit=15)


def _is_trusted_redirect(url: str) -> bool:
    try:
        parsed = urlparse(url)
        if parsed.scheme != "https" or not parsed.hostname:
            return False
        host = parsed.hostname.lower()
        return any(host.endswith(suffix) or host == suffix.lstrip(".") for suffix in _ALLOWED_REDIRECT_SUFFIXES)
    except Exception:
        return False


@router.get("/app-update")
@limiter.limit("30/minute")
async def check_app_update(
    request: Request,
    current: Optional[str] = Query(None, max_length=32),
    build: Optional[int] = Query(None, ge=0),
    platform: str = Query("android", max_length=16),
):
    """Returns latest release metadata, changelog since `current`, and signed download URL."""
    releases = await _fetch_releases()
    latest = _select_target_release(releases)
    if not latest:
        return {
            "available": True,
            "update_available": False,
            "force_update": False,
            "latest_version": "",
            "changelog": [],
        }

    tag_name = str(latest.get("tag_name") or "")
    latest_version, tag_build = _version_from_tag(tag_name)
    latest_tuple = parse_version_tuple(tag_name) or (0, 0, 0, tag_build)

    current_tuple: Optional[Tuple[int, int, int, int]] = None
    if current:
        parsed = parse_version_tuple(current)
        if parsed:
            current_tuple = (parsed[0], parsed[1], parsed[2], build if build is not None else parsed[3])

    update_available = bool(current_tuple and _is_newer(latest_tuple, current_tuple))
    min_supported = os.getenv("MIN_SUPPORTED_APP_VERSION", "").strip()
    min_tuple = parse_version_tuple(min_supported) if min_supported else None
    force_update = bool(current_tuple and min_tuple and _is_newer(min_tuple, current_tuple))

    asset = _pick_asset(latest.get("assets") or [], platform)
    download_url = ""
    if asset:
        base_url = str(request.base_url).rstrip("/")
        if base_url.startswith("http://") and "localhost" not in base_url and "127.0.0.1" not in base_url:
            base_url = "https://" + base_url[7:]
        download_url = f"{base_url}/api/app-update/download?platform={quote(platform.lower(), safe='')}&tag={quote(tag_name, safe='')}"

    return {
        "available": True,
        "latest_version": latest_version,
        "latest_build": tag_build,
        "tag_name": tag_name,
        "release_name": str(latest.get("name") or tag_name),
        "published_at": str(latest.get("published_at") or ""),
        "min_supported_version": min_supported,
        "update_available": update_available,
        "force_update": force_update,
        "changelog": _build_changelog_since(releases, latest, current_tuple),
        "download_url": download_url,
        "asset_name": str(asset.get("name") or "") if asset else "",
        "asset_size_bytes": int(asset.get("size") or 0) if asset else 0,
    }


@router.get("/app-update/download")
@limiter.limit("20/minute")
async def download_app_update(
    request: Request,
    platform: str = Query("android", max_length=16),
    tag: Optional[str] = Query(None, max_length=64),
):
    """Issues a 302 redirect to GitHub's short-lived signed asset URL without exposing tokens."""
    repo, token = _get_repo_config()
    if not token:
        raise HTTPException(status_code=503, detail="Release download service is not configured")

    releases = await _fetch_releases()
    target = _select_target_release(releases, tag=tag)
    if not target:
        raise HTTPException(status_code=404, detail="Release not found")

    asset = _pick_asset(target.get("assets") or [], platform)
    if not asset or not asset.get("id"):
        raise HTTPException(status_code=404, detail=f"No release asset found for platform '{platform}'")

    asset_url = f"https://api.github.com/repos/{repo}/releases/assets/{asset['id']}"
    try:
        async with httpx.AsyncClient(timeout=10.0, follow_redirects=False) as client:
            resp = await client.get(asset_url, headers=_github_headers(token, accept="application/octet-stream"))
    except Exception as exc:
        logger.warning("[AppUpdate] Asset redirect lookup failed: %s", exc)
        raise HTTPException(status_code=502, detail="Unable to reach release storage")

    signed_url = resp.headers.get("location", "")
    if resp.status_code in (301, 302, 303, 307, 308) and _is_trusted_redirect(signed_url):
        redirect = RedirectResponse(url=signed_url, status_code=302)
        redirect.headers["Cache-Control"] = "no-store"
        return redirect

    logger.warning("[AppUpdate] Unexpected asset response status=%s", resp.status_code)
    raise HTTPException(status_code=502, detail="Failed to obtain signed download link")
