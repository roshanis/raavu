# Rules for coding agents

These rules apply to every coding agent that works on this repository
(for example a coding assistant in an editor), except the one merger named below.
Agents working for outside contributors also follow CONTRIBUTING.md:
they work in the contributor's fork, and every commit is signed off.

## Never merge, never touch `main`

- Do **not** merge any pull request, yours or anyone else's. Not with the
  GitHub website, `gh pr merge`, the API, auto-merge, or a local
  `git merge` followed by a push.
- Do **not** push to `main`, force-push any branch, delete branches or
  tags, or create releases.
- Do **not** change repository settings, branch rules, secrets, deploy
  keys, collaborators, or anything under `.github/`.

Only Claude (Anthropic's coding agent, commits as
`Claude <noreply@anthropic.com>`) tests and merges pull requests here.

## What to do instead

1. Start a new branch from the latest `main`. Use a clear branch name.
2. Commit your change there and push only that branch.
3. Open a pull request against `main` and stop. Say in the description
   what you changed and how you tested it. Describe only what the code
   really does.
4. Leave the pull request open. Claude will review, test and merge it,
   or explain what needs to change.

## Every pull request: README and tests

This applies to every coding agent (Google Antigravity, Codex, Claude)
and to every pull request, however small:

- **Tests.** Add or update tests for everything the change adds or
  alters, so each new function is run by a test and the tests show it
  works. Test behaviour (what goes in, what comes out), not the source
  text. Run the whole suite before you open the pull request and say in
  the description what you ran.
- **README.** Update `README.md` when the change adds, removes or
  changes something a person can see or use. Add a `CHANGELOG.md` entry
  under "Unreleased", and update the page in `docs/` that describes the
  feature.
- **Feature tour.** When the change adds something a person can see or
  use, add its entry to `FeatureTour.swift` in `RingDiaryCore`, with
  `since` set to the version it will be released in. End its line under
  "Added" in `CHANGELOG.md` with `<!-- tour: its-id -->`. When nobody
  using the app can see it, or it is a part of setup, of the tour or of
  "New in Raavu", write `<!-- tour: none, the reason -->`. New people
  then see it in the tour at the end of setup, and everyone else once,
  after the update. `tests/test_feature_tour.py` reads the lines under
  "Added" only. The review checks what it can't see: that a new feature
  has a line there, not under "Changed" or nowhere, that a reason holds,
  and that the entry is true.

A pull request without these is sent back or reworked before it merges.

## Changes to `.md` files

Only the repository owner (`@roshanis`) can approve a change to a `.md`
file, and only on GitHub. This binds every coding agent, Claude included.
It covers every `.md` file, `README.md`, `CHANGELOG.md` and this file too,
and every way of changing one: adding, editing, renaming or deleting it.

- **What counts.** On the pull request, an approving review by the owner, or
  a comment in the owner's own words that approves its `.md` changes, such as
  "I approve the .md changes". GitHub doesn't let anyone approve a pull
  request opened from their own account, so there it has to be the comment.
  The comment counts for this rule, not as a GitHub review. A yes in a chat
  or in another app does not count.
- **What it covers.** The `.md` changes on the pull request at that time. If a
  later push or a conflict fix changes what the pull request does to any
  `.md` file, it needs a new approval. Bringing in `main` without changing
  that does not.
- **Before merging.** No `.md` change reaches `main` without this approval, by
  a pull request, a release or a direct push. Claude checks for it right
  before merging, because agents can get past GitHub's own review rule here.
  If it is missing, or it is unclear who wrote it or what it approves,
  Claude waits and asks the owner.
- **Never by an agent.** No agent gives this approval or writes it for the
  owner. Agents here post from the owner's account, so every agent comment
  says which agent wrote it. An agent's review or a pull request's
  description never counts as the owner's approval.

## Design principles

Apply the [core design principles](docs/ARCHITECTURE.md#core-design-principles)
to every feature. When designing or reviewing a change, check whether it
uses anxiety to bring people back, creates dependency, encourages compulsive
checking or pressures people to stay longer. Reject designs that do any of these.
A design that looks for patterns by itself or repeats an experiment has to ask
the person first.

For AI features, also apply the [on-device AI principles](docs/ARCHITECTURE.md#on-device-ai-principles).

## Promises

`docs/PROMISES.md` lists the rules Raavu must always keep (for example
"every score is 0 to 100 or blank" and "the nudge never shows before 3
nights in a row"): scores, the nudge, ring safety, your data, privacy,
display and wording. `tests/test_promises.py`,
`tests/test_promises_fixed.py`, `tests/test_promises_safety.py` and the phone's
`Promise*Tests` (plus any phone test whose name starts with a promise, such as `test_D3_…`) check
them. A promise without a test yet is on the page's "Waiting for their
tests" line; a new feature adds its promise and its test.

- Never weaken, skip or delete a promise test to make a change pass.
- If a change really needs a promise to change, say so at the top of
  the pull request. It needs the repository owner's OK in a comment of
  their own, and `docs/PROMISES.md` and its tests change in the same
  pull request.
- After a deliberate change to `reference/scores.py` or `reference/body_drift.py`, run
  `tools/make_promise_golden.py` and check the phone's copy gives the
  same numbers.

## Cross-review before merge

No coding agent reviews its own pull request alone. Before Claude merges
any pull request into `main`, it must be reviewed by the other two
agents who did not author it:

| Authored by | Reviewed by |
|---|---|
| Google Antigravity | Codex and Claude |
| Codex | Google Antigravity and Claude |
| Claude | Google Antigravity and Codex |

- Each reviewer posts its findings as a comment on the pull request
  prefixed with `[Antigravity review]`, `[Codex review]`, or
  `[Claude review]`, covering correctness, privacy, tests, and any
  Bluetooth or design-rule impact.
- Every agent thinks for itself. Judge from the code, not from what
  another agent says about it: check a finding before you act on it or
  repeat it, and say so, with the reason, when you disagree.
- Only Claude merges into `main`, after both peer reviews are on the
  pull request (and any blocking findings are resolved or explicitly
  waived by the repository owner), and after the owner's approval on
  GitHub when a `.md` file changes (see "Changes to `.md` files").
- When a reviewer agent does not answer, the pull request waits; only
  the repository owner may waive a missing review, in a comment of
  their own.

## The iPhone app is the product; the Mac code is frozen

The iPhone app (`ios/`) does the whole job on its own. Do **not** add new
features that only work on the Mac. The Python in `reference/` stays for two
reasons only (the folder was called `mac/` until
[Mac trim 3/3]):

- **Reference copy.** These modules are what the phone's Swift is checked
  against, through the golden files (`tools/make_*_golden.py`) and the
  promise tests. Change them only together with the matching Swift and
  the golden files: `reference/parsers.py`, `reference/ingest.py`, `reference/store.py`,
  `reference/scores.py`, `reference/battery_stats.py`, `reference/body_drift.py`,
  `reference/ring_guard.py`, `reference/note_facts.py`,
  `reference/demo_data.py`, and the numbers in `reference/build_dashboard.py`
  (`build_data`, `day_baseline`).
- **Spare manual sync.** `./raavu pin`, `./raavu sync`, `./raavu backup` and
  `./raavu settings` (`reference/raavu.py`, `reference/ring_client.py`, `reference/ring_pin.py`,
  `reference/read_connected.py`, `reference/ring_sync.py`, `reference/settings.py`,
  `scripts/ring_sync.sh`, `scripts/backup_db.sh`) stay as a frozen spare that
  can read the ring's last week from a Mac if the phone app ever cannot. It
  keeps its backups on the Mac only. Ring research tools stay too:
  `tools/probe.py`, `tools/diag.py`, `tools/scan.py`, `tools/unpair_ring.py`
  and `reference/input_listener.py`.

The Mac-only extras were removed: the automatic morning sync and its
helper app, the link logger, the iCloud Drive copy of Mac backups, the
`dashboard.html` page, the Mac morning note, the Mac setup check, CSV
export, the phone-backup importer and `ring_check.sh`.
`scripts/autosync_uninstall.sh` stays for a while so a Mac that installed
the morning sync can take it off. Do not bring any of them back.

For the spare sync, only fix bugs and safety problems. A pull request that
adds a Mac-only feature is sent back.

## Content rules

- Never commit health data, databases, backups, exports or logs.
- Never commit device identifiers (ring MAC address, Bluetooth UUIDs,
  ring names), personal names, email addresses, home-folder paths,
  Apple team ids or API keys. The one exception is the company's public
  address, `info@missiontheorylabs.com`, which the app shows.
- Use only synthetic sample data in tests and screenshots.
- Do not change the order or bytes of commands sent to the ring without
  saying so plainly at the top of the pull request.
