#!/usr/bin/env python3
"""Rebuild the two fixture apps and capture the current ShipHook interfaces."""
from argparse import ArgumentParser
from contextlib import nullcontext
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import tempfile

WEBSITE = Path(__file__).resolve().parents[1]
REPO = WEBSITE.parent
WORK = WEBSITE / ".work"
BRAND = REPO / "ShipHook" / "Resources" / "WebBrand"
MEDIA = WEBSITE / "public" / "assets" / "media"
DEVELOPER_CAPTURES = (
    "developer", "developer-setup", "developer-history", "developer-result", "developer-xcode",
)
DASHBOARD_CAPTURES = ("dashboard", "dashboard-builds", "dashboard-light")


def run(command, *, timeout, env, log=None):
    try:
        if log:
            with log.open("w") as output:
                subprocess.run(command, cwd=REPO, env=env, check=True, timeout=timeout,
                               stdout=output, stderr=subprocess.STDOUT)
        else:
            subprocess.run(command, cwd=REPO, env=env, check=True, timeout=timeout)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        if log:
            print(f"See {log}")
        raise SystemExit(str(exc)) from exc


def export_icon(bundle_contents, destination, env):
    with (bundle_contents / "Info.plist").open("rb") as info:
        name = plistlib.load(info)["CFBundleIconFile"]
    filename = name if name.endswith(".icns") else name + ".icns"
    run(["sips", "-s", "format", "png", "-Z", "256", bundle_contents / "Resources" / filename,
         "--out", destination], timeout=30, env=env)


def make_demo_checkout(capture, env):
    root = capture / "tidal-notes"
    source = root / "Tidal Notes"
    source.mkdir(parents=True)
    project = root / "Tidal Notes.xcodeproj"
    schemes = project / "xcshareddata" / "xcschemes"
    schemes.mkdir(parents=True)
    # The handoff scanner reads the shared scheme. This fixture never archives the dummy app.
    (project / "project.pbxproj").write_text("// ShipHook website demo\n")
    (schemes / "Tidal Notes.xcscheme").write_text('''<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.3">
  <BuildAction><BuildActionEntries><BuildActionEntry buildForArchiving="YES">
    <BuildableReference BuildableName="Tidal Notes.app" BlueprintName="Tidal Notes" ReferencedContainer="container:Tidal Notes.xcodeproj"/>
  </BuildActionEntry></BuildActionEntries></BuildAction>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
    git_env = {key: value for key, value in env.items() if not key.startswith("GIT_")}
    git_env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")

    def git(*arguments):
        subprocess.run(["/usr/bin/git", "-C", root, "-c", "core.hooksPath=/dev/null", *arguments],
                       env=git_env, timeout=20, check=True, stdout=subprocess.DEVNULL)

    git("init", "--initial-branch=main", "--template=")
    git("config", "user.name", "Maya Chen")
    git("config", "user.email", "maya@example.com")
    git("config", "commit.gpgsign", "false")
    git("remote", "add", "origin", "https://github.com/northstar-labs/tidal-notes.git")
    (root / "README.md").write_text("# Tidal Notes\nA small Mac app for capturing ideas.\n")
    git("add", ".")
    git("commit", "-m", "Set up the notes workspace")
    (source / "Notebook.swift").write_text('''import Foundation

struct Notebook: Identifiable {
    let id = UUID()
    var name: String
    var notes: [String] = []
}
''')
    git("add", ".")
    git("commit", "-m", "Add notebooks and saved notes")
    quick_capture = '''import SwiftUI

struct QuickCaptureView: View {
    @State private var note = ""
    var save: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick Capture").font(.headline)
            TextField("Capture an idea…", text: $note)
            Button("Save Note") { save(note) }
        }
        .padding(20)
    }
}
'''
    (source / "QuickCaptureView.swift").write_text(quick_capture)
    git("add", ".")
    git("commit", "-m", "Add Quick Capture to the menu bar")
    git("tag", "v2.4.0", "HEAD~1")
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    git("branch", "--set-upstream-to=origin/main", "main")
    git("switch", "-c", "feature/quick-capture")
    (root / "README.md").write_text("# Tidal Notes\nUse Quick Capture to save an idea without opening a notebook.\n")
    git("add", "README.md")
    (source / "QuickCaptureView.swift").write_text(quick_capture.replace(
        '            Button("Save Note") { save(note) }', '''            Button("Save Note") { save(note) }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)'''
    ))


def compile_tool(name, env):
    run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path", WORK / "swift-cache",
         WEBSITE / "scripts" / (name + ".swift"), "-o", WORK / name],
        timeout=180, env=env, log=WORK / f"{name}-build.log")


def capture_interfaces(capture, env, developer_only, dashboard_only):
    if not dashboard_only:
        make_demo_checkout(capture, env)
    packages = Path(env.get("SHIPHOOK_MEDIA_PACKAGES", WORK / "SourcePackages")).expanduser().resolve()
    package_args = ["-clonedSourcePackagesDirPath", packages]
    if (packages / "workspace-state.json").is_file():
        package_args += ["-skipPackageUpdates"]
    for scheme, suffix, derived_name, screenshot, icon in (
        ("ShipHook", "agent", "DerivedData", "shiphook.png", "shiphook-icon.png"),
        ("ShipHook Developer", "developer", "DeveloperDerivedData", "developer.png", "developer-icon.png"),
    ):
        if (developer_only and suffix == "agent") or (dashboard_only and suffix == "developer"):
            continue
        derived = WORK / derived_name
        print(f"Building {scheme} fixtures", flush=True)
        run(["xcodebuild", "-project", REPO / "ShipHook.xcodeproj", "-scheme", scheme,
             "-configuration", "Debug", "-derivedDataPath", derived, *package_args,
             "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO", "ENABLE_DEBUG_DYLIB=NO",
             f"PRODUCT_BUNDLE_IDENTIFIER=com.example.shiphook.website.media.{suffix}",
             "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG SHIPHOOK_MEDIA", "build"],
            timeout=1_200, env=env, log=WORK / f"{suffix}-build.log")
        bundle_contents = derived / "Build" / "Products" / "Debug" / (scheme + ".app") / "Contents"
        executable = bundle_contents / "MacOS" / scheme
        if b"SHIPHOOK_MEDIA_OUTPUT" not in executable.read_bytes():
            raise SystemExit(f"{scheme} is missing the media fixture flag. Refusing to launch it.")
        print(f"Capturing {scheme}", flush=True)
        capture_log = WORK / f"{suffix}-capture.log"
        capture_env = {**env, "SHIPHOOK_MEDIA_OUTPUT": str(capture)}
        if dashboard_only:
            capture_env["SHIPHOOK_MEDIA_DASHBOARD_ONLY"] = "1"
            screenshot = "dashboard.html"
        else:
            export_icon(bundle_contents, capture / icon, env)
        run([executable], timeout=90, env=capture_env, log=capture_log)
        if not (capture / screenshot).is_file():
            raise SystemExit(f"{scheme} closed without capturing its window. See {capture_log}")

    if developer_only:
        shutil.copyfile(MEDIA / "shiphook-icon.png", capture / "shiphook-icon.png")
        shutil.copyfile(MEDIA / "shiphook.png", capture / "shiphook.png")
        for name in ("dashboard", "dashboard-builds"):
            run(["sips", "-s", "format", "png", MEDIA / (name + ".jpg"), "--out", capture / (name + ".png")],
                timeout=30, env=env)
    else:
        compile_tool("dashboard-capture", env)
        print("Capturing the dashboard", flush=True)
        run([WORK / "dashboard-capture", capture, BRAND], timeout=45, env=env, log=WORK / "dashboard-capture.log")


def publish_media(capture, staged, env, developer_only, dashboard_only):
    native_captures = () if dashboard_only else DEVELOPER_CAPTURES
    if not (developer_only or dashboard_only):
        native_captures = ("shiphook", *native_captures)
    dashboard_captures = () if developer_only else DASHBOARD_CAPTURES
    for name in native_captures:
        run(["sips", "-Z", "1680", capture / (name + ".png"), "--out", staged / (name + ".png")],
            timeout=30, env=env)
    for name in dashboard_captures:
        run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "89", "-Z", "1680",
             capture / (name + ".png"), "--out", staged / (name + ".jpg")], timeout=30, env=env)

    assets = [name + ".png" for name in native_captures]
    assets.extend(name + ".jpg" for name in dashboard_captures)
    if not dashboard_only:
        for name in ("shiphook-icon.png", "developer-icon.png"):
            shutil.copyfile(capture / name, staged / name)
        compile_tool("encode-overview", env)
        print("Encoding the product film", flush=True)
        run([WORK / "encode-overview", capture, staged], timeout=240, env=env, log=WORK / "encode-overview.log")
        assets.extend(("developer-icon.png", "overview.jpg", "overview.mp4", "overview.vtt"))
        if not developer_only:
            assets.append("shiphook-icon.png")
    for name in assets:
        if (staged / name).stat().st_size == 0:
            raise SystemExit(f"Media regeneration produced an empty {name}.")
    MEDIA.mkdir(parents=True, exist_ok=True)
    for name in assets:
        (staged / name).replace(MEDIA / name)


def main():
    parser = ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--keep-captures", action="store_true", help="Keep the raw captures")
    source.add_argument("--from-captures", type=Path, help="Render from retained captures without relaunching the apps")
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--developer-only", action="store_true",
                       help="Refresh the Developer screenshots and film using the published dashboard capture")
    scope.add_argument("--dashboard-only", action="store_true", help="Capture the web dashboard from the current source")
    args = parser.parse_args()
    WORK.mkdir(exist_ok=True)
    env = os.environ.copy()
    if "DEVELOPER_DIR" not in env and Path("/Applications/Xcode.app/Contents/Developer").is_dir():
        env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    run(["xcodebuild", "-version"], timeout=30, env=env)

    if args.from_captures:
        scratch = nullcontext(args.from_captures.expanduser().resolve())
    elif args.keep_captures:
        scratch = nullcontext(tempfile.mkdtemp(prefix="media-", dir=WORK))
    else:
        scratch = tempfile.TemporaryDirectory(prefix="media-", dir=WORK)
    with scratch as temporary:
        capture = Path(temporary)
        if args.keep_captures:
            print(f"Keeping raw captures in {capture}", flush=True)
        if not args.from_captures:
            capture_interfaces(capture, env, args.developer_only, args.dashboard_only)
        with tempfile.TemporaryDirectory(prefix="publish-media-", dir=WORK) as staged:
            publish_media(capture, Path(staged), env, args.developer_only, args.dashboard_only)
    print(f"Refreshed website media in {MEDIA}")


if __name__ == "__main__":
    main()
