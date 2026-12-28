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
    # What the two downloads are checked against, which has to be the whole value, spelled out.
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
    assert count_android_tests.count(count_android_tests.read(tmp_path)[0]) == counts
    assert count_android_tests.main(tmp_path) == code


def _printed(tmp_path, capsys, *files):
    for number, text in enumerate(files):
        (tmp_path / f"TEST-{number}.xml").write_text(text, encoding="utf-8")
    assert count_android_tests.main(tmp_path) == 1
    return capsys.readouterr().out


def test_the_counter_names_the_failed_tests_and_why(tmp_path, capsys):
    printed = _printed(tmp_path, capsys, f"""<testsuite>{PASS}
        <testcase name="c" classname="T"><failure message="unused">too late\n  at T.kt:7</failure></testcase>
        <testcase name="d" classname="T"><error message="from the attribute">  \n </error></testcase>
        <testcase name="e" classname="T"><failure/></testcase></testsuite>""")
    assert "FAILED T.c\n    | too late\n    |   at T.kt:7\n" in printed
    assert "FAILED T.d\n    | from the attribute\n" in printed
    assert "FAILED T.e\n    | (no reason given)\n" in printed
    assert "T.a" not in printed and "unused" not in printed


def test_a_long_reason_is_cut_and_says_so(tmp_path, capsys):
    text = "x" * 5000 + "\nline" * 60
    printed = _printed(tmp_path, capsys, f"""<testsuite>
        <testcase name="c" classname="T"><failure>{text}</failure></testcase></testsuite>""")
    assert " (cut)\n" in printed and "    | (21 more lines)\n" in printed
    assert max(map(len, printed.splitlines())) < 400


@pytest.mark.parametrize("broken", [
    f"<testsuite>{PASS}",
    f'<?xml version="1.0" encoding="MadeUpCharset"?><testsuite>{PASS}</testsuite>',
    f'<?xml version="1.0" encoding="shift_jis"?><testsuite>{PASS}</testsuite>',
    None,  # a folder instead of a file: opening it fails, also for a user who may read everything
])
def test_a_broken_result_file_fails_the_run_and_hides_no_other(tmp_path, capfd, broken):
    file, other = tmp_path / "TEST-0##[warning]x.xml", tmp_path / "TEST-1.xml"
    if broken is None:
        file.mkdir()
    else:
        file.write_text(broken, encoding="utf-8")
    other.write_text(f"<testsuite>{PASS}{FAIL}</testsuite>", encoding="utf-8")
    assert count_android_tests.main(tmp_path) == 1
    printed = capfd.readouterr()
    assert "UNREADABLE TEST-0# #[warning]x.xml\n" in printed.out and "FAILED T.c\n    | no\n" in printed.out
    assert "##[" not in printed.out and printed.err == ""
    other.write_text(f"<testsuite>{PASS}</testsuite>", encoding="utf-8")
    assert count_android_tests.main(tmp_path) == 1


def test_no_text_of_a_test_becomes_a_command_to_github(tmp_path, capsys):
    """GitHub's runner acts on `::name::` at the start of a line, after spaces, and on `##[name]` anywhere in it."""
    evil = "::warning::a&#10;   ::error::b&#13;::stop-commands::c&#8232;::debug::d&#10;x ##[warning]e ###[error]f"
    printed = _printed(tmp_path, capsys, f"""<testsuite>
        <testcase name="{evil}" classname="{evil}"><failure>{evil}</failure></testcase>
        <testcase name="g" classname="T"><error message="{evil}"/></testcase></testsuite>""")
    assert "warning" in printed
    for line in printed.splitlines():
        assert not line.strip().startswith("::") and "##[" not in line, line


@pytest.mark.parametrize("gradle, report, counter, code", [
    (7, PASS, None, 7),
    (7, PASS + FAIL, None, 7),
    (7, None, None, 7),
    (7, "<broken", None, 7),
    (7, PASS, 23, 7),
    (0, PASS, None, 0),
    (0, PASS + FAIL, None, 1),
    (0, SKIP, None, 1),
    (0, None, None, 1),
    (0, PASS, 23, 23),
])
def test_the_emulator_step_keeps_gradles_exit_code_and_still_counts(tmp_path, gradle, report, counter, code):
    """Runs the end of the real step, from the trap on, as GitHub does, with a stand-in for Gradle."""
    step = _workflow()["jobs"]["android"]["steps"][-1]["run"]
    app, tools = tmp_path / "android", tmp_path / "tools"
    results = app / "app/build/outputs/androidTest-results/connected"
    results.mkdir(parents=True)
    tools.mkdir()
    if report is not None:
        (results / "TEST-ci.xml").write_text(f"<testsuite>{report}</testsuite>", encoding="utf-8")
    script = (ROOT / "tools" / "count_android_tests.py").read_text(encoding="utf-8")
    (tools / "count_android_tests.py").write_text(f"raise SystemExit({counter})" if counter else script, encoding="utf-8")
    (app / "gradlew").write_text(f"#!/bin/sh\nexit {gradle}\n", encoding="utf-8")
    (app / "gradlew").chmod(0o755)
    done = subprocess.run(["bash", "-e", "-c", "adb=true\n" + step[step.index("trap '"):]], cwd=app,
                          capture_output=True, text=True)
    assert done.returncode == code, done.stdout + done.stderr
    if counter is None:  # said once, not again by the trap when the script itself is what fails
        assert done.stdout.count("emulator tests:") == 1 and done.stderr == ""
        assert done.stdout.count("FAILED T.c") == (1 if report == PASS + FAIL else 0)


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
