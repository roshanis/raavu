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
    def read(name):
        return (ROOT / name).read_text(encoding="utf-8")

    agents = read("AGENTS.md")
    heading = "## Changes to `.md` files"
    rule = " ".join(agents.split(heading + "\n")[1].split("\n## ")[0].split())
    for words in ("Only the repository owner (`@roshanis`) can approve a change to a `.md` file, and only on GitHub.",
                  "binds every coding agent, Claude included",
                  "every `.md` file, `README.md`, `CHANGELOG.md` and this file too",
                  "adding, editing, renaming or deleting it",
                  "an approving review by the owner, or a comment in the owner's own words that approves its `.md` changes",
                  "A yes in a chat or in another app does not count.",
                  "changes what the pull request does to any `.md` file, it needs a new approval",
                  "No `.md` change reaches `main` without this approval, by a pull request, a release or a direct push.",
                  "Claude checks for it right before merging",
                  "unclear who wrote it or what it approves, Claude waits and asks the owner",
                  "No agent gives this approval or writes it for the owner.",
                  "every agent comment says which agent wrote it",
                  "never counts as the owner's approval"):
        assert words in rule, words
    merging = " ".join(agents.split("## Cross-review before merge\n")[1].split("\n## ")[0].split())
    assert "after the owner's approval on GitHub when a `.md` file changes" in merging
    assert heading in read("CONTRIBUTING.md")
    assert "owner-only approval on GitHub for every `.md` change" in read("README.md")


def test_the_readme_names_what_settings_offers():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    page = (ROOT / "ios" / "RingDiary" / "RingDiary" / "SettingsPage.swift").read_text(encoding="utf-8")
    # A section on the Settings page and its line in the README go together.
    for section, words in [("DoctorReportSection()", "report for your doctor"),
                           ("AllDaysSection()", "all your days in one file"),
                           ("BackupSection(", "phone backups")]:
        assert section in page, section
        assert words in readme, words
