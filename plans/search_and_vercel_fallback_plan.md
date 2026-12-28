# Search Accuracy & Vercel Fallback Backend Plan

**Goal:** Deliver fast, accurate search (Tamil, Tanglish, Hindi, English, typos, movie/song, and lyrics) **without ML first**, and add a **slim Vercel backend** for instant **Check for Update** (Vercel first, HF fallback) and—once populated—lightweight search fallback.

---

## 1. Current Status

### Step 1 — Complete (Committed & Pushed)
- Mobile lyric-search fixes pushed separately in commit `b5adb5d` (`7 files, +249 / -196`).
- Tests passed locally (`8/8` lyric + negative precision checks; `14/14` static-invariant & budget guards).
- **Honest note:** `46/50` is a self-seeded local regression check, **not** real-world search accuracy. Live `/music/search` needs its own baseline (Step 3).

---

## 2. Security, Permissions & Architecture Rules

1. **Minimal keys on Vercel:**
   - **For Step 2 (update fallback), add NO Supabase keys to Vercel at all.** It only needs `PRIVATE_RELEASES_REPO`, `PRIVATE_RELEASES_TOKEN`, `UPSTASH_REDIS_REST_URL`, `UPSTASH_REDIS_REST_TOKEN` (and optional `MIN_SUPPORTED_APP_VERSION`).
   - Do **not** add `SUPABASE_SERVICE_ROLE_KEY` to Vercel unless Vercel actually performs writes. In this plan, **all writes stay on Hugging Face**.
2. **Service-role validation:** Because `SUPABASE_SERVICE_ROLE_KEY` bypasses RLS, server code (HF) must strictly validate every input (length, type, allowed values) and rate-limit write endpoints.
3. **Least-privilege release token:** Scope Vercel's `PRIVATE_RELEASES_TOKEN` to **read-only access on the releases repository only** and nothing else.
4. **Failover rules (reads vs. writes):**
   - **Auto-failover idempotent reads:** `/api/app-update` (`~6 s` timeout per attempt, Vercel's internal GitHub call `<= 4.5 s`), `/api/app-update/download`, and `/music/search` (`2.5–3 s` timeout).
   - **Do NOT blindly retry writes** unless each event carries a unique `event_id` idempotency key that prevents duplicates.
5. **Distinguish errors from "no update":** Return **`503`** (or `502`) when the release token is missing or GitHub fetch fails. Reserve `200 { "update_available": false }` **strictly** for a successful GitHub check that found no newer version.
6. **Stateful cache & rate limits on Vercel:** In-memory cache and rate limits do **not** persist across serverless restarts. Store release metadata cache (15 min TTL) and rate-limit counters in **Upstash Redis**.
7. **Single click-logging system & privacy:** `backend-data-hf` already records search clicks against signed-in users. Extend or replace that system—do **not** run two click loggers. Since logs are tied to signed-in users, they are **not anonymous**: document retention duration and give users a way to delete their search logs.
8. **Legacy app note:** Users on older app versions still check **only** Hugging Face. Vercel fallback helps them only after they install one update containing the new fallback logic.
9. **Vercel Hobby plan check:** Confirm usage fits Vercel Hobby's **non-commercial** terms before deploying.

---

## 3. Target Backend Split

| Concern | **Slim Vercel API (`vercel-api/`)** | **HF Spaces (`backend-data-hf/`)** |
|---|---|---|
| `/api/app-update` & `/api/app-update/download` | **Primary** (instant wake-up; `302` redirect to GitHub signed URL, ~0 APK bandwidth) | Fallback |
| `/music/search` (Supabase `pg_trgm` + Redis) | **Added later in Step 5** (read-only) | Primary until Step 5 |
| Index writes & click logging (`SERVICE_ROLE_KEY`) | **No** | **Yes** |
| Heavy `yt-dlp` / long streams / background jobs | **No** (250 MB bundle & timeout limits) | **Yes** |

### Required Vercel Environment Variables (Step 2 only)
- `PRIVATE_RELEASES_REPO`
- `PRIVATE_RELEASES_TOKEN` *(fine-grained, read-only on releases repo only)*
- `MIN_SUPPORTED_APP_VERSION` *(optional)*
- `UPSTASH_REDIS_REST_URL` & `UPSTASH_REDIS_REST_TOKEN` *(release cache + rate limit)*

*(No `SUPABASE_*` keys on Vercel in Step 2.)*

---

## 4. Rollout Order

### Step 1 — Commit Mobile Lyric Search Fixes *(Done: `b5adb5d`)*

### Step 2 — Slim Vercel Update Fallback (`vercel-api/`)
- Minimal `vercel-api/` (`requirements.txt`: `fastapi`, `httpx`, `upstash-redis`, `pydantic` — ~25–35 MB unzipped vs 250 MB limit).
- Port `/api/app-update` and `/api/app-update/download` with:
  - Upstash Redis release cache (15 min TTL) + rate limiting.
  - Internal GitHub fetch timeout `<= 4.5 s`.
  - Proper `503`/`502` on missing token or GitHub failure (never fake `"no update"`).
- Update `AppUpdateService` (`mobile/lib/services/platform/app_update_service.dart`):
  - Try **Vercel first** (`~6 s` timeout), fall back to **HF Spaces** on timeout/error/`5xx`.
   - **Done check (all 5 must pass):**
     1. Vercel healthy → finds update & downloads APK.
     2. Vercel returning `500`/`503` → falls back to HF, finds update & downloads APK.
     3. Vercel timing out → falls back to HF, finds update & downloads APK.
     4. Wrong/missing release token on Vercel → returns `503` (not `"no update"`), falls back to HF, finds update & downloads APK.
     5. Vercel answers the check, but its download link fails → app falls back to the same `/api/app-update/download` path on HF.
   - **Also apply the same `503` + 24 h stale backup fix to HF's `backend-data-hf/routers/app_update.py`.**
   - **Upstash resilience:** short timeout (`<= 1.5 s`) on Redis; if Redis is down/slow, fall through directly to GitHub.

### Step 3 — Live Baseline Evaluation (Current `/music/search`)
- Write the **expected song beside every test query before running it**.
- Run 50+ real queries (Tamil, Tanglish, Hindi, English, misspellings, `"song + movie"`, and negative queries) against live `/music/search`.
- Label each failure: **missing from index**, **spelling variant**, or **ranking order**.
- Record Top-1 and Top-3 hit rates as baseline.

### Step 4 — Song Index, Aliases Table & Rule-Based Ranking (HF writes)
- Enable `pg_trgm` in Supabase and **test early on native Tamil & Hindi titles** to confirm combining vowel signs aren't ignored.
- Create `public.songs_index` (`id`, `source`, `title`, `artists`, `movie`, `language`, `cover_url`, `duration_sec`, `popularity`, `updated_at`) with GIN trigram indexes on normalized `title`, `artists`, and `movie`.
- Create separate **`public.song_aliases`** table (one spelling per row — normal `pg_trgm` GIN indexes do **not** work directly on `text[]` columns): `id`, `song_id` (FK), `alias_text`, `script`, with GIN trigram index on `alias_text`.
- Lock both tables with RLS (no direct client writes; validated server-side writes from HF using `SUPABASE_SERVICE_ROLE_KEY`).
- Clear rule-based ranking: exact title → all-word title/movie → typo/trigram; tie-break by popularity, preferred languages, click counts; deduplicate Saavn + YouTube; lyric-only hits strictly below strong title matches.
- Re-run Step 3 eval queries and compare against baseline.

### Step 5 — Add Read-Only Vercel `/music/search` Fallback
- Enable only **after** `songs_index` + `song_aliases` hold enough songs.
- Uses `SUPABASE_URL` + `SUPABASE_ANON_KEY` backed by explicit **`SELECT`-only RLS policies** (no `INSERT`/`UPDATE`/`DELETE` grants) + Upstash Redis cache.

### Step 6 — Extend Existing Click Logging & Optional Future ML
- Extend (or replace) existing signed-in click logging in `backend-data-hf` with unique `event_id` (idempotency key), `query`, `shown_song_ids`, `clicked_song_id`, `played_over_30s`, `zero_results`, `created_at`.
- Update the **same row** by `event_id` when `played_over_30s` occurs later.
- Define retention (e.g. **90 days** for raw logs, aggregating counts into `song_click_stats`) and provide a user-facing log deletion option in the privacy settings.
- **Optional later:** LightGBM learning-to-rank trained offline once enough real data exists.

---

## 5. Space & Storage Budget

### Vercel (`vercel-api/`)
- **Code/deps:** ~**25–35 MB** unzipped (well under Vercel's **250 MB** limit).
- **APK storage/bandwidth:** **~0 MB** (`/api/app-update/download` returns a `302` redirect to GitHub).

### Supabase Postgres (500 MB free tier)
| Table | Approx. Size / Row | 50k Songs / 100k Logs |
|---|---|---|
| `songs_index` (+ GIN `pg_trgm`) | ~0.5–1 KB | ~50–75 MB |
| `song_aliases` (~3 aliases/song, + GIN) | ~0.2–0.4 KB | ~40–60 MB |
| Search-click logs (raw) | ~0.4–0.6 KB | ~50–60 MB |
| **Total estimate** | — | **~140–195 MB** *(fits inside 500 MB free tier)* |

*(Treat sizes as rough estimates: load ~1,000 songs first, measure actual table + GIN index sizes via `pg_total_relation_size`, then project — existing tables share the same 500 MB allowance.)*

### What to Do If Storage Grows Too Large
1. **90-day retention on raw search logs:** roll older rows into a tiny `song_click_stats` summary table and delete raw events.
2. **Don't blindly prune rarely played songs:** rarely played songs are often what users struggle most to find. Only prune if total DB size actually approaches the limit.
3. **Only store real aliases:** don't duplicate identical lowercase titles into `song_aliases`.
4. **Don't store full lyrics in Supabase Postgres on the free tier** (largest storage consumer + licensing considerations).
