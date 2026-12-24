"""The iPhone app's colours (docs/APP-DESIGN.md 2.1 and 8): the dark green surfaces, text contrast on
the card and on the track, the contrast table in the design doc, the prominent button and the launch screen.

Contrast is WCAG 2.1 (relative luminance of sRGB colours)."""
import json
import plistlib
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"
# The tokens live in Shared/Palette.swift (compiled into the app and its home screen widget); the rest of the
# design system in DesignSystem.swift.
DESIGN = ((HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
          + (APP / "DesignSystem.swift").read_text())
DOC = (HERE / "docs" / "APP-DESIGN.md").read_text()
FLAT = " ".join(DOC.split())    # the doc on one line, so a sentence is found however it is wrapped

TOKEN = re.compile(r"static let (\w+) += Color\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})"
                   r"(?:, lightAlpha: [\d.]+, darkAlpha: [\d.]+)?\)(?!\.)")   # not Color(...).opacity(...)


def tokens(swift):
    """{"Surface.card": ("FFFFFF", "12261C"), ...} for every Color(light:dark:) inside an enum."""
    found, group = {}, None
    for line in swift.splitlines():
        start = re.match(r"enum (\w+) \{", line)
        if start:
            group = start.group(1)
        elif line.startswith("}"):
            group = None
        for m in TOKEN.finditer(line):
            if group:
                found[f"{group}.{m.group(1)}"] = (m.group(2).upper(), m.group(3).upper())
    return found


T = tokens(DESIGN)
LIGHT, DARK = 0, 1


def channel(v):
    v /= 255
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def luminance(rgb):
    r, g, b = (int(rgb[i:i + 2], 16) for i in (0, 2, 4))
    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)


def contrast(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def inks():
    """Every text colour: the metric and status inks, and the two greys."""
    names = [n for n in T if n.endswith("Ink") and n.split(".")[0] in ("Metric", "Status")]
    return sorted(names) + [n for n in T if n.startswith("Ink.") and n != "Ink.onProminent"]


def marks():
    """Every colour that draws data: metrics, sleep stages and states."""
    return [n for n in T if n.split(".")[0] in ("Metric", "Stage", "Status") and not n.endswith("Ink")]


def test_the_parser_finds_the_tokens():
    for name in ("Surface.page", "Surface.card", "Surface.hairline", "Surface.track", "Surface.prominent",
                 "Ink.primary", "Ink.secondary", "Ink.onProminent", "Metric.readinessInk", "Status.fairInk",
                 "Stage.deep", "Metric.battery"):
        assert name in T, name
    # Every colour written with light and dark hex values is one the parser read.
    assert len(re.findall(r"\blight:\s*0x", DESIGN)) == len(T) == 36
    assert sorted(inks()[-2:]) == ["Ink.primary", "Ink.secondary"]
    assert len(inks()) == 13   # 9 metric inks, 2 status inks, 2 greys
    assert len(marks()) == 16  # 9 metrics, 4 stages, 3 states


def test_the_design_docs_token_list_is_the_codes():
    block = DOC.split("### 2.1 Colour", 1)[1].split("```swift", 1)[1].split("```", 1)[0]
    listed = tokens(block)
    assert len(listed) == 34   # all but the prominent button's two, which section 7 describes
    for name, value in listed.items():
        assert T[name] == value, name


def test_every_text_colour_passes_on_the_card_in_both_modes():
    # The design system's own claim, in the colour rules at the top of Shared/Palette.swift.
    assert "it passes WCAG AA there, 5.1:1 or more" in DESIGN
    for mode in (LIGHT, DARK):
        card = T["Surface.card"][mode]
        for name in inks():
            assert contrast(T[name][mode], card) >= 5.1, (name, mode, round(contrast(T[name][mode], card), 2))


def test_the_design_docs_contrast_table_is_what_the_code_gives():
    # "| readinessInk | 5.16 | 7.42 | | temperatureInk | 5.82 | 5.97 |": ink, light, dark, twice per row.
    cells = re.findall(r"\| ((?:Ink\.)?\w+Ink|Ink\.secondary) \| (\d+\.\d\d) \| (\d+\.\d\d) \|", DOC)
    table = {name: (float(light), float(dark)) for name, light, dark in cells}
    expected = [n.split(".", 1)[1] for n in inks() if n not in ("Ink.primary", "Ink.secondary")] + ["Ink.secondary"]
    assert sorted(table) == sorted(expected)
    by_short_name = {n.split(".", 1)[1]: n for n in inks()}
    by_short_name["Ink.secondary"] = "Ink.secondary"
    for name, said in table.items():
        for mode in (LIGHT, DARK):
            got = contrast(T[by_short_name[name]][mode], T["Surface.card"][mode])
            assert abs(got - said[mode]) < 0.0051, (name, mode, said[mode], round(got, 3))
    # The cards the table says it measured on.
    assert (f"light = white `#{T['Surface.card'][LIGHT]}`, dark = `#{T['Surface.card'][DARK]}`") in FLAT


def test_dark_mode_surfaces_are_dark_green():
    for name in ("Surface.page", "Surface.card", "Surface.hairline", "Surface.track", "Surface.prominent"):
        r, g, b = (int(T[name][DARK][i:i + 2], 16) for i in (0, 2, 4))
        assert g > r and g > b, name            # green leads
        assert luminance(T[name][DARK]) < 0.05, name   # and it is dark
    page, card = T["Surface.page"][DARK], T["Surface.card"][DARK]
    assert luminance(page) < luminance(card)    # cards are raised from the page
    for name in ("Surface.hairline", "Surface.track", "Surface.prominent"):
        # Lines, empty tracks and the button stand a visible step above the card.
        assert contrast(T[name][DARK], card) >= 1.15, name
    # Light mode keeps its warm page and white card.
    assert (T["Surface.page"][LIGHT], T["Surface.card"][LIGHT]) == ("F4F3EF", "FFFFFF")


def test_section_8_of_the_design_doc_is_what_the_code_gives():
    rows = re.findall(r"\| `(Surface\.\w+)` \| `#(\w{6})` \| `#(\w{6})` \|", DOC)
    assert [r[0] for r in rows] == ["Surface.page", "Surface.card", "Surface.hairline", "Surface.track",
                                    "Surface.prominent"]
    for name, before, now in rows:
        assert now == T[name][DARK] and before != now, name
    button = re.search(r"from `#17181A`\s+to a deep green, `#(\w{6})`", DOC)
    assert button and button.group(1) == T["Surface.prominent"][LIGHT]
    # "every text colour is 5.2:1 or more ... and every mark colour (...) is 3.2:1 or more", on the dark card.
    assert "every text colour is 5.2:1 or more" in FLAT
    assert "every mark colour (metric, stage and status, at full strength) is 3.2:1 or more" in FLAT
    card = T["Surface.card"][DARK]
    for name in inks():
        assert contrast(T[name][DARK], card) >= 5.2, (name, round(contrast(T[name][DARK], card), 2))
    for name in marks():
        assert contrast(T[name][DARK], card) >= 3.2, (name, round(contrast(T[name][DARK], card), 2))
    # "Readiness and "good" are green too: they are 7.42:1 on the card."
    for name in ("Metric.readiness", "Status.good"):
        assert abs(contrast(T[name][DARK], card) - 7.42) < 0.0051, name


def test_the_greys_pass_on_the_track_in_dark_mode():
    # Text also sits on Surface.track: the calibrating pill, an explainer's "Yours" box and the setup step
    # numbers, always in one of the two greys.
    assert "In dark mode the track is lighter than the card, and they are 5.2:1 or more on it." in FLAT
    track, card = T["Surface.track"][DARK], T["Surface.card"][DARK]
    assert luminance(track) > luminance(card)
    for name in ("Ink.primary", "Ink.secondary"):
        assert contrast(T[name][DARK], track) >= 5.2, (name, round(contrast(T[name][DARK], track), 2))


def test_the_greys_pass_on_the_track_in_light_mode():
    # The "Yours" heading, the calibrating pill and the setup step numbers on the light track: Ink.secondary was
    # 4.34:1 there until the grey was darkened; now both greys pass AA for small text.
    track = T["Surface.track"][LIGHT]
    for name in ("Ink.primary", "Ink.secondary"):
        assert contrast(T[name][LIGHT], track) >= 4.5, (name, round(contrast(T[name][LIGHT], track), 2))


def test_the_prominent_buttons_label_is_as_readable_as_the_comment_says():
    said = re.search(r"A prominent button's label on `Surface\.prominent`: white, or near-white in dark mode "
                     r"\((\d+\.\d):1 or more\)", DESIGN)
    assert said, "the comment on Ink.onProminent changed: update this test with it"
    floor = float(said.group(1))
    ratios = [contrast(T["Ink.onProminent"][m], T["Surface.prominent"][m]) for m in (LIGHT, DARK)]
    assert min(ratios) >= floor
    assert min(ratios) < floor + 0.1    # the comment names the real floor, not a far lower one
    # The button is green in both modes, and never the brightest thing on a dark page.
    for mode in (LIGHT, DARK):
        r, g, b = (int(T["Surface.prominent"][mode][i:i + 2], 16) for i in (0, 2, 4))
        assert g > r and g > b
    assert luminance(T["Surface.prominent"][DARK]) < luminance(T["Ink.secondary"][DARK])


def test_the_launch_screen_has_the_pages_colour():
    info = plistlib.loads((HERE / "ios" / "RingDiary" / "Config" / "Info.plist").read_bytes())
    assert info["UILaunchScreen"] == {"UIColorName": "LaunchBackground"}
    colours = json.loads((APP / "Assets.xcassets" / "LaunchBackground.colorset" / "Contents.json").read_text())["colors"]

    def rgb(entry):
        c = entry["color"]["components"]
        assert entry["color"]["color-space"] == "srgb" and float(c["alpha"]) == 1
        return "".join(c[k][2:].upper() for k in ("red", "green", "blue"))

    plain = [c for c in colours if "appearances" not in c]
    dark = [c for c in colours if c.get("appearances") == [{"appearance": "luminosity", "value": "dark"}]]
    assert len(plain) == 1 and len(dark) == 1 and len(colours) == 2
    assert rgb(plain[0]) == T["Surface.page"][LIGHT]
    assert rgb(dark[0]) == T["Surface.page"][DARK]
