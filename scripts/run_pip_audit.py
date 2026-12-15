#!/usr/bin/env python3
"""Run pip-audit with unexpired allowlist entries from backend-data-hf/.audit-ignore.txt."""
import datetime
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REQ_FILE = ROOT / "backend-data-hf" / "requirements.txt"
IGNORE_FILE = ROOT / "backend-data-hf" / ".audit-ignore.txt"


def load_active_ignores(path: Path, today: datetime.date) -> list[str]:
    if not path.exists():
        return []
    ignores: list[str] = []
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 2:
            print(f"Skipping malformed .audit-ignore.txt line {lineno}: {raw}", file=sys.stderr)
            continue
        vuln_id, expiry_str = parts[0], parts[1]
        try:
            expiry = datetime.date.fromisoformat(expiry_str)
        except ValueError:
            print(f"Skipping invalid expiry date on line {lineno}: {expiry_str}", file=sys.stderr)
            continue
        if expiry >= today:
            ignores.extend(["--ignore-vuln", vuln_id])
        else:
            print(f"Expired audit ignore for {vuln_id} (expired {expiry_str}); enforcing check.", file=sys.stderr)
    return ignores


def main() -> int:
    today = datetime.date.today()
    ignore_flags = load_active_ignores(IGNORE_FILE, today)
    cmd = [
        "pip-audit",
        "-r",
        str(REQ_FILE),
        "--no-deps",
        "--disable-pip",
        *ignore_flags,
    ]
    return subprocess.run(cmd, cwd=ROOT).returncode


if __name__ == "__main__":
    raise SystemExit(main())
