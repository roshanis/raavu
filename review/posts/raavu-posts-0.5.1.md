# Raavu posts for 0.5.1 (draft for review)

Numbers counted on 19 Dec 2026 from raavu main 1f18f1b (= v0.5.1) plus the older private repo's history. Sources are listed at the end.

---

## 1. X thread (15 posts, each under 280 characters)

1/ I've been building Raavu, a smart ring app, for about five weeks. Version 0.5.1 is on TestFlight today. This thread is the technical story: how it was built, how it's tested, and the rules it lives by.

2/ It started with a cheap Colmi R09 ring and no app I trusted with my data. The first problem was getting the ring's data to map correctly. The ring speaks its own Bluetooth language, and early on we read parts of it wrong.

3/ Some early bugs: my Mac paired the ring as an input device, so it would not connect for two days. Skin temperature came back as three packets and we kept only the first. Steps looked wrong next to Apple Health until we fixed when they were read.

4/ For the decoder, three AI agents each wrote one from the same two spec documents, without seeing each other. We compared them on 22,058 generated inputs, settled every disagreement from the spec, then checked against 115 real captures from my ring.

5/ Three AI tools work on the code. Claude is my coordinator: it plans, builds, and does all the merges. OpenAI Codex and Google Antigravity review every pull request. Nothing merges until both have reviewed it.

6/ With three agents in one repo, we needed written rules. AGENTS.md says what every agent must do. Every PR adds tests and updates the README. The repo has 25 .md files, about 95,000 words. Most of what I contribute is in those files.

7/ The most important file is PROMISES.md: 42 rules the app must always keep. Scores are whole numbers from 0 to 100 or blank. A missing reading never counts as a zero. The same data always gives the same score. Each one is checked by tests, many with random data.

8/ Tests: about 3,500 of them. 1,834 in Python and about 1,680 in Swift. Of roughly 110,000 lines of code, about half are tests. The Python code is the reference copy. The iPhone app's Swift has to match it on the same shared test files.

9/ We also run a chaos loop. A test plays a bad ring: lost packets, damaged replies, impossible values, syncs cut off halfway. 11 rules must hold every round. It has found 4 real bugs so far, including calories being saved 10 times too small.

10/ Design choices: your heart rate, HRV and skin temperature are compared with your own usual, never with other people. Every raw reply from the ring is kept, so old data can be decoded again if we fix a bug. The ring's clock is only set after the history is read.

11/ Ask Raavu uses Apple Intelligence on the phone. The AI picks what to look up. Plain code does the math. The answer is checked against the real numbers before you see it. AI never sets a score.

12/ New in 0.5: personal experiments. Try a habit for 14 or 28 days, like no late caffeine, and see how your nights change. And a steps chart inspired by Minard's 1869 map of Napoleon's march to Moscow. The band gets wider when you walk more.

13/ Data stays on your phone. No account, no server, no ads. The app has no network code, and a test checks it. Backups and Apple Health are off unless you turn them on. Storage is small: from simulated data, we estimate about 18 to 25 MB a year, under 300 MB over ten years.

14/ So far: about 700 commits, 230+ pull requests, 150+ merged. The code is open source under MIT. Raavu is a wellness app.

15/ Rashmy Nair, my wife, is our Product Director and shapes the design. Raavu 0.5.1 is on TestFlight. You need a Colmi R09 and a ring sizer. Message me if you want to try it. Code: github.com/roshanis/raavu

---

## 2. X article (long form)

**Title:** How I'm building Raavu, a smart ring app

I wanted the things a smart ring tells you about sleep and recovery, without handing my sleep and activity data to a company. So about five weeks ago I bought a Colmi R09, an inexpensive ring, and started building my own app. It is called Raavu. Version 0.5.1 is on TestFlight now.

**Getting the ring to talk**

The ring speaks its own Bluetooth language, and the first weeks were about reading it correctly. Some of it went wrong. My Mac paired the ring as an input device, and for two days it would not connect at all. Skin temperature arrived as three packets, one per day, and the app kept only the first, so it showed no temperature. Steps looked wrong next to Apple Health. The app was showing a number that was hours old.

For the decoder that turns the ring's bytes into numbers, first we wrote two documents: what each byte means, and what the decoder must do. Then three AI agents each wrote a decoder from those documents alone, in separate sessions, without seeing each other's code. We ran all three on 22,058 generated inputs. Every disagreement was settled by going back to the documents, and where the documents were silent, the choice is written down. The final version was checked against 115 real captures from my ring.

**Three AI tools, one coordinator**

Claude is my coordinator. It plans the work, writes most of the code, and does all the merges. OpenAI Codex and Google Antigravity review every pull request, and they open their own too. Nothing merges until both have reviewed it. For a release they also check that the tag and the build point at the right commit.

**The rule files**

With three agents in one repo, I needed rules they all follow. The repo has 25 Markdown files, about 95,000 words. AGENTS.md is the rulebook: never touch main directly, every PR adds tests and updates the README, the iPhone app is the product. PROTOCOL.md describes the ring. SCORES.md explains every score. PRIVACY.md lists every file the app keeps. ACCURACY.md says plainly what the numbers are and are not. Most of what I contribute is in these files. The AI tools write the code. I write the rules and the design.

**42 promises**

PROMISES.md is the one I care about most. It lists 42 rules the app must always keep, whatever the ring sends. A few of them: every score is a whole number from 0 to 100, or blank. A missing reading is left out, never counted as a zero. The same data always gives the same score. Every raw reply from the ring is kept. Changing a promise needs my approval in writing, plus new tests in the same pull request. One promise is still being fixed, and the file says so.

**How we test**

There are about 3,500 tests: 1,834 in Python and about 1,680 in Swift. Of roughly 110,000 lines of code, about half are tests. The Python code is the reference copy of every rule. The iPhone app, written in Swift, must give the same answers on the same shared test files. Many promise tests use random data: thousands of made-up months of sleep and heart rate, with gaps, zeros and odd values, to see whether any rule breaks.

**The chaos loop**

The chaos loop tests what happens when the ring misbehaves. It plays a bad ring: packets lost or damaged, readings no body can produce, syncs cut off halfway, the same night sent twice. After every round, 11 rules must still hold, such as "a reading the phone has saved is never lost" and "the database file is never damaged". It has found 4 real bugs. One: when the first packet of an activity reply went missing, calories were saved ten times too small and replaced the right values. Another: a heart rate of 1 could be saved and become your resting heart rate. Both are fixed, and each has a test so it can't come back.

**Design decisions**

- Resting heart rate, HRV and skin temperature are compared with your own usual, never with other people.
- Every raw reply from the ring is saved before it is decoded. If we ever find a decoder bug, old data can be decoded again.
- The ring's clock is set only after its history has been read, so a clock change can't scramble stored readings.
- Ask Raavu uses Apple Intelligence on the phone. The AI picks what to look up, plain code does the math, and the answer is checked against the real numbers before you see it. AI never sets a score.
- Raavu is a wellness app, and the wording stays that way.

**What's new in 0.5**

Personal experiments: pick a habit, like late caffeine or a morning walk, for 14 or 28 days, tag your days, and see how your nights change with it and without it. And a new steps chart, the day ribbon, inspired by Charles Minard's 1869 map of Napoleon's march to Moscow. The band gets wider in the hours you walk more. Rashmy Nair, my wife, joined as Product Director and is shaping the design.

**Privacy**

Everything lives on your phone. There is no account, no server and no ads, ever. The app has no network code at all, and a test checks that it stays that way. Backups and Apple Health are off unless you turn them on. The data is small: from simulated data, we estimate about 18 to 25 MB a year, under 300 MB over ten years. The code is open source under the MIT license.

So far that's about 700 commits and more than 230 pull requests, over 150 of them merged.

**Try it**

Raavu 0.5.1 is on TestFlight. You need a Colmi R09 and a ring sizer to get the right fit. Message me and I'll send you a link. The code is at github.com/roshanis/raavu.

---

## 3. LinkedIn (replaces the first draft)

Raavu, the smart ring app I've been building, is now at version 0.5.1 and on TestFlight.

Some news first. My wife, Rashmy Nair, has joined as Product Director and is shaping the design.

What's new in 0.5:
• Personal experiments. Try a habit, like no late caffeine, for two or four weeks and see how your own nights change with it and without it.
• New charts. One of them, the day ribbon, is inspired by Charles Minard's 1869 map of Napoleon's march to Moscow. The band gets wider in the hours you walk more.

How it's built:
• Three AI tools. Claude is my coordinator: it plans, builds and does all the merges. OpenAI Codex and Google Antigravity review every pull request. Nothing merges until both have reviewed it.
• Written rules. The repo has 25 Markdown files, about 95,000 words, including a rulebook that every agent follows. That's where most of my work goes. The AI tools write the code. I write the rules and the design.
• 42 promises. Rules the app must always keep, like "a missing reading never counts as a zero" and "the same data always gives the same score". Each one has tests.
• About 3,500 tests. Of roughly 110,000 lines of code, about half are tests.
• A chaos loop. A test that plays a bad ring: lost packets, damaged replies, impossible values, syncs cut off halfway. It has found 4 real bugs so far, including calories being saved ten times too small. All fixed, each with a test so it stays fixed.

It was hard at first. The ring speaks its own Bluetooth language, and in the first weeks we read parts of it wrong. So we rebuilt the decoder: three AI agents wrote one each from the same spec, we compared them on 22,058 inputs, and then checked against real readings from my ring.

Still true: your data stays on your phone. No account, no server, no ads, ever. It's small, too: from simulated data, about 18 to 25 MB a year. The code is open source. And Raavu compares your heart rate, HRV and skin temperature with your own usual, never with anyone else.

Raavu runs on the Colmi R09, an inexpensive ring. You'll need the ring and a ring sizer. If you'd like to try it on TestFlight, message me and I'll send you a link.

---

## Sources for every number

| Claim | Where it comes from |
|---|---|
| 0.5.1 | `MARKETING_VERSION = 0.5.1` in the Xcode project; tag v0.5.1 = 1f18f1b |
| About five weeks | First commit 16 Nov 2026 (old private repo); ring bought 13 Nov |
| 22,058 inputs, 3 agents, 115 real captures | docs/PROVENANCE.md |
| Mac paired as input device; temperature in 3 packets; steps freshness | docs/PROTOCOL.md §9, project notes from 16–17 Nov |
| 25 .md files, ~95,000 words | `git ls-files '*.md'` (25 files, 95,559 words incl. CHANGELOG) |
| 42 promises | docs/PROMISES.md, IDs S, N, R, D, P, V, W |
| 1,834 Python tests | `pytest --collect-only` on 1f18f1b |
| ~1,680 Swift tests | count of `func test…` in Swift test files |
| ~110,000 lines, about half tests | Swift 78,404 (34,824 in tests) + Python 31,578 (19,925 in tests) = 109,982, 54,749 test lines |
| Chaos loop: 11 rules, 4 bugs | docs/CHAOS.md, rules C1–C11, findings table |
| 18–25 MB a year, under 300 MB in 10 years | docs/FAQ.md storage table: 180–250 MB over 10 years, estimated from synthetic simulations (a real phone's database has not been measured yet) |
| ~700 commits | 288 (old repo) + 408 (raavu) |
| 230+ PRs, 150+ merged | 122 PRs in raavu + 112 in the old repo; merged counted from merge commits (some merges were done locally) |
| Minard day ribbon, experiments | CHANGELOG.md, docs/SCORES.md |
