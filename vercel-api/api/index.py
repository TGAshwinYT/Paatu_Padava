import json
import os
import re
import time
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import quote, urlparse

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import RedirectResponse
import httpx

app = FastAPI(title="Paatu Padava Update API", docs_url=None, redoc_url=None)

_FRESH_TTL_SECONDS = 900      # 15 minutes
_STALE_TTL_SECONDS = 86_400   # 24 hours
_GITHUB_TIMEOUT_SECONDS = 4.5
_REDIS_TIMEOUT_SECONDS = 1.5
_DEFAULT_REPO = "TGAshwinYT/Paatu_Padava_Build"
_ALLOWED_REDIRECT_SUFFIXES = (
    ".githubusercontent.com",
    ".github.com",
    ".amazonaws.com",
)

_SEMVER_RE = re.compile(r"v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?", re.IGNORECASE)
_BUILD_TAG_RE = re.compile(r"build[-_]?(\d+)", re.IGNORECASE)


def parse_version_tuple(raw: Optional[str]) -> Optional[Tuple[int, int, int, int]]:
    if not raw:
        return None
    text = raw.strip()
    m = _SEMVER_RE.search(text)
    if m:
        return (int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4)) if m.group(4) else 0)
    b = _BUILD_TAG_RE.search(text)
    if b:
        return (0, 0, 0, int(b.group(1)))
    return None


def _version_from_tag(tag_name: str) -> Tuple[str, int]:
    m = _SEMVER_RE.search(tag_name or "")
    if m:
        return (f"{m.group(1)}.{m.group(2)}.{m.group(3)}", int(m.group(4)) if m.group(4) else 0)
    b = _BUILD_TAG_RE.search(tag_name or "")
    if b:
        return (tag_name, int(b.group(1)))
    return (tag_name or "0.0.0", 0)


def _is_newer(candidate: Tuple[int, int, int, int], current: Tuple[int, int, int, int]) -> bool:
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
        if not line or line.startswith(("#", "---", "<!--", "```")):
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
        return next((a for a in assets if str(a.get("name", "")).lower().endswith(".ipa")), None)
    return None


def _is_trusted_redirect(url: str) -> bool:
    try:
        parsed = urlparse(url)
        if parsed.scheme != "https" or not parsed.hostname:
            return False
        host = parsed.hostname.lower()
        return any(host.endswith(suffix) or host == suffix.lstrip(".") for suffix in _ALLOWED_REDIRECT_SUFFIXES)
    except Exception:
        return False


def _get_repo_config() -> Tuple[str, str]:
    repo = os.getenv("PRIVATE_RELEASES_REPO", _DEFAULT_REPO).strip() or _DEFAULT_REPO
    token = os.getenv("PRIVATE_RELEASES_TOKEN", "").strip()
    return repo, token


def _github_headers(token: str, accept: str = "application/vnd.github+json") -> Dict[str, str]:
    return {
        "Accept": accept,
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "PaatuPadava-Vercel-Updater/1.0",
        "Authorization": f"Bearer {token}",
    }


def _redis_config() -> Optional[Tuple[str, str]]:
    url = os.getenv("UPSTASH_REDIS_REST_URL", "").strip().rstrip("/")
    tok = os.getenv("UPSTASH_REDIS_REST_TOKEN", "").strip()
    return (url, tok) if (url and tok) else None


async def _redis_cmd(command: List[Any]) -> Optional[Any]:
    cfg = _redis_config()
    if not cfg:
        return None
    url, tok = cfg
    try:
        async with httpx.AsyncClient(timeout=_REDIS_TIMEOUT_SECONDS) as client:
            resp = await client.post(
                url,
                headers={"Authorization": f"Bearer {tok}"},
                json=command,
            )
        if resp.status_code != 200:
            return None
        return resp.json().get("result")
    except Exception:
        # Redis outage/timeout must never block update checks.
        return None


async def _check_rate_limit(request: Request, bucket: str, limit: int, window_sec: int = 60) -> None:
    if not _redis_config():
        return
    forwarded = request.headers.get("x-forwarded-for", "")
    ip = (forwarded.split(",")[0].strip() if forwarded else (request.client.host if request.client else "unknown")) or "unknown"
    key = f"rl:update:{bucket}:{ip}:{int(time.time() // window_sec)}"
    count = await _redis_cmd(["INCR", key])
    if count == 1:
        await _redis_cmd(["EXPIRE", key, window_sec + 5])
    if isinstance(count, int) and count > limit:
        raise HTTPException(status_code=429, detail="Rate limit exceeded")


def _cache_keys(repo: str) -> Tuple[str, str]:
    safe_repo = repo.lower().replace("/", ":")
    return (f"update:fresh:{safe_repo}", f"update:stale:{safe_repo}")


async def _load_cached_releases(key: str) -> Optional[List[Dict[str, Any]]]:
    raw = await _redis_cmd(["GET", key])
    if not raw or not isinstance(raw, str):
        return None
    try:
        data = json.loads(raw)
        return data if isinstance(data, list) else None
    except Exception:
        return None


async def _store_cached_releases(fresh_key: str, stale_key: str, releases: List[Dict[str, Any]]) -> None:
    payload = json.dumps(releases)
    await _redis_cmd(["SET", fresh_key, payload, "EX", _FRESH_TTL_SECONDS])
    await _redis_cmd(["SET", stale_key, payload, "EX", _STALE_TTL_SECONDS])


async def _fetch_releases() -> List[Dict[str, Any]]:
    repo, token = _get_repo_config()
    if not token:
        raise HTTPException(status_code=503, detail="Release check service is not configured")

    fresh_key, stale_key = _cache_keys(repo)
    fresh = await _load_cached_releases(fresh_key)
    if fresh is not None:
        return fresh

    url = f"https://api.github.com/repos/{repo}/releases?per_page=10"
    try:
        async with httpx.AsyncClient(timeout=_GITHUB_TIMEOUT_SECONDS) as client:
            resp = await client.get(url, headers=_github_headers(token))
        if resp.status_code == 200:
            data = resp.json()
            if isinstance(data, list):
                releases = [r for r in data if isinstance(r, dict) and not r.get("draft")]
                await _store_cached_releases(fresh_key, stale_key, releases)
                return releases
    except Exception:
        pass

    # GitHub failed/timed out: fall back to up to 24h stale backup if available.
    stale = await _load_cached_releases(stale_key)
    if stale is not None:
        return stale
    raise HTTPException(status_code=503, detail="Unable to reach release service")


def _select_target_release(releases: List[Dict[str, Any]], tag: Optional[str] = None) -> Optional[Dict[str, Any]]:
    if not releases:
        return None
    if tag:
        for r in releases:
            if r.get("tag_name") == tag:
                return r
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
    return combined[:24] if combined else _extract_changelog_lines(latest.get("body"), limit=15)


@app.get("/")
async def root():
    return {"status": "ok", "service": "paatu-padava-update-api"}


@app.get("/health")
async def health():
    return {"status": "ok"}


@app.get("/api/app-update")
async def check_app_update(
    request: Request,
    current: Optional[str] = Query(None, max_length=32),
    build: Optional[int] = Query(None, ge=0),
    platform: str = Query("android", max_length=16),
):
    await _check_rate_limit(request, "check", limit=30)
    releases = await _fetch_releases()
    latest = _select_target_release(releases)
    if not latest:
        return {"available": True, "update_available": False, "force_update": False, "latest_version": "", "changelog": []}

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


@app.get("/api/app-update/download")
async def download_app_update(
    request: Request,
    platform: str = Query("android", max_length=16),
    tag: Optional[str] = Query(None, max_length=64),
):
    await _check_rate_limit(request, "download", limit=20)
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
        async with httpx.AsyncClient(timeout=_GITHUB_TIMEOUT_SECONDS, follow_redirects=False) as client:
            resp = await client.get(asset_url, headers=_github_headers(token, accept="application/octet-stream"))
    except Exception:
        raise HTTPException(status_code=502, detail="Unable to reach release storage")

    signed_url = resp.headers.get("location", "")
    if resp.status_code in (301, 302, 303, 307, 308) and _is_trusted_redirect(signed_url):
        redirect = RedirectResponse(url=signed_url, status_code=302)
        redirect.headers["Cache-Control"] = "no-store"
        return redirect
    raise HTTPException(status_code=502, detail="Failed to obtain signed download link")


_SEARCH_CACHE_TTL_SECONDS = 300  # 5 minutes
_SUPABASE_TIMEOUT_SECONDS = 2.8


@app.get("/music/search")
async def search_music_readonly(
    request: Request,
    q: str = Query(..., min_length=1, max_length=200),
    language: Optional[str] = Query(None, max_length=32),
    limit: int = Query(20, ge=1, le=50),
):
    """Read-only search endpoint backed by Supabase pg_trgm RPC (SELECT-only anon key)
    and Upstash Redis cache. No writes are performed on Vercel."""
    await _check_rate_limit(request, "search", limit=60)
    supa_url = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
    supa_anon = os.getenv("SUPABASE_ANON_KEY", "").strip()
    if not supa_url or not supa_anon:
        raise HTTPException(status_code=503, detail="Search index is not configured")

    norm_q = q.strip().lower()
    norm_lang = (language or "").strip().lower()
    cache_key = f"search:v1:{norm_lang or 'all'}:{limit}:{norm_q}"
    cached = await _load_cached_releases(cache_key)
    if cached is not None:
        return {"songs": cached, "source": "vercel_pg_trgm", "cached": True}

    rpc_url = f"{supa_url}/rest/v1/rpc/search_songs_index"
    headers = {
        "apikey": supa_anon,
        "Content-Type": "application/json",
    }
    if not supa_anon.startswith("sb_"):
        headers["Authorization"] = f"Bearer {supa_anon}"
    payload = {
        "p_query": q.strip(),
        "p_language": norm_lang or None,
        "p_limit": limit,
    }
    try:
        async with httpx.AsyncClient(timeout=_SUPABASE_TIMEOUT_SECONDS) as client:
            resp = await client.post(rpc_url, headers=headers, json=payload)
    except Exception:
        raise HTTPException(status_code=503, detail="Search index unavailable")

    if resp.status_code != 200:
        raise HTTPException(status_code=503, detail="Search index error")

    rows = resp.json()
    if not isinstance(rows, list):
        raise HTTPException(status_code=502, detail="Unexpected search response")

    await _redis_cmd(["SET", cache_key, json.dumps(rows), "EX", _SEARCH_CACHE_TTL_SECONDS])
    return {"songs": rows, "source": "vercel_pg_trgm", "cached": False}

