"""
Indic phonetic sound-key matching, parallel spelling variants, and bounded
collective query-to-title rewrite cache for Paatu Padava backend.
"""

from collections import OrderedDict
import logging
import re
from typing import Dict, List, Optional, Tuple
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

import models

logger = logging.getLogger(__name__)

_NON_ALNUM = re.compile(r"[^a-z0-9\s]+")
_MULTI_SPACE = re.compile(r"\s+")

_VARIANT_RULES: Tuple[Tuple[str, str], ...] = (
    ("nj", "nch"),
    ("nch", "nj"),
    ("nc", "nch"),
    ("zh", "l"),
    ("th", "dh"),
    ("dh", "th"),
    ("nd", "nth"),
    ("nth", "nd"),
    ("aa", "a"),
    ("ee", "i"),
    ("oo", "u"),
    ("ch", "j"),
    ("j", "ch"),
)


def _encode_word(word: str) -> str:
    if not word:
        return ""
    out: List[str] = []
    last = ""

    def emit(ch: str) -> None:
        nonlocal last
        if ch != last:
            out.append(ch)
            last = ch

    i = 0
    n = len(word)
    while i < n:
        two = word[i : i + 2]
        if two == "ch":
            emit("j")
            i += 2
            continue
        if two == "sh":
            emit("s")
            i += 2
            continue
        if two in ("th", "dh"):
            emit("t")
            i += 2
            continue
        if two in ("ph", "bh"):
            emit("p")
            i += 2
            continue
        if two in ("kh", "gh"):
            emit("k")
            i += 2
            continue
        if two == "zh":
            emit("l")
            i += 2
            continue
        if two in ("ei", "ai"):
            emit("a")
            i += 2
            continue
        if two in ("ou", "au"):
            emit("u")
            i += 2
            continue

        ch = word[i]
        if ch in ("c", "j"):
            emit("j")
        elif ch in ("d", "t"):
            emit("t")
        elif ch in ("b", "p", "f"):
            emit("p")
        elif ch in ("g", "k", "q"):
            emit("k")
        elif ch in ("z", "l"):
            emit("l")
        elif ch in ("v", "w"):
            emit("v")
        elif ch in ("e", "a"):
            emit("a")
        elif ch in ("y", "i"):
            emit("i")
        elif ch in ("o", "u"):
            emit("u")
        elif ch == "h":
            if i == 0:
                emit("h")
        else:
            emit(ch)
        i += 1
    return "".join(out)


def to_strict_sound_key(text: str) -> str:
    """Strict key keeping kadal/kathal, mari/maari, pan/ban, tamil/damil distinct."""
    if not text:
        return ""
    cleaned = _MULTI_SPACE.sub(" ", _NON_ALNUM.sub(" ", text.lower())).strip()
    if not cleaned:
        return ""
    words: List[str] = []
    for w in cleaned.split():
        out: List[str] = []
        i = 0
        while i < len(w):
            two = w[i : i + 2]
            if two == "ch":
                out.append("j")
                i += 2
            elif two in ("dh", "th"):
                out.append("th")
                i += 2
            elif two in ("bh", "ph"):
                out.append("bh")
                i += 2
            elif two == "zh":
                out.append("z")
                i += 2
            else:
                ch = w[i]
                if ch in ("c", "j"):
                    out.append("j")
                elif ch == "w":
                    out.append("v")
                elif ch == "q":
                    out.append("k")
                else:
                    out.append(ch)
                i += 1
        words.append("".join(out))
    return " ".join(words)


def to_sound_key(text: str) -> str:
    if not text:
        return ""
    cleaned = _MULTI_SPACE.sub(" ", _NON_ALNUM.sub(" ", text.lower())).strip()
    if not cleaned:
        return ""
    return " ".join(k for k in (_encode_word(w) for w in cleaned.split()) if k)


def is_near_sound_match(a: str, b: str) -> bool:
    if a == b:
        return True
    if abs(len(a) - len(b)) > 1 or len(a) < 4 or len(b) < 4:
        return False
    i = j = edits = 0
    while i < len(a) and j < len(b):
        if a[i] == b[j]:
            i += 1
            j += 1
            continue
        edits += 1
        if edits > 1:
            return False
        if len(a) == len(b) and i + 1 < len(a) and j + 1 < len(b) and a[i] == b[j + 1] and a[i + 1] == b[j]:
            i += 2
            j += 2
        elif len(a) > len(b):
            i += 1
        elif len(b) > len(a):
            j += 1
        else:
            i += 1
            j += 1
    if i < len(a) or j < len(b):
        edits += 1
    return edits <= 1


def generate_variants(query: str, max_variants: int = 2) -> List[str]:
    clean = (query or "").strip()
    if len(clean) < 3 or max_variants <= 0:
        return []
    lower = clean.lower()
    seen = {lower}
    variants: List[str] = []
    for src, dst in _VARIANT_RULES:
        if len(variants) >= max_variants:
            break
        if src in lower:
            cand = lower.replace(src, dst, 1)
            if len(cand) >= 3 and cand not in seen:
                seen.add(cand)
                variants.append(cand)
    return variants


def phonetic_relevance_boost(query: str, title: str) -> float:
    q_key = to_strict_sound_key(query)
    if len(q_key) < 3:
        return 0.0
    t_key = to_strict_sound_key(title)
    if not t_key:
        return 0.0
    if t_key == q_key:
        return 90.0
    if t_key.startswith(q_key):
        return 55.0
    if q_key in t_key:
        return 35.0
    q_tokens = [t for t in q_key.split() if len(t) >= 3]
    if not q_tokens:
        return 0.0
    t_tokens = [t for t in t_key.split() if len(t) >= 3]
    matched = sum(1 for qt in q_tokens if any(tt == qt or is_near_sound_match(qt, tt) for tt in t_tokens))
    return 45.0 * (matched / len(q_tokens)) if matched > 0 else 0.0


class CollectiveRewriteCache:
    """Bounded in-memory aggregator mapping (sound_key, raw_query) -> canonical title."""

    _max_entries = 2000
    _max_titles_per_bucket = 20
    _max_title_len = 120
    _entries: "OrderedDict[str, Dict[str, int]]" = OrderedDict()

    @classmethod
    def record_click(cls, query: Optional[str], title: Optional[str]) -> None:
        q_norm = " ".join((query or "").lower().split())
        t_clean = (title or "").strip()[: cls._max_title_len]
        if len(q_norm) < 2 or not t_clean:
            return
        keys = [f"q:{q_norm}"]
        sk = to_sound_key(q_norm)
        if len(sk) >= 3:
            keys.append(f"s:{sk}")
        for k in keys:
            bucket = cls._entries.get(k)
            if bucket is None:
                if len(cls._entries) >= cls._max_entries:
                    cls._entries.popitem(last=False)
                bucket = {}
                cls._entries[k] = bucket
            else:
                cls._entries.move_to_end(k)
            if t_clean not in bucket and len(bucket) >= cls._max_titles_per_bucket:
                min_title = min(bucket.items(), key=lambda kv: kv[1])[0]
                del bucket[min_title]
            bucket[t_clean] = bucket.get(t_clean, 0) + 1

    @classmethod
    def get_rewrite(cls, query: str) -> Optional[str]:
        q_norm = " ".join((query or "").lower().split())
        if len(q_norm) < 2:
            return None
        for k in (f"q:{q_norm}", f"s:{to_sound_key(q_norm)}"):
            bucket = cls._entries.get(k)
            if bucket:
                cls._entries.move_to_end(k)
                return max(bucket.items(), key=lambda kv: kv[1])[0]
        return None

    @classmethod
    def clear(cls) -> None:
        cls._entries.clear()


async def record_persistent_click(db: Optional[AsyncSession], query: Optional[str], title: Optional[str]) -> None:
    """Persists collective (query/sound_key -> title) click votes in Postgres."""
    if db is None:
        return
    q_norm = " ".join((query or "").lower().split())
    t_clean = (title or "").strip()[:120]
    if len(q_norm) < 2 or not t_clean:
        return
    keys = [f"q:{q_norm[:200]}"]
    sk = to_sound_key(q_norm)
    if len(sk) >= 3:
        keys.append(f"s:{sk[:200]}")
    try:
        for k in keys:
            stmt = select(models.CollectiveSearchRewrite).where(
                models.CollectiveSearchRewrite.query_key == k,
                models.CollectiveSearchRewrite.title == t_clean,
            )
            res = await db.execute(stmt)
            row = res.scalar_one_or_none()
            if row is not None:
                row.click_count = (row.click_count or 0) + 1
            else:
                db.add(models.CollectiveSearchRewrite(query_key=k, title=t_clean, click_count=1))
        await db.commit()
    except Exception as exc:
        logger.warning("CollectiveSearchRewrite persist notice: %s", exc)
        await db.rollback()


async def get_persistent_rewrite(db: Optional[AsyncSession], query: str) -> Optional[str]:
    """Looks up collective rewrite from memory first, falling back to Postgres."""
    cached = CollectiveRewriteCache.get_rewrite(query)
    if cached:
        return cached
    if db is None:
        return None
    q_norm = " ".join((query or "").lower().split())
    if len(q_norm) < 2:
        return None
    keys = [f"q:{q_norm[:200]}"]
    sk = to_sound_key(q_norm)
    if len(sk) >= 3:
        keys.append(f"s:{sk[:200]}")
    try:
        for k in keys:
            stmt = (
                select(models.CollectiveSearchRewrite)
                .where(models.CollectiveSearchRewrite.query_key == k)
                .order_by(models.CollectiveSearchRewrite.click_count.desc())
                .limit(1)
            )
            res = await db.execute(stmt)
            row = res.scalar_one_or_none()
            if row and row.title:
                CollectiveRewriteCache.record_click(query, row.title)
                return row.title
    except Exception as exc:
        logger.warning("CollectiveSearchRewrite lookup notice: %s", exc)
    return None
