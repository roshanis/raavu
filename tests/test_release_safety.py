# SPDX-License-Identifier: MIT
"""Release safety checks for the iPhone app (0.6.0 pilot plan, issue 178 section F).

These keep three things true by test, not by habit:

- P1: the app pulls in no code from the internet. Every Swift package it uses is a local folder in this
  repository, and the Xcode project names no remote package.
- P3: nothing the app or the widget logs can carry a reading, a ring name or address, or a tag. Logging
  calls (`print`, `debugPrint`, `NSLog`, `dump`, `os_log`, `Logger`) may appear only inside `#if DEBUG`, and
  nothing is ever marked `privacy: .public` or `%{public}`.
- A TestFlight build carries no test switch: the Release configurations, the shared settings file and the
  upload script add no compilation conditions or Swift flags, so `#if DEBUG` and `#if RING_GESTURE_TEST`
  code is never in it.

The source is read as text with comments removed; no app code runs here.
"""
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
PROJECT = IOS / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj"

APP_ROOTS = [IOS / "RingDiary" / "RingDiary", IOS / "RingDiary" / "RingWidget", IOS / "RingDiary" / "Shared",
             IOS / "RingDiaryCore" / "Sources", IOS / "RingKit" / "Sources"]

LOG_CALL = re.compile(r"(?<![\w.])(print|debugPrint|NSLog|dump|os_log)\s*\(|(?<![\w.])Logger\s*\(")
PUBLIC_LOG = ("privacy: .public", "privacy:.public", "%{public}")


def strip_comments(text: str) -> str:
    """The Swift text without /* */ and // comments. String contents are kept as they are."""
    text = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), text, flags=re.S)
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


def lines_outside_debug(text: str):
    """(line number, line) for every line that a Release build compiles: lines inside an `#if DEBUG`
    branch (or an `#if` whose condition needs DEBUG) are left out, and so is the `#else` of `#if !DEBUG`."""
    stack = []  # one entry per open #if: True while the current branch is debug-only
    for number, line in enumerate(strip_comments(text).splitlines(), start=1):
        directive = line.strip()
        if directive.startswith("#if"):
            condition = directive[3:]
            stack.append(_needs_debug(condition))
            continue
        if directive.startswith("#elseif"):
            if stack:
                stack[-1] = _needs_debug(directive[7:])
            continue
        if directive.startswith("#else"):
            if stack:
                stack[-1] = _else_needs_debug(stack[-1], _last_if_condition(text, number))
            continue
        if directive.startswith("#endif"):
            if stack:
                stack.pop()
            continue
        if not any(stack):
            yield number, line


def _needs_debug(condition: str) -> bool:
    """True when every way into this branch needs DEBUG: `DEBUG`, `DEBUG && x`, `(DEBUG && x)`."""
    condition = condition.strip()
    if "!DEBUG" in condition.replace(" ", "") or "||" in condition:
        return False
    return re.search(r"\bDEBUG\b", condition) is not None


def _else_needs_debug(branch_needed_debug: bool, condition: str) -> bool:
    # The #else of `#if !DEBUG` is debug-only; the #else of `#if DEBUG` is the Release branch.
    if condition is not None and condition.replace(" ", "").strip() == "!DEBUG":
        return True
    return False


def _last_if_condition(text: str, before_line: int):
    """The condition of the #if that the #else at `before_line` belongs to."""
    depth = 0
    lines = strip_comments(text).splitlines()[:before_line - 1]
    for line in reversed(lines):
        directive = line.strip()
        if directive.startswith("#endif"):
            depth += 1
        elif directive.startswith("#if") and not directive.startswith("#elseif"):
            if depth == 0:
                return directive[3:]
            depth -= 1
    return None


def app_swift_files():
    files = [p for root in APP_ROOTS for p in sorted(root.rglob("*.swift"))]
    assert len(files) > 100, "the app's sources were not found"
    return files


# ------------------------------------------------------------------ the scanner itself


def test_the_scanner_leaves_out_debug_branches_only():
    source = "\n".join([
        "let a = 1",
        "#if DEBUG",
        "print(\"debug only\")",
        "#else",
        "let release = 2",
        "#endif",
        "#if DEBUG && targetEnvironment(simulator)",
        "print(\"simulator\")",
        "#endif",
        "#if !DEBUG",
        "let releaseOnly = 3",
        "#else",
        "print(\"debug else\")",
        "#endif",
        "#if DEBUG || RING_GESTURE_TEST",
        "print(\"not debug-only\")",
        "#endif",
        "print(\"always\") // print(\"in a comment\")",
        "/* print(\"in a block comment\") */",
    ])
    kept = [line for _, line in lines_outside_debug(source)]
    assert "let a = 1" in kept and "let release = 2" in kept and "let releaseOnly = 3" in kept
    assert not any("debug only" in l or "simulator" in l or "debug else" in l for l in kept)
    assert any("not debug-only" in l for l in kept)
    assert any("always" in l for l in kept)
    assert not any("comment" in l for l in kept)


@pytest.mark.parametrize("line, hit", [
    ('print("x")', True), ('debugPrint(x)', True), ('NSLog("x")', True), ('dump(x)', True),
    ('os_log("x")', True), ('let log = Logger(subsystem: "a", category: "b")', True),
    ('blueprint(x)', False), ('model.print(x)', False), ('let printed = 1', False), ('dumpTruck()', False),
])
def test_the_log_pattern_finds_calls_and_nothing_else(line, hit):
    assert (LOG_CALL.search(line) is not None) == hit


# ------------------------------------------------------------------ P3: no logging in a Release build


def test_P3_release_builds_log_nothing():
    hits = []
    for path in app_swift_files():
        for number, line in lines_outside_debug(path.read_text(encoding="utf-8")):
            if LOG_CALL.search(line):
                hits.append(f"{path.relative_to(ROOT)}:{number}: {line.strip()}")
    assert hits == [], "logging outside #if DEBUG:\n" + "\n".join(hits)


def test_P3_nothing_is_ever_logged_as_public():
    hits = [f"{p.relative_to(ROOT)}: {w}" for p in app_swift_files()
            for w in PUBLIC_LOG if w in strip_comments(p.read_text(encoding="utf-8"))]
    assert hits == []


# ------------------------------------------------------------------ P1: no code from the internet


def test_P1_the_xcode_project_uses_only_local_packages():
    text = PROJECT.read_text(encoding="utf-8")
    assert "XCRemoteSwiftPackageReference" not in text
    assert "repositoryURL" not in text
    assert text.count("isa = XCLocalSwiftPackageReference;") >= 2


def test_P1_every_swift_package_depends_only_on_folders_in_this_repository():
    manifests = sorted(IOS.glob("*/Package.swift"))
    assert len(manifests) >= 2
    for manifest in manifests:
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        for call in re.findall(r"\.package\s*\((.*?)\)", text, flags=re.S):
            assert re.match(r"\s*(name:\s*\"[^\"]*\"\s*,\s*)?path:", call), f"{manifest}: .package({call})"
        assert "url:" not in text, f"{manifest} names a package by URL"


def test_P1_there_is_no_package_resolved_file_pinning_remote_code():
    pins = [p for p in IOS.rglob("Package.resolved")]
    for pin in pins:
        assert '"location" : "http' not in pin.read_text(encoding="utf-8").replace(" ", " "), pin


# ------------------------------------------------------------------ a TestFlight build has no test switch


def release_blocks(text: str):
    blocks = re.findall(r"/\* (Debug|Release) \*/ = \{\s*isa = XCBuildConfiguration;(.*?)\bname = (\w+);",
                        text, flags=re.S)
    return [body for label, body, name in blocks if label == name == "Release"]


def test_release_configurations_add_no_compilation_conditions_or_swift_flags():
    blocks = release_blocks(PROJECT.read_text(encoding="utf-8"))
    assert len(blocks) == 3, "expected the project, app and widget Release configurations"
    for block in blocks:
        assert "SWIFT_ACTIVE_COMPILATION_CONDITIONS" not in block
        assert "OTHER_SWIFT_FLAGS" not in block
        assert "GCC_PREPROCESSOR_DEFINITIONS" not in block


def test_only_the_debug_configuration_defines_debug():
    text = PROJECT.read_text(encoding="utf-8")
    assert "RING_GESTURE_TEST" not in text
    conditions = re.findall(r"SWIFT_ACTIVE_COMPILATION_CONDITIONS = \"?([^\";]*)\"?;", text)
    assert conditions and all(c.split() == ["DEBUG", "$(inherited)"] for c in conditions)


def test_the_shared_settings_file_adds_no_flags():
    text = (IOS / "RingDiary" / "Config" / "Shared.xcconfig").read_text(encoding="utf-8")
    for key in ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS"):
        assert key not in text


def test_the_testflight_upload_archives_release_with_no_extra_flags():
    text = (ROOT / "tools" / "testflight_upload.sh").read_text(encoding="utf-8")
    archive = re.search(r"xcodebuild archive(.*?)>", text, flags=re.S)
    assert archive, "the upload script no longer archives with xcodebuild"
    command = archive.group(1)
    assert "-configuration Release" in command
    for key in ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "-D", "Local.xcconfig"):
        assert key not in command


# ------------------------------------------------------------------ CI builds the app on every pull request


def test_ci_builds_the_app_in_debug_and_release_on_every_pull_request():
    text = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
    ios_job = text.split("\n  ios:\n", 1)[1].split("\n  screenshots:\n", 1)[0]
    assert "github.event_name == 'pull_request'" in ios_job
    assert re.search(r"-scheme RingDiary\s*-configuration Release", ios_job)
    assert re.search(r"-scheme RingDiary\s*-configuration Debug", ios_job)


def test_ask_sample_nights_switch_is_debug_only():
    """F.4: a tester's TestFlight build answers Ask from their own nights only. The "Try with sample nights"
    switch is compiled only into Debug builds, so `sample` can never turn on in Release."""
    sheet = (IOS / "RingDiary" / "RingDiary" / "AskSheet.swift").read_text(encoding="utf-8")
    assert "Toggle(AskTexts.sampleToggle" in sheet
    release = "\n".join(line for _, line in lines_outside_debug(sheet))
    assert "AskTexts.sampleToggle" not in release
    assert "$sample" not in release
    # Nothing else in the app turns it on.
    assert not re.search(r"\bsample\s*=\s*true", release)
