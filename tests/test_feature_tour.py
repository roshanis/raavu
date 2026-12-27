"""Principle 8 (docs/ARCHITECTURE.md): what a change adds is shown once to new people and once to people who use Raavu.

A line under "### Added" in CHANGELOG.md, from 0.7.2 on, ends with the feature tour's entry for it:

    - **A small sparkle ...** ... <!-- tour: step-sparkle -->

or, when nobody using the app can see or use it, with the reason: `<!-- tour: none, a tool for developers -->`. What the tour
and "New in Raavu" show, and when, is FeatureTourTests' (Swift).

It reads the changelog only. A feature that has no line there, or stands under "Changed", is for the review to find.
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RingDiary/RingDiary"
TOUR = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/FeatureTour.swift").read_text(encoding="utf-8")
CHANGELOG = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
FIRST = (0, 7, 2)
NUMBER = re.compile(r"\s*\d+[.)]\s")
MARK = re.compile(r"<!-- tour: (none, \S+ \S.*|(?!none\b)[a-z0-9-]+(?:, [a-z0-9-]+)*) -->$")


def _version(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split("."))


def _entries() -> dict[str, str | None]:
    """Each entry's id and the version that brought it."""
    found = {}
    for block in re.split(r"(?=Feature\(id: )", TOUR)[1:]:
        since = re.search(r'since: "([\d.]+)"\s*\)', block)
        found[re.match(r'Feature\(id: "([^"]+)"', block).group(1)] = since.group(1) if since else None
    return found


def _items(text: str) -> list[str]:
    """The list's items. `-`, `*`, `+` and `1.` all begin one, however far they are indented, and so does a paragraph.
    `2.` begins one only after a numbered one: elsewhere it can be the wrapped line of a sentence."""
    items, open_item = [], False
    for line in text.splitlines():
        if not line.strip():
            open_item = False
        elif open_item and not re.match(r"\s*([-*+]|1[.)])\s", line) and not (NUMBER.match(line) and NUMBER.match(items[-1])):
            items[-1] += "\n" + line
        else:
            items.append(line)
            open_item = True
    return items


def _added(changelog: str) -> list[tuple[str, str]]:
    """(heading, item) for each item under "### Added", in "Unreleased" and the releases from 0.7.2 on."""
    items = []
    for section in re.split(r"^## ", changelog, flags=re.M)[1:]:
        heading = section.split("\n", 1)[0].split(" - ")[0].strip()
        if heading != "Unreleased" and _version(heading) < FIRST:
            continue
        for part in re.split(r"^### ", section, flags=re.M)[1:]:
            title, _, text = part.partition("\n")
            if title.strip() == "Added":
                items += [(heading, item) for item in _items(text)]
    return items


def _problems(changelog: str, entries: dict[str, str | None]) -> list[str]:
    released = [_version(v) for v in re.findall(r"^## (\d+\.\d+\.\d+) - ", changelog, re.M)]
    problems, named = [], set()
    for heading, item in _added(changelog):
        mark = MARK.search(item)
        if not mark:
            problems.append(f"no tour entry named at the end of: {item[:90]}")
            continue
        if mark.group(1).startswith("none, "):
            continue
        for name in mark.group(1).split(", "):
            since = entries.get(name)
            if name in named:
                problems.append(f"{name} is named by two lines: a new feature has an entry of its own")
            elif not since:
                problems.append(f"{name} is not in FeatureTour.swift, or has no `since`")
            elif heading == "Unreleased" and _version(since) <= max(released):
                problems.append(f"{name}: `since` is the version it will be released in")
            elif heading != "Unreleased" and since != heading:
                problems.append(f"{name}: `since` is {since}, its line is under {heading}")
            named.add(name)
    problems += [f"{name} has no line under Added" for name, since in entries.items()
                 if since and _version(since) >= FIRST and name not in named]
    return problems


def test_every_added_line_names_its_entry_in_the_tour_or_says_why_there_is_none():
    assert _added(CHANGELOG) and _problems(CHANGELOG, _entries()) == []


def test_what_the_check_finds():
    """Each of these passed or failed wrongly at some time in the review of PR 259."""
    def log(added: str, rest: str = "") -> str:
        return f"# Changelog\n\n## Unreleased\n\n### Added\n\n{added}\n\n{rest}## 0.7.1 - 2026-12-26\n\n### Added\n\n- Old.\n"

    entries = {"old": None, "history": "0.7.2"}
    good = "- A new history filter. <!-- tour: history -->"
    for fine in (good, good.replace("- ", "* ", 1), "- A new filter,\n  on two lines. <!-- tour: history -->",
                 "- A filter for COLMI Ring\n  2. It has two lines. <!-- tour: history -->",
                 good + "\n- A check. <!-- tour: none, CI only -->"):
        assert _problems(log(fine), entries) == [], fine
    assert _problems(log(good, "### Fixed\n\n- A fix needs nothing.\n\n"), entries) == []
    # Two lines, the first without a mark: the second one's reason doesn't cover it.
    for first in ("- One more filter.\n- ", "  - One more filter.\n  - ", "- One more filter.\n  - ", "1. One more filter.\n2. "):
        assert len(_problems(log(f"{good}\n\n{first}A check. <!-- tour: none, CI only -->"), entries)) == 1, first
    for bad in ("- One more filter.", "* One more filter.", "+ One more filter.", "One more filter.", "  - One more filter.",
                "- One more filter. <!-- tour: history -->", "- One more filter. <!-- tour: old -->", "- One more filter. <!-- tour: typo -->"):
        assert len(_problems(log(good + "\n\n" + bad), entries)) == 1, bad
    assert _problems(log("- Nothing. <!-- tour: none, CI only -->"), entries) == ["history has no line under Added"]
    assert _problems(log(good), {"history": "0.7.1"}) == ["history: `since` is the version it will be released in"]


def test_the_mark_is_strict():
    for ok in ("a <!-- tour: step-sparkle -->", "a <!-- tour: a, b-2 -->", "a <!-- tour: none, CI only -->"):
        assert MARK.search(ok), ok
    for bad in ("a", "a <!-- tour: none -->", "a <!-- tour: none, no -->", "a <!-- tour: -->", "a <!-- tour: x --> b"):
        assert not MARK.search(bad), bad


def test_new_people_get_the_tour_and_others_the_news_once():
    model = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")

    def func(head: str) -> str:
        start = model.index(head)
        return model[start:model.index("\n    }\n", start)]

    # The end of the tour notes everything as shown before the tabs appear, so the news doesn't follow it. A setup without
    # the tour (someone who has had it) notes nothing: an update's news may still wait.
    finish = func("func finishSetup()")
    assert finish.index("if setupStep == .tour { noteFeaturesSeen() }") < finish.index("setSetupStep(nil)")
    assert "FeatureTour.unseen(seen: defaults.stringArray(forKey: Key.seenFeatures))" in func("var newFeatures: [Feature]")
    assert "FeatureTour.noted(seen: defaults.stringArray(forKey: Key.seenFeatures))" in func("func noteFeaturesSeen()")
    # Nothing is written while Delete all my data runs, or in sample mode.
    assert "guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }" in func("func noteFeaturesSeen()")
    tabs = (APP / "TodayView.swift").read_text(encoding="utf-8")
    main = tabs[tabs.index("struct MainTabs: View {"):tabs.index("final class ScrubClock")]
    # Noted once it can be read, so an app that ends while the page is open doesn't show it again.
    assert ".sheet(isPresented: $showingNews) { FeatureNewsSheet(features: news) { ring.noteFeaturesSeen() } }" in main
    sheet = (APP / "FeatureTourViews.swift").read_text(encoding="utf-8")
    assert ".onChange(of: scenePhase == .active && !appCovered, initial: true)" in sheet and "if canBeRead { shown() }" in sheet
    assert "showingNews = !news.isEmpty" in main
    # The day's one shower of sparkles waits until that page is closed.
    assert "inFront: tab == .today && !showingNews)" in main


def test_the_list_stays_in_settings_and_nothing_marks_it_as_new():
    page = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    assert "NavigationLink(FeatureTour.title) { FeatureListPage() }" in page
    views = (APP / "FeatureTourViews.swift").read_text(encoding="utf-8")
    assert "ForEach(FeatureTour.pages)" in views and "showsPlace: true" in views
    assert ".badge(" not in views and "UNUserNotificationCenter" not in views
