#!/usr/bin/env python3
"""Build a standalone native app from a checkout; never installs or reads personal data."""
from pathlib import Path
import argparse
import os
import platform
import plistlib
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", choices=["universal", "native", "arm64", "x86_64"], default="universal")
    parser.add_argument("--skip-tests", action="store_true")
    args = parser.parse_args()
    if platform.system() != "Darwin":
        raise SystemExit("macOS with Xcode Command Line Tools is required for the Mac build.")
    shared = ROOT / "shared"
    if not (shared / "EnglishChinese.sqlite").is_file():
        raise SystemExit("Run python3 scripts/prepare_resources.py first.")
    chosen = platform.machine() if args.arch == "native" else args.arch
    arches = ["arm64", "x86_64"] if chosen == "universal" else [chosen]
    output = ROOT / "dist" / "macOS"
    build = ROOT / "build" / "macOS"
    output.mkdir(parents=True, exist_ok=True)
    build.mkdir(parents=True, exist_ok=True)
    app = output / "随手记词.app"
    if app.exists():
        shutil.rmtree(app)
    contents = app / "Contents"
    resources = contents / "Resources"
    executable = contents / "MacOS" / "QuickWords"
    resources.mkdir(parents=True)
    executable.parent.mkdir()
    modules = ["main", "DeepSeekClient", "ModelSettings", "ExplanationPanel", "WordDetailPanel",
               "AppAI", "VisualContext", "WordForms", "ScreenText"]
    command = ["xcrun", "swiftc", "-swift-version", "5", "-Osize", "-framework", "AppKit",
               "-framework", "Security", "-framework", "Vision", "-framework", "ScreenCaptureKit", "-lsqlite3"]
    binaries = []
    for arch in arches:
        binary = build / ("QuickWords-" + arch)
        subprocess.run(command + ["-target", arch + "-apple-macosx14.0"] +
                       [str(HERE / "Sources" / (name + ".swift")) for name in modules] +
                       ["-o", str(binary)], check=True)
        binaries.append(binary)
    if len(binaries) == 1:
        shutil.copy2(binaries[0], executable)
    else:
        subprocess.run(["lipo", "-create", *map(str, binaries), "-output", str(executable)], check=True)
    for name in ["AI-prompt.txt", "EnglishChinese.sqlite", "CommonMeanings.json", "ECDICT-LICENSE.txt",
                 "ECDICT-SOURCE.txt", "dictionary-manifest.json", "CommonMeanings-Sources.txt",
                 "CommonMeanings-Sources.json", "AppIcon.icns"]:
        shutil.copy2(shared / name, resources / name)
    shutil.copy2(ROOT / "LICENSE", resources / "LICENSE.txt")
    (resources / "THIRD-PARTY-NOTICES.txt").write_text(
        "Quick Words macOS distribution notices\n\n"
        "Quick Words application source: MIT License. See LICENSE.txt.\n\n"
        "ECDICT / skywind3000: MIT License.\n"
        "https://github.com/skywind3000/ECDICT\n"
        "Complete copyright and license: ECDICT-LICENSE.txt.\n"
        "Pinned source and conversion details: ECDICT-SOURCE.txt and dictionary-manifest.json.\n\n"
        "Curated brief meanings and reference sources: CommonMeanings-Sources.txt and\n"
        "CommonMeanings-Sources.json. The underlying ECDICT data retains its original license.\n\n"
        "The application dynamically links SQLite and Apple system frameworks supplied\n"
        "by macOS; their binaries are not copied into this app bundle.\n",
        encoding="utf-8",
    )
    info = {
        "CFBundleIdentifier": "app.quickwords.desktop", "CFBundleName": "随手记词",
        "CFBundleDisplayName": "随手记词", "CFBundleExecutable": "QuickWords",
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "20",
        "CFBundleIconFile": "AppIcon", "LSMinimumSystemVersion": "14.0", "LSUIElement": True,
        "LSMultipleInstancesProhibited": True, "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    identity = os.environ.get("CODE_SIGN_IDENTITY", "-")
    sign = ["codesign", "--force", "--deep", "--sign", identity]
    if identity != "-":
        sign += ["--options", "runtime", "--timestamp"]
    subprocess.run(sign + [str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    if not args.skip_tests:
        subprocess.run([str(executable), "--self-test"], check=True)
    archive = output / ("QuickWords-macOS-" + chosen + ".zip")
    if archive.exists():
        archive.unlink()
    subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app), str(archive)], check=True)
    print("Built:", app)
    print("Archive:", archive)
    print("Signing:", "ad hoc (local development)" if identity == "-" else "Developer ID identity")


if __name__ == "__main__":
    main()
