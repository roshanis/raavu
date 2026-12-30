# Raavu iPhone app: design spec

> **This is the plan of November 2026 for the first dashboard, kept as history.** The app has changed a lot since, and
> names such as `DashboardStyle.swift` or `BatteryTile` in it are no longer in the code. For the app as it is, read
> [IPHONE.md](IPHONE.md) and the first page of [ARCHITECTURE.md](ARCHITECTURE.md).

Status then: ready to build, on branch `app-dashboard` at `acb1457`. It is one spec for one engineering pass.
Scope: the iPhone app in `ios/RingDiary/RingDiary/`, small wording changes in `ios/RingDiaryCore`, and matching
colour and line tokens in `dashboard_template.html`.

Out of scope (do not change): Bluetooth, sync, RingKit storage and any write path; every number and score
(this is a presentation pass, so `RingScores`, `Insights.swift`, `scores.py` and the golden files stay as they are);
network code. Wellness wording only. Keep the honest words "estimate" and "calibrating". No brand or model
names, and no copied competitor screens.

---

## 0. The idea in one paragraph

The owner picked **07 Through the day**. It works for six reasons, and this spec turns them into the rules for every
screen:

1. **One module, repeated.** Each module has a title on the left, the latest value on the right in the metric's colour on the same
   baseline (at large text sizes the value moves onto its own line under the title), a full-width chart under them, and one plain grey sentence at the bottom. People learn the pattern once and then just read.
2. **Colour only marks data.** Each module uses one hue, for its line and for the one number that sums it up. Everything else is
   greyscale.
3. **Light ink.** Thin lines with no fills and no dots in a wide, airy plot.
4. **Nothing nested.** Modules sit straight on the card, with no tiles or boxes inside it.
5. **Quiet type.** Hierarchy comes from weight and grey, not size.
6. **Dark mode is picked by hand**, so the lines glow without looking neon.

Everything below applies those six rules everywhere: Today, Last night, Vitals, Activity, Trends, Battery,
Settings, Your Mac and Setup. The rules also fix what 07 itself still gets wrong: jagged smoothing, misaligned
plots, and coloured text that fails contrast in light mode.

---

## 1. Decisions where the critiques disagreed

| Topic | Options proposed | Decision | Why |
|---|---|---|---|
| Coloured text (latest values, band words) | (a) darker "ink" variant of each metric colour; (b) all text in primary/secondary, with a coloured dot next to it | **(a) ink variants** for the one summary number per module; **status words never in colour** | The coloured "latest 37" is part of what the owner liked in 07. Ink variants keep the look and pass AA (table 2.1). Status colour would add a second colour meaning, so a band word is plain text and only gets a small symbol when it is *not* good. |
| Line smoothing | monotone; monotone plus faint raw dots; hourly median plus a min–max band | **Monotone, no dots, broken at gaps** | Monotone never overshoots a real reading, which fixes the "seismograph" look. Raw dots and median bands add ink and a new derived layer, which goes against rule 3. |
| Vertical gridlines | keep the dashed 6-hour lines (07); remove all x gridlines (as on the Mac) | **Keep them on intraday and overnight charts, remove them on day-category charts** | The 6-hour lines are what let you read across the 07 stack. On Trends they fall between days (a bug), so they go. |
| Card title size | `.title3` semibold; keep `.headline` ("nothing over 17pt") | **`.title3` semibold (20pt) for card titles only** | With more modules per card, 15pt module titles under 17pt card titles do not separate. Numbers and module text inside cards stay at 17pt or below, so rule 5 still holds inside the module. |
| Today header | title menu in the nav bar; a principal-toolbar Menu with an inline title; keep the DayPickerBar card | **Large title + `.toolbarTitleMenu` day list + one subtitle line in content; DayPickerBar removed** | Native, with no extra chrome. The first score moves up by about 150pt. Swipe and VoiceOver adjust still move between days. A fallback is given in 3.11 in case the menu chevron does not show with a large title on iOS 18. |
| This phone / Your Mac switch | toolbar icon menu; a row in Settings that pushes the Mac view | **None (removed after 0.5.0 at the owner's ask)** | Today shows the phone's own data whenever it has any; the Mac's summary shows only when the phone has none. |
| Page length (about 10 screens) | one scroll; 3 tabs | **3 tabs: Today · Trends · Ring** | Trends and Battery are different jobs from "how am I today?". Both are already independent of the selected day (`index.trends`, `index.battery`), so the split is clean. The gear sheet goes away because Ring is where settings live. |
| Score cards with 5–6 contributor bars, mostly at 100 | show all, weakest first; show 2 weakest plus a disclosure | **2 weakest + "All contributors" disclosure (collapsed)**; a Readiness contributor that the advice line names (HRV below, or resting heart rate above, its normal range) is always one of the shown rows, first | Eleven full bars make a wall. The two weakest are the information, and so is a contributor the advice line names. |
| Today hero background | MeshGradient tinted by the band; plain card | **Plain card** | A tinted surface breaks rule 2. The premium feel comes from air, type and the rings. |
| Score ring stroke | AngularGradient; flat | **Flat** | A trimmed angular gradient shows a seam at 100 and with round caps. Flat matches 07's flat lines. |
| Trends "Scores" chart | tighten the domain; 3 small multiples (bars); 3 small multiples (lines) | **3 small-multiple line rows in the 07 module pattern** | The lines no longer overlap, each row gets its own latest value (which doubles as the legend), and it matches 07. |
| Usual-range bands | metric colour at an opacity that depends on the mode; neutral | **Neutral grey band** | It keeps the coloured line as the only coloured thing (rule 2), and it fixes the maroon and green slabs in dark mode. |
| Vitals | 5 rows; rows + sparkline; rows + range capsule | **5 rows with dividers, no sparkline** | The same trend lines are one tab away in Trends. Sparklines at that size would crowd a 402pt-wide row. |
| HRV colour | keep the same green as Readiness; teal | **Teal** `#0F9AAE` / `#3FC6D6` | Green had four meanings (Readiness, HRV, Battery, "good"). HRV is never drawn in the same plot as Readiness or SpO2, and each is titled, so a closer hue is acceptable (validator results in 2.2). |
| Battery colour | green; slate; system grey | **Neutral grey** `#8E9196` | Battery is equipment, not the body. A full battery should not look like a "good" verdict. |
| Accent / tint | sleep indigo; none (system blue) | **Monochrome ink** (near-black / near-white) | Every hue already means a metric. Black buttons and tint read as premium and keep rule 2 true in the chrome too. |
| "Weakest contributor: resting heart rate (80)" | reword in DashboardWording | **Leave it** | It comes from `RingScores/Insights.swift`, which is golden-tested and shared with the Mac's `scores.py`. The (80) matches the bar shown directly under it. |
| Note author line (it names the assistant) | reword | **"Written on your Mac"** | The brief says no model names anywhere. This is a wording-only change in `Wording.noteAuthor`; update the test at `RingDiaryCoreTests.swift:55`. |
| Setup screen | visual refresh; phone-first "Find my ring" flow | **Visual refresh now. Phone-first path only if its empty state is handled (P10)** | The redesign is safe. Changing what `RootView` gates on changes behaviour, so it ships only with its empty state. |

---

## 2. Design tokens (`DashboardStyle.swift`)

Replace the single `Palette` enum with these groups. Keep the old names as deprecated aliases for one pass if that
is easier; nothing outside this target uses them.

### 2.1 Colour

`Color(light:dark:)` stays as it is. **Marks** are lines, bars, rings and swatches. **Ink** is mostly text; the greys also tint small controls
(buttons, steppers and the selected chip's border). A metric's or a state's ink appears only on a card surface.

```swift
enum Metric {               // marks                                   // ink (text)
    static let readiness   = Color(light: 0x16A37F, dark: 0x34C79B); static let readinessInk   = Color(light: 0x0E7C60, dark: 0x34C79B)
    static let sleep       = Color(light: 0x5866F2, dark: 0x8590FF); static let sleepInk       = Color(light: 0x3F4BD8, dark: 0x8590FF)
    static let activity    = Color(light: 0xEF8A1F, dark: 0xF6A24C); static let activityInk    = Color(light: 0xA85600, dark: 0xF6A24C)
    static let heartRate   = Color(light: 0xE2475F, dark: 0xF26D82); static let heartRateInk   = Color(light: 0xC02A43, dark: 0xF26D82)
    static let hrv         = Color(light: 0x0F9AAE, dark: 0x3FC6D6); static let hrvInk         = Color(light: 0x0B7686, dark: 0x3FC6D6)   // NEW hue
    static let spo2        = Color(light: 0x3A8FD6, dark: 0x62AEEE); static let spo2Ink        = Color(light: 0x1F6FB0, dark: 0x62AEEE)
    static let stress      = Color(light: 0x9A6BD1, dark: 0xB690E8); static let stressInk      = Color(light: 0x7A4BB5, dark: 0xB690E8)
    static let temperature = Color(light: 0xC75B86, dark: 0xE47FA6); static let temperatureInk = Color(light: 0xA8406B, dark: 0xE47FA6)
    static let battery     = Color(light: 0x8E9196, dark: 0x8E9196)   // NEW: neutral
}
enum Stage {   // hypnogram + stage swatches: a depth ramp (Deep darkest)
    static let deep  = Color(light: 0x2D3AA8, dark: 0x5664E0)
    static let light = Color(light: 0x8A97FF, dark: 0x97A2FF)
    static let rem   = Color(light: 0xD46BC0, dark: 0xE66BC9)   // NEW: orchid; was 0xB78CFF/0xC4A0FF
    static let awake = Color(light: 0xF0B440, dark: 0xF0B440)
}
enum Status {  // reserved for state; never a series colour; always with a symbol or word
    static let good = Color(light: 0x16A37F, dark: 0x34C79B); static let goodInk = Color(light: 0x0E7C60, dark: 0x34C79B)
    static let fair = Color(light: 0xD9822B, dark: 0xF0A04B); static let fairInk = Color(light: 0xA8590F, dark: 0xF0A04B)
    static let low  = Color(light: 0xD64545, dark: 0xF06A6A)
}
enum Surface { // light: page, card and line as on the Mac dashboard; dark: dark green (section 8), except the band
    static let page     = Color(light: 0xF4F3EF, dark: 0x0B1A13)
    static let card     = Color(light: 0xFFFFFF, dark: 0x12261C)
    static let hairline = Color(light: 0xE6E4DE, dark: 0x24392E)   // card edge, gridlines, dividers
    static let track    = Color(light: 0xECEBE6, dark: 0x1F3329)   // empty part of rings and bars
    static let band     = Color(light: 0x17181A, dark: 0xF1F1F2)   // use at .opacity(0.06) light / (0.09) dark for "usual range"
}
enum Ink {
    static let primary   = Color(light: 0x17181A, dark: 0xF1F1F2)
    static let secondary = Color(light: 0x67696E, dark: 0xA0A2A8)   // replaces system .secondary for text
    static let accent    = primary                                   // app tint (see 1)
}
```

Use `Ink.secondary` instead of `.foregroundStyle(.secondary)` for all text. The system secondary label measures about
**3.4:1** on white, which fails AA at footnote size. `Ink.secondary` is 5.2:1.

**Measured text contrast** (WCAG 2.1, ink on card; light = white `#FFFFFF`, dark = `#12261C`; AA body text needs 4.5):

| Ink | Light | Dark | | Ink | Light | Dark |
|---|---|---|---|---|---|---|
| readinessInk | 5.16 | 7.42 | | temperatureInk | 5.82 | 5.97 |
| sleepInk | 6.54 | 5.63 | | stressInk | 6.00 | 6.17 |
| activityInk | 5.26 | 7.72 | | goodInk | 5.16 | 7.42 |
| heartRateInk | 5.75 | 5.52 | | fairInk | 5.12 | 7.45 |
| hrvInk | 5.32 | 7.77 | | Ink.secondary | 5.49 | 6.23 |
| spo2Ink | 5.30 | 6.67 | | | | |

Before this pass the light-mode text was 2.5:1 to 4.0:1 (for example activity 2.52, "Good" 3.19, heart rate 3.96). A metric's
or a state's ink is only used on `Surface.card`: on the warm page, activityInk drops to 4.73, so it must not be used there.

Marks against the card: every metric mark is at least 3:1 except light-mode activity (2.52) and Stage.light/awake.
These are wide bars or rings (not hairlines) and always come with a title or label, so the 3:1 non-text rule is
met through the label (dataviz rule: "contrast WARN obligates visible labels").

### 2.2 Palette validation (run with `dataviz/scripts/validate_palette.js`)

- **Sleep stages, light** `#2D3AA8,#8A97FF,#D46BC0,#F0B440`: CVD worst adjacent ΔE **9.8** (deutan) PASS; normal-vision
  **16.0** PASS. Before (REM `#B78CFF`): protan ΔE **0.9**, normal 6.7, both FAIL. REM and Light were the same colour for
  protanopes.
- **Sleep stages, dark** `#5664E0,#97A2FF,#E66BC9,#F0B440`: CVD **8.1** PASS; normal **17.1** PASS.
- The lightness-band check FAILs for the stages on purpose: they are a depth ramp (Deep is darkest). The row position in
  the hypnogram and the stage name next to every swatch are the secondary encoding.
- **Through the day** (stress, HRV, temperature), light: CVD 6.5 WARN; normal 19.2 PASS. Dark: CVD 6.2 WARN; normal 18.7 PASS. This is
  legal because each series sits in its own titled plot and they are never overlaid.
- **Scores** (readiness, sleep, activity): CVD 23.5 / normal 27.3, PASS.
- HRV teal against Readiness green (normal 8.4) and against SpO2 blue (7.9) is below 15. Rule: **these pairs never share a plot.**
  If a future chart overlays them, it must use small multiples instead.

### 2.3 Type scale

```swift
enum DashFont {
    static let cardTitle   = Font.title3.weight(.semibold)                                // 20, card headers
    static let moduleTitle = Font.subheadline.weight(.semibold)                           // 15, as in 07
    static let moduleValue = Font.subheadline.monospacedDigit()                           // 15, "latest 37", in ink
    static let heroNumber  = Font.system(.title, design: .rounded).weight(.semibold)      // 28, inside hero rings
    static let statNumber  = Font.system(.title2, design: .rounded).weight(.semibold)     // 22, steps, battery, stage totals
    static let rowNumber   = Font.system(.title3, design: .rounded).weight(.semibold)     // 20, vitals rows, score-card header
    static let body        = Font.subheadline                                             // 15, insights, contributor names
    static let unit        = Font.footnote                                                // 13, Ink.secondary, after a number
    static let caption     = Font.footnote                                                // 13, Ink.secondary, ChartCaption
    static let axis        = Font.caption2.monospacedDigit()                              // 11, Ink.secondary, chart axes only
}
```

Rules:
- Every standalone number uses rounded design with `.monospacedDigit()`. Inline numbers in sentences stay in the default design.
- Nothing inside a card is larger than `heroNumber`. Only the nav large title is bigger.
- Insights drop from `.body` (17) to `DashFont.body` (15), so they stop being louder than the numbers they explain.
- `caption2` is used only for axis labels. Other text is `footnote` or larger (VitalTile's `caption2` "why" line goes).

### 2.4 Spacing, radii, card

```swift
enum Space { static let xs = 4.0, s = 8.0, m = 12.0, l = 16.0, xl = 20.0, xxl = 24.0 }
enum Radius { static let card = 22.0, inner = 14.0, mark = 4.0 }   // all .continuous
```

- **Page:** horizontal margin 16, set once with `.contentMargins(.horizontal, 16, for: .scrollContent)`. Cards are 20 apart
  (`Space.xl`). Background is `Surface.page`.
- **Card:** padding 20. The title is 16 above the first content. **Modules inside a card are 24 apart.** That is more than the 20
  between cards, which is fine because each card edge and the page colour already separate the cards. In a module, title to chart is
  8 and chart to caption is 8.
- **Card style:** one modifier, used by every card-shaped view (DashCard, ScoreDetailCard, ScoreCard, NoteCard, WeekStrip,
  dayNotice, Banner, hero):

```swift
struct DashCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Surface.hairline, lineWidth: 0.5))
    }
}
extension View { func dashCard() -> some View { modifier(DashCardStyle()) } }
```

No shadows anywhere. Nothing nested in a card has a fill. Where an inner shape is unavoidable (the calibrating pill,
buttons), it uses `Radius.inner`.

- **Tint:** `.tint(Ink.accent)` on `RootView`. Toggles keep the system green (`.tint(Status.good)` on the Toggle) because a
  black switch reads as "off".

---

## 3. Shared components

### 3.1 `DashCard` (card + section header)
- The header is `Text(title).font(DashFont.cardTitle)` on the left, with an optional trailing `String` in `DashFont.body` and `Ink.secondary`, on
  the first text baseline. Keep the existing `ViewThatFits` stacking and `.isHeader` trait.
- An optional trailing **value** (`Text` in a metric ink), used by the score cards.
- The body is a `VStack(alignment: .leading, spacing: Space.xxl)` of modules, then `.dashCard()`.

### 3.2 `Module` (the 07 pattern, promoted)
`ChartTitle` + content + `ChartCaption`, in a `VStack(spacing: Space.s)`. `ChartTitle` keeps its layout: title in
`moduleTitle`, value in `moduleValue` and the metric's **ink**, on one line when both fit and otherwise stacked, the value under the
title (`ViewThatFits(in: .horizontal)`; the number and its unit are joined by a no-break space so the unit never wraps alone). `SeriesChart`, `TrendChart`, the steps chart and
overnight heart rate all use it. Remove `SeriesChart`'s `.padding(.bottom, 4)`; the module spacing handles it.

### 3.3 `ScoreRing`
- Default size 84 (`@ScaledMetric(relativeTo: .title)`), line width `size * 0.10`, round cap, track `Surface.track`, flat stroke in
  the metric's **mark** colour.
- The number is `DashFont.heroNumber`. Use `.minimumScaleFactor(0.6)`.
- No score (–) shows only the track and an en dash in `Ink.secondary`.
- **In progress** (today's Activity until its steps were read at or after 21:00, `activityInProgress`, then
  `scoreBand(_, inProgress:).muted`): draw the trimmed arc at `opacity(0.45)` so a morning 67 does not read as a final score.
- Animation: on first appear, trim from 0 with `.spring(duration: 0.8)`. Turn it off with `accessibilityReduceMotion`.

### 3.4 `ScoreHero` (new, the top of Today)
One card, three columns: `HStack` with equal widths, each a `Button` that opens its explainer card (3.14). The detail cards sit
right under the hero, so the rings no longer scroll to them.
- Each column holds `ScoreRing`, then the name (`footnote`, `Ink.secondary`), then the band word (`footnote.weight(.semibold)`, `Ink.primary`;
  "In progress" in `Ink.secondary`). A fair or low band puts `exclamationmark.circle.fill` (in `Status.fair`/`Status.low`, `.imageScale(.small)`) before the
  word. A good band has no symbol, so it stays calm unless something needs attention.
- Under the rings, after a hairline, is the **vitals strip** (3.4a), on this phone's own days.
- Under the rings (and the strip), separated by 16, is the **morning note**: the first sentence in `DashFont.body`/`Ink.primary`. If there is more, a
  "More" text button expands it in place. Below it is the author line (`Wording.noteAuthor`) in `caption` and `Ink.secondary`. When the
  hero shows the note, `NoteCard` is not drawn on Today.
- When `page.calibrating` is true, show the **calibrating pill** (3.10) under the note.
- At accessibility sizes, switch the columns to a `VStack` with a horizontal row per score (ring at 56 on the left, name and band on
  the right) with `AnyLayout`.
- VoiceOver: the rings are one element, "Today. Readiness 90, good. Sleep 94, good. Activity 67, in progress." Then one
  element per vital in the strip, then the note (its full text), then the calibrating pill (its full sentence).

### 3.4a Vitals strip (inside `ScoreHero`, between the rings and the note)
Resting heart rate, HRV, skin temperature and blood oxygen, so the numbers behind Readiness are the first thing under it.
- Four columns: the vital's symbol (the `VitalRow` symbol, in its **mark** colour) and short name ("Resting HR", "HRV", "Skin temp",
  "SpO2", `footnote.weight(.semibold)` in its **ink**), the value in `DashFont.rowNumber` with its unit in `DashFont.unit`/`Ink.secondary`,
  and a tiny comparison with the 14-day average in `footnote`: "↓3", "↑2" or "same". It is `VitalComparison.short`, rounded exactly as the
  Vitals card's sentence, coloured as the card's comparison (better `Status.goodInk`, notable `Status.fairInk`, steady `Ink.secondary`).
  Arrows, not a minus sign, so a difference never looks like the missing-value dash. While the 14-day average is calibrating it shows nothing.
- A missing value is a quiet "–" (regular weight, `Ink.secondary`); VoiceOver says "no reading yet". When all four are missing the strip
  still shows, with four dashes. The Mac's summary has no vitals, so its hero has no strip.
- The values are `DayPage.stripVitals`: the Vitals card's own `VitalBlock`s, whose comparison, short line and spoken sentence are worked
  out once when the day is read. The Vitals card stays as it is.
- Tapping any column opens that vital's explainer card (3.14).
- Layout with `ViewThatFits(in: .horizontal)`: one row of four (each column at its own width, the room shared out between them),
  then two by two (`Grid`) at larger text sizes or on a narrow phone, then one under the other at the largest sizes.
- VoiceOver: one sentence per column, `VitalComparison.spoken`: "Resting heart rate 52 bpm, 3 bpm below your 14-day average 55.", with the
  hint "Opens a card that explains it."

### 3.5 `ScoreDetailCard` (restyled to the 07 header)
- Header: title (`cardTitle`) on the left. On the right, the score in `DashFont.rowNumber` in the metric **ink**, and the band word in
  `DashFont.body` `Ink.secondary` after it ("**90** Good"). No ring here, because the hero already has it. Remove "Out of 100" (VoiceOver
  keeps "out of 100").
- The insight is `DashFont.body`/`Ink.primary`, max 3 lines.
- **Contributors:** the 2 lowest `block.parts` (stable sort by value, ties in the Mac's order), then
  `DisclosureGroup("All contributors")` holding the rest in the Mac's order. Collapsed by default; remember it per card with
  `@SceneStorage("contributors.<title>")`.
- The footnote (calibrating) moves to the hero pill. Do not repeat it here.

### 3.6 `ContributorRow` (replaces `PartRow`'s side-by-side layout)
- Always stacked: the name in `DashFont.body` on the left and the value on the right in `body.monospacedDigit()`/`Ink.secondary`, with a
  `PercentBar` full width 6pt under it. Rows are 12 apart.
- Bar colour: the metric mark when the part is good, `Status.fair`/`Status.low` when it is weak. Keep `PartRow.barColor`'s logic; that use of status
  colour is correct.
- `PercentBar` track is `Surface.track`.

### 3.7 Chart style (one modifier and one helper for every chart)

```swift
extension View {
    /// Shared chrome: trailing y labels in a fixed-width column (so stacked plots line up), hairline grid,
    /// no plot border, no ticks.
    func dashChart() -> some View {
        self.chartPlotStyle { $0.background(.clear) }
    }
}
func dashYAxis(_ ticks: [Double], format: @escaping (Double) -> String) -> some AxisContent {
    AxisMarks(position: .trailing, values: ticks) { v in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Surface.hairline)
        AxisValueLabel {
            if let d = v.as(Double.self) {
                Text(format(d)).font(DashFont.axis).foregroundStyle(Ink.secondary)
                    .frame(width: 36, alignment: .leading)
            }
        }
    }
}
```

This was the first pass. Since 0.6.0 (issue 182) the label width is the shared column (`AxisText.columnWidth`, 40pt at the default text size, wider at large sizes) and labels shrink to 0.6 to fit; see `dashYAxis(_:text:format:)`.

- **Lines:** `LineMark` with 2pt width and round cap and join, `.interpolationMethod(.monotone)`. No `catmullRom` anywhere.
- **Gaps:** add `segment: Int` to `ChartPoint`, set in `DashboardDates.points` (a new segment whenever the gap to the previous sample is
  more than 90 minutes). Draw with `LineMark(..., series: .value("Segment", p.segment))`. A segment with one point is a 16-size
  `PointMark`. Trend charts break the line at days with no value (build the segments from `days`, not from compacted points).
- **Endpoint:** on every line chart, the last point gets a ringed dot: `PointMark` with `symbolSize(90)` in `Surface.card`, under a
  `symbolSize(36)` in the mark colour. No other points (this removes the beaded trend and battery lines).
- **Area:** only for overnight heart rate. Use `LinearGradient([mark.opacity(0.22), mark.opacity(0)], top→bottom)`,
  in both modes.
- **Usual-range bands** (Trends): `AreaMark` in `Surface.band.opacity(0.06 light / 0.09 dark)`, `.interpolationMethod(.linear)`, with
  `.annotation(position: .trailing)` "usual" in `DashFont.axis` on the last band only.
- **Grid:** horizontal hairlines at the y ticks only, and always 3 ticks. Vertical lines: intraday and overnight charts keep a dashed 0.5pt
  `Surface.hairline` line every 6h (every 2h overnight). Day-category charts (Trends) have **no vertical lines**, which fixes the off-by-half-a-day
  gridlines.
- **X labels:** `DashFont.axis`, `Ink.secondary`, with the clock labels of `ClockText` ("06:00", or "6 AM" on a 12-hour phone, 0.6.0) and no ticks.
- **Y domains:** add one helper so normal wobble does not look dramatic:

```swift
/// The smallest step-aligned range that holds the values (and band), at least `minSpan` wide.
func niceDomain(_ values: [Double], band: [ClosedRange<Double>] = [], minSpan: Double, step: Double) -> ClosedRange<Double>
```

| Chart | Domain | Ticks | Label |
|---|---|---|---|
| Stress (day, trend) | fixed 0…100 | 0, 50, 100 | `%.0f` |
| HRV | `niceDomain(minSpan: 20, step: 10)` | 3 | `%.0f` |
| Skin temperature (trend) | `niceDomain(minSpan: 1.0, step: 0.5)` | 3 | `%.1f` (never 2 decimals) |
| Skin temperature (through the day) | `niceDomain(minSpan: 2.0, step: 1.0)` | 3 | `%.1f` |
| Resting HR trend | `niceDomain(minSpan: 12, step: 5)` | 3 | `%.0f` |
| Overnight HR | `floor5(min−3)…ceil5(max+3)` | 3 | `%.0f` |
| Blood oxygen | `min(90, floor5(lowest−2))…100` (the Mac keeps 85…100) | 2 (bottom, 100) | `%.0f` |
| Steps per hour | 0…max(1000, ceil500(max)) | 3 | `%.0f` with grouping |
| Scores rows | `max(0, min(50, floor10(lowest−10)))…104`, per row, today's in-progress Activity left out while any day is finished | both ends labelled (the bottom and 100) | `%.0f` |
| Steps (trend) | `0…ceil5000(max(10,000, highest))` | 0, 10k, top (or 0, 5k, 10k), so the Activity score's 10,000 reference line has its label | `5k` style |

  This changes only the view, never a value.
- **Heights** (`@ScaledMetric`): module 120 (unchanged), hypnogram 160, overnight HR 160, scores rows 56.
- **Scrubbing (07 and Trends):** `.chartXSelection(value: $scrub)`. While scrubbing, draw `RuleMark(x: scrub)` in
  `Ink.secondary.opacity(0.4)`, and `ChartTitle` swaps "latest 37" for "14:20 · 31" (or "Thu 12 · 48 bpm" on Trends), using the nearest reading
  in the same segment. In 07 the three charts **share one `@State var scrub: Date?`**, so a single crosshair runs across stress,
  HRV and temperature together. Haptic: `.sensoryFeedback(.selection, trigger: scrubbedIndex)`.
- **VoiceOver:** keep every existing label and `rangeSummary` value. Where it is cheap, add `.accessibilityChartDescriptor` to SeriesChart and
  TrendChart (Audio Graphs).

### 3.8 `StatColumn` (replaces `BatteryTile` and the boxed stats)
A label in `footnote`/`Ink.secondary`, then the value in `DashFont.statNumber` + unit in `DashFont.unit`/`Ink.secondary`. No background.
A group of them sits in an `HStack` with `Divider().frame(height: 32)` between them, and becomes a `VStack` at accessibility sizes.

### 3.9 `VitalRow` (replaces `VitalTile`)
One row per vital, rows separated by `Divider()` (hairline), with 12 vertical padding. Three lines, each with the row's full width
beside the symbol, so nothing can squeeze the name:

```
♥ Resting heart rate                                  64 bpm
  ↗ 4 bpm above your 14-day average 60
  Lower than your 14-day average often means rested.
```
- **Line 1:** the vital's symbol in its **mark** colour (an 18pt column), the name in `DashFont.body.weight(.semibold)` on the left, and the
  value in `DashFont.rowNumber` + unit in `DashFont.unit`/`Ink.secondary` on the right. The value is short by construction, is sized first
  (`layoutPriority(1)`) and stays on one line; the name takes the rest of the row and wraps at word boundaries if it must. With no value,
  "No reading" (today's stress: "Not yet today") in `footnote`/`Ink.secondary` takes the value's place.
- **Line 2:** the comparison with the 14-day average, under the name and aligned with its text, full width, in `footnote`: `Ink.secondary` for
  steady, `Status.goodInk` with `arrow.up.right`/`arrow.down.right` for better, `Status.fairInk` with the same arrows for notable. It wraps at
  word boundaries. While there is no 14-day average yet, "Calibrating" in `Ink.secondary`.
- **Line 3:** `k.why` in `footnote`/`Ink.secondary`, 4pt under the comparison.
- At accessibility sizes the value moves under the name; lines 2 and 3 stay as they are. There "No reading" and "Not yet today" may wrap
  between words rather than be cut short on a narrow phone; the number and its unit stay on one line.
- Nothing holding a sentence is ever `fixedSize(horizontal: true)`. (An earlier layout put the comparison sentence in a right-hand column
  sized to the whole sentence, which on a real phone left the name and hint a few letters wide.)
- The screenshot sample (`tools/make_screenshot_data.py`) moves last night's resting heart rate and HRV a few points off the 14-day average,
  so the screenshots show whole comparison sentences, not only "Same as your 14-day average".
- VoiceOver reads one element: the name, then "64 bpm. 4 bpm above your 14-day average 60. Lower than…".

### 3.10 Empty, loading and calibrating states
- **Empty** (`EmptyState`): centred, with an SF Symbol at `.title2` in `Ink.secondary` (`moon.zzz` for no night, `waveform.path` for no readings,
  `battery.0percent` for no battery), and the existing sentence in `DashFont.body`/`Ink.secondary`. It has a minimum height so the card does not
  collapse. Keep the existing wording and `context` VoiceOver labels.
- **Loading:** no bare spinners on Today. Render `ScoreHero` and the first two cards from a placeholder `DayPage`, with
  `.redacted(reason: .placeholder)` and a gentle opacity pulse (`phaseAnimator([0.55, 1])`, 1.2s; static with Reduce Motion).
  `dayNotice` ("Your ring is syncing… this day appears when it ends.") becomes a `.dashCard()` with the same sentence and a
  small `ProgressView` inline before it.
- **Calibrating pill:** inside the hero, a `Radius.inner` capsule in `Surface.track` with
  `ProgressView(value: nights, total: 3).tint(Metric.readiness)` 4pt high, and the text "Calibrating · 2 of 3 nights · Readiness is a rough estimate until
  then" in `footnote` (as built; see section 7). VoiceOver reads the full existing `DashboardWording.calibrating(nights:)` sentence, which contains "calibrating" and
  "estimate". This replaces the footnote on the Readiness card.

### 3.11 Day picker (replaces `DayPickerBar`)
- `.navigationTitle(screenTitle)` stays large. Add `.toolbarTitleMenu { Picker("Day", selection: …) { ForEach(dash.days.reversed()) … } }`,
  which gives the title a chevron and the list of days. `dash.choose` stays the action.
- Swipe on the cards stays exactly as it is.
- The **subtitle line** is the first row of content, inset 4 to line up with the large title: `"Mon 16 Nov · synced 07:42"` in `footnote`/
  `Ink.secondary`, with no icon. While syncing it reads `"Mon 16 Nov · updating…"` with a small `ProgressView`. On a past day it reads
  `"Sat 14 Nov"` only.
- VoiceOver: the subtitle row carries `accessibilityAdjustableAction` (move ±1), with label "Day shown" and value `longDay`. That keeps the
  previous and next day reachable without the arrow buttons.
- **Fallback** if, on the iOS 18 simulator, the title menu chevron does not show with a large title: set
  `.navigationBarTitleDisplayMode(.inline)` with an empty title on Today (keep the bar for the toolbar items), and draw an in-content `DayHeader`. It is a `Menu` whose label is the day name in `.largeTitle.bold()` + `chevron.down` (`.title3`, `Ink.secondary`),
  with the subtitle row under it.

### 3.12 Source switch
Removed after 0.5.0 (owner's ask). Today has no source menu: it shows the phone's own data whenever it has any, otherwise the Mac's summary (`TodaySource.choose`).

### 3.13 `Banner`
`.dashCard()` with a 3pt leading `Capsule` in `Status.fair`, the symbol in `Status.fairInk`, and the text in `DashFont.body`/`Ink.primary`.
No orange fill, and the radius is now continuous.

### 3.14 Explainer cards
One small "what is this?" card per score and vital, so a number on screen can always say what it means. The words were
written from `docs/SCORES.md` and `docs/ACCURACY.md` and checked line by line against the scoring code (`Scores.swift`,
`DayBaseline.swift`, `DayMetrics.swift`, `BatteryStats.swift`, RingDiaryCore's `Wording` and `Dashboard`). They live as
constants in `ios/RingDiary/RingDiary/MetricExplainers.swift` (`ExplainerText`), and nowhere else, so a change to a score's
rule must change its card too.
- **Cards:** Readiness, Sleep, Activity, Sleep stages, Steps distance and calories, Resting heart rate, HRV, Skin temperature,
  Blood oxygen, and Stress (`Explainer`, keyed by the spec's ids).
- **Layout:** a sheet, `.presentationDetents([.medium, .large])` with the drag indicator, on `Surface.card` with `Radius.card`.
  A dot in the metric's **mark** colour and the title (`cardTitle`), a Done button, then "Yours" (the value it was opened from,
  on `Surface.track`) only when the caller passes one, then the same five headed sections in the same order: What it is, Why it
  matters, How to read yours, What feeds it, How sure we are (`moduleTitle` headings, `DashFont.body` text, grey bullets). Last,
  after a hairline, the shared footer in `footnote`/`Ink.secondary`: `Wording.notMedical` and "Do not use it to make decisions
  about your health."
- **Where they open:** each score ring in the hero (with "Today: 82 out of 100 · Good"); each column of the vitals strip and each
  row of the Vitals card (with the vital's spoken sentence; the Vitals card is Today's way to the Stress card, which the strip
  leaves out); and a small grey `info.circle` button after the title of every Trends chart, the Sleep stages, Overnight heart
  rate and Steps per hour modules and the three Through the day charts on Today
  (`Module(info:)`, `ChartTitle(info:)`, `SeriesChart(info:)`). The loading placeholder's rings open nothing. No other view
  changed.
- **Accessibility:** every text wraps at every Dynamic Type size and the sheet scrolls. Headings carry the header trait, each
  bullet is read as one sentence, and the dot is hidden. The rings are one VoiceOver element, so each score gets an action,
  "About Readiness". The info button reads "About HRV (heart rate variability)" with the hint "Opens a card that explains it",
  and its hit area is 44 points around the small symbol. All colours are the design system's light and dark pairs.
- **Wording rules:** plain words, your own normal rather than other people's (except the fixed lines the app itself uses, which
  the cards say are the same for everyone), no em-dashes, no brand names, no medical claims. The app's word check
  (`tests/test_ios_project.py`) also covers these strings, so the cards say "read ... as" or "take ... as", never "treat".

### 3.15 Widget
The widget (`ios/RingDiary/Shared/WidgetFaces.swift`, `WidgetFace`), in two sizes on the Home Screen and three on the Lock Screen
(`AccessoryFaces.swift`), on the container background `Surface.card`. Its rules and words are RingDiaryCore's (`WidgetDisplay`,
`WidgetWording`, `WidgetAccessory`); the face only lays them out.
- **Small:** the header top left (`footnote.weight(.semibold)`, `Ink.secondary`): "Today", "Yesterday", "Example" in the gallery,
  or "Needs your Mac" once the app stops opening within a day (except over yesterday's scores or the example's). Under it two
  rings side by side, 60pt (52pt, with the names shrinking to the ring's width, where the widget is too narrow, as the 148pt
  and 158pt ones are), line width `size * 0.10`, the number in `DashFont.heroNumber` (`.minimumScaleFactor(0.6)`, `Ink.primary`),
  the name under each (`footnote`, `Ink.secondary`).
- **Medium:** the header "Today", "Yesterday" or "Example" (never "Needs your Mac": near the app's expiry the footer carries the
  expiry line instead), then two columns, each a 72pt ring with the name (`footnote`, `Ink.secondary`) and the band word
  (`footnote.weight(.semibold)`, `Ink.primary`) to its right; a fair or low band is led by `exclamationmark.circle.fill` in
  `Status.fair`/`Status.low`, as in the hero (3.4). Readiness while it calibrates says "Calibrating". One footer line (`footnote`,
  `Ink.secondary`, up to 2 lines): the expiry line, "No sleep recorded", the calibrating line, "Synced 07:42" or when last night syncs.
- **States without scores:** an SF Symbol at `.title2` in `Ink.secondary` (`moon.zzz` for the night states, `clock` for no sync in
  days, `circle.circle` for no ring and nothing to read), then the lines in `DashFont.body`/`Ink.secondary`, as `EmptyState` (3.10).
  No rings.
- **Lock Screen** (`AccessoryFace`): WidgetKit draws these in its vibrant mode, in one colour, and without the card colour, so
  they set no colour of their own. **Round:** Readiness as the system's capacity gauge (`Gauge`, `.accessoryCircularCapacity`,
  whose track and arc the system tells apart in that mode) with the number inside (`DashFont.rowNumber`), and "Yesterday" or
  "Example" under it (`caption2`) when the score is not today's; a state without scores shows its symbol on
  `AccessoryWidgetBackground`. **Rectangular:** a header (`headline`: "Today", "Yesterday", "Example", or "Raavu" over a
  state's short sentence; "Needs your Mac" in place of "Today" or "Raavu" once the app stops opening within a day), then
  "Readiness 86" and "Sleep 90" (`body`), or the sentence on up to two lines. **One line:** "Readiness 86 · Sleep 90",
  "Yesterday: Readiness 81", a state's short line, or "Needs your Mac"; at most 25 characters, so a number is never cut off, and
  no font or colour of its own. Each has the one tap target, and is one VoiceOver element (`WidgetAccessory.spoken`). The
  Lock Screen sizes are fixed, so their text grows with the phone's text size only up to one step above the default (`xLarge`).
- **Placeholder** (before the widget has its data, and on a locked phone): empty tracks and en dashes, no numbers, no header;
  on the Lock Screen an empty ring and "–", or "Readiness –" and "Sleep –".
- **Hidden by iOS** (`redactionReasons` not empty, such as a hidden copy on a locked phone): the Home Screen faces draw the
  placeholder whatever the state, so each ring draws its track alone with no number, there is no header, band word, footer or
  message line, and the large-text rows show en dashes; the rings and rows are `.privacySensitive()`.
  A hidden Lock Screen face (`AccessoryFace`) draws the placeholder's empty ring and texts, and is `.privacySensitive()` too.
- **Colour only marks data:** the arcs are in `Metric.readiness` and `Metric.sleep` (marks); every text is `Ink.primary` or
  `Ink.secondary`. No coloured text, so no ink variants are needed.
- **The rings** are drawn by `ScoreArc` (`ios/RingDiary/Shared/ScoreArc.swift`), the same track and arc as `ScoreRing` (3.3), with no
  animation and no state: a widget is drawn once, so an animation on appear would leave its arc at 0. `ScoreRing` draws through
  `ScoreArc` too and keeps its own animation.
- **Text size and width:** `ViewThatFits`. The small face shows rings while they and their names fit, and at the Accessibility
  sizes two rows ("Readiness 86", "Sleep 90"), which stop growing at the first of these sizes. The medium face drops the band
  words first, then shrinks its rings to 60pt, and shows the same two rows where even those are too wide. A widget can't
  scroll, so when its lines are too tall for it they step down (first Accessibility size, `xxxLarge`, `large`) until all fit;
  in the end the footer shrinks to one line.
- **Tinted and clear Home Screens:** the arcs carry `.widgetAccentable()` and the track is white at 25%; the numbers stay primary.
- **VoiceOver:** one element, `WidgetWording.spoken` ("Raavu. Today. Readiness 86, good, calibrating: a rough estimate. Sleep 90,
  good. Synced 07:42.").
- The tokens the widget uses live in `ios/RingDiary/Shared/Palette.swift`, compiled into both the app and the widget.

---

## 4. Screen changes, in priority order

### P1. Foundation (tokens, card, chart style)
Build sections 2 and 3.1–3.7 first. On its own this fixes the light-mode contrast, the four meanings of green, the REM/Light
clash, the jagged lines, the misaligned 07 plots, the Trends gridline bug, and the edge-less cards on the page.

### P2. Structure: three tabs (`TodayView.swift`, `RingDiaryApp.swift`)
`RootView` shows a `TabView` once it has data. Each tab has its own `NavigationStack`:

| Tab | Symbol | Content |
|---|---|---|
| Today | `sun.max` | subtitle row, `ScoreHero`, Readiness / Sleep / Activity detail cards, Last night, Vitals, Activity, Through the day, Daily tags, footer |
| Trends | `chart.line.uptrend.xyaxis` | `TrendsScreen` (4.7) |
| Ring | `circle.circle` | `RingScreen` (4.8), which absorbs Settings and the battery card |

- The gear button and the Settings sheet go away. `SettingsView`'s content moves into `RingScreen`.
- On a Mac-only setup (no phone data), Today shows the Mac summary as now, and Trends shows its existing empty state.
- **Scrolled header:** on every tab ScrollView, add `.toolbarBackground(Surface.page, for: .navigationBar)` and
  `.toolbarBackgroundVisibility(.visible, for: .navigationBar)`. Under `if #available(iOS 26, *)`, add
  `.scrollEdgeEffectStyle(.hard, for: .top)`. This stops cards showing through the bar (04–10).
- Demo screenshots: `RING_DIARY_DEMO_SCREEN` values `trends`, `trends-day`, `trends-recovery`, `trends-30` (Recovery on 30 days), `trends-week`, `trends-week-more`, `trends-scores-low` (the Activity row with made-up scores 80, 5, 70 and today's 1) and `trends-scores` (the Scores card) select the Trends tab
  (`trends-week` also opens "More about last week", `trends-week-more` also opens it and scrolls to it), `experiments`, `experiments-numbers`,
  `experiments-past` and `experiments-start` open Experiments and habits from Today, `battery`, `settings`, `ring-mac`, `ring-backups`, `ring-delete` (the Delete all my data page) and `features` (What Raavu can do) select the Ring tab
  (since 0.6.0 `ring-section` scrolls to the ring's own section, and `settings`, `settings-display`, `settings-about`, `ring-mac`, `ring-backups`, `ring-delete`, `features` and `doctor-report` open its Settings page), `whats-new` opens "New in Raavu" over Today,
  and the others scroll Today as now. Keep the sample-data mechanism exactly as it is.

### P3. Today, above the fold (02)
In order, from the top:
1. Large title (the day) with its title menu. The source menu is leading and only shows when comparison is possible.
2. Subtitle row.
3. `ScoreHero` (the three rings, the vitals strip, the note's first sentence, the calibrating pill if present). The first ring starts about 170pt from the top of the
   screen, not 325.
4. The Readiness, Sleep and Activity detail cards (3.5), which are now about 210pt each, not 300.
5. Last night, Vitals, Activity, Through the day, Daily tags.
6. Footer: `Wording.notMedical` and the "simple documented estimates" line only, in `footnote`/`Ink.secondary`. "Last synced" is already in the subtitle;
   app expiry moves (4.8).

**App expiry:** when `AppExpiry` reports 2 days or fewer left, show a `Banner` at the top of Today with
`clock.badge.exclamationmark` and the existing `AppExpiry.message` text. Otherwise the message appears only in Settings > About.

### P4. Through the day (07): keep it, make it better
Keep: one card, three modules (Stress, HRV, Skin temperature), a shared 00:00–24:00 axis, "latest …" values on the right, one
caption each, and dashed 6-hour lines.

Change:
- Monotone lines broken at gaps, with a ringed endpoint dot.
- Fixed-width y labels, so the 06:00/12:00/18:00 lines line up down the whole card.
- The domains from the table: stress 0–100, HRV with at least a 20 span, temperature with at least 1.0 °C and labels to 1 decimal. The lines calm down
  without any value changing.
- A shared scrub crosshair across all three charts (3.7).
- On today before 12:00, the card shows the charts as they are. Do not collapse it; the empty afternoon is honest, and the owner picked this card.

### P4a. Daily tags
One card after Through the day (`DailyTagsCard`). A grey prompt line (and, on today's page before the wake-up time, a second grey line
saying the card is for yesterday), then the tags as outlined buttons that wrap into rows (`TagFlow`): an SF Symbol and the tag's name in
`DashFont.body`/`Ink.primary`, `Radius.inner` continuous corners, a 1pt `Surface.hairline` edge, at least 44pt tall with `Space.xs` above and
below the text. A tag that is on shows `checkmark` in place of its symbol (both are laid out, one hidden, so a tap never changes the button's
width or moves a tag to another row) and a 1.5pt `Ink.primary` edge, and VoiceOver says "Selected", so on and off never differ by colour
alone. No fills: nothing in a card has a fill of its own. The card starts with the tags this person taps most (`TagShortList`), then "Nothing to
tag", then "More" with a chevron, in `Ink.secondary` and without an edge, so that it doesn't look like one more tag. "More" puts every tag on the
card, in the same order, and turns into "Less"; VoiceOver says "More, Daily tags" and "Less, Daily tags". When it has neither tags nor the rule to show, it isn't there. A running experiment on a tag has a row under
them (`ExperimentAskRow`): "Alcohol experiment · day 6 of 14" in `caption` and, once it asks, its question and four of the same buttons. Under the buttons, in `caption`, a line when
the day has tags from another version of the app, and a line when a tap could not be saved (VoiceOver also reads it out). Above the prompt, in
`caption`, a notice while the file is damaged or from a newer version. Then each tag with enough nights: its name in `moduleTitle`, then one
sentence for each measure in `DashFont.body`, one VoiceOver element, then the footer in `caption`/`Ink.secondary`. Before any tag has enough
nights, a short message in `caption` instead (`progressShort`), or, with "More" open, the whole progress line. When the file could not be read, the card shows the empty state and a Try again button.
Rules in `docs/SCORES.md` "Daily tags".

### P5. Last night (04)
- **Hypnogram:** numeric rows (`deep 0, light 1, rem 2, awake 3`). Each span is a `RectangleMark(xStart:xEnd:yStart: r−0.36, yEnd: r+0.36)`
  with `.cornerRadius(Radius.mark)` and `.chartYScale(domain: -0.5...3.5)`. Row labels sit on the leading side, centred on their bars (`AxisMarks(position: .leading,
  values: [0,1,2,3])`, with `DashFont.axis`), and there are no horizontal gridlines. 1pt connectors (`RuleMark(x: end, yStart: row, yEnd: nextRow)` in
  `Ink.secondary.opacity(0.3)`) join consecutive spans, so the night reads as one descent and rise. Awake spans draw at least 3 minutes wide.
  Height 160. The colours are the new Stage tokens.
- "Asleep 6 h 29 m": `Asleep` in `DashFont.body`/`Ink.secondary`, the duration in `DashFont.statNumber`.
- **Stage totals** (keep the 2×2 grid): a swatch + name in `footnote`/`Ink.secondary`, the duration in `DashFont.rowNumber`, then the
  target line in `footnote`/`Ink.secondary`. On target, it gets a leading `checkmark.circle.fill` in `Status.good`. Off target, it gets
  `exclamationmark.circle.fill` in `Status.fair` and the text in `Status.fairInk`. The four green lines go.
- **Overnight heart rate:** a module with the header "Lowest 50 bpm at 02:29" in `heartRateInk`. Monotone line, gradient area (3.7), domain from the
  table, and a ringed lowest-point dot (card-coloured `symbolSize(120)` under a heart-rate `symbolSize(50)`) with a `.annotation(position: .bottom)` "50" in
  `DashFont.axis`. Add a dashed `RuleMark(y: usual)` when the page's resting-HR comparison has a usual value (an existing number); its
  label "14-day avg 49" goes in a key row under the chart (`AverageLineKey`: a short dash and the text), never in the plot, where it
  could print over the lowest point's number.
- The divider between the hypnogram block and overnight HR is replaced by module spacing (24).
- **Overnight heart rate sentence:** the module's own caption, under the chart's caption (which stays as it is): one sentence from
  `OvernightHRCurve` on when the heart rate came within 2 bpm of its lowest inside the sleep record, or that it stayed within 3 bpm.
  None without a sleep record with stages, with a record under 3 or over 16 hours or too few readings in it, unless the chart's
  lowest point is inside the record, within 30 to 180 bpm and the lowest of the readings the sentence uses, and none for a steady
  night with a reading over 180 bpm inside the record (docs/SCORES.md "Overnight heart rate sentence").
- **Last 14 nights** (`SleepNightsPicture`): after Sleep debt and Regularity, a module titled "Last 14 nights" with one `RectangleMark` per night (60% of its slot, from 0 to the night's length) in `Metric.sleep` (no other colour, no red), a dashed `RuleMark` at the sleep need in `Ink.secondary`, the y axis at 0, the need and the top, no x axis; height 120 pt scaled with Dynamic Type. VoiceOver reads it as one element (`SleepBalanceWording.pictureSpoken`). Under it, while the need is Automatic and the usual night is under 7 hours, the short-usual hint as a caption.
- **Tonight's bedtime** (today only): a module after Sleep debt, Regularity and Last 14 nights with the title "Tonight's bedtime", the time as its value
  in `Ink.primary`, and the line from `TonightBedtime` under it; no chart. VoiceOver reads it as one element (the title, then
  `TonightBedtime.Line.accessibilityValue`: the time and the line). Left out on a day the note suggests the usual bedtime; when the
  note, the Sleep card (a short night or low REM on a night of 9 hours or less, or a late or irregular bedtime) or a Sleep debt of 2 hours or more says early nights
  help, shown only when earlier than last night's bedtime (docs/SCORES.md "Sleep debt and regularity").

### P6. Vitals and Activity (05, 06)
- **Vitals:** a `DashCard("Vitals", trailing: "vs your 14-day average")` with five `VitalRow`s (3.9). The grid, the tile fills and the orphan
  Stress tile go. The bottom caption stays.
- **Activity:**
  - Steps line: "5,816" in `DashFont.statNumber`, then " of 9,000 steps" (the day's own target from Readiness; just " steps" and no bar on a day with no Readiness score, 0.5.2) in `DashFont.body`/`Ink.secondary`.
  - The `ProgressView` is replaced by `PercentBar(value: min(steps*100/goal, 100), color: Metric.activity)` at 8pt.
  - Details ("4.86 km · about 162 kcal (estimate) · 8 active hours") in `footnote`/`Ink.secondary`. The wording is unchanged.
  - **Steps per hour** module: hours plotted as numbers (`BarMark(x: .value("Hour", h), y: …, width: .ratio(0.7))`, `.chartXScale(domain: 0...24)`,
    labels 00/06/12/18), `.cornerRadius(3)`. The title value is the busiest hour's count ("busiest 10:00 · 962", from the same
    `hourly` array `busiestHour` reads), in `activityInk`. On today, add a `RuleMark(x: nowHour)` in `Ink.secondary.opacity(0.4)` with a "now"
    annotation, so the empty future is not read as zero steps. The y axis uses `dashYAxis` with 3 ticks.
  - **As of** (today only): under the details, "As of 07:42" in `footnote`/`Ink.secondary`, the time today's steps were read
    (`RingSyncModel.stepsReadAt`, in the phone's clock like every other time in the app, via `RingWording.hourMinute`). On the steps chart, a `RectangleMark` from that time to now,
    full height, in `Surface.band` (the neutral band colour, light and dark), drawn under the columns
    (`DashboardWording.unsyncedSpan`). While it shows, the chart's caption ends "Shaded: not synced yet."
    (`stepsPerHourShaded`), so the band is never read as a usual range, and the chart's VoiceOver value adds "Not synced
    since 07:42." (the chart is one VoiceOver element, so the band has no label of its own). Shown only on today's card
    for a read made today (`DashboardWording.stepsAsOfShown`); nothing on a past day, or when no read was recorded. Today
    before any steps, "As of 07:42" sits under "No step data for this day.", so "nothing counted yet" never looks like
    "not synced".

### P7. Trends tab (08)
`TrendsScreen`: a `ScrollView` on `Surface.page` with the 7 / 30 days segmented `Picker` under the page header; the picker
scrolls with the cards. Above the range picker, the Last week card (0); under the picker, three cards:
0. **Last week** (above the range picker, only once the phone has worked out a week): a `DashCard` titled "Last week" with the
   week's dates as its trailing text (`WeekReviewCard.swift`). A short headline in `DashFont.body`/`Ink.primary`, then Readiness, Sleep
   and Activity rows laid out like `VitalRow` lines 1 and 2 without the symbol: the title in `DashFont.body.weight(.semibold)` on the left,
   the value in `DashFont.rowNumber` in the metric's ink on the right (a row without a value is left out, and one line in
   `caption`/`Ink.secondary` at the end of the card, or of the disclosure for its rows, names it with the reason),
   a grey caption under them (`footnote`/`Ink.secondary`), and a `Hairline` between rows. At accessibility sizes the value moves under the title.
   A "More about last week" disclosure, styled like "All contributors", closed by default and remembered with `@SceneStorage`, holds the
   other rows (time asleep and bed and wake times in `sleepInk`, resting heart rate in `heartRateInk`, HRV in `hrvInk`, steps in
   `activityInk`, and Readiness's high and low days when there are both) and the coverage line. The closing caption sits under it.
   Until the week is ready, or with fewer than 4 days with data, the card holds only a grey notice that says so. No chart, no good or
   bad colour: the captions under the rows, the coverage line and the closing caption are always `Ink.secondary`, and VoiceOver reads
   each row as one element.
1. **Scores**, three small-multiple rows (Readiness, Sleep, Activity) in the 07 module pattern: the name on the left, the latest value in its ink
   on the right, a 56pt monotone line, and x labels on the last row only. There is no legend, because each row's title is the legend. **Today's in-progress
   Activity** (until its steps were read at or after 21:00, the same rule as `scoreBand`): a hollow dot with no line to it when its score is inside the row's range (0.6.0; before, a dashed line dropped to it like a crash), and the
   value says "7 so far" either way. The finished line keeps its ringed endpoint. One caption under the card: "Your three scores each day, out of 100. Look for the direction, not a single day."
2. **Recovery**: resting heart rate, HRV, skin temperature, blood oxygen. Each is a `TrendChart` module with a neutral usual band.
3. **Day**: stress and steps per day (the Activity score's 10,000 reference stays as the dashed `RuleMark`).

PointMarks on every day go; only the ringed endpoint stays. The scrub crosshair (3.7) runs per chart.

### P8. Ring tab (09, 10, 11)
**Since 0.6.0** items 4 to 6 below, and Apple Health, Display and the backups, are on the Settings page (`SettingsPage`), opened by a "Settings" button with a gear at the top of the tab. Its order is `SettingsLayout.Part`; a note sits under the switch it is about (`settingNote`).

`RingScreen`: an inset-grouped `List` with `.scrollContentBackground(.hidden)` on `Surface.page`. Change only view code: every
`Button` keeps its existing action call (`findRing`, `choose`, `syncNow`, `importFromMac` and the rest).

1. **Status header** (one row, `listRowBackground(Surface.card)`): ring name in `DashFont.cardTitle`. Under it, "Synced 07:42" in `Ink.secondary`.
   Then a `StatColumn` group: Level `76%` with a battery SF Symbol (`battery.75percent` etc., in `Metric.battery`), Drain `1.0 %/h`, and Time left
   `2.8 days`. Then the existing `BatteryWording.timeLeft` sentence in `footnote`/`Ink.secondary`, and a "Charge soon" capsule (`Status.fair` at 15% fill,
   text `Status.fairInk`) when `battery.warn` is true: the latest reading is 25% or less, or under 12 hours are left
   (`battery_stats.should_warn`, `BatteryStats.shouldWarn`; 100% at 4.7% an hour, 21 hours, gets the plain estimate, no capsule). A
   `StatColumn`'s number and unit are one `Text` on one line: its symbol gives way first when the column is narrow ("100" with the battery
   symbol and "%"), then the number and unit shrink together, to at most 70% ("14.6 days" at XXXL on a 375-point phone). Then a full-width **Sync now** button (`.borderedProminent`, `.controlSize(.large)`), with
   `ProgressView(value: ring.syncFraction)` under it while syncing.
   - **One battery number:** the Level shows the newest of `ring.lastSync.battery` and `battery.latest`, by time. When it is the logged
     reading, add "at 05:00". The 68% / 76% mismatch goes away without any change to the data.
2. The battery history (a 30-day level chart, a list of nights and the drain dots) was here until 0.6.1. It was more than the tab needs, so 0.7.0
   took it out (issue 231); the header keeps the level, the drain and the time left.
3. **Ring**: the `RingSettingsSection` rows. "Paired to this iPhone" uses `checkmark.circle.fill` in `Status.good`. The button labels get symbols
   (`Label("Find my ring again", systemImage: "dot.radiowaves.left.and.right")`). "Readings received" moves into a `DisclosureGroup("Details")`
   at the end of this section. Keep the read-only footer wording.
4. **Reminders**: the toggle label becomes "Morning reminder", with the footer "At 08:30 if last night hasn't synced." (wording only).
5. **Your Mac**: import history, the backups folder, and the Mac's summary source. The import result's row counts move into a "Details"
   disclosure. The visible line is the existing first line, without the file name, if `RingWording` already has a short form. Otherwise leave it.
6. **About**: since 0.6.0 first the version and build, the release date and "What's new" (`ReleaseRows`, words in `ReleaseNotes`); then app expiry (`AppExpiry.message`), the "simple documented estimates" line, `Wording.notMedical`.

### P9. Your Mac (12)
- Score cards: `ScoreHero` from the Mac summary's three scores (the same component, so both sources look the same). Then one compact card
  per score with the 3.5 header and the insight. The Mac summary has no contributor parts, so there is no disclosure.
- Today's Activity on the Mac view uses `DashboardWording.scoreBand(_, activityToday:, hour:)`, so 08:02 reads "In progress", not "Low"
  (wording only).
- `Banner` restyled (3.13). The note goes into the hero, like on the phone.
- `Wording.noteAuthor`: "Written on your Mac" when `writtenByClaude`, otherwise the existing plain-note line, also without any
  model name. Update `RingDiaryCoreTests.swift:55`.
- WeekStrip: `.dashCard()`, lines per 3.7, no legend dots (it uses direct labels in the title row, as in Trends Scores).

### P10. Setup (01)
**Since 0.7.2** setup is `SetupView` with the steps in `FirstSetup`: "Do you have a ring?", then the ring's screen, one thing at a time, or the example morning, then the feature tour ([IPHONE.md](IPHONE.md), "First setup"). Since 0.7.3 a flock of starlings makes the brand mark (`FlockView`, the same trims and colours, up to 260pt tall), and the page is dark from the tap on the ring to its first sync; the drawn mark below is for accessibility text sizes. The pinned button is still as described; the numbered steps moved to the ring's screen, and "Find my ring" came with 0.6.0. One prominent button per screen; the second answer to the question and "Look again" beside the found rings are outlines, because the system's grey fill stands out more than `Surface.prominent` in dark mode, and the ways out are plain. The first screen is centred; on the others the words begin at the top, so the title stays in its place. At accessibility text sizes the buttons aren't pinned but follow the words. The found rings come right after one line on what a tap does, so the first isn't far down at the largest text size.
- Background `Surface.page`. Content is centred vertically in a `VStack(spacing: 24)`:
  - The **brand mark**: three concentric trimmed arcs (Readiness, Sleep, Activity mark colours, 96pt outer, 8pt strokes, 5pt gaps (diameters 96, 70, 44, so the inner arc reads as a ring), trims 0.9 /
    0.75 / 0.6, round caps). It animates once on appear and is static with Reduce Motion. Reuse `ScoreRing`'s drawing. Use the same mark at 16pt
    anywhere `circle.circle` stood for the app.
  - "Raavu" in `.largeTitle.bold()`, and the existing one-line description in `DashFont.body`/`Ink.secondary`.
  - The steps as a numbered list of `Label`s (`icloud`, `folder`, `checkmark.circle`), with the same words as today, split per step.
- The button is pinned to the bottom with `.safeAreaInset(edge: .bottom)`: `.borderedProminent`, `.controlSize(.large)`, full width, in the
  monochrome tint. Under it is the read-only line, with a leading `lock` symbol, in `footnote`/`Ink.secondary`.
- **Phone-first path (only if it can ship complete):** add a secondary `.bordered` "Find my ring" button that runs the existing
  `ring.findRing()` and lists `ring.candidates` the same way `RingSettingsSection` does, and let `RootView` pass when `ring.hasRing`. Ship this
  only together with a Today empty state for `hasRing && !phoneHasData` ("Your first sync is running. Keep the ring close."). Otherwise
  the source logic would show the Mac's "Getting your Mac's summary from iCloud…" spinner. If there is not time, ship the visual
  refresh alone.

### P11. Mac dashboard parity (`dashboard_template.html`, tokens and line drawing only)
- `--hrv: #0f9aae` (dark `#3fc6d6`) and `--rem: #d46bc0` (dark `#e66bc9`), plus a neutral battery colour if the battery chart uses
  `--ready`/`--good` (`#8e9196`).
- `lineDs`: replace `tension:.35` with `cubicInterpolationMode:'monotone'` and set `spanGaps:false`, so the Mac draws the same honest lines.
- No change to any number, calculation or layout on the Mac.

---

## 5. Keep (do not redesign)

- **Everything that makes 07 work** (section 0): the module pattern, one hue per module, thin unfilled lines, no nesting, quiet type,
  hand-picked dark colours, and the shared time axis with its 6-hour dashed lines.
- One colour per metric shared with the Mac, with hand-picked dark variants (now plus ink variants).
- `ChartCaption` under every chart, and every caption's wording.
- The VoiceOver labels and summaries on every chart, `@ScaledMetric` heights, accessibility-size stacking, and the dimmed previous day being
  hidden from VoiceOver.
- `PercentBar` and the contributor bar's switch to fair or low colour for weak parts.
- The lowest-heart-rate dot and its "Lowest 50 bpm at 02:29" line.
- The usual-range bands on trend charts (now neutral).
- The Activity score's 10,000-step reference as a dashed rule (not a personal goal), and the fixed 0–100 baselines where they are honest.
- Swipe between days, and the title naming the chosen day (acb1457).
- The honest words: "estimate", "Calibrating", "In progress", "Look for the direction, not a single day", the read-only reassurance, and
  `Wording.notMedical`.
- The native inset-grouped List for settings rows.
- No shadows. Continuous corners.

## 6. Done means

- Light and dark screenshots for 01–12 regenerated from the sample data (`RING_DIARY_DEMO_SCREEN`) and checked by eye for label
  collisions, alignment down 07, and the scrolled bar.
- No text style uses a metric **mark** colour or `.secondary`. A grep for `.foregroundStyle(Palette.` on `Text` returns nothing.
- `validate_palette.js` re-run on the stage set (light and dark) if any stage value changes again.
- At AX3 and xSmall sizes, the hero, Vitals rows, battery stats and contributor rows stack and do not truncate.
- `swift test` passes for RingDiaryCore and RingKit. The golden files are untouched. The only test edit is the `noteAuthor` expectation.
- No change under `RingKit/`, `RingSync*`, `PhoneRingStore` write paths, or any scoring code.

---

## 7. As built (design pass on `app-dashboard`)

Shared components live in `ios/RingDiary/RingDiary/DesignSystem.swift` and the tokens in `ios/RingDiary/Shared/Palette.swift`,
which the home screen widget compiles too (together they replace `DashboardStyle.swift`; the old `Palette` type is gone, not aliased). Where the build differs from the sections above, and why:

- **Day picker (3.11):** the fallback is built, so nothing depends on how a title menu draws with a large title. Today
  uses an inline bar. The day is an in-content `DayHeader` (large title, chevron, menu of days) with the subtitle under it.
  Once it scrolls away, the bar shows the day's name with a small chevron, and it opens the same day menu. It is a
  `.principal` toolbar item that is empty while the header is on screen, not `.toolbarTitleMenu`: a title menu stays
  attached while the title is empty, which can leave a stray chevron in the bar at the top of Today.
- **Captions:** every chart's `ChartCaption` sits directly after the chart, not in `Module(caption:)`. The repository test
  `test_every_chart_in_the_app_has_a_voiceover_summary_and_a_caption` reads it that way.
- **Gaps:** `ChartPoint.segment` starts a new segment after more than 90 minutes. Trend lines break at days with no value.
  On the Mac, the "Through the day" chart keeps `spanGaps: true`. It merges three series onto one minute axis, so a null
  there is another series' minute, not a gap. Every other Mac line breaks at gaps.
- **Day swipe and the crosshair:** a horizontal drag that moved the Through-the-day crosshair in the last 0.6 s does not
  also change the day.
- **Hero and buttons:** the prominent buttons (Sync now, the main button of each setup screen) are tinted `Surface.prominent`
  (deep green in light mode, a raised green in dark mode, so the button is never a near-white slab on a dark page)
  with the label in `Ink.onProminent`. Sync now does this only while it is enabled; disabled (during a sync, or with no
  ring chosen) its label is `Ink.secondary` on the system's grey fill.
  The hero's rings stop growing at 92pt, so three still fit a 375pt-wide phone at the largest non-accessibility text
  size. `ScoreHeader` drops the score under the card title when the row doesn't fit.
- **Calibrating:** the pill under the hero says "Calibrating · 2 of 3 nights · Readiness is a rough estimate until then",
  so the honest words are on screen, not only in VoiceOver. While the line under Readiness counts the nights learned, the
  pill has no count and no bar: "Calibrating · Readiness is a rough estimate for a few nights".
- **Ring tab text:** List headers, footers and `LabeledContent` values use `Ink.secondary`, never the system secondary
  colour (about 3.4:1 on the page). The "Charge soon" capsule's fill is 10% (4.65:1 in light mode). With no battery
  readings, the status shows the empty state "No battery readings yet. The ring's level is read at every sync."
- **The ring's clock:** the steps chart's "now" line reads the hour with `DashboardDates.nowHour()` (the same wall clock as
  "today"), never `Calendar.current`. "In progress" on Today and Trends is judged by the wall-clock time today's steps
  were read (`DashboardWording.activityInProgress`), not by the clock now.
- **Setup:** the content is centred vertically and the steps show their numbers. The brand mark replaces `circle.circle`
  only where it stood for the app. The Ring tab's icon and the ring rows in the Ring tab keep `circle.circle`: there it
  stands for the ring itself, and a tab item needs a system image.
- **Steps per hour:** the y axis tops out at the next 1,000, not 500, so the middle label is a round number.
- **Visual QA of the design pass (screenshots of 0290725):**
  - *Headers:* Trends and Ring use Today's pattern: an inline bar whose title appears only once the page has scrolled,
    and an in-content `PageHeader`. Nothing depends on the system large title, which drew an empty band on both tabs.
    The 7/30 picker sits in the content under the Trends header, so nothing scrolls under a pinned bar with a hard cut.
    The Ring tab's list uses the same 16pt sides and 20pt section spacing as the cards, and one 28pt symbol column.
  - *Steps per hour:* a column from 0 (`RectangleMark` with `yStart`/`yEnd`) only for hours with steps.
    `BarMark(xStart:xEnd:y:)` is a horizontal interval bar at y, which drew floating pills. The "now" label is kept inside
    the chart (`overflowResolution: .fit(to: .chart)`), so it never overprints the module title.
  - *Time axes:* the clock labels use `AxisValueLabel(centered: false, anchor: .top)`. Screenshots of the Last night and
    Through the day cards show each clock label starting just to the right of its dashed line (5pt on the Last night card)
    and running to the right. So the night charts (`nightClockAxis`) draw a dashed line at every even hour of their shared
    time domain (`NightAxis.lines`) and a label only at an hour with room for it before the right end of the plot, by the
    app's estimate (`NightAxis.labels`): a 30pt label (grown with the text size) and an 8pt gap (the 5pt seen, plus 3pt to
    spare), on a plot as wide as the chart less 46pt at the default text size (the 40pt label column and 6pt beside it, where about 4.4pt is seen); at large sizes the inset grows with the column (`AxisText.plotInset`).
    No room is asked at the left end.
    The hypnogram's stage names moved to the right-hand label column. All label columns are 40pt (`axisLabelColumn`) at the default text size, and grow together at large sizes until the usual widest labels fit (`AxisColumn`, 0.6.0, issue 182; measured at each chart view's own `dynamicTypeSize` and Bold Text through `AxisText`; longer labels such as "7 h 30 m" shrink to 0.6 to fit). The clock and night time labels keep every dashed line but thin out to every second, third or fourth label when two would touch at the chart's width and text size (`AxisThinning`, measured with `thinnedLabels`); a label that would run past either end of the plot is left out, never cut, and clock labels start at their line (`clockLabels`), and
    both night charts share one time domain, so a stage sits right above the heart rate at the same moment.
  - *In progress:* one rule for every view (now `DashboardWording.activityInProgress`, by the time today's steps were
    read; at the time of this pass it was the clock now, `DashboardDates.nowHour()`). Today's Activity contributor bars are faded,
    never amber or red. Trends steps call today's bar "so far" and fade it. The fade is 45% in light mode and 70% in dark
    mode (`inProgressOpacity`), because orange at 45% on the dark track turned brown. A Mac summary is judged at the time
    the Mac wrote it, so a stale 08:02 snapshot reads "In progress", not a red "Low". An old Mac summary's title is its day,
    not "Today", and its banner has a "Show this phone's data" button.
  - *Scores trend:* each row has its own domain, clamped at 0, with today's in-progress Activity left out of it (on the first morning, with no finished score, today's sets it). A partial
    score outside the row is said only in the title ("7 so far"). Both ends of each row are labelled (0.6.0: with only the lower
    end labelled, the 30 and 20 of two rows read as one scale), and the caption says "out of 100". The rules and words are
    `ScoreTrend` in RingDiaryCore.
  - *Wording:* "22:59 → 05:35 · 6h 36m in bed" next to "Asleep 6h 29m", so the morning note's night length and the time
    asleep are both labelled. "From this phone" as the note's author line. Stage times are short ("7m", "1h 50m"), and so
    were their targets ("1h–1h 50m"; since then the guides are Deep "16%+" and REM "20%+" of the time asleep, where the
    Sleep score gives them full marks, Light "3h+" and Awake "under 30m", written "< 30m" on the Mac's page); the Mac's
    `Wording.duration` is unchanged. Since then every length of time on the phone has a gap between a number and its unit
    ("0 m", "1 h 50 m", "Asleep 6 h 29 m", "3 h+"), because "0m" read as "Om": `Wording.unitGap`, a no-break space, so a
    length never breaks over two lines. The note and the Sleep line arrive worded ("7h 54m", from the phone's own scoring
    or the Mac) and get the gap where they are shown (`Wording.spacedDurations`); what is stored, and the Mac's page, keep
    their form. A missing vital says "No reading" (today's
    stress: "Not yet today"), not a bold dash. Each vital has a symbol in its colour. A trend whose last value is not the
    last day says the day ("15 Nov · 39"). The import result is "Added 18,240 readings from your Mac's backup." The
    app-expiry line uses the 24-hour clock.
  - *Sample mode:* `DashboardDates.fixedNow` makes the app's "now" 08:15, the same as the simulator's status bar.
  - *Tests changed:* the phone note's author line (`PhoneSyncTests`) and the deep-sleep target text (`DashboardTests`).
    New tests cover `shortDuration`, the stage targets and the 24-hour expiry line.
- **Not built:** `.scrollEdgeEffectStyle` (it needs the iOS 26 SDK, and the bar already sits on the page colour), the
  "usual" text label on the trend bands (the captions already say what the band is), `accessibilityChartDescriptor`,
  and the phone-first Setup path (P10, by the rule above: Setup got the visual refresh only).
- **Wording:** Settings is now the Ring tab. So the Mac-stopped note says "(the Ring tab)", the lost-folder message says
  "Open the Ring tab", and the reminder is "Morning reminder". The changed `DashboardTests` line checks "the Ring tab".
  Besides `noteAuthor`, that is the only edit to an existing test. New tests cover the new wording helpers.

---

## 8. Dark green (November 2026)

The owner asked for dark green in place of black. In dark mode these surfaces are now a very dark green:

| Token | Before | Now |
|---|---|---|
| `Surface.page` | `#0F1012` | `#0B1A13` |
| `Surface.card` | `#18191C` | `#12261C` |
| `Surface.hairline` | `#2A2C30` | `#24392E` |
| `Surface.track` | `#26282C` | `#1F3329` |
| `Surface.prominent` | `#2C2E33` | `#1E3A2C` |

- Light mode keeps its warm page and white card. Of its tokens only the prominent button's fill changed, from `#17181A`
  to a deep green, `#14352A`.
- No metric, stage, status or ink colour changed. On the new card every text colour is 5.2:1 or more (the table in 2.1)
  and every mark colour (metric, stage and status, at full strength) is 3.2:1 or more. Readiness and "good" are green
  too: they are 7.42:1 on the card. `Ink.primary` and `Ink.secondary` are also drawn on `Surface.track` (the calibrating
  pill, an explainer's "Yours" box, the setup step numbers). In dark mode the track is lighter than the card, and they
  are 5.2:1 or more on it. In light mode both are 4.5:1 or more on the track (`Ink.secondary` light was darkened
  from `#6B6D72` to `#67696E` for this).
- This sets rule 2 (section 0, "Everything else is greyscale") aside for surfaces. In dark mode the page, the cards, the
  hairlines (card edges, gridlines, dividers) and the empty tracks are dark green, and the prominent button is green in
  both modes while it is enabled (section 7), no longer one of the "black buttons" of section 1. Marks and text keep
  their colours.
- The tint stays monochrome ink (section 1). The prominent button has had a fill of its own since the design pass
  (section 7); that fill is what turned green.
- The launch screen has the page's colour in both modes: `LaunchBackground` in the asset catalogue, named by
  `UILaunchScreen` in `Config/Info.plist`.
- The Mac's dashboard keeps its own dark colours (`dashboard_template.html`). In light mode the two still share the page,
  card and line colours.
- The tab bar, the menus, the 7/30 picker and the folder picker are drawn by iOS. Of the two bars, the app sets a
  background colour only for the navigation bar (`Surface.page`), none for the tab bar.
- `tests/test_app_colours.py` checks this against `Shared/Palette.swift`: the token list and the contrast table in 2.1, the
  table above (its "Now" column, and the three "Before" values that the Mac's dashboard still has), the green surfaces,
  the marks, the greys on the track, the button's label and the launch colour.
