#!/usr/bin/env python3
"""Fail before publication if candidate source files include personal data or credentials.

This is a conservative local check, not a substitute for reviewing the Git diff.
Only finding locations and categories are printed; matching values are never printed.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
IGNORED_DIRS = {".git", ".build", "dist", "build", "bin", "obj", ".venv", "venv", "__pycache__", "node_modules"}
BINARY_SUFFIXES = {".gz", ".icns", ".ico", ".png", ".jpg", ".jpeg", ".traineddata"}
FORBIDDEN_NAMES = {"words.json", "words.backup.json", "config.json", "capture-status.json", "hosts.yml", ".DS_Store"}
PATTERNS = [
    ("API or GitHub credential", re.compile(r"(?:sk-|gh[pousr]_|github_pat_)[A-Za-z0-9_-]{18,}")),
    ("private key", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    ("personal macOS home path", re.compile(r"/Users/[A-Za-z0-9][^/\s<>\"']*/")),
    ("personal Windows home path", re.compile(r"[A-Za-z]:[\\/]Users[\\/][A-Za-z0-9][^\\/\s<>\"']*[\\/]")),
    ("hard-coded bearer token", re.compile(r"Bearer\s+[A-Za-z0-9_.-]{24,}")),
]


def candidate_files(root: Path, *, tracked: bool) -> list[Path]:
    if tracked:
        result = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True)
        return [root / name.decode("utf-8") for name in result.stdout.split(b"\0") if name]
    return [path for path in root.rglob("*") if path.is_file()
            and not any(part in IGNORED_DIRS for part in path.relative_to(root).parts)]


def inspect(path: Path, root: Path) -> list[tuple[str, int, str]]:
    relative = path.relative_to(root).as_posix()
    findings: list[tuple[str, int, str]] = []
    name = path.name.lower()
    if (name in {value.lower() for value in FORBIDDEN_NAMES} or name.startswith(".env")
            or path.suffix.lower() in {".p12", ".pfx", ".key", ".pem", ".keychain-db"}
            or "备份" in relative or "clipboard-" in relative):
        findings.append((relative, 0, "personal/runtime/credential file"))
    if path.is_symlink():
        findings.append((relative, 0, "symlink must be reviewed before publication"))
        return findings
    if path.suffix.lower() in BINARY_SUFFIXES:
        return findings
    # Prepared dictionary is intentionally generated, never committed.
    if path.suffix.lower() in {".sqlite", ".db", ".zip", ".exe", ".dll", ".app"}:
        findings.append((relative, 0, "generated binary must not be committed"))
        return findings
    if path.stat().st_size > 2_000_000:
        findings.append((relative, 0, "unexpected large source file"))
        return findings
    try:
        content = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        findings.append((relative, 0, "unrecognized binary file"))
        return findings
    for number, line in enumerate(content.splitlines(), 1):
        for category, pattern in PATTERNS:
            if pattern.search(line):
                findings.append((relative, number, category))
    return findings


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tracked", action="store_true", help="Check only files staged/tracked by Git")
    args = parser.parse_args()
    try:
        files = candidate_files(ROOT, tracked=args.tracked)
        # Untracked build prerequisites are allowed locally; --tracked still rejects them.
        if not args.tracked:
            files = [path for path in files if path != ROOT / "shared/EnglishChinese.sqlite"]
        findings = [finding for path in files for finding in inspect(path, ROOT)]
    except (OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Public-source check could not finish: {type(error).__name__}\n")
    if findings:
        for filename, line, category in findings:
            print(f"{filename}:{line}: {category}", file=sys.stderr)
        parser.exit(1, f"Public-source check failed: {len(findings)} finding(s). Values were not printed.\n")
    print(f"Public-source check passed: {len(files)} file(s); no detected credentials or personal data")


if __name__ == "__main__":
    main()
