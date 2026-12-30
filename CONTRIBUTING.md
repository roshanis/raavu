# Contributing to Raavu

Thank you for wanting to help. This is a small hobby project about a cheap
smart ring and the health readings it stores, so it has a few rules that
protect the people who use it. Please read them before you open a pull request.

## How to send a change

You never need write access to this repository. Every change comes in from
your own copy (a fork):

1. Fork the repository on GitHub, then clone your fork.
2. Make a new branch from the latest `main`.
3. Make your change, with tests where it changes behaviour.
4. Run the tests (see below).
5. Commit with a sign-off (see below) and push the branch to your fork.
6. Open a pull request against `main` here and fill in the template.

A maintainer reviews every pull request. The first time you contribute, the
automatic checks wait until a maintainer starts them. That is normal.

## Sign your work (DCO)

Every commit must carry a `Signed-off-by:` line with your name and an email
address you control (GitHub's noreply address is fine). It says you agree to
the [Developer Certificate of Origin](https://developercertificate.org/):
in short, you wrote the change, or have the right to send it, and it may be
published under this project's MIT license.

Add the line with `-s`:

```
git commit -s -m "Explain the change"
```

To sign commits you already made on your branch:

```
git rebase --signoff main
git push --force-with-lease
```

A pull request with an unsigned commit cannot be merged.

## Never commit these

The repository is public and its history is permanent. Never add, in code,
tests, screenshots, logs, issues or pull request text:

- real health readings of any person (heart rate, HRV, SpO2, temperature,
  sleep, steps, stress, battery history), or any database, backup, export or
  log made from a real ring (`ring.db`, `backups/`, `exports/`, `logs/`,
  `tests/vectors-private/`);
- device identifiers: a ring's Bluetooth address, a CoreBluetooth UUID, a
  ring's advertised name (`R09_` followed by four characters);
- home-folder paths, personal names, email addresses or phone numbers (the one
  exception is the company's public address, `info@missiontheorylabs.com`, which
  the app shows);
- Apple team ids, bundle ids, provisioning profiles, API keys or any other
  secret.

Use only made-up data in tests and screenshots. `reference/demo_data.py` and the
`tools/make_*` scripts make synthetic data for you.

If you commit one of these by mistake, do not just delete it in a later
commit: tell a maintainer, privately if it is sensitive, so the history can be
fixed before it merges.

## Changes that talk to the ring

Some commands can damage a ring or wipe its data (power off, factory reset,
firmware commands). Every packet the Python code writes to the ring goes
through `reference/ring_guard.py`, and the iPhone app has the same guard in
`ios/RingKit/Sources/RingGuard`. See [SECURITY.md](SECURITY.md).

If your change adds, removes, reorders or changes the bytes of any command
sent to the ring, or changes the guard, say so plainly at the top of the pull
request. These changes need extra review and are never merged without a
test on a real ring by a maintainer.

## Every pull request: README and tests

Every pull request adds or updates tests for what it changes, so each new function is run by a test, and updates `README.md` (plus `CHANGELOG.md` and the matching page in `docs/`) when it changes something a person can see or use. A pull request without these is sent back.

## Cross-review before merge

Pull requests written by a coding agent (Google Antigravity, Codex, or Claude) are reviewed by the other two coding agents before Claude merges them into `main`, using `[Antigravity review]`, `[Codex review]`, and `[Claude review]` comments on the pull request. See [AGENTS.md](AGENTS.md).

## Changes to `.md` files

Only the repository owner can approve a change to a `.md` file, and only on GitHub, on the pull request. [AGENTS.md](AGENTS.md) says what counts.

## The Mac code is frozen

The iPhone app is the product. The Python in `reference/` is kept as the
reference copy the phone is tested against, plus a spare manual Mac
sync. The Mac-only extras (automatic morning sync, iCloud Drive copy,
dashboard page, Mac morning note and others) were removed. Please do
not add features that only work on the Mac; bug and safety fixes are
welcome. `AGENTS.md` lists which files are the reference copy.

## Running the tests

Python 3.11 or 3.12:

```
python -m venv .venv
.venv/bin/python -m pip install -r requirements-dev.txt
.venv/bin/python -m pytest -q
```

The tests do not need a ring or a Mac; a stand-in replaces Bluetooth.

The iPhone app's Swift packages have their own tests:

```
cd ios/RingKit && swift test
cd ios/RingDiaryCore && swift test
```

To build the app itself you need Xcode and your own Apple developer team. Copy
`ios/RingDiary/Config/Local.xcconfig.example` to `Local.xcconfig` and fill in
your own team and bundle id. That file is ignored by git: never commit it.

## Wording

The app is a wellness tool, not a medical device. Do not add text that
diagnoses, treats or warns of an illness, or that claims the readings are
medically accurate. Describe only what the code really does.

## AI-assisted changes

You may use AI coding tools. You are still the author: you sign off the
commit, you must understand the change, and you must have checked it.
Coding agents must also follow [AGENTS.md](AGENTS.md).

## Reporting a security problem

Please do not open a public issue. Follow [SECURITY.md](SECURITY.md).

## License

By contributing you agree that your contribution is licensed under the
[MIT License](LICENSE) of this project.
