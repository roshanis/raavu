"""Repository rules that began with the morning note: a Mac's own settings files are never tracked, no
model name or tier alias stands anywhere, and no wording says that code was borrowed."""
import fnmatch
import re
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
NOTE_FILES = ["reference/note_facts.py", "ios/RingKit/Sources/RingScores/NoteFacts.swift", "tests/test_note_facts.py",
              "tests/test_note_dashboard.py", "tests/test_note_repo_rules.py"]
CHANGED_DOCS = ["README.md", "CHANGELOG.md", "SECURITY.md", "docs/PRIVACY.md", "docs/ACCURACY.md"]


def documents():
    """Every Markdown document in the repository, outside caches and environments."""
    skip = {".git", ".venv", "__pycache__", ".hypothesis", ".pytest_cache", "node_modules"}
    return sorted(p for p in REPO.rglob("*.md")
                  if not any(part in skip or part.startswith(".venv") for part in p.relative_to(REPO).parts))


def read(rel) -> str:
    return (REPO / rel).read_text(encoding="utf-8")


# ---------------------------------------------------------------- 55

def test_switch_file_is_ignored_and_not_tracked():
    lines = [ln.strip() for ln in read(".gitignore").splitlines()]
    patterns = [ln for ln in lines if ln and not ln.startswith("#")]
    assert any(fnmatch.fnmatch("morning-note.local.json", p) for p in patterns)
    if not (REPO / ".git").exists() or not shutil.which("git"):
        pytest.skip("not a git checkout")
    # The owner's own switch file may exist in the folder; it must never be tracked.
    tracked = subprocess.run(["git", "-C", str(REPO), "ls-files", "--", "*.local.json"],
                             capture_output=True, text=True)
    if tracked.returncode != 0:
        pytest.skip("git could not list the files")
    assert tracked.stdout.strip() == ""


# ---------------------------------------------------------------- 57 (amended)

# Built from pieces, so that this file itself never spells a model name (BUILD-RULES rule 3).
_NAMES = ["son" + "net", "op" + "us", "hai" + "ku", "fa" + "ble", "myth" + "os"]
MODEL_WORDS = re.compile(r"(?i)\b(" + "|".join(_NAMES) + r")\b|claude-[a-z]+-\d|claude-\d")


# The phone's code, its build settings, its golden files, the reference modules and the tools, besides
# every document and every test. Local.xcconfig is left out: it is git-ignored, never in
# the repository, and is where the owner's Mac keeps the phone's model id (spec section 5).
PHONE_AND_TOOLS = ["ios/**/*.swift", "ios/**/*.xcconfig*", "ios/**/Info.plist", "ios/**/Golden/*.json", "tools/*.py",
                   "reference/*.py"]
NOT_IN_THE_REPOSITORY = {"ios/RingDiary/Config/Local.xcconfig"}


def test_no_model_name_or_tier_alias_anywhere():
    targets = ([str(p.relative_to(REPO)) for p in documents()]
               + [str(p.relative_to(REPO)) for p in sorted((REPO / "tests").glob("*.py"))]
               + [str(p.relative_to(REPO)) for pattern in PHONE_AND_TOOLS for p in sorted(REPO.glob(pattern))
                  if ".build" not in p.parts and str(p.relative_to(REPO)) not in NOT_IN_THE_REPOSITORY])
    assert "README.md" in targets and "docs/PRIVACY.md" in targets
    for rel in ("ios/RingKit/Sources/RingScores/NoteFacts.swift", "reference/note_facts.py",
                "tools/make_scores_golden.py", "ios/RingKit/Tests/RingScoresTests/Golden/demo.json",
                "ios/RingDiary/Config/Shared.xcconfig", "ios/RingDiary/Config/Info.plist"):
        assert rel in targets, rel
    for rel in targets:
        found = MODEL_WORDS.search(read(rel))
        assert found is None, f"{rel}: {found.group(0)!r}"


# ---------------------------------------------------------------- 58

def test_no_borrowed_code_wording():
    # Built from pieces so this file does not contain the phrases it looks for.
    phrases = ["based" + " on", "ported" + " from", "derived" + " from", "translated" + " from"]
    pattern = re.compile("|".join(phrases), re.IGNORECASE)
    for rel in NOTE_FILES + CHANGED_DOCS:
        found = pattern.search(read(rel))
        assert found is None, f"{rel}: {found.group(0)!r}"
