"""Ring nearby's documents (the Ring nearby design, sections 7.3 and 8, the meter's part): what the privacy and
iPhone docs say about it, the chooser's new name, and the changelog lines. Nothing of the blink is here."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IPHONE = (ROOT / "docs" / "IPHONE.md").read_text(encoding="utf-8")
PRIVACY = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
CHANGELOG = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")

PRIVACY_SENTENCE = ("Ring nearby, a screen you open yourself, reads the strength of the ring's Bluetooth signal on the "
                    "phone for up to 3 minutes at a time; Raavu sends no command to the ring for it, and the "
                    "readings are not stored")
PRIVACY_STORAGE = "and how many times Ring nearby was started today (a date and a count)"
IPHONE_READS = ("Ring nearby reads the ring's signal strength on the phone's side (`readRSSI`); that is not a write, "
                "Raavu sends no command for it, and it goes through no guard.")
IPHONE_BULLET = (
    "- **Ring nearby.** Ring tab > Ring nearby. One line says whether this iPhone is connected to the ring now "
    "(iOS's own list; no connection of the app's). Start looking uses only the link iOS already holds with the "
    "ring (it never scans or makes a new connection), reads the signal strength about once a second and shows "
    "Closer, Further or About the same, for up to 3 minutes, at most 10 times a day. It stops when you leave the "
    "page or the phone locks, never runs in the background, and holds syncs back while it runs (a Sync now "
    "tapped meanwhile runs right after). It discovers nothing and Raavu sends no command to the ring for "
    "it. It works only within Bluetooth range; it is not Apple's Find My.")
CHANGELOG_ADDED = (
    "- iPhone app: Ring nearby on the Ring tab. It says whether this iPhone is connected to your ring now and, "
    "when you tap Start looking, reads the ring's Bluetooth signal on the phone for up to 3 minutes and shows "
    "Closer, Further or About the same. Raavu sends no command to the ring for it. Works only within "
    "Bluetooth range.")
CHANGELOG_CHANGED = ("- iPhone app: Find my ring is now called Choose my ring, because it chooses your ring and does "
                     "not locate it.")
NEW_TEXTS = (PRIVACY_SENTENCE, PRIVACY_STORAGE, IPHONE_READS, IPHONE_BULLET, CHANGELOG_ADDED, CHANGELOG_CHANGED)


def _unreleased(section: str) -> str:
    # These entries were released in 0.2.0, so they are read from that release's part.
    unreleased = CHANGELOG[CHANGELOG.index("## 0.2.0 - "):]
    unreleased = unreleased[:unreleased.index("\n## ", 1)] if "\n## " in unreleased[1:] else unreleased
    part = unreleased[unreleased.index(f"### {section}\n"):]
    return part[:part.index("\n### ", 1)] if "\n### " in part[1:] else part


def test_privacy_says_what_ring_nearby_reads_and_keeps():
    assert PRIVACY.count(PRIVACY_SENTENCE) == 1
    # In the paragraph about the phone reading the ring, right after the clock clause.
    paragraph = next(line for line in PRIVACY.splitlines() if line.startswith("The app also reads the ring itself"))
    assert "sets the ring's clock to the phone's local time; " + PRIVACY_SENTENCE in paragraph
    # The day's count is listed with the other settings the app keeps.
    row = next(line for line in PRIVACY.splitlines() if line.startswith("| When it last synced"))
    assert PRIVACY_STORAGE in row and row.endswith("| the app's settings storage |")


def test_iphone_doc_says_what_ring_nearby_does():
    reads = next(line for line in IPHONE.splitlines() if line.startswith("- **Reads, plus the clock.**"))
    assert IPHONE_READS in reads
    lines = IPHONE.splitlines()
    at = lines.index(IPHONE_BULLET)
    assert lines[at - 1].startswith("- **Choosing the ring.** Ring tab > Choose my ring lists rings by name")


def test_the_chooser_is_called_choose_my_ring_in_the_docs():
    assert "find my ring" not in IPHONE.lower()
    assert "find my ring" not in PRIVACY.lower()
    assert "find my ring" not in (ROOT / "ios" / "RingKit" / "README.md").read_text(encoding="utf-8").lower()
    for phrase in ("Ring tab > Choose my ring lists rings", "tap Choose my ring and choose it again",
                   "The first Choose my ring waits", "Choose my ring is then on the Ring tab"):
        assert phrase in IPHONE, phrase


def test_the_changelog_has_the_two_lines():
    assert CHANGELOG_ADDED in _unreleased("Added").splitlines()
    assert CHANGELOG_CHANGED in _unreleased("Changed").splitlines()
    # The only "Find my ring" left outside the dated records is the line that announces the new name.
    unreleased = CHANGELOG[CHANGELOG.index("## Unreleased"):]
    mentions = [line for line in unreleased.splitlines() if "find my ring" in line.lower()]
    dated = [line for line in mentions if line != CHANGELOG_CHANGED]
    assert CHANGELOG_CHANGED in mentions
    assert all(line.startswith("- iPhone app, step 2 (`docs/IPHONE.md`)") for line in dated), dated


def test_the_new_sentences_are_plain():
    for text in NEW_TEXTS:
        assert "\u2014" not in text, text
        assert "nothing is sent" not in text.lower(), text
        for word in ("accurate", "precise", "lost or stolen", "metres", "meters", "doctor", "medical", "diagnos"):
            assert word not in text.lower(), (word, text)
    # The meter part claims no blink: that needs its own yes and its own changes.
    for text in (IPHONE_BULLET, PRIVACY_SENTENCE, CHANGELOG_ADDED):
        assert "blink" not in text.lower() and "50 55 AA" not in text
    assert "RING_BLINK_TEST" not in IPHONE and "RING_BLINK_TEST" not in PRIVACY and "RING_BLINK_TEST" not in CHANGELOG
