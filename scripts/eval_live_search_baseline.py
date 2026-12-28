"""Step 3: Live /music/search Baseline Evaluation Script.

Every test query lists its expected song substring BEFORE running so Top-1 / Top-3
accuracy can be compared honestly before and after index & ranking changes.

Usage:
    python scripts/eval_live_search_baseline.py
    python scripts/eval_live_search_baseline.py --base-url https://tgashwinyt-paatu-padava.hf.space
"""
import argparse
import sys
import time
from typing import List, Tuple

import httpx

# (category, query, expected_title_substring_or_None_for_negative)
EVAL_QUERIES: List[Tuple[str, str, str]] = [
    # Tamil native
    ("tamil", "முன்பே வா", "munbe vaa"),
    ("tamil", "வசீகரா", "vaseegara"),
    ("tamil", "என்ன சொல்ல போகிறாய்", "enna solla"),
    ("tamil", "உயிரே", "uyire"),
    ("tamil", "பச்சை நிறமே", "pachai nirame"),
    ("tamil", "காதலே காதலே", "kaathalae"),
    # Tanglish
    ("tanglish", "munbe vaa", "munbe vaa"),
    ("tanglish", "enna solla pogirai", "enna solla"),
    ("tanglish", "vaseegara", "vaseegara"),
    ("tanglish", "nenjukkul peidhidum", "nenjukkul"),
    ("tanglish", "anbae peranbae", "anbae peranbae"),
    ("tanglish", "arabic kuthu", "arabic kuthu"),
    ("tanglish", "hukum", "hukum"),
    ("tanglish", "vaathi coming", "vaathi"),
    # Song + Movie
    ("song_movie", "munbe vaa sillunu oru kadhal", "munbe vaa"),
    ("song_movie", "uyire bombay", "uyire"),
    ("song_movie", "new york nagaram", "new york nagaram"),
    ("song_movie", "naa ready leo", "naa ready"),
    ("song_movie", "venmegam yaaradi nee mohini", "venmegam"),
    ("song_movie", "tum hi ho aashiqui 2", "tum hi ho"),
    # Hindi
    ("hindi", "tum hi ho", "tum hi ho"),
    ("hindi", "kesariya", "kesariya"),
    ("hindi", "channa mereya", "channa mereya"),
    ("hindi", "kal ho naa ho", "kal ho naa ho"),
    ("hindi", "तुम ही हो", "tum hi ho"),
    # English
    ("english", "blinding lights", "blinding lights"),
    ("english", "shape of you", "shape of you"),
    ("english", "night changes", "night changes"),
    ("english", "perfect ed sheeran", "perfect"),
    # Misspellings / typos
    ("typo", "munbae vaa", "munbe vaa"),
    ("typo", "vasigara", "vaseegara"),
    ("typo", "kesaria", "kesariya"),
    ("typo", "blindng lights", "blinding lights"),
    ("typo", "arbic kuthu", "arabic kuthu"),
    ("typo", "nenjukul peidhidum", "nenjukkul"),
]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="https://tgashwinyt-paatu-padava.hf.space")
    parser.add_argument("--timeout", type=float, default=10.0)
    args = parser.parse_args()

    base = args.base_url.rstrip("/")
    top1 = 0
    top3 = 0
    failures: List[str] = []

    with httpx.Client(timeout=args.timeout) as client:
        for cat, query, expected in EVAL_QUERIES:
            t0 = time.monotonic()
            try:
                r = client.get(f"{base}/music/search", params={"q": query, "limit": 5})
                elapsed_ms = int((time.monotonic() - t0) * 1000)
                if r.status_code != 200:
                    failures.append(f"[{cat}] {query!r} -> HTTP {r.status_code} ({elapsed_ms}ms)")
                    continue
                payload = r.json()
                songs = payload.get("songs") or payload.get("results") or (payload if isinstance(payload, list) else [])
                titles = [str(s.get("title", "")).lower() for s in songs[:5] if isinstance(s, dict)]
                rank = next((i for i, t in enumerate(titles) if expected in t), -1)
                if rank == 0:
                    top1 += 1
                if 0 <= rank < 3:
                    top3 += 1
                else:
                    failures.append(f"[{cat}] {query!r} -> expected {expected!r}, got {titles[:3]} ({elapsed_ms}ms)")
            except Exception as exc:
                failures.append(f"[{cat}] {query!r} -> ERROR {exc}")

    total = len(EVAL_QUERIES)
    print(f"Live Baseline ({base}): Top-1={top1}/{total} ({top1 * 100 // total}%), Top-3={top3}/{total} ({top3 * 100 // total}%)")
    if failures:
        print(f"Failures ({len(failures)}):")
        for line in failures:
            print(f"  - {line}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
