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

# The packages the app may use: exactly these two folders in this repository.
KNOWN_PACKAGES = {IOS / "RingKit", IOS / "RingDiaryCore"}

# A logging function named in code (string contents are blanked first), plain, module-qualified
# (`Swift.print`) or in brackets (`(print)("x")`). Only a member (`model.print`) or a label (`print:`) is
# left alone.
LOG_CALL = re.compile(r"(?<![\w.])(?:(?:Swift|Foundation|os|OSLog)\.)?(print|debugPrint|NSLog|dump|os_log)\b(?!\s*:)")
# Any use of the unified logging types, however it is made (`Logger(...)`, `Logger.init(...)`,
# `let log: Logger = .init(...)`, `OSLog(...)`): the word alone is enough.
LOG_TYPE = re.compile(r"(?<![\w.])(?:(?:os|OSLog)\.)?(Logger|OSLog|OSLogPrivacy)\b")
# A value marked public in a log line, whatever the spacing: `privacy: .public`, `privacy :.public`,
# `privacy: OSLogPrivacy.public`, `%{public}`, `%{public, ...}`.
PUBLIC_LOG = re.compile(r"\bprivacy\s*:\s*(?:OSLogPrivacy)?\.public\b|%\{\s*public\b")


def strip_comments(text: str, blank_strings: bool = False) -> str:
    """The Swift text without /* */ (nested, as Swift allows) and // comments. String literals ("...",
    \"\"\"...\"\"\", raw #"..."#) are kept as they are, `//` inside them included, and so is the code in a
    `\\( )` interpolation. Every newline is kept, so line numbers stay the same. With `blank_strings`, the
    text inside string literals becomes spaces (their quotes and interpolations stay), so nothing written in
    a string can look like code or a compiler directive."""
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
                if j < n and text[j] == "(":
                    out.append(text[i:j] + "(")
                    i = code_until_close(j + 1)
                    continue
                out.append(" " * (j + 1 - i) if blank_strings else text[i:j + 1])
                i = j + 1
                continue
            if c == "\n" and not multi:
                out.append(c)
                return i + 1  # an unclosed single-line string ends at the line's end
            out.append(" " if blank_strings and c != "\n" else c)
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


def code_only(text: str) -> str:
    """The Swift text without comments and with string contents blanked: what the compiler reads as code."""
    return strip_comments(text, blank_strings=True)


def lines_outside_debug(text: str):
    """(line number, line) for every line that a Release build compiles: lines inside an `#if DEBUG`
    branch (or an `#if` whose condition needs DEBUG) are left out, and so is the `#else` of `#if !DEBUG`."""
    stack = []  # one entry per open #if: True while the current branch is debug-only
    for number, line in enumerate(code_only(text).splitlines(), start=1):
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


def _top_level(condition: str, op: str):
    """`condition` split at `op` where it is outside any brackets."""
    parts, depth, start, i = [], 0, 0, 0
    while i < len(condition):
        c = condition[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        elif depth == 0 and condition.startswith(op, i):
            parts.append(condition[start:i])
            start = i + len(op)
            i += len(op)
            continue
        i += 1
    return parts + [condition[start:]]


def _unwrap(term: str) -> str:
    """`term` without brackets that wrap all of it: "(DEBUG)" -> "DEBUG", but "(a)&&(b)" stays."""
    while term.startswith("(") and term.endswith(")"):
        depth = 0
        for i, c in enumerate(term):
            depth += (c == "(") - (c == ")")
            if depth == 0 and i < len(term) - 1:
                return term
        term = term[1:-1]
    return term


def _needs_debug(condition: str) -> bool:
    """True only when every way into this branch needs DEBUG: a top-level `&&` chain (no top-level `||`)
    with a plain `DEBUG` among its parts: `DEBUG`, `DEBUG && x`, `(DEBUG && x)`,
    `DEBUG && (os(iOS) || os(macOS))`. `!DEBUG`, `!(DEBUG)`, `!(DEBUG && x)` and `DEBUG || x` count as
    compiled into Release, so their lines are checked."""
    condition = _unwrap(re.sub(r"\s+", "", condition))
    if len(_top_level(condition, "||")) > 1:
        return False
    return any(_unwrap(term) == "DEBUG" for term in _top_level(condition, "&&"))


def _else_needs_debug(branch_needed_debug: bool, condition: str) -> bool:
    # The #else of `#if !DEBUG` is debug-only; the #else of `#if DEBUG` is the Release branch.
    if condition is not None and condition.replace(" ", "").strip() == "!DEBUG":
        return True
    return False


def _last_if_condition(text: str, before_line: int):
    """The condition of the #if that the #else at `before_line` belongs to."""
    depth = 0
    lines = code_only(text).splitlines()[:before_line - 1]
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
    """Every Swift file that can end up in the app: all of ios/ except test folders and build output."""
    files = sorted(p for p in IOS.rglob("*.swift")
                   if not any(part == ".build" or part.endswith("Tests") for part in p.relative_to(IOS).parts)
                   and not p.name.startswith("Package"))
    assert len(files) > 100, "the app's sources were not found"
    return files


def where(path: Path, number: int) -> str:
    """Path and line only: a failure never copies the source line (it may hold a reading or a name)."""
    return f"{path.relative_to(ROOT)}:{number}"


# ------------------------------------------------------------------ the scanner itself


def test_the_scanner_leaves_out_debug_branches_only():
    # Markers are names, not strings: the scanner blanks string contents.
    source = "\n".join([
        "let a = 1",
        "#if DEBUG",
        "print(debugOnly)",
        "#else",
        "let release = 2",
        "#endif",
        "#if DEBUG && targetEnvironment(simulator)",
        "print(simulator)",
        "#endif",
        "#if DEBUG && (os(iOS) || os(macOS))",
        "print(debugOnAnApplePlatform)",
        "#endif",
        "#if !DEBUG",
        "let releaseOnly = 3",
        "#else",
        "print(debugElse)",
        "#endif",
        "#if DEBUG || RING_GESTURE_TEST",
        "print(notDebugOnly)",
        "#endif",
        "#if !(DEBUG)",
        "print(negatedInBrackets)",
        "#endif",
        "#if !(DEBUG && targetEnvironment(simulator))",
        "print(negatedConjunction)",
        "#endif",
        "#if (DEBUG && targetEnvironment(simulator))",
        "print(bracketedConjunction)",
        "#endif",
        "print(always) // print(inAComment)",
        "/* print(inABlockComment) */",
        'let u = "https://example.com"; print(afterAURL)',
        'let m = """',
        "#if DEBUG",
        '"""',
        "print(afterAStringThatLooksLikeADirective)",
        'let n = """',
        "#endif",
        '"""',
    ])
    kept = " ".join(line for _, line in lines_outside_debug(source))
    for name in ("let a = 1", "let release = 2", "let releaseOnly = 3", "notDebugOnly", "negatedInBrackets",
                 "negatedConjunction", "always", "afterAURL", "afterAStringThatLooksLikeADirective"):
        assert name in kept, name
    for name in ("debugOnly)", "simulator)", "debugOnAnApplePlatform", "debugElse", "bracketedConjunction",
                 "inAComment", "inABlockComment"):
        assert name not in kept, name


def test_text_in_a_string_is_not_code():
    kept = " ".join(line for _, line in lines_outside_debug('let help = "Call print(x) to see it"'))
    assert not LOG_CALL.search(kept)


@pytest.mark.parametrize("line, hit", [
    ('print("x")', True), ('debugPrint(x)', True), ('NSLog("x")', True), ('dump(x)', True),
    ('os_log("x")', True), ('let log = Logger(subsystem: "a", category: "b")', True),
    ('Swift.print("x")', True), ('Swift.debugPrint(x)', True), ('Swift.dump(x)', True),
    ('Foundation.NSLog("x")', True), ('os.os_log("x")', True), ('let l = os.Logger()', True),
    ('let l = Logger.init(subsystem: "a", category: "b")', True), ('let log: Logger = .init()', True),
    ('let l = OSLog(subsystem: "a", category: "b")', True), ('(print)("probe")', True),
    ('let f = print', True), ('func f(print: Bool)', False),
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
                hits.append(where(path, number))
    assert hits == [], "logging outside #if DEBUG at:\n" + "\n".join(hits)


def test_P3_nothing_is_ever_logged_as_public():
    hits = []
    for path in app_swift_files():
        text = strip_comments(path.read_text(encoding="utf-8"))
        hits += [where(path, text.count("\n", 0, m.start()) + 1) for m in PUBLIC_LOG.finditer(text)]
    assert hits == [], "a log value marked public at:\n" + "\n".join(hits)


# ------------------------------------------------------------------ P1: no code from the internet


def test_P1_the_xcode_project_uses_only_the_two_local_packages():
    text = PROJECT.read_text(encoding="utf-8")
    assert "XCRemoteSwiftPackageReference" not in text
    assert "repositoryURL" not in text
    refs = re.findall(r"isa = XCLocalSwiftPackageReference;\s*relativePath = \"?([^\";]+)\"?;", text)
    assert len(refs) == text.count("isa = XCLocalSwiftPackageReference;")
    project_dir = PROJECT.parent.parent  # relative paths start at the folder holding the .xcodeproj
    assert {(project_dir / r).resolve() for r in refs} == {p.resolve() for p in KNOWN_PACKAGES}


def swift_manifests():
    """Every SwiftPM manifest, version-specific ones (named Package, an at sign, swift-6.swift) included."""
    return sorted(p for p in IOS.rglob("Package*.swift") if ".build" not in p.parts)


def test_P1_the_only_swift_packages_are_the_two_known_ones():
    assert {p.parent.resolve() for p in swift_manifests()} == {p.resolve() for p in KNOWN_PACKAGES}
    assert all(p.name == "Package.swift" for p in swift_manifests()), "a version-specific manifest"


def test_P1_every_swift_package_depends_only_on_the_known_folders():
    for manifest in swift_manifests():
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        assert not re.search(r"\burl\s*:", text), f"{manifest} names a package or binary by URL"
        for call in re.findall(r"\.package\s*\((.*?)\)", text, flags=re.S):
            m = re.match(r"\s*(?:name\s*:\s*\"[^\"]*\"\s*,\s*)?path\s*:\s*\"([^\"]+)\"\s*$", call)
            assert m, f"{manifest}: a .package that is not a plain path"
            target = (manifest.parent / m.group(1)).resolve()
            assert target in {p.resolve() for p in KNOWN_PACKAGES}, f"{manifest}: {m.group(1)}"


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
    # Shared.xcconfig brings in only the person's own Local.xcconfig (team and bundle id, not in git).
    shared = (IOS / "RingDiary" / "Config" / "Shared.xcconfig").read_text(encoding="utf-8")
    assert re.findall(r"^[ \t]*#include.*$", shared, flags=re.M) == ['#include? "Local.xcconfig"']
    for path in files:
        text = path.read_text(encoding="utf-8")
        for key in ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS"):
            assert key not in text, f"{path}: {key}"


ARCHIVE_COMMAND = (
    "xcodebuild archive -project RingDiary.xcodeproj -scheme RingDiary -configuration Release "
    "-destination 'generic/platform=iOS' -archivePath \"$WORK/App.xcarchive\" "
    "-allowProvisioningUpdates CURRENT_PROJECT_VERSION=\"$BUILD\""
)


def test_the_testflight_upload_archives_release_with_no_extra_flags():
    """The archive command, word for word: any added setting, variable or config file fails this."""
    text = (ROOT / "tools" / "testflight_upload.sh").read_text(encoding="utf-8")
    commands = [m.group(0) for m in re.finditer(r"xcodebuild\s+archive(?:[^\n]*\\\n)*[^\n]*", text)]
    assert len(commands) == 1, "expected one xcodebuild archive"
    command = re.sub(r"\s*\\\n\s*", " ", commands[0]).split(" >", 1)[0].strip()
    assert command == ARCHIVE_COMMAND
    # The two variables it uses are set by the script itself, never from outside.
    assert re.search(r'^WORK="?\$\(mktemp -d', text, flags=re.M), "WORK must be the script's own temp folder"
    assert re.search(r"^BUILD=", text, flags=re.M)


# ------------------------------------------------------------------ CI builds the app on every pull request


def test_ci_builds_the_app_in_debug_and_release_on_every_pull_request():
    import yaml

    data = yaml.safe_load((ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8"))
    triggers = data.get("on", data.get(True))  # YAML 1.1 reads a bare `on` as true
    assert "pull_request" in triggers
    job = data["jobs"]["ios"]
    assert not job.get("continue-on-error")
    condition = re.sub(r"\s+", " ", str(job.get("if", ""))).strip()
    assert "github.event_name == 'pull_request'" in [part.strip() for part in condition.split("||")], condition
    assert "&&" not in condition.split("github.event_name == 'pull_request'")[1].split("||")[0]
    for config in ("Debug", "Release"):
        steps = [st for st in job["steps"]
                 if re.search(rf"-scheme RingDiary\s*-configuration {config}\b", str(st.get("run", "")))]
        assert len(steps) == 1, config
        assert "if" not in steps[0] and not steps[0].get("continue-on-error"), config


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
