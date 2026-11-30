#!/usr/bin/env python3
"""Pure regression tests. No screens, personal files, Keychain, or network are accessed."""
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SRC = HERE / "Sources"
FLAGS = ["xcrun", "swiftc", "-swift-version", "5", "-Osize", "-framework", "AppKit", "-framework", "Security",
         "-framework", "Vision", "-framework", "ScreenCaptureKit", "-lsqlite3"]
MODULES = ["DeepSeekClient", "ModelSettings", "ExplanationPanel", "WordDetailPanel", "AppAI", "VisualContext", "WordForms", "ScreenText"]

with tempfile.TemporaryDirectory(prefix="quickwords-tests-") as folder:
    folder = Path(folder)
    for name, modules in [
        ("VisualContextTests", ["WordForms", "VisualContext"]),
        ("WordFormsTests", ["WordForms", "VisualContext", "ScreenText"]),
        ("ConfigAndTextTests", ["ModelSettings", "DeepSeekClient", "ExplanationPanel", "WordForms", "ScreenText"]),
    ]:
        files = [SRC / (m + ".swift") for m in modules]
        if name == "ConfigAndTextTests":
            # Client validation uses this production pure helper, without app startup.
            source = (SRC / "main.swift").read_text()
            helper = source[source.index("enum BriefMeaning {"):source.index("enum DictionaryError:")]
            (folder / "BriefMeaning.swift").write_text("import Foundation\n" + helper)
            files.append(folder / "BriefMeaning.swift")
        exe = folder / name
        subprocess.run(FLAGS + [*map(str, files), str(HERE / (name + ".swift")), "-o", str(exe)], check=True)
        subprocess.run([str(exe), str(ROOT / "shared" / "EnglishChinese.sqlite")], cwd=ROOT, check=True)
    source = (SRC / "main.swift").read_text().split('if CommandLine.arguments.contains("--self-test") {', 1)[0]
    source += '\ndo { try selfTest(); lookupFlowTest(); try notebookPersistenceTests() } catch { fputs("Tests failed: \\(error)\\n", stderr); exit(1) }\n'
    (folder / "main.swift").write_text(source)
    exe = folder / "NotebookTests"
    subprocess.run(FLAGS + [str(folder / "main.swift"), *[str(SRC / (m + ".swift")) for m in MODULES],
                           str(HERE / "NotebookPersistenceTests.swift"), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
print("All macOS pure tests passed.")
