"""The Android check on GitHub builds with the versions the Android project pins, and can only read."""
import re
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import count_android_tests  # noqa: E402

WORKFLOW = ROOT / ".github" / "workflows" / "android.yml"


def _workflow():
    return yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))


def _pinned(name, file, pattern):
    found = re.findall(pattern, (ROOT / "android" / file).read_text(encoding="utf-8"), re.MULTILINE)
    assert len(found) == 1, f"{name}: expected one pinned version in {file}"
    return found[0]


def test_the_workflow_uses_the_versions_the_android_project_pins():
    env = _workflow()["env"]
    assert env["NDK_VERSION"] == _pinned("NDK", "gradle/libs.versions.toml", r'^ndk = "([^"]+)"$')
    assert env["SWIFT_VERSION"] == _pinned("Swift", "swift-engine.gradle.kts", r'^val pinnedSwiftVersion = "([^"]+)"$')
    # What the two downloads are checked against: empty or a pattern, it would let anything through.
    assert re.fullmatch(r"[0-9A-F]{40}", env["SWIFTLY_SIGNER"])
    assert re.fullmatch(r"[0-9a-f]{64}", env["SWIFT_ANDROID_SDK_SHA256"])


def test_the_workflow_runs_for_the_app_and_the_shared_swift_code_and_only_reads():
    data = _workflow()
    triggers = data.get("on", data.get(True))  # YAML 1.1 reads a bare `on` as true
    wanted = {"android/**", "ios/RingKit/**", "ios/RingDiaryCore/**", ".github/workflows/android.yml",
              "tools/count_android_tests.py"}
    assert set(triggers) == {"pull_request", "push"}
    # Exactly these keys: another filter could keep it from running.
    assert set(triggers["pull_request"]) == {"paths"}
    assert set(triggers["push"]) == {"branches", "paths"}
    assert set(triggers["pull_request"]["paths"]) == wanted
    assert set(triggers["push"]["paths"]) == wanted
    assert triggers["push"]["branches"] == ["main"]
    assert data["permissions"] == {"contents": "read"}
    assert list(data["jobs"]) == ["android"]
    assert "permissions" not in data["jobs"]["android"]  # it would replace the one above
    assert "secrets." not in WORKFLOW.read_text(encoding="utf-8")


def _commands():
    """Every command of the job, one per line: without comment lines, and with continued lines joined."""
    text = "\n".join(step.get("run", "") for step in _workflow()["jobs"]["android"]["steps"])
    joined = re.sub(r"[ \t]*\\\n[ \t]*", " ", text)
    return [line.strip() for line in joined.splitlines() if line.strip() and not line.strip().startswith("#")]


def test_no_android_step_can_be_skipped_or_fail_quietly():
    data = _workflow()
    job = data["jobs"]["android"]
    assert "defaults" not in data and "defaults" not in job and "env" not in job
    assert "if" not in job and "needs" not in job and not job.get("continue-on-error")
    for step in job["steps"]:
        assert "if" not in step and "shell" not in step and "env" not in step and not step.get("continue-on-error")
    commands = _commands()
    assert not [line for line in commands if "||" in line or re.search(r"\bset \+|\bexit\b(?! 1$)|\bif false\b", line)]


def test_the_android_check_runs_every_test_and_release_check():
    commands = _commands()
    start = commands.index('gpg --status-fd 1 --verify "$archive.sig" "$archive" | tee signature.txt')
    assert commands[start + 1] == 'grep -q "^\\[GNUPG:\\] VALIDSIG .* $SWIFTLY_SIGNER\\$" signature.txt'
    assert "set -o pipefail" in commands[:start]
    installs = [line for line in commands if "swift sdk install" in line]
    assert len(installs) == 1 and installs[0].endswith(' --checksum "$SWIFT_ANDROID_SDK_SHA256"')
    for wanted in (
        '"$SWIFTLY_BIN" run "+$SWIFT_VERSION" swift test --package-path android/engine',
        "./gradlew --no-daemon :app:testDebugUnitTest :app:assembleRelease :app:bundleRelease"
        " :app:verifyReleaseManifestPrivacy :app:verifyReleaseApkArtifacts :app:verifyReleaseBundleArtifacts"
        " :app:assembleDebugAndroidTest",
        "./gradlew --no-daemon :app:connectedDebugAndroidTest",
        "python3 ../tools/count_android_tests.py app/build/outputs/androidTest-results/connected",
    ):
        assert commands.count(wanted) == 1, wanted


PASS = '<testcase name="a" classname="T"/>'
SKIP = '<testcase name="b" classname="T"><skipped/></testcase>'
FAIL = '<testcase name="c" classname="T"><failure>no</failure></testcase>'
ERROR = '<testcase name="d" classname="T"><error>no</error></testcase>'


@pytest.mark.parametrize("cases, counts, code", [
    (PASS + PASS, (2, 0, 0), 0),
    ("", (0, 0, 0), 1),
    (SKIP + SKIP, (0, 0, 2), 1),
    (PASS + SKIP, (1, 0, 1), 1),
    (PASS + FAIL, (1, 1, 0), 1),
    (PASS + ERROR, (1, 1, 0), 1),
])
def test_the_counter_accepts_only_a_run_in_which_every_test_passed(tmp_path, cases, counts, code):
    folder = tmp_path / "debug"
    folder.mkdir()
    (folder / "TEST-ci.xml").write_text(f"<testsuite>{cases}</testsuite>", encoding="utf-8")
    assert count_android_tests.count(tmp_path) == counts
    assert count_android_tests.main(tmp_path) == code


def test_the_counter_names_the_failed_tests_and_why(tmp_path, capsys):
    (tmp_path / "TEST-ci.xml").write_text(f"<testsuite>{PASS}{FAIL}{ERROR}</testsuite>", encoding="utf-8")
    assert count_android_tests.main(tmp_path) == 1
    printed = capsys.readouterr().out
    assert "FAILED T.c\n    no\n" in printed and "FAILED T.d\n    no\n" in printed
    assert "T.a" not in printed


def test_a_failed_emulator_run_names_its_tests_and_still_fails():
    commands = _commands()
    run = commands.index("./gradlew --no-daemon :app:connectedDebugAndroidTest")
    counter = "python3 ../tools/count_android_tests.py app/build/outputs/androidTest-results/connected"
    assert commands[run - 1] == f"trap '{counter}' ERR"
    assert commands[run + 1] == "trap - ERR"
    # As GitHub runs a step: the trap prints, and the failed command's own code stays.
    done = subprocess.run(["bash", "-e", "-c", "trap 'echo named; true' ERR\nsh -c 'exit 7'\necho after"],
                          capture_output=True, text=True)
    assert (done.returncode, done.stdout) == (7, "named\n")


def test_the_counter_refuses_a_run_without_result_files(tmp_path):
    assert count_android_tests.main(tmp_path) == 1
    assert count_android_tests.main(tmp_path / "missing") == 1


@pytest.mark.parametrize("report, passes", [
    (f"<testsuite>{PASS}</testsuite>", True),
    (f"<testsuite>{SKIP}</testsuite>", False),
    (f"<testsuite>{PASS}", False),  # cut off halfway
])
def test_the_counter_fails_the_step_when_run_as_the_workflow_runs_it(tmp_path, report, passes):
    (tmp_path / "TEST-ci.xml").write_text(report, encoding="utf-8")
    script = ROOT / "tools" / "count_android_tests.py"
    done = subprocess.run([sys.executable, str(script), str(tmp_path)], capture_output=True)
    assert (done.returncode == 0) == passes
