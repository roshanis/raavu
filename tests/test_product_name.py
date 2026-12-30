"""The app is called Raavu (the owner's choice, 2026-12-15). No tracked file may use an old name.

Old names: Roshi Ring, Roshi, Vilya, Nokte. These places may still hold one, and only these:
- names stored on phones, which keep the old spelling so existing data still opens (KEPT below);
- CHANGELOG.md's entry for the rename itself, which names what kept the old spelling.
"""
import re
import shutil
import subprocess
from pathlib import Path

import pytest

from test_release_safety import strip_comments

REPO = Path(__file__).resolve().parent.parent
OLD = re.compile(r"(?i)roshi|vilya|nokte")

# Stored on phones or in the person's own folders. Renaming any of these would lose a backup key,
# hide a backups folder or send Apple Health a second copy of every night and step.
KEPT = [
    "roshi-ring.backup-key",            # BackupKeychain service (keychain entry on the phone)
    "roshi-ring-backups",               # backups folder marker file names
    "roshi-ring-phone-backups",         # the marker's kind
    "roshi-ring backup key v1",         # text hashed into every locked backup's key id
    "roshiring.",                       # Apple Health sync ids
    "roshiring....",
    'legacyURLSchemes: Set<String> = ["roshiring"]',  # a widget placed before the rename keeps its old link
    "roshiring://",                     # tests of that old link
    "https://github.com/roshanis/vilya/fhir/measure",  # FHIR code system: reports keep one key
]
SKIP = {"tests/test_product_name.py"}


def tracked_files():
    if not (REPO / ".git").exists() or not shutil.which("git"):
        pytest.skip("needs a git checkout")
    out = subprocess.run(["git", "ls-files", "-z"], cwd=REPO, capture_output=True, check=True).stdout
    return [f for f in out.decode().split("\0") if f]


def leftovers(path, text):
    if path == "CHANGELOG.md":
        text = "\n".join(l for l in text.splitlines() if "now called Raavu" not in l)  # the rename's own entry
    for kept in sorted(KEPT, key=len, reverse=True):
        text = text.replace(kept, "")
    return [line.strip() for line in text.splitlines() if OLD.search(line)]


def test_no_old_name_in_any_tracked_file_or_path():
    found = []
    for f in tracked_files():
        if f in SKIP:
            continue
        if OLD.search(f):
            found.append(f"{f}: file name")
        p = REPO / f
        if not p.is_file():
            continue
        try:
            text = p.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        found += [f"{f}: {line[:120]}" for line in leftovers(f, text)]
    assert not found, "old app name still used:\n" + "\n".join(found)


# The ring's maker is never named in the app (the owner, 2026-12-30): not on a screen, by VoiceOver, in a report or in
# Apple Health. The website and the guides say which rings work. Only the code that reads a ring's own name may hold it.
MAKER = re.compile(r"(?i)colmi")
APP_SOURCES = ("ios/RingDiary/", "ios/RingDiaryCore/Sources/", "ios/RingKit/Sources/", "android/app/src/main/", "android/engine/Sources/")
READS_THE_NAME = {
    "ios/RingDiaryCore/Sources/RingDiaryCore/PhoneSync.swift": ['name.range(of: "colmi", options: .caseInsensitive)'],
    "ios/RingDiaryCore/Sources/RingDiaryCore/FirstSetup.swift": [
        'if name == "COLMI RING" || name.hasPrefix("COLMI RING ") { return brandName }', '|| name.hasPrefix("COLMI R09") ? nil : otherModel'],
    "ios/RingKit/Sources/RingSync/RingPin.swift": ['return name == "COLMI RING" || ["COLMI RING ", "COLMI R0", "COLMI R1"].contains {'],
}


def names_the_maker(path, text):
    if path.endswith((".swift", ".kt")):
        text = strip_comments(text)
    for kept in READS_THE_NAME.get(path, []):
        assert text.count(kept) == 1, f"{path}: {kept}"
        text = text.replace(kept, "")
    return [line.strip() for line in text.splitlines() if MAKER.search(line)]


def test_the_app_never_names_the_rings_maker():
    found, read = [], 0
    for f in tracked_files():
        if not f.startswith(APP_SOURCES):
            continue
        try:
            text = (REPO / f).read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        read += 1
        found += [f"{f}: {line[:120]}" for line in names_the_maker(f, text)]
    assert read > 200 and not found, "the app names the ring's maker:\n" + "\n".join(found)
    assert names_the_maker("x.swift", 'Text("Made for the Colmi R09") // yes')
    assert not names_the_maker("x.swift", 'Text("Made for the R09") // a Colmi ring')


def test_the_app_shows_raavu():
    pbx = (REPO / "ios/RingDiary/RingDiary.xcodeproj/project.pbxproj").read_text()
    names = re.findall(r'INFOPLIST_KEY_CFBundleDisplayName = "?([^";]+)"?;', pbx)
    assert names and set(names) == {"Raavu"}
    widget = (REPO / "ios/RingDiaryCore/Sources/RingDiaryCore/Widget.swift").read_text()
    assert 'appName = "Raavu"' in widget and 'urlScheme = "raavu"' in widget
    assert (REPO / "raavu").is_file() and not (REPO / "vilya").exists()


def test_stored_names_keep_their_old_spelling():
    keychain = (REPO / "ios/RingDiary/RingDiary/BackupKeychain.swift").read_text()
    assert 'service = "roshi-ring.backup-key"' in keychain
    folder = (REPO / "ios/RingKit/Sources/RingStore/PhoneBackupFolder.swift").read_text()
    assert 'markerName = "roshi-ring-backups.json"' in folder and 'markerKind = "roshi-ring-phone-backups"' in folder
    lock = (REPO / "ios/RingKit/Sources/RingStore/PhoneBackupLock.swift").read_text()
    assert '"roshi-ring backup key v1"' in lock
    health = (REPO / "ios/RingKit/Sources/RingHealth/HealthSample.swift").read_text()
    assert 'prefix = "roshiring."' in health
    widget = (REPO / "ios/RingDiaryCore/Sources/RingDiaryCore/Widget.swift").read_text()
    assert 'legacyURLSchemes: Set<String> = ["roshiring"]' in widget
    fhir = (REPO / "ios/RingKit/Sources/RingReport/FHIRReport.swift").read_text()
    assert 'localSystem = "https://github.com/roshanis/vilya/fhir/measure"' in fhir
    assert 'kSecAttrLabel as String: "Raavu backup key"' in keychain  # the label is shown nowhere and not searched on


def test_leftovers_finds_an_old_name_and_lets_kept_ones_through():
    assert leftovers("x.md", "Open Roshi Ring now")
    assert leftovers("x.md", "run ./vilya sync")
    assert leftovers("x.md", "NOKTE")
    assert not leftovers("x.swift", 'let s = "roshi-ring.backup-key"')
    assert not leftovers("x.md", "https://github.com/roshanis/raavu/issues")
    assert not leftovers("CHANGELOG.md", "- **The app is now called Raavu**: `./vilya` is now `./raavu`")
    assert leftovers("CHANGELOG.md", "- Roshi Ring reads the ring")
