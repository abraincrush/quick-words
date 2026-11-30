#!/usr/bin/env python3
"""Verify and unpack the pinned offline dictionary; no network or user-data access."""
from __future__ import annotations

import argparse
from contextlib import closing
import gzip
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MAX_DICTIONARY_BYTES = 80 * 1024 * 1024


def digest(path: Path) -> str:
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def validate_database(path: Path, manifest: dict) -> None:
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as database:
        if database.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
            raise ValueError("Dictionary SQLite integrity check failed")
        for table, count_key in [("entries", "entries"), ("forms", "forms")]:
            count = database.execute("SELECT count(*) FROM " + table).fetchone()[0]
            if count != manifest[count_key]:
                raise ValueError("Dictionary record count differs from its manifest")


def prepare(resource_dir: Path = ROOT / "shared", *, verify_only: bool = False) -> Path:
    manifest = json.loads((resource_dir / "dictionary-manifest.json").read_text(encoding="utf-8"))
    if (manifest.get("format_version") != 1 or manifest.get("archive") != "dictionary.sqlite.gz"
            or manifest.get("output") != "EnglishChinese.sqlite"):
        raise ValueError("Unrecognized dictionary manifest")
    expected_size = manifest["output_bytes"]
    if not isinstance(expected_size, int) or not 0 < expected_size <= MAX_DICTIONARY_BYTES:
        raise ValueError("Dictionary output size exceeds the allowed bound")
    if not (resource_dir / "ECDICT-LICENSE.txt").is_file():
        raise ValueError("The ECDICT license notice must accompany the dictionary")
    archive = resource_dir / manifest["archive"]
    if archive.stat().st_size != manifest["archive_bytes"] or digest(archive) != manifest["archive_sha256"]:
        raise ValueError("Dictionary archive checksum mismatch; restore it from Git")
    output = resource_dir / manifest["output"]
    if output.is_file() and output.stat().st_size == expected_size and digest(output) == manifest["output_sha256"]:
        validate_database(output, manifest)
        return output
    if verify_only:
        raise ValueError("Prepared dictionary is absent or changed; run prepare_resources.py")

    temporary: Path | None = None
    try:
        descriptor, filename = tempfile.mkstemp(prefix=".dictionary-", suffix=".tmp", dir=resource_dir)
        temporary = Path(filename)
        checksum = hashlib.sha256()
        total = 0
        with os.fdopen(descriptor, "wb") as destination, gzip.open(archive, "rb") as compressed:
            while chunk := compressed.read(1024 * 1024):
                total += len(chunk)
                if total > expected_size:
                    raise ValueError("Dictionary expanded beyond the manifest size")
                checksum.update(chunk)
                destination.write(chunk)
            destination.flush()
            os.fsync(destination.fileno())
        if total != expected_size or checksum.hexdigest() != manifest["output_sha256"]:
            raise ValueError("Expanded dictionary checksum mismatch")
        validate_database(temporary, manifest)
        temporary.replace(output)
        return output
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="Check resources without generating files")
    args = parser.parse_args()
    try:
        result = prepare(verify_only=args.verify_only)
    except (OSError, ValueError, KeyError, sqlite3.DatabaseError) as error:
        parser.exit(1, f"Resource preparation failed: {error}\n")
    print(f"Dictionary ready: {result.name} (verified SHA-256 and SQLite contents)")


if __name__ == "__main__":
    main()
