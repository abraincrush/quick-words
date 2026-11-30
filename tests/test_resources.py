import gzip
from contextlib import closing
import hashlib
import importlib.util
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare_resources", ROOT / "scripts/prepare_resources.py")
resources = importlib.util.module_from_spec(spec)
spec.loader.exec_module(resources)


class DictionaryPreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="quick-words-resource-test-")
        self.root = Path(self.temp.name)
        database = self.root / "fixture.sqlite"
        with closing(sqlite3.connect(database)) as con:
            con.execute("CREATE TABLE entries(word TEXT, meaning TEXT)")
            con.execute("INSERT INTO entries VALUES ('anchor', '锚')")
            con.execute("CREATE TABLE forms(form TEXT, lemma TEXT)")
            con.execute("INSERT INTO forms VALUES ('anchors', 'anchor')")
            con.commit()
        self.raw = database.read_bytes()
        database.unlink()
        compressed = gzip.compress(self.raw, mtime=0)
        (self.root / "dictionary.sqlite.gz").write_bytes(compressed)
        (self.root / "ECDICT-LICENSE.txt").write_text("Test license fixture only", encoding="utf-8")
        self.manifest = {
            "format_version": 1, "archive": "dictionary.sqlite.gz", "output": "EnglishChinese.sqlite",
            "archive_bytes": len(compressed), "archive_sha256": hashlib.sha256(compressed).hexdigest(),
            "output_bytes": len(self.raw), "output_sha256": hashlib.sha256(self.raw).hexdigest(),
            "entries": 1, "forms": 1,
        }
        self.write_manifest()

    def tearDown(self):
        self.temp.cleanup()

    def write_manifest(self):
        (self.root / "dictionary-manifest.json").write_text(json.dumps(self.manifest), encoding="utf-8")

    def test_verified_unpack_and_idempotent_reuse(self):
        output = resources.prepare(self.root)
        self.assertEqual(output.read_bytes(), self.raw)
        before = output.stat().st_mtime_ns
        self.assertEqual(resources.prepare(self.root, verify_only=True), output)
        self.assertEqual(output.stat().st_mtime_ns, before)

    def test_corrupt_archive_never_overwrites_existing_dictionary(self):
        output = resources.prepare(self.root)
        (self.root / "dictionary.sqlite.gz").write_bytes(b"broken archive")
        with self.assertRaisesRegex(ValueError, "archive checksum"):
            resources.prepare(self.root)
        self.assertEqual(output.read_bytes(), self.raw)

    def test_bounded_output_and_cleanup(self):
        self.manifest["output_bytes"] = 1
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, "expanded beyond"):
            resources.prepare(self.root)
        self.assertFalse((self.root / "EnglishChinese.sqlite").exists())
        self.assertEqual(list(self.root.glob(".dictionary-*")), [])

    def test_invalid_manifest_cannot_write_outside_resource_directory(self):
        self.manifest["output"] = "../outside.sqlite"
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, "Unrecognized"):
            resources.prepare(self.root)

    def test_license_must_ship_with_dictionary(self):
        (self.root / "ECDICT-LICENSE.txt").unlink()
        with self.assertRaisesRegex(ValueError, "license"):
            resources.prepare(self.root)


if __name__ == "__main__":
    unittest.main()
