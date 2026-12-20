"""The standing rule for every pull request (tests and README) is written where agents and people read it,
and the README names the features the app has."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_the_rule_for_every_pull_request_is_in_both_rule_files():
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    contributing = (ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    for text in (agents, contributing):
        assert "## Every pull request: README and tests" in text
        assert "README.md" in text and "CHANGELOG.md" in text
    for agent in ("Antigravity", "Codex", "Claude"):
        assert agent in agents


def test_the_cross_review_rule_is_in_both_rule_files():
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    contributing = (ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    for text in (agents, contributing):
        assert "## Cross-review before merge" in text
        for tag in ("[Antigravity review]", "[Codex review]", "[Claude review]"):
            assert tag in text, tag
    assert "| Google Antigravity | Codex and Claude |" in agents
    assert "| Codex | Google Antigravity and Claude |" in agents
    assert "| Claude | Google Antigravity and Codex |" in agents
    assert "only\n  the repository owner may waive a missing review" in agents or "waive a missing review" in agents


def test_the_readme_names_what_the_ring_tab_offers():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    ring_screen = (ROOT / "ios" / "RingDiary" / "RingDiary" / "RingScreen.swift").read_text(encoding="utf-8")
    # A section in the Ring tab and its line in the README go together.
    for section, words in [("DoctorReportSection()", "report for your doctor"),
                           ("BackupSection(", "phone backups")]:
        assert section in ring_screen, section
        assert words in readme, words
