"""Sending sleep and steps to Apple Health is documented as it is built: docs/PRIVACY.md has the Apple Health
section and the changed sentences, docs/ACCURACY.md no longer says the app never writes to Health, the write
usage text quoted in docs/IPHONE.md is the one in Info.plist, no document promises that times "land right",
and the app's texts (Info.plist, the About card) come from HealthWording."""
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
INFO = ROOT / "ios" / "RingDiary" / "Config" / "Info.plist"
WORDING = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "HealthWording.swift"


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def _swift_string(name: str) -> str:
    """The value of `public static let <name> = "..."` in HealthWording.swift (one literal, maybe on the next line)."""
    text = WORDING.read_text(encoding="utf-8")
    found = re.search(rf"public static let {name} =\s*\"((?:[^\"\\]|\\.)*)\"", text)
    assert found, name
    return found.group(1)


PRIVACY_SECTION = [
    "### Apple Health (off unless you switch it on)",
    "If you turn on Ring tab > Settings > Apple Health, Raavu writes the ring's nights (in bed and the light, deep, REM and "
    "awake stages) and the ring's steps per 15 minutes to the Health app on the same iPhone, for the last 30 days and "
    "from then on.",
    "Apple's own screen asks which of the two it may write.",
    "It writes nothing else: no heart rate, HRV, blood oxygen, skin temperature, calories or distance, and no name, "
    "ring name or ring address.",
    'Each entry names the device only as "Ring" by "Colmi", model "R09".',
    "The entries of a night also carry the phone's time zone name, such as Europe/London, as Apple recommends for "
    "sleep.",
    "Sending never reads from Health. It writes only while the app is open.",
    "**Show Apple Watch workouts** in the same place is a switch of its own, off until you turn it on.",
    "It shows the ones recorded on an Apple Watch, whichever app recorded them, and leaves out those from other devices, "
    "because Health can't be asked for a watch's workouts alone. It keeps no copy of any, so they are in no backup, "
    "export, report or widget, and no score uses them. It reads no other Health data. Turning the switch off stops the "
    "reading.",
    "Once in Health, the data is handled by Health under your own settings.",
    "Other apps you allow to read sleep or steps in Health can read it.",
    "If Health is set to sync with iCloud, Health copies it to your iCloud account; Apple says Health data is "
    "encrypted in iCloud and on the way (support.apple.com/en-us/108779).",
    "Apple also says summaries of data that apps save to Health can appear as suggestions in the Journal app.",
    "Turning the switch off stops new writes and keeps what is in Health.",
    '"Remove what Raavu sent to Health" deletes all of it and turns sending off, as long as Health still allows '
    "the app to write that kind of data.",
    "You can always delete it in the Health app yourself.",
    "Each phone has its own switch: the second person's phone sends nothing until they turn it on there and allow it.",
]

PRIVACY_SENTENCES = [
    "Your ring data stays in the Raavu app on your iPhone (and on your Mac, if you use the spare Mac sync), "
    "with two exceptions described below, both off unless you switch them on: the phone's backups if you choose a "
    "folder for them, and the copy of sleep and steps to Apple Health on the iPhone.",
    "Nothing of this leaves the app by itself: the app has no network code (a test checks this). It writes outside "
    "the app in only two cases, each off unless you turn it on: a backups folder you choose in Ring tab > Settings > "
    "Your "
    "backups, and Apple Health, below.",
    "Deleting the app deletes all of this from the phone, except what is in the backups folder you chose (the "
    "copies, any temporary copy a save left there, and the marker file) and perhaps the widget's keychain entry, as "
    "above; the ring and the Mac keep their own "
    "copies. What the app sent to Apple Health stays in Health until you remove it there, or with the app's Remove "
    "button before deleting the app.",
    "| A record of what was sent to Apple Health: for each entry its kind, day, start and end time, value and version "
    "| `Library/Application Support/Ring/health-export.db` in the app |",
    "so the ring's times can be placed in Health | the app's settings storage |",
    "or screenshots of the Health app.",
]


def test_privacy_has_the_apple_health_section_and_sentences():
    text = read("docs/PRIVACY.md")
    for sentence in PRIVACY_SECTION + PRIVACY_SENTENCES:
        assert sentence in text, sentence
    # The section sits in the iPhone part, before the phone's morning note, and each table row is listed once.
    assert text.index("### The iPhone app (Raavu)") < text.index(PRIVACY_SECTION[0]) < text.index(
        "### The morning note on the iPhone")
    assert text.count("Each time the app set the ring's clock") == 1
    assert text.count("health-export.db") == 1
    # The old sentences are gone.
    for old in ("Your ring data stays on your Mac, with two exceptions",
                "Nothing of this leaves the phone by itself"):
        assert old not in text, old


def test_accuracy_no_longer_says_the_app_never_writes_to_health():
    text = read("docs/ACCURACY.md")
    assert "does not read from or write to Health" not in text
    assert ("The app never reads steps from Health. If you turn on Ring tab > Settings > Apple Health > Send to Apple Health, "
            "it writes the ring's steps there, and Health decides which source it counts first (`docs/IPHONE.md`, Apple Health).") in text


def test_the_write_text_quoted_in_iphone_md_is_the_apps():
    info = plistlib.loads(INFO.read_bytes())
    write = info["NSHealthUpdateUsageDescription"]
    text = read("docs/IPHONE.md")
    bullet = next(line for line in text.splitlines() if line.startswith("- **Apple Health (off unless turned on).**"))
    assert f'The permission sheet says: "{write}"' in bullet
    # The app's own copies of both texts are the same as Info.plist's.
    assert _swift_string("updateUsage") == write
    assert _swift_string("shareUsage") == info["NSHealthShareUsageDescription"]
    workouts = next(line for line in text.splitlines()
                    if line.startswith("- **Workouts from an Apple Watch (off unless turned on).**"))
    assert f'The permission sheet says: "{info["NSHealthShareUsageDescription"]}"' in workouts
    # Raavu reads workouts there, so no document says that it can't read Health at all.
    for rel in ("README.md", "docs/IPHONE.md", "docs/PRIVACY.md", "docs/ACCURACY.md"):
        assert "can't read Health" not in read(rel), rel
    # The bullet sits in step 2, after the import from the Mac; the layout row no longer says Health is unused.
    assert text.index("- **History from the Mac.**") < text.index(bullet) < text.index("- **Without a ring**")
    assert "does not use Health yet" not in text
    assert ("`RingDiary/RingDiary.entitlements` holds only the HealthKit entitlement, which a free Apple ID may use."
            in text)


def test_no_document_promises_that_times_land_right():
    for rel in ("CHANGELOG.md", "docs/IPHONE.md"):
        text = read(rel).lower()
        assert "land right" not in text, rel
        assert "right moments" not in text, rel


def test_the_changelog_has_one_apple_health_entry():
    text = read("CHANGELOG.md")
    # The entry was released in 0.2.0, so it is read from that release's part.
    unreleased = text[text.index("## 0.2.0 - "):]
    unreleased = unreleased[:unreleased.index("\n## ", 1)] if "\n## " in unreleased[1:] else unreleased
    entries = [line for line in unreleased.splitlines() if "Apple Health" in line and line.startswith("- ")]
    assert len(entries) == 1
    assert entries[0].startswith("- iPhone app: send sleep and steps to Apple Health. Ring tab > Apple Health, off "
                                 "until you turn it on, per phone.")
    assert "first part of the Apple Health export" not in text


def test_the_about_card_says_it_writes_to_health_only_when_turned_on():
    screen = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    # The About card's words live in RingDiaryCore (SettingsLayout.about) since 0.6.0.
    layout = (APP.parents[1] / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "SettingsLayout.swift").read_text(
        encoding="utf-8")
    assert "\\(PhoneBackupWording.aboutInternet) \\(HealthWording.aboutSentence)\"," in layout
    assert "ForEach(SettingsLayout.about" in screen
    assert _swift_string("aboutSentence") == (
        "If you turn on Apple Health, Raavu also writes sleep and steps to the Health app on this iPhone. If you turn on "
        "Apple Watch workouts, it reads workouts and their heart rate from there.")
    # The card comes before the Mac's section.
    assert screen.index("HealthSection()") < screen.index('Text("Your Mac")')


def test_the_health_texts_hold_no_dash_or_banned_word():
    # One letter of some words in brackets, so this file does not hold the words it keeps out.
    banned = re.compile(r"(?i)docto[r]|diagn[o]sis|medica[l]|accura[c]y|\u2014")
    for path in (WORDING, APP / "HealthSection.swift", APP / "HealthExport.swift", APP / "HealthExportRunner.swift",
                 APP / "HealthKitWriter.swift", APP / "HealthKitWorkouts.swift", WORDING.with_name("WatchWorkout.swift")):
        for literal in re.findall(r"\"((?:[^\"\\]|\\.)*)\"", path.read_text(encoding="utf-8")):
            assert not banned.search(literal), f"{path.name}: {literal}"
    # The new paragraphs of the documents too.
    iphone = [line for line in read("docs/IPHONE.md").splitlines()
              if line.startswith(("- **Apple Health (off unless turned on).**",
                                  "- **Workouts from an Apple Watch (off unless turned on).**"))]
    assert len(iphone) == 2
    for text in PRIVACY_SECTION + PRIVACY_SENTENCES + iphone:
        assert not banned.search(text), text
