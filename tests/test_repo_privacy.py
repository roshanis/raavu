"""The repository is public: no tracked file may hold private details.

Scans every file git tracks for things that must never be published (see CONTRIBUTING.md,
"Never commit these"). Patterns are general on purpose: no real value is written here.
"""
import hashlib
import re
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent

FORBIDDEN_NAMES = [
    re.compile(p) for p in (
        r"(^|/)ring\.db$", r"\.db$", r"\.db-(wal|shm|journal)$", r"\.sqlite3?$",
        r"(^|/)(backups|exports|logs|archive)/", r"(^|/)tests/vectors-private/",
        r"(^|/)\.ring_id$", r"(^|/)Local\.xcconfig$", r"\.mobileprovision$", r"\.p12$", r"\.cer$",
        r"\.local\.json$", r"(^|/)today\.json$", r"(^|/)widget\.json$", r"(^|/)dashboard\.html$",
        r"(^|/)settings-backup-[^/]*\.json$", r"(^|/)\.env$",
    )
]

HOME_PATH = re.compile(r"/Users/(?!<|\$|Shared\b|\{)[A-Za-z0-9._-]+")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
EMAIL_OK = re.compile(r"(?i)(noreply|no-reply)@|@users\.noreply\.github\.com$|@example\.(com|org|net)$")
# The company's public address, which Help and feedback in the app shows to everyone (#242). No other address, and no person's.
PUBLIC_CONTACT = "info@missiontheorylabs.com"
MAC = re.compile(r"\b[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}\b")
# Made-up addresses that name no device: all zeros or all F.
MAC_OK = re.compile(r"^(?:00|[Ff]{2})(?:[:-](?:00|[Ff]{2})){5}$")
RING_NAME = re.compile(r"\bR09_[0-9A-Fa-f]{4}\b")
PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
API_KEY = re.compile(r"\b(sk-ant-[A-Za-z0-9_-]{10,}|sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_\w{20,}"
                     r"|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|xox[abp]-[A-Za-z0-9-]{10,})")
# A real Apple team id set in a committed build setting (tests use made-up ones).
TEAM_SETTING = re.compile(r"^\s*DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\s*$", re.M)


def tracked_files():
    if not (REPO / ".git").exists() or not shutil.which("git"):
        pytest.skip("not a git checkout")
    out = subprocess.run(["git", "-C", str(REPO), "ls-files", "-z"], capture_output=True)
    if out.returncode != 0:
        pytest.skip("git could not list the files")
    return [name for name in out.stdout.decode("utf-8").split("\0") if name]


# Only the one existing image asset may bypass the text scan. Review the pixels and
# metadata before updating a digest. A path or extension alone cannot identify the file.
ICON = "ios/RingDiary/RingDiary/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
BINARY_ASSETS = {
    ICON: "11082421d22031bb3f2169fa86b2d8f55e6b946aa4ed7078f4f20f25652be707",
}


def scan_input(name, data):
    if name in BINARY_ASSETS:
        if hashlib.sha256(data).hexdigest() == BINARY_ASSETS[name]:
            return None
        raise ValueError("changed image requires privacy review")
    if b"\0" in data:
        raise ValueError("unreviewed binary file")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError("unreviewed non-UTF-8 file") from None


def test_P3_only_exact_image_assets_can_bypass_the_text_scan():
    assert scan_input("synthetic.txt", b"hello") == "hello"
    for name, data in [("another.png", b"\x89PNG\0"), ("body.txt", b"a" * 9000 + b"\0"),
                       ("body.txt", b"\xff"), (ICON, b"changed")]:
        with pytest.raises(ValueError):
            scan_input(name, data)


def test_no_private_files_are_tracked():
    bad = [name for name in tracked_files() if any(p.search(name) for p in FORBIDDEN_NAMES)]
    assert bad == []


def in_build_folder(name):
    """In any spelling: on a Mac, Git can list a file under .Build that lies in .build on disk."""
    return ".build" in name.lower().split("/")


def test_no_build_output_is_tracked():
    # Other tests skip what `swift test` writes into .build, so nothing of ours may be in one.
    assert [name for name in tracked_files() if in_build_folder(name)] == []
    for name in ("Kit/.build/debug/A.swift", "Kit/.Build/A.swift", "Kit/Sources/.BUILD/A.swift", ".build"):
        assert in_build_folder(name), name
    assert not in_build_folder("Kit/.builder/A.swift")


def test_no_private_details_in_tracked_text():
    problems = []
    for name in tracked_files():
        path = REPO / name
        if not path.is_file():
            continue
        try:
            text = scan_input(name, path.read_bytes())
        except ValueError as error:
            problems.append(f"{name}: {error}")
            continue
        if text is None:
            continue
        for what, pattern in [("home-folder path", HOME_PATH), ("device address", MAC), ("ring name", RING_NAME),
                              ("private key", PRIVATE_KEY), ("API key or token", API_KEY)]:
            found = next((m for m in pattern.finditer(text)
                          if not (pattern is MAC and MAC_OK.match(m.group(0)))), None)
            if found:
                problems.append(f"{name}: {what}")
        for found in EMAIL.finditer(text):
            if not EMAIL_OK.search(found.group(0)) and found.group(0) != PUBLIC_CONTACT:
                problems.append(f"{name}: email address")
        if not name.startswith("tests/") and TEAM_SETTING.search(text):
            problems.append(f"{name}: an Apple team id in a build setting")
    assert problems == []


@pytest.mark.parametrize("sample, pattern", [
    ("/Users" + "/someone/Documents", HOME_PATH), (":".join(["AA"] * 6), MAC), ("R09_" + "1A2B", RING_NAME),
    ("-----BEGIN " + "PRIVATE KEY-----", PRIVATE_KEY), ("ghp_" + "a" * 30, API_KEY),
])
def test_the_patterns_catch_what_they_are_for(sample, pattern):
    assert pattern.search(sample)


def test_allowed_addresses_and_placeholders_pass():
    assert not HOME_PATH.search("/Users/<name>/Library and /Users/$USER")
    assert EMAIL_OK.search("Claude <noreply@anthropic.com>".split("<")[1].rstrip(">"))
    assert EMAIL_OK.search("1+someone@users.noreply.github.com")
    assert not EMAIL_OK.search("someone" + "@" + "gmail.com")
    assert MAC_OK.match(":".join(["00"] * 6)) and MAC_OK.match("-".join(["FF"] * 6))
    assert not MAC_OK.match(":".join(["00"] * 5 + ["1A"]))
