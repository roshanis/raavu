"""docs/BUILD-FAQ.md is linked from the README and does not drift from the files it describes."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FAQ = ROOT / "docs" / "BUILD-FAQ.md"


def test_the_faq_is_linked_from_the_readme():
    assert "(docs/BUILD-FAQ.md)" in (ROOT / "README.md").read_text(encoding="utf-8")


def test_every_file_the_faq_names_exists():
    text = FAQ.read_text(encoding="utf-8")
    names = set(re.findall(r"`((?:docs/)?[A-Z][A-Z-]+\.md)`", text)) | set(re.findall(r"\]\(([A-Z-]+\.md)\)", text))
    assert len(names) >= 4, names
    for name in names:
        assert (ROOT / name).exists() or (ROOT / "docs" / name).exists(), name


def test_every_question_has_an_answer_and_nothing_is_left_to_fill_in():
    text = FAQ.read_text(encoding="utf-8")
    assert "to fill in" not in text and "TODO" not in text and "@" not in text
    lines = text.splitlines()
    questions = [i for i, line in enumerate(lines) if re.match(r"^\*\*.+\?\*\*", line)]
    assert len(questions) >= 30
    for i in questions:
        after = lines[i][lines[i].index("?**") + 3:].strip()
        if not after:
            rest = [l for l in lines[i + 1:i + 4] if l.strip()]
            assert rest and not rest[0].startswith(("**", "#")), lines[i]


def test_the_faq_agrees_with_the_rule_files():
    text = FAQ.read_text(encoding="utf-8")
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    # The FAQ says the app has no network code; PRIVACY.md is where that is promised and tested.
    assert "no network code" in text and "no network code" in privacy
    # The agents it names are the ones the rules name.
    for agent in ("Antigravity", "Codex", "Claude"):
        assert agent in text and agent in agents
    # Wellness wording: the only use of "diagnose" is to say the app does not.
    lowered = text.lower()
    assert lowered.count("diagnos") == lowered.count("doesn't diagnose")
    for word in ("clinical", "abnormal", "disease"):
        assert word not in lowered, word


def test_the_faq_does_not_say_everything_is_in_one_file():
    text = FAQ.read_text(encoding="utf-8")
    assert "Everything is one SQLite file" not in text
    storage = next(line for line in text.splitlines() if line.startswith("**How much space does the data take?**"))
    assert "made-up sample data" in storage
    # The files kept outside the ring database are named, and they are the ones the app really writes.
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    for words, stored in [("daily tags", "day-tags.json"), ("morning check-ins", "morning-checkins.json"),
                          ("experiments", "experiments.json"), ("Apple Health", "health-export.db")]:
        assert words in storage, words
        assert stored in privacy, stored


def test_privacy_names_every_file_the_app_keeps_beside_the_ring_history():
    names = set()
    for folder in ("ios/RingDiaryCore/Sources", "ios/RingKit/Sources", "ios/RingDiary"):
        for path in (ROOT / folder).rglob("*.swift"):
            names |= set(re.findall(r'\b(?:static|private) let \w*[nN]ame = "([\w-]+\.json)"', path.read_text(encoding="utf-8")))
    assert {"score-revisions.json", "morning-checkins.json", "day-tags.json", "sleep-times.json"} <= names
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert [name for name in sorted(names) if name not in privacy] == []


def test_the_faq_tells_the_phones_own_backup_from_the_apps_backups_folder():
    text = FAQ.read_text(encoding="utf-8")
    where = next(line for line in text.splitlines() if line.startswith("**Where does my data go?**"))
    assert "a backups folder you choose" in where
    assert "iPhone's own backup" in where and "a setting of the phone, not of the app" in where
    assert "does not change it" in where


def test_the_faq_does_not_promise_more_tests_than_there_are():
    text = FAQ.read_text(encoding="utf-8")
    checked = next(line for line in text.splitlines() if line.startswith("**How are promises checked?**"))
    assert "Each one has a test" not in text
    assert "random" in checked and "fixed examples" in checked
    promises = (ROOT / "docs" / "PROMISES.md").read_text(encoding="utf-8")
    if "Waiting for their tests" in promises:
        assert "still waiting for their tests" in checked and "`docs/PROMISES.md`" in checked


def test_the_faq_does_not_say_every_command_is_16_bytes():
    text = FAQ.read_text(encoding="utf-8")
    assert "16-byte" not in text and "two Bluetooth message formats" in text
