"""The guides name only files and code that exist, and the first page of ARCHITECTURE.md covers every part.

A name in backticks that is a file, or looks like code (camelCase or snake_case), must be found in the repository. So
a rename or a removal that forgets the guides fails here.
"""
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CODE = (".swift", ".py", ".sh", ".yml", ".plist", ".pbxproj", ".toml", ".h", ".modulemap", ".entitlements")

# Whole documents that name things not in the code, on purpose. Each must say so at its top.
NOT_THE_CODE = {
    "CHANGELOG.md": "All notable changes",            # history, names what was removed
    "docs/APP-DESIGN.md": "kept as history",          # the plan of the first dashboard
    "docs/FIRMWARE_SPEC.md": "future custom",         # a ring that doesn't exist yet
}
# Single names, with the reason.
ALLOWED = {
    "AskCheck", "AskCheckChaosTests", "otherWords",             # CHAOS.md's log of a check removed in 0.7.0
    "test_futureDateSlot_",                                     # the start of several tests' names
    "YawellRingConstants", "YawellRingPacketHandler",           # files of another project, in PROVENANCE.md
    "clock_sets", "samples_overlap", "tx_log",                  # planned, and said to be, in RingKit's README
    "note-selftest.json", "morning-note.local.json",            # left by removed Mac features, and said to be
    "ring_check.sh", "link_log.sh",                             # removed Mac scripts, and said to be
    "ITSAppUsesNonExemptEncryption",                            # the project writes it with INFOPLIST_KEY_ in front
}


def _tracked() -> list[str]:
    out = subprocess.check_output(["git", "-C", str(ROOT), "ls-files"], text=True)
    return [line for line in out.splitlines() if (ROOT / line).is_file()]


def _checker(files: list[str], code: str, tests: str = ""):
    """A function that gives the names in a text that are in neither `files` nor `code`. Of `tests` only what they
    define counts: a test that looks for a removed name must not keep that name alive."""
    names = {part for f in files for part in (f, Path(f).name, Path(f).stem, *Path(f).parts)}
    words = set(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", code))
    words |= set(re.findall(r"\b(?:func|def|class|struct|enum|let|var|case) ([A-Za-z_][A-Za-z0-9_]*)", tests))
    return lambda text: _missing(text, files, code, names, words)


def _missing(text: str, files: list[str], code: str, names: set[str], words: set[str]) -> list[str]:
    found = []
    for quoted in re.findall(r"`([^`\n]+)`", text):
        if re.fullmatch(r"[\w./-]+\.(py|swift|sh|yml|toml|json)", quoted):
            path = quoted.removeprefix("./")
            # A file with its folder has to be there. One without can also be a file that the code writes.
            here = path in names or any(f.endswith("/" + path) for f in files) or ("/" not in path and path in code)
            if not here and Path(path).name not in ALLOWED:
                found.append(quoted)
            continue
        for word in re.findall(r"[A-Za-z_][A-Za-z0-9_]*", quoted):
            looks_like_code = re.search(r"[a-z][A-Z]", word) or re.fullmatch(r"[a-z]+(_[a-z0-9]+)+", word)
            if looks_like_code and word not in words and word not in names and word not in ALLOWED:
                found.append(word)
    return found


def test_the_guides_name_only_what_is_in_the_repository():
    files = _tracked()
    # Not this file: its own list would make every name on it "found".
    texts = {f: (ROOT / f).read_text(encoding="utf-8", errors="ignore") for f in files
             if f.endswith(CODE) and "/Golden/" not in f and Path(f).name != Path(__file__).name}
    is_test = re.compile(r"(^|/)(tests|Tests)/")
    code = "\n".join(t for f, t in texts.items() if not is_test.search(f))
    missing, wrong = _checker(files, code, "\n".join(t for f, t in texts.items() if is_test.search(f))), []
    for f in files:
        if not f.endswith(".md") or f in NOT_THE_CODE:
            continue
        for n, line in enumerate((ROOT / f).read_text(encoding="utf-8").splitlines(), 1):
            wrong += [f"{f}:{n}: `{name}`" for name in missing(line)]
    assert not wrong, "the guides name what is no longer in the code:\n" + "\n".join(wrong)
    for f, says in NOT_THE_CODE.items():
        assert says in (ROOT / f).read_text(encoding="utf-8")[:1500], f


def test_the_check_finds_a_renamed_file_and_a_removed_name():
    files, code = ["ios/App/TodayView.swift", "reference/store.py"], "struct TodayView { func dayCards() {} }"
    missing = _checker(files, code)
    assert missing("`TodayView.swift`, `dayCards`, `reference/store.py`, `./reference/store.py`, `plain words`") == []
    assert missing("`OldView.swift` has `oldCards()` and `old_name`") == ["OldView.swift", "oldCards", "old_name"]
    assert missing("`wrong/folder/TodayView.swift`") == ["wrong/folder/TodayView.swift"]
    # A test that says a name is gone defines nothing.
    missing = _checker(files, code, 'def test_the_old_card_is_gone():\n    assert "OldCard" not in view')
    assert missing("`OldCard`, `test_the_old_card_is_gone`") == ["OldCard"]


def test_the_first_page_of_architecture_is_one_page_and_names_every_part():
    text = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    page = text[text.index("## The code on one page"):text.index("## In more detail")]
    assert len(page.split()) < 700
    for part in ("ios/RingKit", "ios/RingDiaryCore", "ios/RingDiary", "reference"):
        assert f"- `{part}`:" in page, part
        assert (ROOT / part).is_dir()
