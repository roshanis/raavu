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


def test_only_the_owner_approves_md_changes_and_only_on_github():
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    assert "## Changes to `.md` files" in agents
    rule = " ".join(agents.split("## Changes to `.md` files")[1].split("\n## ")[0].split())
    for words in ("Only Roshan (`@roshanis`, the repository owner) can approve a change to a `.md` file, "
                  "and only on GitHub.",
                  "every `.md` file in the repository",
                  "A yes in a chat or in another app does not count.",
                  "does not merge before that approval is on it",
                  "No agent gives this approval or writes it for Roshan."):
        assert words in rule, words


def test_the_readme_names_what_settings_offers():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    page = (ROOT / "ios" / "RingDiary" / "RingDiary" / "SettingsPage.swift").read_text(encoding="utf-8")
    # A section on the Settings page and its line in the README go together.
    for section, words in [("DoctorReportSection()", "report for your doctor"),
                           ("AllDaysSection()", "all your days in one file"),
                           ("BackupSection(", "phone backups")]:
        assert section in page, section
        assert words in readme, words
