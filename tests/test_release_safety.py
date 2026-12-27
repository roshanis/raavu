# SPDX-License-Identifier: MIT
"""Release safety checks for the iPhone app (0.6.0 pilot plan, issue 178 section F).

These keep three things true by test, not by habit:

- P1: the app pulls in no code from the internet. Every Swift package it uses is a local folder in this
  repository, and the Xcode project names no remote package.
- P3: nothing the app or the widget logs can carry a reading, a ring name or address, or a tag. Logging
  calls (`print`, `debugPrint`, `NSLog`, `dump`, `os_log`, `Logger`) may appear only inside `#if DEBUG`, and
  nothing is ever marked `privacy: .public` or `%{public}`.
- A TestFlight build carries no test switch: the Release configurations, the shared settings file and the
  upload script add no compilation conditions or Swift flags, so `#if DEBUG`
  code is never in it.

The source is read as text with comments removed; no app code runs here.
"""
import json
import os
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
PROJECT = IOS / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj"

# The packages the app may use: exactly these two folders in this repository.
KNOWN_PACKAGES = {IOS / "RingKit", IOS / "RingDiaryCore"}

# Not a member: the name is not right after a single `.` (`model.print`, `.print`). After a range operator
# (`0...print(x)`, `0..<dump(x)`) it is a call.
NOT_MEMBER = r"(?<!\w)(?<![^.]\.)(?<!^\.)"
# A logging function named in code (string contents are blanked first), plain, module-qualified
# (`Swift.print`), in brackets (`(print)("x")`) or after a range operator (`0 ... dump(x)`). Only a member
# (`model.print`) or a label (`print:`) is left alone.
LOG_CALL = re.compile(NOT_MEMBER + r"(?:(?:Swift|Foundation|os|OSLog)\.)?(print|debugPrint|NSLog|dump|os_log)\b(?!\s*:)",
                      re.M)
# Any use of the unified logging types, however it is made (`Logger(...)`, `Logger.init(...)`,
# `let log: Logger = .init(...)`, `OSLog(...)`): the word alone is enough.
LOG_TYPE = re.compile(NOT_MEMBER + r"(?:(?:os|OSLog)\.)?(Logger|OSLog|OSLogPrivacy)\b", re.M)
# An import declaration (`import OSLog`, `@preconcurrency import os.log`, `internal import OSLog`,
# `import struct os.Logger`) only makes names available: it logs nothing. Only the declarations themselves
# are left out, also one after another on a line (`import Foundation; import OSLog`), never the rest of
# the line (`import OSLog; print(x)` still counts).
IMPORT_DECL = re.compile(r"(?:^|(?<=;))[ \t]*(?:@\w+(?:\([^()\n]*\))?[ \t]+)*"
                         r"(?:(?:public|package|internal|fileprivate|private)[ \t]+)?import[ \t]+"
                         r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?[\w.]+")
# A value marked public in a log line, whatever the spacing: `privacy: .public`, `privacy :.public`,
# `privacy: OSLogPrivacy.public`, `privacy: os.OSLogPrivacy.public`, `%{public}`, `%{public, ...}`.
PUBLIC_LOG = re.compile(r"\bprivacy\s*:\s*(?:(?:(?:os|OSLog)\s*\.\s*)?OSLogPrivacy\s*)?\.\s*public\b"
                        r"|%\{\s*public\b")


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
                if blank_strings:
                    # `\` at a line's end in a multi-line string: the newline stays, so line numbers do.
                    out.append(" " * (j - i) + ("\n" if j < n and text[j] == "\n" else " "))
                else:
                    out.append(text[i:j + 1])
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
            out.append(" ")   # `return/* x */print(y)` is `return print(y)`, not `returnprint(y)`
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


# The packages' test targets: the only Swift that never reaches the app. A folder called Tests anywhere
# else (inside Sources, say) is still app code.
TEST_ROOTS = [IOS / "RingKit" / "Tests", IOS / "RingDiaryCore" / "Tests"]
MANIFEST = re.compile(r"Package(?:@swift-[\d.]+)?\.swift")


def is_manifest(path: Path) -> bool:
    return MANIFEST.fullmatch(path.name) is not None


def app_swift_files(ios: Path = IOS, test_roots=None, minimum: int = 100):
    """Every Swift file that can end up in the app: all of ios/ except the packages' test targets, their
    manifests and build output."""
    roots = TEST_ROOTS if test_roots is None else test_roots
    files = sorted(p for p in ios.rglob("*.swift")
                   if ".build" not in p.relative_to(ios).parts
                   and not any(p.is_relative_to(root) for root in roots)
                   and not is_manifest(p))
    assert len(files) >= minimum, "the app's sources were not found"
    return files


def release_code(text: str):
    """The code a Release build compiles, as one text (debug-only lines blanked, so line numbers stay),
    with the spaces and line breaks around every member-access `.` taken out (`Swift\n.print` is
    `Swift.print`; the dots of `...` and `..<` are left as they are). Import lines are left out.
    Returns the text and, for each of its characters, the line it came from."""
    keep = {n: IMPORT_DECL.sub(lambda m: " " * len(m.group(0)), line) for n, line in lines_outside_debug(text)}
    lines = [keep.get(n, "") for n in range(1, len(code_only(text).splitlines()) + 1)]
    out, line_of = [], []
    for number, line in enumerate(lines, start=1):
        out.append(line + "\n")
        line_of += [number] * (len(line) + 1)
    joined = "".join(out)
    text_out, lines_out, last = [], [], 0
    # A `.` that is one dot alone (member access), not part of `...` or `..<`.
    for m in re.finditer(r"\s*(?<!\.)\.(?![.<])\s*", joined):
        text_out.append(joined[last:m.start()])
        lines_out += line_of[last:m.start()]
        text_out.append(".")
        lines_out.append(line_of[m.start()] if m.start() < len(line_of) else len(lines))
        last = m.end()
    text_out.append(joined[last:])
    lines_out += line_of[last:]
    return "".join(text_out), lines_out


def rel(path: Path) -> str:
    """A path inside the repository, as a failure reports it (never the person's own folders)."""
    return str(path.relative_to(ROOT))


def check(ok: bool, message: str) -> None:
    """Fail with `message` only. A plain `assert x in text` would make pytest print the compared values (a
    whole file, a URL, an absolute path); these checks never do."""
    if not ok:
        pytest.fail(message, pytrace=False)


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
        "#if DEBUG || SOME_TEST_FLAG",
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


@pytest.mark.parametrize("text, lines", [
    ('let a = 1\nSwift\n.print("probe")\n', [2]),
    ('Foundation\n    .NSLog("x")\n', [1]),
    ('let a = model\n    .print(x)\n', []),
    ('#if DEBUG\nSwift\n.print("x")\n#endif\n', []),
    ('let s = """\nline \\\nmore\n"""\nprint("x")\n', [5]),
    ('let r = 0 ... dump(maximum)\n', [1]),
    ('let r = 0 ... Swift.dump(maximum)\n', [1]),
    ('let r = 0...dump(maximum)\n', [1]),
    ('let r = 0..<Swift.print(x)\n', [1]),
    ('let r = 0 ... maximum\n', []),
    ('func f() { return/* action */print("probe") }\n', [1]),
    ('import OSLog\n#if DEBUG\nlet log = Logger()\n#endif\n', []),
    ('@preconcurrency import os.log\nlet x = 1\n', []),
    ('import OSLog\nlet log = Logger()\n', [2]),
    ('import OSLog; print("leak")\n', [1]),
    ('import OSLog; let log = Logger()\n', [1]),
    ('internal import OSLog\nlet x = 1\n', []),
    ('@_implementationOnly import os.log\n', []),
    ('import struct os.Logger\n', []),
    ('import Foundation; import OSLog\n#if DEBUG\nlet log = Logger()\n#endif\n', []),
    ('import Foundation;import OSLog; print("leak")\n', [1]),
    ('import Foundation; import OSLog; let log = Logger()\n', [1]),
])
def test_qualified_logging_split_over_lines_is_found_on_its_line(text, lines):
    assert log_hits(text) == lines


def test_an_escaped_line_end_in_a_string_keeps_line_numbers():
    text = 'let s = """\na \\\nb\n"""\nlet x = 1\n'
    assert code_only(text).count("\n") == text.count("\n")


def test_only_the_packages_test_targets_are_left_out(tmp_path):
    """A Tests folder inside Sources is app code, and so is a file whose name only starts with Package.
    Runs the real file search on a made-up ios/ folder."""
    files = {str(p.relative_to(IOS)) for p in app_swift_files()}
    assert not any(f.startswith(("RingKit/Tests/", "RingDiaryCore/Tests/")) for f in files)
    assert not any(is_manifest(Path(f)) for f in files)
    assert is_manifest(Path("Package.swift")) and is_manifest(Path("Package" + "@swift-6.1.swift"))
    assert not is_manifest(Path("PackageInfo.swift")) and not is_manifest(Path("PackageHelper.swift"))
    ios = tmp_path / "ios"
    made = ["RingKit/Sources/RingTime/Tests/Probe.swift", "RingKit/Sources/RingTime/PackageInfo.swift",
            "RingDiary/RingDiary/AppTests/Screen.swift", "RingKit/Tests/RingKitTests/Real.swift",
            "RingDiaryCore/Tests/CoreTests/Real.swift", "RingKit/Package.swift",
            "RingKit/Package" + "@swift-6.1.swift", "RingKit/.build/checkouts/x/Thing.swift"]
    for name in made:
        (ios / name).parent.mkdir(parents=True, exist_ok=True)
        (ios / name).write_text("let x = 1\n")
    found = {str(p.relative_to(ios)) for p in
             app_swift_files(ios, [ios / "RingKit" / "Tests", ios / "RingDiaryCore" / "Tests"], minimum=1)}
    assert found == {"RingKit/Sources/RingTime/Tests/Probe.swift", "RingKit/Sources/RingTime/PackageInfo.swift",
                     "RingDiary/RingDiary/AppTests/Screen.swift"}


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
    ('"\\(x, privacy: os.OSLogPrivacy.public)"', True), ('"\\(x, privacy: OSLog.OSLogPrivacy.public)"', True),
    ('"\\(x, privacy: os . OSLogPrivacy\n .public)"', True),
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


def log_hits(text: str):
    """Line numbers of logging a Release build would compile in `text`."""
    code, line_of = release_code(text)
    return sorted({line_of[m.start()] for rx in (LOG_CALL, LOG_TYPE) for m in rx.finditer(code)})


def test_P3_release_builds_log_nothing():
    hits = []
    for path in app_swift_files():
        hits += [where(path, number) for number in log_hits(path.read_text(encoding="utf-8"))]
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
    check("XCRemoteSwiftPackageReference" not in text, "the Xcode project names a remote package")
    check("repositoryURL" not in text, "the Xcode project names a repository URL")
    refs = re.findall(r"isa = XCLocalSwiftPackageReference;\s*relativePath = \"?([^\";]+)\"?;", text)
    check(len(refs) == text.count("isa = XCLocalSwiftPackageReference;"), "a local package reference has no plain path")
    project_dir = PROJECT.parent.parent  # relative paths start at the folder holding the .xcodeproj
    check({(project_dir / r).resolve() for r in refs} == {p.resolve() for p in KNOWN_PACKAGES},
          "the Xcode project's local packages are not exactly ios/RingKit and ios/RingDiaryCore")


def swift_manifests():
    """Every SwiftPM manifest, version-specific ones (named Package, an at sign, swift-6.swift) included.
    Another file whose name starts with Package (PackageInfo.swift) is ordinary code."""
    return sorted(p for p in IOS.rglob("Package*.swift") if ".build" not in p.parts and is_manifest(p))


def package_problems(manifests, known):
    """What is wrong with the set of Swift package manifests, as fixed sentences: never a path, which could
    hold the person's own folders (or a test folder inside the checkout)."""
    known = {p.resolve() for p in known}
    found = {p.parent.resolve() for p in manifests}
    problems = []
    others = sum(1 for p in manifests if p.parent.resolve() not in known)
    if others:
        problems.append(f"{others} Swift package manifest(s) outside ios/RingKit and ios/RingDiaryCore")
    if not known <= found:
        problems.append("ios/RingKit or ios/RingDiaryCore has no Package.swift")
    versioned = sum(1 for p in manifests if p.name != "Package.swift")
    if versioned:
        problems.append(f"{versioned} version-specific manifest(s)")
    return problems


def test_P1_the_only_swift_packages_are_the_two_known_ones():
    problems = package_problems(swift_manifests(), KNOWN_PACKAGES)
    check(not problems, "\n".join(problems))


def test_P1_every_swift_package_depends_only_on_the_known_folders():
    problems = []
    known = {p.resolve() for p in KNOWN_PACKAGES}
    for manifest in swift_manifests():
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        if re.search(r"\burl\s*:", text):
            problems.append(f"{rel(manifest)}: names a package or binary by URL")
        for call in re.findall(r"\.package\s*\((.*?)\)", text, flags=re.S):
            m = re.match(r"\s*(?:name\s*:\s*\"[^\"]*\"\s*,\s*)?path\s*:\s*\"([^\"]+)\"\s*$", call)
            if not m:
                problems.append(f"{rel(manifest)}: a .package that is not a plain path")
            elif (manifest.parent / m.group(1)).resolve() not in known:
                problems.append(f"{rel(manifest)}: a .package outside the two known folders")
    assert not problems, "\n".join(problems)


def test_no_swift_package_adds_compilation_flags():
    """A Swift package's own settings reach Release builds too: no defines, no unsafe flags. Linking a
    system library or framework (`linkerSettings: [.linkedLibrary("z")]`) is allowed."""
    problems = []
    for manifest in swift_manifests():
        text = strip_comments(manifest.read_text(encoding="utf-8"))
        problems += [f"{rel(manifest)}: {word}" for word in
                     ("swiftSettings", "cSettings", "cxxSettings", "unsafeFlags", ".define(") if word in text]
    assert not problems, "\n".join(problems)


def test_P1_there_is_no_package_resolved_file_pinning_remote_code():
    problems = []
    for pin in IOS.rglob("Package.resolved"):
        if ".build" in pin.parts:
            continue
        data = json.loads(pin.read_text(encoding="utf-8"))
        pins = data.get("pins") or data.get("object", {}).get("pins") or []
        if pins:
            problems.append(f"{rel(pin)} pins {len(pins)} package(s)")
    assert not problems, "\n".join(problems)


# ------------------------------------------------------------------ a TestFlight build has no test switch


def release_blocks(text: str):
    blocks = re.findall(r"/\* (Debug|Release) \*/ = \{\s*isa = XCBuildConfiguration;(.*?)\bname = (\w+);",
                        text, flags=re.S)
    return [body for label, body, name in blocks if label == name == "Release"]


def release_block_problems(text: str):
    """What is wrong with the project's Release configurations: the setting's name only, never its value."""
    blocks = release_blocks(text)
    problems = [] if len(blocks) == 3 else ["expected the project, app and widget Release configurations"]
    for number, block in enumerate(blocks, start=1):
        problems += [f"Release configuration {number}: sets {key}" for key in
                     ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS")
                     if key in block]
    return problems


def test_release_configurations_add_no_compilation_conditions_or_swift_flags():
    problems = release_block_problems(PROJECT.read_text(encoding="utf-8"))
    check(not problems, "\n".join(problems))


def test_only_the_debug_configuration_defines_debug():
    text = PROJECT.read_text(encoding="utf-8")
    # Scalar ("DEBUG $(inherited)") or Xcode's array form ((DEBUG, "$(inherited)",)).
    values = re.findall(r"SWIFT_ACTIVE_COMPILATION_CONDITIONS\s*=\s*(\(.*?\)|\"[^\"]*\"|[^;]*);", text, flags=re.S)
    conditions = [re.findall(r"\$\(inherited\)|[^\s(),\"]+", v) for v in values]
    check(bool(conditions) and all(c == ["DEBUG", "$(inherited)"] for c in conditions),
          "a SWIFT_ACTIVE_COMPILATION_CONDITIONS value other than DEBUG $(inherited)")


FLAG_SETTINGS = ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS")

def tracked_settings_files(root: Path = ROOT):
    """The .xcconfig files git tracks anywhere in the repository (a tracked one outside ios/ could be named
    by the project too). The person's own Local.xcconfig and any copy of it (Local.xcconfig.bak) are not in
    git and are never read."""
    import subprocess
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    names = [n for n in out.decode().split("\0") if n and ".xcconfig" in Path(n).name]
    return sorted(root / n for n in names)


def test_settings_files_are_found_anywhere_in_git_and_never_outside_it(tmp_path):
    """Codex: limiting the search to ios/ missed a tracked settings file at the root. A made-up repository
    with a tracked root file, a tracked one under ios/, and an untracked local backup."""
    import subprocess

    env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "noreply@example.com",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "noreply@example.com"}
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True, env=env)
    (tmp_path / "ReleaseProbe.xcconfig").write_text("SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) X\n")
    (tmp_path / "ios").mkdir()
    (tmp_path / "ios" / "Shared.xcconfig").write_text("\n")
    (tmp_path / "ios" / "Local.xcconfig.bak").write_text("DEVELOPMENT_TEAM = ZZTEAM0001\n")
    # Staged is enough for git ls-files (no commit: commit signing may be on and its signer missing).
    subprocess.run(["git", "add", "ReleaseProbe.xcconfig", "ios/Shared.xcconfig"], cwd=tmp_path, check=True, env=env)
    found = tracked_settings_files(tmp_path)
    # Fixed messages: a plain assert would print the test folder's full path.
    check(tmp_path / "ReleaseProbe.xcconfig" in found, "a tracked settings file at the repository root was missed")
    check(tmp_path / "ios" / "Shared.xcconfig" in found, "a tracked settings file under ios/ was missed")
    check(len(found) == 2, "an untracked settings file (a local backup) was read")


def test_no_settings_file_adds_flags():
    """Every tracked .xcconfig, so a new one can't bring flags in either. A failure names the file and the
    setting only, never a line of it (the person's team or bundle id must not reach a log)."""
    files = tracked_settings_files()
    check(IOS / "RingDiary" / "Config" / "Shared.xcconfig" in files, "Shared.xcconfig is not tracked")
    check(IOS / "RingDiary" / "Config" / "Local.xcconfig" not in files, "the person's Local.xcconfig is tracked")
    problems = []
    # Shared.xcconfig brings in only the person's own Local.xcconfig (team and bundle id, not in git).
    shared = (IOS / "RingDiary" / "Config" / "Shared.xcconfig").read_text(encoding="utf-8")
    if re.findall(r"^[ \t]*#include.*$", shared, flags=re.M) != ['#include? "Local.xcconfig"']:
        problems.append("ios/RingDiary/Config/Shared.xcconfig: includes something other than Local.xcconfig")
    for path in files:
        text = path.read_text(encoding="utf-8")
        problems += [f"{rel(path)}: {key}" for key in FLAG_SETTINGS if key in text]
    assert not problems, "\n".join(problems)


ARCHIVE_COMMAND = (
    "xcodebuild archive -project RingDiary.xcodeproj -scheme RingDiary -configuration Release "
    "-destination 'generic/platform=iOS' -archivePath \"$WORK/App.xcarchive\" "
    "-allowProvisioningUpdates CURRENT_PROJECT_VERSION=\"$BUILD\""
)


def archive_script_problems(text: str):
    """What is wrong with the upload script's archive step, as fixed sentences (never a line of it)."""
    commands = [m.group(0) for m in re.finditer(r"xcodebuild\s+archive(?:[^\n]*\\\n)*[^\n]*", text)]
    if len(commands) != 1:
        return ["expected one xcodebuild archive"]
    problems = []
    line = re.sub(r"\s*\\\n\s*", " ", commands[0]).strip()
    # Xcode also reads a settings file named in the environment: the line before the archive clears it.
    before = text[:text.index(commands[0])].rstrip().splitlines()
    if not before or before[-1].strip() != "unset XCODE_XCCONFIG_FILE":
        problems.append("the line before the archive must be: unset XCODE_XCCONFIG_FILE")
    # Nothing between the command and its log, and nothing after the log but the failure branch.
    if line != ARCHIVE_COMMAND + ' > "$WORK/archive.log" 2>&1 || {':
        problems.append("the archive command is not word for word")
    # The two variables it uses are set by the script itself, never from outside.
    if not re.search(r'^WORK="?\$\(mktemp -d', text, flags=re.M):
        problems.append("WORK must be the script's own temp folder")
    if not re.search(r"^BUILD=", text, flags=re.M):
        problems.append("BUILD must be set by the script")
    return problems


def test_the_testflight_upload_archives_release_with_no_extra_flags():
    """The archive command, word for word: any added setting, variable or config file fails this.
    tests/test_testflight_upload.py also runs the script with a stand-in xcodebuild and checks the
    arguments it really received."""
    problems = archive_script_problems((ROOT / "tools" / "testflight_upload.sh").read_text(encoding="utf-8"))
    check(not problems, "\n".join(problems))


# ------------------------------------------------------------------ CI builds the app on every pull request


# Build settings, and the environment variable that names a settings file Xcode reads on top of the
# project's (it could bring any of them in).
ENV_SETTINGS = ("XCODE_XCCONFIG_FILE",)
CI_BUILD = ("xcodebuild -project ios/RingDiary/RingDiary.xcodeproj -scheme RingDiary -configuration {config} "
            "-destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build")


def ci_problems(data):
    """What is wrong with the workflow's iOS job, as fixed sentences (never a value from the file)."""
    problems = []
    triggers = data.get("on", data.get(True)) or {}  # YAML 1.1 reads a bare `on` as true
    # Every pull request, with no path, branch or type filter.
    if not isinstance(triggers, dict) or "pull_request" not in triggers or triggers["pull_request"]:
        problems.append("the workflow must run on every pull request, with no filter")
    job = (data.get("jobs") or {}).get("ios")
    if not isinstance(job, dict):
        return problems + ["there is no ios job"]
    if job.get("continue-on-error"):
        problems.append("the ios job may fail without failing the run")
    # The job's condition lets every pull request through: one of its top-level `||` parts is exactly
    # that test (brackets around a part count, an `&&` inside one does not).
    condition = re.sub(r"\s+", " ", str(job.get("if", ""))).strip()
    if condition:
        parts = [_unwrap(part.strip()) for part in _top_level(condition, "||")]
        if "github.event_name == 'pull_request'" not in parts:
            problems.append("the ios job's condition can skip a pull request")
    steps = job.get("steps") or []
    # No build setting comes in through the environment either.
    for scope in [data, job] + steps:
        env = scope.get("env") or {}
        if [k for k in env if k in FLAG_SETTINGS + ENV_SETTINGS]:
            problems.append("a build setting in the workflow's env")
    # The job waits on no other job (one that is skipped on pull requests would skip it too), and every
    # step runs in the default shell (`shell: echo {0}` would only print the command).
    if "needs" in job:
        problems.append("the ios job waits on another job")
    for scope in (data, job):
        if "shell" in ((scope.get("defaults") or {}).get("run") or {}):
            problems.append("a default shell is set")
    for config in ("Debug", "Release"):
        found = [st for st in steps if f"-configuration {config}" in str(st.get("run", ""))
                 and "RingDiary.xcodeproj" in str(st.get("run", ""))]
        if len(found) != 1:
            problems.append(f"{config}: expected one build step")
            continue
        step = found[0]
        if "if" in step or step.get("continue-on-error"):
            problems.append(f"{config}: the build step can be skipped or fail quietly")
        if "shell" in step:
            problems.append(f"{config}: the build step sets its own shell")
        # Exactly two shell lines once explicit continuations are folded: clearing XCODE_XCCONFIG_FILE (an
        # earlier step could have put it in $GITHUB_ENV), then the build, word for word. A missing
        # backslash leaves the rest of the command as a line of its own, which fails here.
        lines = [ln.strip() for ln in re.sub(r"[ \t]*\\\n[ \t]*", " ", str(step["run"])).strip().splitlines()]
        if lines != ["unset XCODE_XCCONFIG_FILE", CI_BUILD.format(config=config)]:
            problems.append(f"{config}: the step must be exactly: unset XCODE_XCCONFIG_FILE, then the build")
    return problems


def test_ci_builds_the_app_in_debug_and_release_on_every_pull_request():
    import yaml

    data = yaml.safe_load((ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8"))
    problems = ci_problems(data)
    check(not problems, "\n".join(problems))


def test_ci_runs_the_python_tests_on_a_mac_and_asks_github_for_one():
    """GitHub often has no free Mac and cancels the job, so an ordinary run asks for a single one."""
    import yaml

    data = yaml.safe_load((ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8"))
    jobs = data["jobs"]
    # The screenshots job runs only when it is asked for by hand.
    macs = [name for name, job in jobs.items() if "macos" in str(job["runs-on"]) and name != "screenshots"]
    assert macs == ["ios"]
    # Both steps run when an earlier one failed, and neither can fail quietly.
    setup, run = jobs["ios"]["steps"][-2:]
    assert setup["uses"].startswith("actions/setup-python@") and setup["with"]["python-version"] == "3.12"
    assert run["run"].splitlines() == ["python -m pip install -r requirements-dev.txt", "python -m pytest -q"]
    for step in (setup, run):
        assert step["if"] == "${{ !cancelled() }}" and not step.get("continue-on-error") and "shell" not in step
    assert "working-directory" not in run and "defaults" not in jobs["ios"] and "defaults" not in data


def test_a_ci_build_split_by_a_missing_backslash_fails():
    """Codex: with a line-continuation backslash deleted, bash runs `-destination ...` as a second command,
    and the joined check still passed. The broken steps are made here, whatever the workflow's own wrapping:
    the build written on one line passes, and the same build split by a line end with no backslash fails."""
    import copy

    import yaml

    data = yaml.safe_load((ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8"))
    assert ci_problems(data) == []
    for config in ("Debug", "Release"):
        build = CI_BUILD.format(config=config)
        head, tail = build.split(" -destination ", 1)
        for run, ok in ((f"unset XCODE_XCCONFIG_FILE\n{build}\n", True),
                        (f"unset XCODE_XCCONFIG_FILE\n{head} \\\n  -destination {tail}\n", True),
                        (f"unset XCODE_XCCONFIG_FILE\n{head}\n  -destination {tail}\n", False)):
            changed = copy.deepcopy(data)
            step = next(st for st in changed["jobs"]["ios"]["steps"]
                        if f"-configuration {config}" in str(st.get("run", "")))
            step["run"] = run
            want = [] if ok else [f"{config}: the step must be exactly: unset XCODE_XCCONFIG_FILE, then the build"]
            assert ci_problems(changed) == want


def test_failures_never_print_a_value_or_a_path(tmp_path):
    """Codex: the manifest, Release settings, archive and CI checks printed paths and values when they
    failed. Each is fed a made-up mistake carrying a marker; its messages hold neither the marker nor the
    test folder's path."""
    import yaml

    marker = "ZZMARKER0042"
    found = []
    # A manifest outside the known packages, both outside the checkout and inside it (pytest's temporary
    # folder can be inside the checkout).
    for extra in (tmp_path / marker / "Package.swift", ROOT / "build" / marker / "Package.swift"):
        found.append(package_problems(sorted(swift_manifests()) + [extra], KNOWN_PACKAGES))
    project = PROJECT.read_text(encoding="utf-8")
    block = re.search(r"/\* Release \*/ = \{\s*isa = XCBuildConfiguration;", project)
    found.append(release_block_problems(project[:block.end()] + f"\n\t\t\t\tOTHER_SWIFT_FLAGS = -D{marker};"
                                        + project[block.end():]))
    script = (ROOT / "tools" / "testflight_upload.sh").read_text(encoding="utf-8")
    found.append(archive_script_problems(script.replace('CURRENT_PROJECT_VERSION="$BUILD"',
                                                        f'OTHER_SWIFT_FLAGS=-D{marker} CURRENT_PROJECT_VERSION="$BUILD"')))
    found.append(archive_script_problems(script.replace("\nWORK=", f"\nWORK_{marker}=", 1)))
    data = yaml.safe_load((ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8"))
    data["jobs"]["ios"]["needs"] = marker
    data["jobs"]["ios"]["env"] = {"OTHER_SWIFT_FLAGS": marker}
    found.append(ci_problems(data))
    for problems in found:
        assert problems
        text = "\n".join(problems)
        assert marker not in text and str(tmp_path) not in text


def ask_switch_problems(sheet: str, app_files, model: str):
    """What is wrong with the Ask sample switch, as fixed sentences or a file and line number only (never
    a line of source, which pytest would otherwise print when an assertion fails)."""
    problems = []
    code = code_only(sheet).splitlines()
    toggles = [i for i, line in enumerate(code) if "Toggle(AskTexts.sampleToggle" in line]
    if len(toggles) != 1:
        return problems + ["AskSheet.swift: expected one sample-nights switch"]
    toggle = toggles[0]
    if "isOn: $sample)" not in code[toggle]:
        problems.append("AskSheet.swift: the switch is not bound to `sample`")
    # The directives open at the switch, outermost first: exactly `#if DEBUG` (an enclosing `#if !DEBUG`
    # would hide it from Debug too, and an `#else` branch is not Debug).
    open_at = []
    for line in code[:toggle]:
        directive = line.strip()
        if directive.startswith("#if"):
            open_at.append(directive)
        elif directive.startswith("#else"):   # #else and #elseif
            if open_at:
                open_at[-1] = directive
        elif directive.startswith("#endif") and open_at:
            open_at.pop()
    if [re.sub(r"\s+", " ", d) for d in open_at] != ["#if DEBUG"]:
        problems.append("AskSheet.swift: the switch is not under #if DEBUG alone")
    if any(re.match(r"#(?:else)?if\s+(?:false|0)\b", line.strip()) for line in code):
        problems.append("AskSheet.swift: an #if false block")
    release = "\n".join(line for _, line in lines_outside_debug(sheet))
    if "AskTexts.sampleToggle" in release or "$sample" in release:
        problems.append("AskSheet.swift: the switch reaches Release builds")
    if re.search(r"\bsample\s*=\s*true|\bsample\.toggle\(", release):
        problems.append("AskSheet.swift: sample can turn on in Release")
    if not re.search(r"@State private var sample = false\b", release):
        problems.append("AskSheet.swift: sample does not start off")
    if "AskRaavu.inputs(sample: sample," not in release:
        problems.append("AskSheet.swift: Ask does not read its inputs through AskRaavu.inputs(sample:)")
    # Nothing in the app reaches the made-up data any other way, except sample mode's own line on Today
    # (`ring.isDemo ? ...`): isDemo is set only in a Debug Simulator build.
    for path, text in app_files:
        if path.name == "AskRaavu.swift":
            continue
        for number, line in lines_outside_debug(text):
            if any(name in line for name in ("sampleNights(", "sampleTags(", "sampleDays(")):
                if not re.search(r"\bring\.isDemo\s*\?", line):
                    problems.append(f"{where(path, number)}: made-up data outside sample mode")
    if re.search(r"\bisDemo\s*=\s*true", "\n".join(l for _, l in lines_outside_debug(model))):
        problems.append("RingSyncModel.swift: isDemo can turn on in Release")
    return problems


def _ask_inputs():
    sheet = (IOS / "RingDiary" / "RingDiary" / "AskSheet.swift").read_text(encoding="utf-8")
    files = [(path, path.read_text(encoding="utf-8")) for path in app_swift_files()]
    model = (IOS / "RingDiary" / "RingDiary" / "RingSyncModel.swift").read_text(encoding="utf-8")
    return sheet, files, model


def test_ask_sample_nights_switch_is_debug_only():
    """F.4: a tester's TestFlight build answers Ask from their own nights only. The "Try with sample nights"
    switch is compiled only into Debug builds (under exactly `#if DEBUG`, so Debug keeps it), `sample` can
    never turn on in Release, and the only way to the made-up data is `AskRaavu.inputs(sample:)`, whose
    behaviour AskRaavuTests checks both ways."""
    problems = ask_switch_problems(*_ask_inputs())
    check(not problems, "\n".join(problems))


def test_the_pretend_rings_are_in_simulator_debug_builds_only():
    """The Simulator's pretend rings (`PretendRingLink`) never reach an iPhone or a Release build: the class is
    compiled only in Debug and never for a device, and the app names it in one place, under the same
    condition, with the real Bluetooth link in the `#else`."""
    link = (IOS / "RingKit" / "Sources" / "RingSync" / "PretendRingLink.swift").read_text(encoding="utf-8")
    code = [line.strip() for line in code_only(link).splitlines() if line.strip()]
    check(code[0] == "#if DEBUG && (targetEnvironment(simulator) || !os(iOS))" and code[-1] == "#endif",
          "PretendRingLink.swift is not wholly inside its #if")
    check(sum(line.startswith("#") for line in code) == 2, "PretendRingLink.swift has another directive")
    # The ring made for tests is behind the same kind of wall: all of its file, in Debug builds only.
    fake = (IOS / "RingKit" / "Sources" / "RingSync" / "FakeRing.swift").read_text(encoding="utf-8")
    lines = [line.strip() for line in code_only(fake).splitlines() if line.strip()]
    check(lines[0] == "#if DEBUG" and lines[-1] == "#endif" and sum(line.startswith("#") for line in lines) == 2,
          "FakeRing.swift is not wholly inside #if DEBUG")
    named = {}
    for path in app_swift_files():
        text = path.read_text(encoding="utf-8")
        if IOS / "RingDiary" not in path.parents:   # RingKit itself: only its own file names them
            check(path.name == "PretendRingLink.swift" or "PretendRing" not in code_only(text),
                  f"{path.name} names the pretend rings")
            continue
        check(not any("PretendRing" in line or "FakeRing" in line for _, line in lines_outside_debug(text)),
              f"{path.name}: a pretend ring outside #if DEBUG")
        if "PretendRing" in code_only(text) or "FakeRing" in code_only(text):
            named[path.name] = code_only(text)
    model = named.pop("RingSyncModel.swift", "")
    check(not named, "a pretend ring is named outside RingSyncModel.swift")
    check(model.count("PretendRing") == 1 and "FakeRing" not in model, "named more than once")
    check(re.search(r"#if DEBUG && targetEnvironment\(simulator\)\n\s*\n?typealias PhoneLink = PretendRingLink\n"
                    r"#else\ntypealias PhoneLink = CoreBluetoothLink\n#endif\n", model) is not None,
          "PhoneLink is not the Bluetooth link outside Debug Simulator builds")


def test_an_app_with_pretend_rings_takes_no_real_history_in_and_gives_none_out():
    """The Debug Simulator app is an app of its own (Shared.xcconfig, checked by CI with Xcode's own answer). In it no
    import, restore or backup starts, no folder is read, and nothing goes to Apple Health, the widget or a report. That
    holds for every launch of it, whatever its launch settings: what one launch stores, the next one reads."""
    app = IOS / "RingDiary" / "RingDiary"
    model = code_only((app / "RingSyncModel.swift").read_text(encoding="utf-8"))
    flag = model[model.index("static var pretendsRings: Bool"):]
    check(re.match(r"static var pretendsRings: Bool \{\n#if DEBUG && targetEnvironment\(simulator\)\n\s*true\n#else\n\s*false\n#endif\n", flag)
          is not None, "pretendsRings is not exactly: a Debug Simulator build")
    own = model[model.index("static func requireOwnBundleID()"):]
    check(re.match(r"static func requireOwnBundleID\(\) \{\n#if DEBUG && targetEnvironment\(simulator\)\n\s*guard Bundle\.main\.bundleIdentifier"
                   r"\?\.hasSuffix\([^)]*\) == true else \{\n\s*fatalError\([^\n]*\n\s*\}\n#endif", own) is not None, "requireOwnBundleID")
    start = code_only((app / "RingDiaryApp.swift").read_text(encoding="utf-8"))
    start = start[start.index("init() {"):]
    check(start.index("RingSyncModel.requireOwnBundleID()") < start.index("DeleteAllRun.shared"), "the id is checked after something opened")
    for opener, work in (("func importFromMac()", "store.importBackup("), ("func restorePhoneBackup(", "store.importPhoneBackup("),
                         ("func chooseBackupFolder(", "backups.chooseFolder("), ("func backUpNow()", "backups.backUpNow(")):
        body = model[model.index(opener):]
        check(body.index("guard !Self.pretendsRings else {") < body.index("start()") < body.index(work), opener)
    for name, line in (("HealthExport.swift", "writer = available && !RingSyncModel.pretendsRings ? HealthKitWriter() : nil"),
                       ("WidgetPublisher.swift", "guard !RingSyncModel.pretendsRings || RingSyncModel.demoFile != nil else { return .unchanged }"),
                       ("DoctorReportPage.swift", "if RingSyncModel.pretendsRings { return false }")):
        check(line in (app / name).read_text(encoding="utf-8"), f"{name}: {line}")
    report = code_only((app / "DoctorReportPage.swift").read_text(encoding="utf-8"))
    for opener in ("func makeFiles()", "func makeDataFiles()"):
        body = report[report.index(opener):]
        check(body.index("guard !RingSyncModel.pretendsRings,") < body.index("Self.writing += 1"), opener)
    # Sample mode publishes its fixed example and nothing else.
    check("guard !isDemo else { return }" in model[model.index("private func publishWidget()"):][:400], "publishWidget")
    # The Mac's folder: not picked, not read, and what an earlier build kept is not shown.
    summary = code_only((app / "SummaryModel.swift").read_text(encoding="utf-8"))
    made = summary[summary.index("init() {"):summary.index("func usePickedFolder(")]
    check(made.index("guard !RingSyncModel.pretendsRings else { return }") < made.index("bookmarkKey") < made.index("SummaryCache.read()"),
          "a kept folder or summary is read")
    picked = summary[summary.index("func usePickedFolder("):]
    check(picked.index("guard !RingSyncModel.pretendsRings else {") < picked.index("startAccessingSecurityScopedResource"), "a folder is kept")
    check("guard !isDemo, !RingSyncModel.pretendsRings," in summary[summary.index("func reload("):][:200], "reload")
    # Pictures start without the pretend ring of another launch.
    shown = model[model.index("|| Self.demoFile != nil {"):model.index("loadDemoSetup(screen)")]
    for name in ("ringName", "setupStep", "loggingIsOn", "loggingSummary"):
        check(f"{name} = nil" in shown, name)
    keychain = next((IOS / "RingDiary").glob("*/WidgetKeychain.swift")).read_text(encoding="utf-8")
    check('#if DEBUG && targetEnvironment(simulator)\n        WidgetShare.pretendKeychainService\n#else\n        WidgetShare.keychainService\n#endif' in keychain,
          "the pretend app's widget reads the ordinary app's entry")
    steps = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
    for name, ids in (("RingDiary Debug", "local.example.ringdiary.pretend group local.example.ringdiary.pretend "),
                      ("RingWidget Debug", "local.example.ringdiary.pretend.widget group local.example.ringdiary.pretend "),
                      ("RingDiary Release", "local.example.ringdiary group local.example.ringdiary "),
                      ("RingWidget Release", "local.example.ringdiary.widget group local.example.ringdiary ")):
        check(f'test "$(id {name} iphonesimulator)" = "{ids}"\n' in steps, f"ci.yml doesn't ask Xcode for {name}")


def _ask_positions(sheet: str):
    """The lines of `sheet`, and the indexes (found in `code_only`, so a commented or quoted copy never
    counts) of the `sample` declaration, the switch, the `#if` that guards it and that `#if`'s `#endif`.
    A position that can't be found fails with a fixed message, never the source."""
    lines = sheet.split("\n")
    code = code_only(sheet).split("\n")
    check(len(code) == len(lines), "code_only changed the line count")
    declared = [i for i, line in enumerate(code) if re.search(r"@State private var sample = false\b", line)]
    toggles = [i for i, line in enumerate(code) if "Toggle(AskTexts.sampleToggle" in line]
    check(len(declared) == 1 and len(toggles) == 1, "AskSheet.swift: no single sample declaration and switch")
    toggle = toggles[0]
    depth, opener = 0, None
    for i in range(toggle - 1, -1, -1):   # the #if still open at the switch, skipping closed blocks
        directive = code[i].strip()
        if directive.startswith("#endif"):
            depth += 1
        elif directive.startswith("#if"):
            if depth == 0:
                opener = i
                break
            depth -= 1
    depth, closer = 0, None
    for i in range(toggle + 1, len(code)):
        directive = code[i].strip()
        if directive.startswith("#if"):
            depth += 1
        elif directive.startswith("#endif"):
            if depth == 0:
                closer = i
                break
            depth -= 1
    check(opener is not None and closer is not None, "AskSheet.swift: the switch's #if or #endif not found")
    return lines, declared[0], toggle, opener, closer


def _after_declaration(extra: str):
    def mutate(sheet: str) -> str:
        lines, declared, _, _, _ = _ask_positions(sheet)
        lines[declared] += "\n    " + extra
        return "\n".join(lines)
    return mutate


def _unbound_switch(sheet: str) -> str:
    lines, _, toggle, _, _ = _ask_positions(sheet)
    # The binding the compiler reads: a commented copy earlier on the same line must not be the one replaced
    # (Codex on 188: `/* isOn: $sample) */` before the live binding).
    line, binding = lines[toggle], "isOn: $sample)"
    live = code_only(line).count(binding)
    for at in [m.start() for m in re.finditer(re.escape(binding), line)]:
        edited = line[:at] + "isOn: .constant(ZZMARKER0042 == 1))" + line[at + len(binding):]
        if code_only(edited).count(binding) == live - 1:
            lines[toggle] = edited
            return "\n".join(lines)
    check(False, "AskSheet.swift: the switch line has no binding to replace")


def _renamed_guard(sheet: str) -> str:
    lines, _, _, opener, _ = _ask_positions(sheet)
    lines[opener] = "#if ZZMARKER0042"
    return "\n".join(lines)


def _guard_inside_not_debug(sheet: str) -> str:
    lines, _, _, opener, closer = _ask_positions(sheet)
    lines[closer] += "\n#endif"
    lines[opener] = "#if !DEBUG || ZZMARKER0042\n" + lines[opener]
    return "\n".join(lines)


# Each change, and the one fixed rule it must break. The marker is in the code (never only in a comment,
# which the check strips), so a failure that printed source would show it. Every change is placed by the
# positions `code_only` gives, never by the first match in the raw text (a commented copy would win).
ASK_MUTANTS = (
    (_after_declaration("func zz() { let ZZMARKER0042 = 1; sample = true }"),
     "AskSheet.swift: sample can turn on in Release"),
    (_after_declaration("let zz = AskRaavu.sampleNights(ZZMARKER0042)"), "made-up data outside sample mode"),
    (_unbound_switch, "AskSheet.swift: the switch is not bound to `sample`"),
    (_renamed_guard, "AskSheet.swift: the switch is not under #if DEBUG alone"),
    (_guard_inside_not_debug, "AskSheet.swift: the switch is not under #if DEBUG alone"),
)


def test_ask_mutants_ignore_commented_copies(tmp_path):
    """Codex: a commented copy of the switch or its binding (also on the switch's own line), or a closed #if
    block before the guard, must not move where a mutant edits. Each mutant on a sheet with such decoys
    changes the same code lines, and the real check fails on it with that mutant's own rule."""
    sheet, _, _ = _ask_inputs()
    _, _, toggle, _, _ = _ask_positions(sheet)
    decoys = ("// Toggle(AskTexts.sampleToggle, isOn: $sample)\n// @State private var sample = false\n"
              "#if os(iOS)\n#endif\n")
    lines = sheet.split("\n")
    indent = lines[toggle][:len(lines[toggle]) - len(lines[toggle].lstrip())]
    lines[toggle] = ("#if canImport(Foundation)\n#endif\n" + indent + "/* isOn: $sample) */ "
                     + lines[toggle].lstrip())
    decoyed = decoys + "\n".join(lines)
    check(_run_ask_probe(tmp_path, decoyed).returncode == 0, "the Ask probe fails on the decoyed sheet")
    for number, (mutate, rule) in enumerate(ASK_MUTANTS, start=1):
        plain, tricky = mutate(sheet), mutate(decoyed)
        check(code_only(plain).count("ZZMARKER0042") == code_only(tricky).count("ZZMARKER0042") >= 1,
              f"Ask mutant {number} edited a commented copy or the wrong block")
        out = _run_ask_probe(tmp_path, tricky)
        check(out.returncode == 1 and rule in out.stdout + out.stderr,
              f"Ask mutant {number} on the decoyed sheet does not break its own rule")


def _run_ask_probe(tmp_path, sheet_text: str):
    """Runs the real `test_ask_sample_nights_switch_is_debug_only` in a fresh pytest, with AskSheet.swift
    replaced by `sheet_text` through `_ask_inputs`."""
    import subprocess
    import sys

    mutant = tmp_path / "mutant_AskSheet.swift"
    mutant.write_text(sheet_text, encoding="utf-8")
    probe = tmp_path / "test_ask_probe.py"
    probe.write_text(
        "import sys\n"
        f"sys.path.insert(0, {str(Path(__file__).parent)!r})\n"
        "from pathlib import Path\n"
        "import test_release_safety as t\n"
        "_real = t._ask_inputs\n"
        "def _mutated():\n"
        "    _, files, model = _real()\n"
        f"    sheet = Path({str(mutant)!r}).read_text(encoding='utf-8')\n"
        "    return sheet, [(p, sheet if p.name == 'AskSheet.swift' else x) for p, x in files], model\n"
        "t._ask_inputs = _mutated\n"
        "def test_probe():\n"
        "    t.test_ask_sample_nights_switch_is_debug_only()\n", encoding="utf-8")
    return subprocess.run([sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider", str(probe)],
                          cwd=tmp_path, capture_output=True, text=True)


def test_ask_switch_failures_print_no_source(tmp_path):
    """Codex: assertion rewriting printed the Swift line (with whatever it held) when the Ask check failed.
    The real test runs on each mutant in a fresh pytest: it must fail as a test failure (exit 1, not a
    collection error), name the rule the mutant breaks, and print no marker. Unchanged, it passes."""
    sheet, _, _ = _ask_inputs()
    check(_run_ask_probe(tmp_path, sheet).returncode == 0, "the Ask probe fails on the unchanged sheet")
    for number, (mutate, rule) in enumerate(ASK_MUTANTS, start=1):
        text = mutate(sheet)
        check(text != sheet and "ZZMARKER0042" in text, f"Ask mutant {number} changed nothing")
        out = _run_ask_probe(tmp_path, text)
        output = out.stdout + out.stderr
        check(out.returncode == 1, f"Ask mutant {number}: the check did not fail as a test failure")
        check(rule in output, f"Ask mutant {number}: the failure does not name its rule")
        check("ZZMARKER0042" not in output, f"Ask mutant {number}: a failure printed source")

