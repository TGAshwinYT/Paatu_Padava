#!/usr/bin/env python3
"""Compile backend-data-hf/requirements.in into a Linux Python 3.13 hashed requirements.txt."""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REQ_IN = ROOT / "backend-data-hf" / "requirements.in"
REQ_OUT = ROOT / "backend-data-hf" / "requirements.txt"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Re-compile in place and fail if backend-data-hf/requirements.txt has uncommitted drift.",
    )
    args = parser.parse_args()

    if args.check and "--hash=sha256:" not in REQ_OUT.read_text(encoding="utf-8"):
        print(
            "::warning::backend-data-hf/requirements.txt is not yet compiled with hashes; "
            "skipping drift check until compile-linux-lockfile is committed.",
            file=sys.stderr,
        )
        return 0

    cmd = [
        sys.executable,
        "-m",
        "uv",
        "pip",
        "compile",
        str(REQ_IN),
        "--no-header",
        "--generate-hashes",
        "--python-version",
        "3.13",
        "--python-platform",
        "x86_64-unknown-linux-gnu",
        "-o",
        str(REQ_OUT),
    ]
    res = subprocess.run(cmd, cwd=ROOT)
    if res.returncode != 0:
        return res.returncode

    if args.check:
        diff = subprocess.run(["git", "diff", "--exit-code", str(REQ_OUT)], cwd=ROOT)
        if diff.returncode != 0:
            print(
                "::error::backend-data-hf/requirements.txt is out of date with requirements.in. "
                "Run: python scripts/compile_backend_reqs.py",
                file=sys.stderr,
            )
            return diff.returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
