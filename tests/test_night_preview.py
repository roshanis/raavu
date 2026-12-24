"""Before you go to bed (issue 85): the docs name the limits the code uses, and the page keeps and sends nothing."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CODE = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/NightPreview.swift").read_text()
SHEET = (ROOT / "ios/RingDiary/RingDiary/NightPreviewSheet.swift").read_text()


def _number(name):
    return int(re.search(rf"static let {name} = (\d+)", CODE)[1])


def test_the_docs_name_the_limits():
    text = (ROOT / "docs/SCORES.md").read_text().split("## Before you go to bed")[1].split("\n## ")[0]
    assert f"last {_number('historyDays')} days" in text
    assert f"needs {_number('minimumHistory')} of them, and {_number('minimumNights')} that began within {_number('window')} minutes" in text
    assert f"last {_number('checkedMornings')} mornings" in text


def test_it_stores_and_sends_nothing():
    for word in ("UserDefaults", "URLSession", ".write(", "FileManager"):
        assert word not in CODE and word not in SHEET, word
    # Read only when its page opens, from days scored like every other page's.
    store = (ROOT / "ios/RingDiary/RingDiary/PhoneRingStore.swift").read_text()
    body = store[store.index("func previewNights("):]
    body = body[:body.index("\n    }\n")]
    assert "guard !syncing" in body and "basis: d.scores.readinessBasis" in body
