# FAQ: the app and how it was built

Questions people ask about the app and how it was built, with short answers. Numbers were counted on 13 Dec 2026, from this repository and the private one the project started in. For how to use the app, see [IPHONE.md](IPHONE.md) and [PRIVACY.md](PRIVACY.md).

## The ring and the app

**What is the app called?** Raavu.

**Which ring?** A Colmi R09, about $35. No screen. It records heart rate, HRV, SpO2, skin temperature, steps and sleep. The app reads up to 7 days of history over Bluetooth.

**Why not use the ring's own app?** It's poorly rated. QRing, the app that comes with these rings, had about 2.6 stars on the US App Store when I checked.

**What does the app do?** Readiness, Sleep and Activity scores out of 100, each with a one-line reason. Sleep stages, sleep debt, and 7 and 30 day trends against your own normal. Also a widget, Apple Health export, a signal meter to find the ring, backups, and a notice when 3 nights in a row are off your usual.

**How should Raavu feel to use?** You should be able to check your readings and put your phone away. The [core design principles](ARCHITECTURE.md#core-design-principles) rule out using anxiety to keep you in the app or bring you back.

**How does Raavu compare readings?** It compares each person with their own history. Resting heart rate, HRV, skin temperature and sleep timing are measured against your own usual. The Sleep score's 7 to 9 hours and the 10,000 steps are still fixed targets. With a cheap sensor, the change from your normal is more useful than the raw number.

**How does the phone talk to the ring?** Bluetooth Low Energy. The ring uses two Bluetooth message formats: short fixed-size commands, and longer variable-length requests and replies for history. The format isn't officially published. We used public protocol notes and our own tests, and wrote it up in `docs/PROTOCOL.md`.

**Android?** Not yet. I use an iPhone. On Android, the open-source Gadgetbridge app already supports Colmi rings.

**Other rings?** Only the R09 is tested. I'm adding support for a spare ring from a different family.

**Mac version?** It started on the Mac, with a Python sync and an offline dashboard. Now the iPhone does everything. The Mac keeps a Python copy of the decoder and the scores as a reference, and a spare manual sync.

## Building it with AI

**Who wrote the code?** The AI tools. Of about 500 commits, about 455 are by Claude and 47 by Antigravity and Codex. I wrote the design and the principles, and I test it on my phone.

**Which AI does what?**

| Tool | What it does |
| --- | --- |
| Claude coordinator | Talks with me, keeps the plan and project notes, starts a thread per task |
| Claude threads | One per feature; write code, tests and docs; open and merge pull requests |
| Google Antigravity | Opens and reviews pull requests; can't merge |
| Codex and Gemini | Review pull requests. Codex also opens them. Claude merges after the reviews |
| Claude on my Mac (Remote Control) | Builds the app, takes Simulator screenshots, installs it on my iPhone |

**How do threads running at the same time not clash?** Big features come as a series of small pull requests, numbered like "Widget 1/3". A thread tells the others before it merges anything into main. Only one job runs on the Mac at a time.

**How does a new thread know what happened before?** Claude keeps project notes, one per topic: ring protocol facts, what's merged, my preferences, the rules. A new thread reads them first.

**How do you make decisions?** When a decision is mine, I get a few options with a recommendation and pick one. I judge by screenshots and by using the app.

**How long did it take?** 31 days from buying the ring (13 Nov) to today (13 Dec). I was travelling for part of that.

**How big is it?** About 76,000 lines of Swift and Python, about 3,300 automated tests, and over 130 merged pull requests.

## Under the hood

**How is the code laid out?** The iPhone app is SwiftUI with a Home Screen widget. Below it are Swift packages: the ring protocol, the decoder, the SQLite database, the sync and the scores. A Python copy on the Mac is the reference. Tests check that the phone gives the same numbers.

**How does data flow?** The ring sends replies over Bluetooth. Each raw reply is saved first, then decoded into readings and nights in a SQLite database on the phone. Scores are worked out from that database. The widget reads a small summary the app puts in the keychain.

**Does the app call the internet?** No. The app has no network code, and a test checks this.

**How does the app get onto your phone?** I'm on a free Apple ID, so Xcode signs the app for 7 days at a time. One script on my Mac does the install, and Claude starts it through Remote Control. The steps:

1. Check the phone on the cable by name, model and a fingerprint of its device ID. Wrong phone, stop.
2. Download the code and check it's the exact commit I approved.
3. Run the Swift tests in a temporary copy. One failure, stop.
4. Build and sign. If the 7-day profile is about to run out, get a new one.
5. Install over the old app without deleting it, so the ring data stays.
6. Write a report: installed or not, the version, the tests and the new end date.

The $99 a year developer account would make the signature last a year.

**How was the install script tested?** It ran against fake versions of Xcode's command-line tools, so every failure path could be tried without a phone. It went through four rounds of review before it ran on the Mac.

**What are promises?** Rules the app must always keep, whatever the ring sends. They cover the scores, the nudge, ring safety, your data, privacy, the display and the wording. They are listed in `docs/PROMISES.md`. Some of them:

- Every score is 0 to 100, or blank.
- A missing reading is left out. It never counts as zero.
- The phone and the Mac give the same numbers.
- The nudge needs 3 off nights in a row, and at least 2 readings off on the same night.

**How are promises checked?** By tests: some run on thousands of random made-up months, with missing nights, zeros and silly numbers, and some use fixed examples on both sides of each threshold. The test map in `docs/PROMISES.md` links each rule to its checks and lists separate device checks for VoiceOver, widget refresh and notifications. If a change breaks a tested promise, the test fails and the change can't merge. The AI tools are told they can't weaken or delete a promise test. Changing a promise needs my OK.

**Why principles?** As the code base got bigger I started using Antigravity and Codex besides Claude. I needed rules between the three agents. So I set up `AGENTS.md` and the principles. Any change has to fit the principles and cannot clash with them. The principles cover autonomy and psychological well-being, comparisons with your own history, privacy, scores from 0 to 100 or blank, careful nudges, keeping every reading, and sending only approved commands to the ring.

**How much space does the data take?** The ring's readings are in one SQLite database on the phone. On a year of made-up sample data that database's readings came to about 4 MB, about 39 bytes a reading. So 10 years of readings is about 40 MB. The saved raw replies from the ring add to that. Some things are kept in separate small files, not in that database: daily tags, morning check-ins, experiments, dreams, corrected sleep times, how scores changed in the last 14 days, and the record of what was sent to Apple Health. The copies Your backups makes include the tags, check-ins and experiments since 0.7.1 and the corrected sleep times since 0.7.6, but not the others. `docs/PRIVACY.md` lists every file.

## Quality and safety

**How do you stop the AI from breaking things?**

- A rules file in the repo (`AGENTS.md`) says only Claude can merge, push to main or change settings.
- Claude, Codex and Antigravity review each other's pull requests. Each change is read in full and tested before it merges.
- Changes to the commands sent to the ring, or to Bluetooth behaviour, need my OK.
- Merges to main need my OK.

**How do you protect the ring?** Only approved commands are sent to it. Some commands can change how the ring pairs or leave a sensor on, so they're never sent.

**How do you test without a ring?** With recorded and made-up replies. Every raw reply from the ring is saved before decoding, so the decoder can re-read old nights after a fix. Recordings from my own ring never go in the repo.

**How was the decoder written?** One agent wrote a spec of the ring's data format. Three other agents each wrote a decoder from that spec without seeing each other's code. We ran all three on 22,058 test inputs and fixed every place they disagreed. Two more agents then tried to break the final version. On my real data it matched the earlier decoder row for row.

**Do you trust AI code reviews?** I have Claude check every point. Gemini once found a real bug in the chart labels, but its fix would have moved every label. Since then I check the screen myself.

**What went wrong?**

The biggest one: for 2 days the ring would not connect. We were working with the ring from the Mac. In the end we found the Mac had paired the ring as an input device, like a mouse or keyboard, and kept holding it. While the Mac held it, the ring stopped showing up. Now the app asks only for the ring's data service. Smaller things:

- Apple's on-phone AI copied my example notes. 17 of 30 test notes passed and I needed 27, so it stayed off by default, and in 0.6.0 it was removed.
- With a free Apple ID the app has to be reinstalled every 7 days.
- GitHub Actions stopped for a while over billing, so tests ran in the cloud and on the Mac.
- Once we hit a usage limit and a thread stopped for 22 hours.

## Privacy, accuracy and wellness

**Where does my data go?** It stays on your phone. There's no account and no server. The app sends data out only if you turn something on: Apple Health export, a backups folder you choose (which can be in iCloud Drive), or a doctor report, a plain data file or the file with all your days, which you share yourself. Your iPhone's own backup (iCloud Backup, or a backup to a computer) is a different thing. It is a setting of the phone, not of the app, and it can include the app's files. Turning off the app's backups folder does not change it.

**What does Claude see in the morning note?** Nothing from the phone. The phone's note uses fixed rules. Earlier I tried a Claude note from the Mac with my own key. It got a few phrases about the night, without the numbers. That Mac feature is removed.

**Why not run the AI on the phone?** I tried Apple's on-device model so nothing would leave the phone. Replies took under 2.5 seconds, but it copied the examples in its instructions. When I took the examples out, it copied the instructions instead. It was a switch, off by default, until 0.6.0 removed it. The note is always the plain one now.

**Is the ring secure?** Not fully. The R09 has no pairing security. Someone nearby with the right software could read its stored history while it isn't connected to your phone. The docs say this.

**How accurate is a $35 ring?** Not well proven. We haven't tested it against medical equipment, and I'm not sure the sleep stages mean much. The app compares you with your own normal, which helps with a cheap sensor.

**Is it a medical device?** No. It's a wellness app. It doesn't diagnose or treat anything. We check the wording against the FDA's general wellness guidance (revised January 2026) and Apple's App Store health rules.

## Cost, business and what's next

**What did it cost?** The ring was about $35. Apple's developer account is $99 a year once I move off the free Apple ID.

**Is it open source?** Yes, MIT, at github.com/roshanis/raavu. Pull requests are welcome. See `CONTRIBUTING.md`.

**What was added last?** A report for your doctor: pick 30, 60 or 90 days and the phone makes a PDF and a FHIR file (the standard format for health records).

**What's next?**

- TestFlight for friends and family.
- Counting reps (squats, push-ups) from the ring's motion sensor.
- A way to ask questions about your data entirely on your phone, following the [on-device AI principles](ARCHITECTURE.md#on-device-ai-principles).
- An accuracy check against a chest strap, with the results published.
- A bedside orb: a small round screen that shows readiness as a colour.

**What would you do differently?** Write the rules for the AI tools on day one: who can merge and what needs my OK. And pay for the Apple developer account early.
