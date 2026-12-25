"""The Tree Ring picture (docs/IPHONE.md, "Your tree ring"): no reading in the picture, covered by Privacy mode, and read
without getting in a sync's way. The shape itself is tested in Swift (TreeRingTests)."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
PAGE = (APP / "TreeRingPage.swift").read_text()


def test_the_picture_is_drawn_without_text():
    drawing = PAGE[PAGE.index("enum TreeRingPicture"):]
    for word in ("Text(", "NSAttributedString", "NSString", "CTLine", ".iso", "readiness", "asleep"):
        assert word not in drawing, word


def test_privacy_mode_covers_the_picture_and_its_sharing():
    page = PAGE[PAGE.index("struct TreeRingPage"):PAGE.index("enum TreeRingPicture")]
    assert "picture\n                    .privacyCover(privacyMode)" in page
    assert page.count("ShareSheet(") == 1
    shown = page.index("if case .done(_, let square, let tall) = state, !privacyMode {")
    shares = [k for k in range(len(page)) if page.startswith("share(square,", k) or page.startswith("share(tall,", k)]
    assert len(shares) == 2 and all(shown < k < shown + 300 for k in shares)


def test_the_tree_ring_and_the_diary_do_not_depend_on_the_last_days():
    """Both are about older nights: a week without the ring must not take the way to them off Trends."""
    trends = (APP / "TrendsScreen.swift").read_text()
    cards = trends[trends.index("func content("):trends.index("// MARK: - Weekend vs weekday sleep")]
    body = trends[trends.index("var body: some View"):trends.index("func content(")]
    for card in ("DreamDiaryCard(", "TreeRingCard()"):
        assert card in body and card not in cards, card
    assert "DreamDiaryModel.shared.load(sample: model.isDemo)" in body, "read by the page: an empty card has no onAppear"
    # With a database of a newer version, Trends shows only that line (docs/IPHONE.md).
    assert body.index("if ring.syncProblem != .dataFromNewerVersion {") < body.index("DreamDiaryCard(")


def test_the_tags_are_read_from_the_calendar_not_from_the_nights():
    """A day without any reading isn't among the nights, and its Travel tag still keeps a trip in one piece."""
    assert "TreeRing(nights, travelDays: tags.days(with: .travel))" in PAGE


def test_a_sync_goes_first_and_nothing_is_kept():
    store = (APP / "PhoneRingStore.swift").read_text()
    body = store[store.index("func treeNights("):]
    body = body[:body.index("\n    }\n")]
    assert body.split("\n")[1].strip() == "guard !syncing else { throw StoreError.busy }"
    assert "let count = min(30, left)" in PAGE, "a month at a time, so that a sync or another page can come between"
    for word in ("write(", "UserDefaults", "FileManager", "temporaryDirectory"):
        assert word not in PAGE, word
