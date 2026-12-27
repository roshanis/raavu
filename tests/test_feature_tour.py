"""Principle 8 (docs/ARCHITECTURE.md): what a change adds is shown once to new people and once to people who use Raavu.

A line under "### Added" in CHANGELOG.md, from 0.7.2 on, ends with the feature tour's entry for it:

    - **A small sparkle ...** ... <!-- tour: step-sparkle -->

or, when nobody using the app can see or use it, with the reason: `<!-- tour: none, a tool for developers -->`. What the tour
and "New in Raavu" show, and when, is FeatureTourTests' (Swift).
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RingDiary/RingDiary"
TOUR = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/FeatureTour.swift").read_text(encoding="utf-8")
CHANGELOG = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
FIRST = (0, 7, 2)
MARK = re.compile(r"<!-- tour: (none, \S.{9,}|(?!none\b)[a-z0-9-]+(?:, [a-z0-9-]+)*) -->$")


def _version(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split("."))


def _entries() -> dict[str, str | None]:
    """Each entry's id and the version that brought it."""
    found = {}
    for block in re.split(r"(?=Feature\(id: )", TOUR)[1:]:
        since = re.search(r'since: "([\d.]+)"\)', block)
        found[re.match(r'Feature\(id: "([^"]+)"', block).group(1)] = since.group(1) if since else None
    return found


def _added() -> list[tuple[str, str]]:
    """(heading, line) for each line under "### Added", in "Unreleased" and the releases from 0.7.2 on."""
    lines = []
    for section in re.split(r"^## ", CHANGELOG, flags=re.M)[1:]:
        heading = section.split("\n", 1)[0].split(" - ")[0].strip()
        if heading != "Unreleased" and _version(heading) < FIRST:
            continue
        for part in re.split(r"^### ", section, flags=re.M)[1:]:
            if part.startswith("Added\n"):
                lines += [(heading, line) for line in re.findall(r"^- .*(?:\n(?![-#\n]).*)*", part, re.M)]
    return lines


def test_every_added_line_names_its_entry_in_the_tour_or_says_why_there_is_none():
    entries, released = _entries(), [_version(v) for v in re.findall(r"^## (\d+\.\d+\.\d+) - ", CHANGELOG, re.M)]
    for heading, line in _added():
        mark = MARK.search(line)
        assert mark, f"no tour entry named at the end of: {line[:90]}"
        if mark.group(1).startswith("none, "):
            continue
        for name in mark.group(1).split(", "):
            since = entries.get(name)
            assert since, f"{name} is not in FeatureTour.swift, or has no `since`"
            if heading == "Unreleased":
                assert _version(since) > max(released), f"{name}: `since` is the version it will be released in"
            else:
                assert since == heading, name


def test_every_new_entry_has_its_line_in_the_changelog():
    named = {name for _, line in _added() if (mark := MARK.search(line)) for name in mark.group(1).split(", ")}
    for name, since in _entries().items():
        if since and _version(since) >= FIRST:
            assert name in named, name


def test_the_mark_is_strict():
    for good in ("a <!-- tour: step-sparkle -->", "a <!-- tour: a, b-2 -->", "a <!-- tour: none, a tool for developers -->"):
        assert MARK.search(good), good
    for bad in ("a", "a <!-- tour: none -->", "a <!-- tour: none, no -->", "a <!-- tour: -->", "a <!-- tour: x --> b"):
        assert not MARK.search(bad), bad


def test_new_people_get_the_tour_and_others_the_news_once():
    model = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")

    def func(head: str) -> str:
        start = model.index(head)
        return model[start:model.index("\n    }\n", start)]

    # The end of the tour notes everything as shown before the tabs appear, so the news doesn't follow it.
    finish = func("func finishSetup()")
    assert finish.index("noteFeaturesSeen()") < finish.index("setSetupStep(nil)")
    assert "FeatureTour.unseen(seen: defaults.stringArray(forKey: Key.seenFeatures))" in func("var newFeatures: [Feature]")
    assert "FeatureTour.noted(seen: defaults.stringArray(forKey: Key.seenFeatures))" in func("func noteFeaturesSeen()")
    # Nothing is written while Delete all my data runs, or in sample mode.
    assert "guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }" in func("func noteFeaturesSeen()")
    tabs = (APP / "TodayView.swift").read_text(encoding="utf-8")
    main = tabs[tabs.index("struct MainTabs: View {"):tabs.index("final class ScrubClock")]
    assert ".sheet(isPresented: $showingNews, onDismiss: { ring.noteFeaturesSeen() }) { FeatureNewsSheet(features: news) }" in main
    assert "showingNews = !news.isEmpty" in main


def test_the_list_stays_in_settings_and_nothing_marks_it_as_new():
    page = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    assert "NavigationLink(FeatureTour.title) { FeatureListPage() }" in page
    views = (APP / "FeatureTourViews.swift").read_text(encoding="utf-8")
    assert "ForEach(FeatureTour.pages)" in views and "showsPlace: true" in views
    for file in APP.glob("*.swift"):
        assert ".badge(" not in file.read_text(encoding="utf-8"), file.name
