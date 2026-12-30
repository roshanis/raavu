"""Plain or Ambient look (cleaner look, part 4): a faint backdrop behind the scores on Today. The rules are
RingDiaryCore's (AmbientLookTests); this file checks the screen: decoration only, never while the page is
covered, one slot for the day's sentence, and the docs."""
import re

from test_app_colours import contrast
from test_folded_cards import APP, CORE, HERE, _body, _code

CARDS = _code(APP / "DashboardCards.swift")
HERO = _body(CARDS, "struct ScoreHero")
BACKDROP = _code(APP / "AmbientBackdrop.swift")


def test_the_backdrop_is_decoration_only():
    for line in [".allowsHitTesting(false)", ".accessibilityHidden(true)", "if contrast != .increased {"]:
        assert line in BACKDROP, line
    for word in ["withAnimation", ".animation(", "TimelineView", "Text("]:
        assert word not in BACKDROP, word
    # A tint and nothing else: the sun, its line and the ring around it on a best day are gone (issue 290).
    assert BACKDROP.count("LinearGradient(") == 1
    for shape in ["Circle(", "Rectangle(", "Capsule(", "Path", "Canvas"]:
        assert shape not in BACKDROP, shape
    # Behind the text: inside the card's own background, between its fill and its content, clipped to the
    # card, and only when the Core rule gives a mood. Never an overlay over the labels.
    body = _body(HERO, "var body: some View")
    back = _body(body, ".background ")
    assert "Surface.card" in back and "if let mood { AmbientBackdrop(mood: mood) }" in back
    assert ".clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))" in back
    assert HERO.count("AmbientBackdrop(") == 1 and ".overlay {" not in body
    # The hero keeps the card style's padding and hairline.
    style = _code(APP / "DesignSystem.swift")
    for line in [".padding(Space.xl)", ".strokeBorder(Surface.hairline, lineWidth: 0.5)"]:
        assert line in style and line in body, line
    assert HERO.count("AmbientLook.mood(") == 1


def test_no_tint_or_best_line_while_the_page_is_covered():
    mood = _body(HERO, "private var mood: AmbientLook.Mood?")
    best = _body(HERO, "private var isBest: Bool")
    for body in (mood, best):
        assert "guard !redactionReasons.contains(.placeholder)" in body
    # The tint reads the standing next to the person's usual, never the score.
    assert "usual(for: $0) }?.standing" in mood and "score" not in mood.replace("scores.first", "")
    assert "usualWindowLoaded" in best and "!lead.inProgress" in best


def test_the_day_sentence_keeps_one_slot_and_plain_is_one_choice_away():
    assert HERO.count("if let line = dayLine {") == 1 and "if let line = overnightLine {" not in HERO
    line = _body(HERO, "private var dayLine: String?")
    assert "mood == .evening" in line and "return overnightLine" in line
    ring = _code(APP / "SettingsPage.swift")
    assert "Picker(AmbientLook.pickerTitle, selection: $lookRaw)" in ring
    assert "ForEach(AmbientLook.Look.allCases" in ring
    today = _code(APP / "TodayView.swift")
    # The clock is read again every minute, so 17:59 becomes 18:00 with the page open; a past day has none.
    cards = _body(today, "func dayCards(")
    clock = _body(cards, "TimelineView(.everyMinute) {")
    assert "ScoreHero(heading: TodayMoment.heroFolds(moment) ? TodayMoment.morningTitle : screenTitle," in clock
    assert "minuteOfDay: isToday ? DashboardDates.nowMinute(DashboardDates.fixedNow ?? context.date) : nil" in clock
    assert "nowMinute(DashboardDates.fixedNow ?? Date()) : nil" not in cards


def test_large_text_shows_the_personal_best_sentence_too():
    column = _body(HERO, "private func column(_ s: HeroScore)")
    lead = _body(HERO, "private func leadColumn(_ s: HeroScore)")
    for body in (column, lead):
        assert "isBest ? AmbientLook.bestLine : nil].compactMap { $0 }" in body
    assert "isLead && isBest ? AmbientLook.bestLine : nil" in column
    core = _code(CORE / "AmbientLook.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession", "SwiftUI"]:
        assert word not in core, word


def test_docs():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        text = (HERE / name).read_text()
        assert "Ambient" in text and "Plain" in text, name


def _over(top, alpha, bottom):
    """`top` at `alpha` over `bottom`, as sRGB hex (plain alpha compositing, as the screen does)."""
    mix = [round(alpha * int(top[i:i + 2], 16) + (1 - alpha) * int(bottom[i:i + 2], 16)) for i in (0, 2, 4)]
    return "".join(f"{v:02X}" for v in mix)


def test_V3_grey_text_keeps_its_contrast_over_the_backdrop_in_both_modes():
    # The strongest the backdrop can be anywhere: the gradient's top. No opacity is written anywhere else in the file.
    strongest = float(re.search(r"static let gradientTop = ([\d.]+)", BACKDROP).group(1))
    others = [float(v) for v in re.findall(r"\.opacity\(([\d.]+)\)", BACKDROP)]
    assert others and max(others) <= strongest, others
    assert set(re.findall(r"\.opacity\((Self\.\w+)\)", BACKDROP)) == {"Self.gradientTop"}
    palette = (HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
    card = re.search(r"static let card = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    grey = re.search(r"static let secondary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    tints = re.findall(r"case \.(\w+): return Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", BACKDROP)
    assert [t[0] for t in tints] == ["warm", "calm", "soft", "evening"]
    for name, light, dark in tints:
        for mode, tint in enumerate((light, dark)):
            for step in range(101):
                alpha = strongest * step / 100
                ratio = contrast(grey[mode], _over(tint, alpha, card[mode]))
                assert ratio >= 4.5, (name, "dark" if mode else "light", step, round(ratio, 2))
