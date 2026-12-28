#!/usr/bin/env python3
"""Reads the result files of the Android app's emulator tests and fails unless every test passed.

Gradle calls a run a success when it had no test at all or skipped every one, so the Android check on GitHub
asks this afterwards.

    python tools/count_android_tests.py android/app/build/outputs/androidTest-results/connected
"""
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def count(folder):
    """How many tests passed, failed and were skipped, in all result files under `folder`."""
    passed = failed = skipped = 0
    for file in sorted(Path(folder).rglob("TEST-*.xml")):
        for case in ET.parse(file).getroot().iter("testcase"):
            if case.find("failure") is not None or case.find("error") is not None:
                failed += 1
            elif case.find("skipped") is not None:
                skipped += 1
            else:
                passed += 1
    return passed, failed, skipped


def main(folder):
    passed, failed, skipped = count(folder)
    print(f"emulator tests: {passed} passed, {failed} failed, {skipped} skipped")
    return 0 if passed and not failed and not skipped else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: count_android_tests.py FOLDER")
    sys.exit(main(sys.argv[1]))
