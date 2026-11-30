import datetime
import hashlib
import json
from pathlib import Path
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]
AI_FIELDS = {
    "short_meaning", "basic_meaning", "scene_reconstruction", "sentence_translation",
    "native_intuition", "why_this_word", "usage_feel", "comparison", "memory_hook",
    "example_en", "example_zh", "uncertainty",
}


class SharedContractTests(unittest.TestCase):
    def test_windows_ocr_model_is_bundled_and_matches_pinned_source(self):
        resources = ROOT / "windows/Resources/tessdata"
        provenance = json.loads((resources / "SOURCE.json").read_text(encoding="utf-8"))
        model = resources / "eng.traineddata"
        self.assertTrue(model.is_file(), "The offline model must be committed; no runtime fetch is used")
        self.assertEqual(hashlib.sha256(model.read_bytes()).hexdigest(), provenance["eng_sha256"])
        self.assertEqual(len(provenance["commit"]), 40)
        self.assertTrue((resources / "LICENSE").is_file())

    def test_prompt_has_exact_twelve_string_fields(self):
        prompt = (ROOT / "shared/AI-prompt.txt").read_text(encoding="utf-8")
        template = json.loads(prompt[prompt.rfind("\n{") + 1:])
        self.assertEqual(set(template), AI_FIELDS)
        self.assertTrue(all(isinstance(value, str) for value in template.values()))
        self.assertLess(list(template).index("basic_meaning"), list(template).index("scene_reconstruction"))

    def test_notebook_fixture_uses_cross_platform_types(self):
        fixture = json.loads((ROOT / "tests/fixtures/notebook.json").read_text(encoding="utf-8"))
        self.assertEqual(fixture["version"], 1)
        for word in fixture["words"]:
            uuid.UUID(word["id"])
            for key in ("created", "updated"):
                datetime.datetime.fromisoformat(word[key].replace("Z", "+00:00"))
            self.assertIsInstance(word["text"], str)
            self.assertIsInstance(word["meaning"], str)
            saved = word.get("ai")
            if saved:
                self.assertEqual(set(saved["explanation"]), AI_FIELDS)
                self.assertTrue(all(isinstance(v, str) for v in saved["explanation"].values()))
                datetime.datetime.fromisoformat(saved["generatedAt"].replace("Z", "+00:00"))
                for key in ("context", "source", "sentence"):
                    self.assertIsInstance(saved[key], str)
        # There is deliberately no credential or machine-specific path in the portable file.
        self.assertNotIn("api_key", json.dumps(fixture))


if __name__ == "__main__":
    unittest.main()
