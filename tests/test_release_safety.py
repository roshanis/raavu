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
import json
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
PROJECT = IOS / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj"

APP_ROOTS = [IOS / "RingDiary" / "RingDiary", IOS / "RingDiary" / "RingWidget", IOS / "RingDiary" / "Shared",
             IOS / "RingDiaryCore" / "Sources", IOS / "RingKit" / "Sources"]

# A call to a logging function, plain or module-qualified (`Swift.print`, `Foundation.NSLog`, `os.os_log`).
LOG_CALL = re.compile(r"(?<![\w.])(?:(?:Swift|Foundation|os|OSLog)\.)?(print|debugPrint|NSLog|dump|os_log)\s*\(")
# Any use of the unified logging types, however it is made (`Logger(...)`, `Logger.init(...)`,
# `let log: Logger = .init(...)`, `OSLog(...)`): the word alone is enough.
LOG_TYPE = re.compile(r"(?<![\w.])(?:(?:os|OSLog)\.)?(Logger|OSLog|OSLogPrivacy)\b")
# A value marked public in a log line, whatever the spacing: `privacy: .public`, `privacy :.public`,
# `privacy: OSLogPrivacy.public`, `%{public}`, `%{public, ...}`.
PUBLIC_LOG = re.compile(r"\bprivacy\s*:\s*(?:OSLogPrivacy)?\.public\b|%\{\s*public\b")


def strip_comments(text: str) -> str:
    """The Swift text without /* */ (nested, as Swift allows) and // comments. String literals ("...",
    \"\"\"...\"\"\", raw #"..."#) are kept as they are, `//` inside them included, and so is the code in a
    `\\( )` interpolation. Every newline is kept, so line numbers stay the same."""
    out = []
    i, n = 0, len(text)

    def string_end(i: int, hashes: int, multi: bool) -> int:
        """`i` is just past the opening quote(s); returns the index just past the closing ones."""
        close = ('"""' if multi else '"') + "#" * hashes
        while i < n:
            if text.startswith(close, i):
                out.append(close)
                return i + len(close)
            c = text[i]
            if c == "\\" and text.startswith("#" * hashes, i + 1):
                j = i + 1 + hashes
                out.append(text[i:j])
                if j < n and text[j] == "(":
                    out.append("(")
                    i = code_until_close(j + 1)
                    continue
                if j < n:
                    out.append(text[j])
                i = j + 1
                continue
            if c == "\n" and not multi:
                out.append(c)
                return i + 1  # an unclosed single-line string ends at the line's end
            out.append(c)
            i += 1
        return i

    def code_until_close(i: int) -> int:
        """Code inside an interpolation, up to and including its closing parenthesis."""
        depth = 0
        while i < n:
            c = text[i]
            if c == ")" and depth == 0:
                out.append(c)
                return i + 1
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            i = code_step(i)
        return i

    def code_step(i: int) -> int:
        """One piece of code at `i`: a comment (dropped), a string (kept) or one character."""
        if text.startswith("//", i):
            j = text.find("\n", i)
            return n if j < 0 else j
        if text.startswith("/*", i):
            depth, j = 0, i
            while j < n:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                    if depth == 0:
                        break
                else:
                    if text[j] == "\n":
                        out.append("\n")
                    j += 1
            return j
        m = re.match(r'(#*)("""|")', text[i:i + 64])
        if m and (m.group(1) or text[i] == '"'):
            out.append(m.group(0))
            return string_end(i + len(m.group(0)), len(m.group(1)), m.group(2) == '"""')
        out.append(text[i])
        return i + 1

    while i < n:
        i = code_step(i)
    return "".join(out)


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
    """True only when every way into this branch needs DEBUG: `DEBUG`, `DEBUG && x`, `(DEBUG && x)`.
    Anything with a `!` or `||` anywhere (`!DEBUG`, `!(DEBUG)`, `!(DEBUG && x)`, `DEBUG || x`) counts as
    compiled into Release, so its lines are checked."""
    condition = re.sub(r"\s+", "", condition)
    if "!" in condition or "||" in condition:
        return False
    terms = [t.strip("()") for t in condition.split("&&")]
    return "DEBUG" in terms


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
        "#if !(DEBUG)",
        "print(\"negated in brackets\")",
        "#endif",
        "#if !(DEBUG && targetEnvironment(simulator))",
        "print(\"negated conjunction\")",
        "#endif",
        "#if (DEBUG && targetEnvironment(simulator))",
        "print(\"bracketed conjunction\")",
        "#endif",
        "print(\"always\") // print(\"in a comment\")",
        "/* print(\"in a block comment\") */",
        "let u = \"https://example.com\"; print(\"after a url\")",
    ])
    kept = [line for _, line in lines_outside_debug(source)]
    assert "let a = 1" in kept and "let release = 2" in kept and "let releaseOnly = 3" in kept
    assert not any("debug only" in l or "simulator" in l or "debug else" in l for l in kept)
    assert not any("bracketed conjunction" in l for l in kept)
    assert any("not debug-only" in l for l in kept)
    assert any("negated in brackets" in l for l in kept)
    assert any("negated conjunction" in l for l in kept)
    assert any("after a url" in l for l in kept)
    assert any("always" in l for l in kept)
    assert not any("comment" in l for l in kept)


@pytest.mark.parametrize("line, hit", [
    ('print("x")', True), ('debugPrint(x)', True), ('NSLog("x")', True), ('dump(x)', True),
    ('os_log("x")', True), ('let log = Logger(subsystem: "a", category: "b")', True),
    ('Swift.print("x")', True), ('Swift.debugPrint(x)', True), ('Swift.dump(x)', True),
    ('Foundation.NSLog("x")', True), ('os.os_log("x")', True), ('let l = os.Logger()', True),
    ('let l = Logger.init(subsystem: "a", category: "b")', True), ('let log: Logger = .init()', True),
    ('let l = OSLog(subsystem: "a", category: "b")', True),
    ('blueprint(x)', False), ('model.print(x)', False), ('let printed = 1', False), ('dumpTruck()', False),
    ('let loggerName = 1', False), ('struct SyncLogger {}', False),
])
def test_the_log_pattern_finds_calls_and_nothing_else(line, hit):
    assert (LOG_CALL.search(line) is not None or LOG_TYPE.search(line) is not None) == hit


@pytest.mark.parametrize("text, hit", [
    ('"\\(x, privacy: .public)"', True), ('"\\(x, privacy:  .public)"', True), ('"\\(x, privacy :\n .public)"', True),
    ('"\\(x, privacy: OSLogPrivacy.public)"', True), ('"%{public}s"', True), ('"%{public, x}s"', True),
    ('"\\(x, privacy: .private)"', False), ('let publicKey = 1', False),
])
def test_the_public_pattern_finds_every_spelling(text, hit):
    assert (PUBLIC_LOG.search(text) is not None) == hit


def test_comments_are_dropped_but_strings_are_kept():
    source = "\n".join([
        'let u = "https://example.com"; print("a") // gone',
        'log("https://x \\(y, privacy: .public)")',
        'let s = "a \\("b // c") d" // gone too',
        'let r = #"raw // "kept""#',
        'let m = """',
        'line // kept',
        '"""',
        '/* outer /* inner */ still comment */ let after = 1',
    ])
    stripped = strip_comments(source)
    assert stripped.count("\n") == source.count("\n")
    assert 'print("a")' in stripped and "gone" not in stripped
    assert "privacy: .public" in stripped
    assert '"b // c"' in stripped
    assert 'raw // "kept"' in stripped
    assert "line // kept" in stripped
    assert "still comment" not in stripped and "let after = 1" in stripped


# ------------------------------------------------------------------ P3: no logging in a Release build


def test_P3_release_builds_log_nothing():
    hits = []
    for path in app_swift_files():
        for number, line in lines_outside_debug(path.read_text(encoding="utf-8")):
            if LOG_CALL.search(line) or LOG_TYPE.search(line):
                hits.append(f"{path.relative_to(ROOT)}:{number}: {line.strip()}")
    assert hits == [], "logging outside #if DEBUG:\n" + "\n".join(hits)


def test_P3_nothing_is_ever_logged_as_public():
    hits = [f"{p.relative_to(ROOT)}: {m.group(0)}" for p in app_swift_files()
            for m in PUBLIC_LOG.finditer(strip_comments(p.read_text(encoding="utf-8")))]
    assert hits == []


# ------------------------------------------------------------------ P1: no code from the internet


def test_P1_the_xcode_project_uses_only_local_packages():
    text = PROJECT.read_text(encoding="utf-8")
    assert "XCRemoteSwiftPackageReference" not in text
    assert "repositoryURL" not in text
    assert text.count("isa = XCLocalSwiftPackageReference;") >= 2


def swift_manifests():
    return sorted(p for p in IOS.rglob("Package.swift") if ".build" not in p.parts)


def test_P1_every_swift_package_depends_only_on_folders_in_this_repository():
    manifests = swift_manifests()
    assert len(manifests) >= 2
    for manifest in manifests:
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        for call in re.findall(r"\.package\s*\((.*?)\)", text, flags=re.S):
            assert re.match(r"\s*(name\s*:\s*\"[^\"]*\"\s*,\s*)?path\s*:", call), f"{manifest}: .package({call})"
        assert not re.search(r"\burl\s*:", text), f"{manifest} names a package or binary by URL"


def test_no_swift_package_adds_compilation_flags():
    """A Swift package's own settings reach Release builds too: no defines, no unsafe flags. Linking a
    system library or framework (`linkerSettings: [.linkedLibrary("z")]`) is allowed."""
    for manifest in swift_manifests():
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        for word in ("swiftSettings", "cSettings", "cxxSettings", "unsafeFlags", ".define("):
            assert word not in text, f"{manifest}: {word}"


def test_P1_there_is_no_package_resolved_file_pinning_remote_code():
    for pin in IOS.rglob("Package.resolved"):
        if ".build" in pin.parts:
            continue
        data = json.loads(pin.read_text(encoding="utf-8"))
        pins = data.get("pins") or data.get("object", {}).get("pins") or []
        assert pins == [], f"{pin} pins {len(pins)} package(s)"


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
    # Scalar ("DEBUG $(inherited)") or Xcode's array form ((DEBUG, "$(inherited)",)).
    values = re.findall(r"SWIFT_ACTIVE_COMPILATION_CONDITIONS\s*=\s*(\(.*?\)|\"[^\"]*\"|[^;]*);", text, flags=re.S)
    conditions = [re.findall(r"\$\(inherited\)|[^\s(),\"]+", v) for v in values]
    assert conditions and all(c == ["DEBUG", "$(inherited)"] for c in conditions), conditions


def test_no_settings_file_adds_flags():
    """Every .xcconfig in the repository (Shared.xcconfig and the Local.xcconfig example), so a new one
    can't bring flags in either."""
    files = sorted(p for p in IOS.rglob("*.xcconfig*") if ".build" not in p.parts)
    assert any(p.name == "Shared.xcconfig" for p in files)
    for path in files:
        text = path.read_text(encoding="utf-8")
        for key in ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS"):
            assert key not in text, f"{path}: {key}"


def test_the_testflight_upload_archives_release_with_no_extra_flags():
    text = (ROOT / "tools" / "testflight_upload.sh").read_text(encoding="utf-8")
    archive = re.search(r"xcodebuild archive(.*?)>", text, flags=re.S)
    assert archive, "the upload script no longer archives with xcodebuild"
    command = archive.group(1)
    assert "-configuration Release" in command
    for key in ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS",
                "-D", "-xcconfig", "Local.xcconfig"):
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
    switch is compiled only into Debug builds (under exactly `#if DEBUG`, so Debug keeps it), `sample` can
    never turn on in Release, and the only way to the made-up data is `AskRaavu.inputs(sample:)`, whose
    behaviour AskRaavuTests checks both ways."""
    sheet = (IOS / "RingDiary" / "RingDiary" / "AskSheet.swift").read_text(encoding="utf-8")
    code = strip_comments(sheet).splitlines()
    toggle = next(i for i, line in enumerate(code) if "Toggle(AskTexts.sampleToggle" in line)
    opener = next(code[i].strip() for i in range(toggle, -1, -1) if code[i].strip().startswith("#if"))
    assert opener == "#if DEBUG", opener
    release = "\n".join(line for _, line in lines_outside_debug(sheet))
    assert "AskTexts.sampleToggle" not in release
    assert "$sample" not in release
    assert not re.search(r"\bsample\s*=\s*true|\bsample\.toggle\(", release)
    assert re.search(r"@State private var sample = false\b", release)
    assert "AskRaavu.inputs(sample: sample," in release
    # Nothing in the app reaches the made-up data any other way, except sample mode's own line on Today
    # (`ring.isDemo ? ...`): isDemo is set only in a Debug Simulator build.
    for path in app_swift_files():
        if path.name == "AskRaavu.swift":
            continue
        for number, line in lines_outside_debug(path.read_text(encoding="utf-8")):
            if any(name in line for name in ("sampleNights(", "sampleTags(", "sampleDays(")):
                assert re.search(r"\bring\.isDemo\s*\?", line), f"{path.name}:{number}: {line.strip()}"
    model = (IOS / "RingDiary" / "RingDiary" / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert not re.search(r"\bisDemo\s*=\s*true", "\n".join(l for _, l in lines_outside_debug(model)))
