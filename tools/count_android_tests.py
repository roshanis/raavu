#!/usr/bin/env python3
"""Reads the result files of the Android app's emulator tests and fails unless every test passed.

Gradle can call a run a success when it had no test at all or skipped every one, so the Android check on
GitHub asks this afterwards. It also names each failed test with the start of its reason, because Gradle's log
doesn't and its report is gone with GitHub's machine.

    python tools/count_android_tests.py android/app/build/outputs/androidTest-results/connected
"""
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

REASON_LINES = 40
LINE_WIDTH = 300


def read(folder):
    """All test cases in the result files under `folder`, and the names of the files that can't be read."""
    cases, unreadable = [], []
    for file in sorted(Path(folder).rglob("TEST-*.xml")):
        try:
            cases += ET.parse(file).getroot().iter("testcase")
        except (ET.ParseError, OSError, LookupError, ValueError):  # broken, locked, or in an unknown encoding
            unreadable.append(file.name)
    return cases, unreadable


def reasons(case):
    """The failure and error elements of a test case: none when it passed or was skipped."""
    return [*case.findall("failure"), *case.findall("error")]


def count(cases):
    """How many tests passed, failed and were skipped."""
    failed = sum(1 for case in cases if reasons(case))
    skipped = sum(1 for case in cases if not reasons(case) and case.find("skipped") is not None)
    return len(cases) - failed - skipped, failed, skipped


def plain(text):
    """One line that GitHub only shows. It would act on `##[...]` anywhere in a line."""
    line = "".join(char if char.isprintable() else " " for char in text).replace("##[", "# #[")
    return line if len(line) <= LINE_WIDTH else line[:LINE_WIDTH] + " (cut)"


def describe(case):
    """The lines to print for a failed test. The bar keeps GitHub from acting on a line that starts with `::`."""
    lines = [f"FAILED {plain(str(case.get('classname')) + '.' + str(case.get('name')))}"]
    for reason in reasons(case):
        text = (reason.text or "").strip() or (reason.get("message") or "").strip() or "(no reason given)"
        given = text.splitlines()
        lines += [f"    | {plain(line)}" for line in given[:REASON_LINES]]
        if len(given) > REASON_LINES:
            lines.append(f"    | ({len(given) - REASON_LINES} more lines)")
    return lines


def main(folder):
    cases, unreadable = read(folder)
    passed, failed, skipped = count(cases)
    for case in cases:
        if reasons(case):
            print("\n".join(describe(case)))
    for name in unreadable:
        print(f"UNREADABLE {plain(name)}")
    print(f"emulator tests: {passed} passed, {failed} failed, {skipped} skipped")
    return 0 if passed and not failed and not skipped and not unreadable else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: count_android_tests.py FOLDER")
    sys.exit(main(sys.argv[1]))
