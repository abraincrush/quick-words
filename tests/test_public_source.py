import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("check_public", ROOT / "scripts/check_public.py")
public = importlib.util.module_from_spec(spec)
spec.loader.exec_module(public)


class PublicSourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="quick-words-source-test-")
        self.root = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def inspect_text(self, text, name="example.txt"):
        path = self.root / name
        path.write_text(text, encoding="utf-8")
        return public.inspect(path, self.root)

    def test_credential_detected_without_echoing_value(self):
        value = "sk-" + "x" * 30
        results = self.inspect_text(value)
        self.assertEqual(results[0][2], "API or GitHub credential")
        self.assertNotIn(value, repr(results))

    def test_local_notebook_rejected(self):
        self.assertTrue(self.inspect_text("{}", "words.json"))

    def test_ordinary_source_allowed(self):
        self.assertEqual(self.inspect_text("API keys stay in the operating system credential store."), [])

    def test_personal_home_path_detected(self):
        path = "/".join(["", "Users", "personal-account", "private.txt"])
        self.assertEqual(self.inspect_text(path)[0][2], "personal macOS home path")


if __name__ == "__main__":
    unittest.main()
