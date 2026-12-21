"""tools/testflight_upload.sh: builds a TestFlight copy and uploads only with --upload.

Each test runs the real script in a small made-up repository (with its own origin), with a stand-in
`xcodebuild` that records what it was asked to do. No Apple tool, team or real id is used.
"""
import os
import plistlib
import re
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
SCRIPT = HERE / "tools" / "testflight_upload.sh"
PBXPROJ = HERE / "ios" / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj"
TEAM = "ZZTEAM0001"          # made up, 10 capitals and digits like a real team id
BUNDLE = "local.ringdiary.0000000000"

pytestmark = pytest.mark.skipif(shutil.which("bash") is None or shutil.which("git") is None,
                                reason="needs bash and git")

# The stand-in records each call's arguments one by one (NUL between them, a line feed after the call),
# so an argument with a space in it stays one argument. It also notes whether Xcode would have seen a
# settings file named in the environment.
STUB = """#!/bin/bash
printf '%s\\0' "$@" >> "$CALLS_DIR/calls.bin"; printf '\\n' >> "$CALLS_DIR/calls.bin"
if [ -n "${XCODE_XCCONFIG_FILE+set}" ]; then echo "$1" >> "$CALLS_DIR/env-xcconfig.txt"; fi
if [ "$1" = "archive" ]; then cp Config/Local.xcconfig "$CALLS_DIR/staged.xcconfig"; fi
for ((i=1; i<=$#; i++)); do
  if [ "${!i}" = "-exportOptionsPlist" ]; then j=$((i+1)); cp "${!j}" "$CALLS_DIR/ExportOptions.plist"; fi
done
if [ -n "${STUB_FAIL:-}" ]; then echo "error: signing failed for team ZZTEAM0001"; exit 65; fi
if [ -n "${STUB_FAIL_EXPORT:-}" ] && [ "$1" = "-exportArchive" ]; then echo "error: export for ZZTEAM0001 refused"; exit 70; fi
exit 0
"""


def _git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True,
                   env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "noreply@example.com",
                        "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "noreply@example.com"})


@pytest.fixture
def repo(tmp_path, request):
    versions = getattr(request, "param", "\t\t\t\tMARKETING_VERSION = 0.3.0;\n" * 2)
    origin = tmp_path / "origin.git"
    work = tmp_path / "work"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
    (work / "tools").mkdir(parents=True)
    shutil.copy(SCRIPT, work / "tools" / "testflight_upload.sh")
    proj = work / "ios" / "RingDiary" / "RingDiary.xcodeproj"
    proj.mkdir(parents=True)
    (proj / "project.pbxproj").write_text(versions)
    (work / ".gitignore").write_text("ios/RingDiary/Config/Local.xcconfig\n")
    (work / "ios" / "RingDiary" / "Config").mkdir()
    (work / "ios" / "RingDiary" / "Config" / "Shared.xcconfig").write_text("#include? \"Local.xcconfig\"\n")
    _git(tmp_path, "init", "-q", "-b", "main", str(work))
    _git(work, "add", ".")
    _git(work, "commit", "-q", "-m", "start")
    _git(work, "remote", "add", "origin", str(origin))
    _git(work, "push", "-q", "origin", "main")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    stub = bin_dir / "xcodebuild"
    stub.write_text(STUB)
    stub.chmod(stub.stat().st_mode | stat.S_IEXEC)
    calls = tmp_path / "calls"
    calls.mkdir()
    return work, bin_dir, calls, tmp_path


def _local(work, team=TEAM, bundle=BUNDLE):
    (work / "ios" / "RingDiary" / "Config" / "Local.xcconfig").write_text(
        f"DEVELOPMENT_TEAM = {team}\nRING_BUNDLE_ID = {bundle}\n")


def _run(repo, *args, **env):
    work, bin_dir, calls, tmp = repo
    full = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "CALLS_DIR": str(calls),
            "TMPDIR": str(tmp), **env}
    return subprocess.run(["bash", str(work / "tools" / "testflight_upload.sh"), *args], cwd=tmp,
                          capture_output=True, text=True, env=full)


def _calls(repo):
    """Each xcodebuild call as its list of arguments."""
    f = repo[2] / "calls.bin"
    if not f.exists():
        return []
    return [call.split("\0") for call in f.read_text().split("\0\n") if call]


def check(ok, message):
    """Fail with `message` only: a plain assert would print the compared values (arguments, paths with the
    person's user name)."""
    if not ok:
        pytest.fail(message, pytrace=False)


ARCHIVE_ARGS = ["archive", "-project", "RingDiary.xcodeproj", "-scheme", "RingDiary", "-configuration", "Release",
                "-destination", "generic/platform=iOS", "-archivePath", None, "-allowProvisioningUpdates", None]


def archive_problems(archive, work, tmp):
    """What is wrong with the archive's arguments, as fixed sentences (never an argument or a path)."""
    problems = []
    if not (work.parent == tmp and work.name.startswith("app-testflight-") and ".." not in work.parts):
        problems.append("the build folder is not the script's own temporary folder")
    if len(archive) != len(ARCHIVE_ARGS):
        return problems + [f"xcodebuild archive got {len(archive)} arguments, expected {len(ARCHIVE_ARGS)}"]
    for i, (got, want) in enumerate(zip(archive, ARCHIVE_ARGS)):
        if want is not None and got != want:
            problems.append(f"argument {i + 1} of xcodebuild archive is not the expected one")
    path = Path(archive[10])
    if str(path) != str(work / "App.xcarchive") or ".." in path.parts:
        problems.append("the archive path is not App.xcarchive in the build folder")
    m = re.fullmatch(r"CURRENT_PROJECT_VERSION=(\d+)", archive[-1])
    if not m or len(m.group(1)) != 12 or not m.group(1).startswith("20"):
        problems.append("the last argument is not CURRENT_PROJECT_VERSION=<UTC minute>")
    return problems


def test_archive_problems_never_print_an_argument_or_a_path(tmp_path):
    """Codex: a failed comparison printed an added flag's value and a temporary path with the user name."""
    marker = "ZZMARKER0042"
    work = tmp_path / "app-testflight-1"
    good = ["archive", "-project", "RingDiary.xcodeproj", "-scheme", "RingDiary", "-configuration", "Release",
            "-destination", "generic/platform=iOS", "-archivePath", str(work / "App.xcarchive"),
            "-allowProvisioningUpdates", "CURRENT_PROJECT_VERSION=202612210300"]
    assert archive_problems(good, work, tmp_path) == []
    extra_flag = good[:-1] + [f"OTHER_SWIFT_FLAGS=-D{marker}", good[-1]]
    dotted = good[:10] + [str(work / ".." / marker / "App.xcarchive")] + good[11:]
    outside = tmp_path / marker / "app-testflight-1"
    for archive, folder in ((extra_flag, work), (dotted, work), (good, outside)):
        problems = archive_problems(archive, folder, tmp_path)
        assert problems
        text = "\n".join(problems)
        assert marker not in text and str(tmp_path) not in text


def test_unknown_option_stops_before_anything():
    out = subprocess.run(["bash", str(SCRIPT), "--yes"], capture_output=True, text=True)
    assert out.returncode == 2 and "Unknown option" in out.stderr


def test_extra_options_stop_before_anything(repo):
    _local(repo[0])
    out = _run(repo, "--upload", "--upload")
    assert out.returncode == 2 and "Too many options" in out.stderr
    assert _calls(repo) == []


def test_no_local_config_builds_nothing(repo):
    out = _run(repo)
    assert out.returncode == 1 and "Local.xcconfig" in out.stderr
    assert _calls(repo) == []


@pytest.mark.parametrize("team,bundle", [("CHANGE-ME", BUNDLE), (TEAM, "local.ringdiary.CHANGE-ME"), (TEAM, "")])
def test_an_unfilled_local_config_builds_nothing(repo, team, bundle):
    _local(repo[0], team, bundle)
    out = _run(repo)
    assert out.returncode == 1 and "Nothing was built" in out.stderr
    assert _calls(repo) == []


def test_only_merged_main_is_built(repo):
    work = repo[0]
    _local(work)
    (work / "extra.txt").write_text("not merged\n")
    _git(work, "add", "extra.txt")
    _git(work, "commit", "-q", "-m", "local only")
    out = _run(repo)
    assert out.returncode == 1 and "HEAD is not origin's main" in out.stderr
    assert _calls(repo) == []


def test_the_build_copy_gets_only_the_team_and_bundle_id(repo):
    (repo[0] / "ios" / "RingDiary" / "Config" / "Local.xcconfig").write_text(
        f"DEVELOPMENT_TEAM = {TEAM}\nRING_BUNDLE_ID = {BUNDLE}\n"
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) RING_GESTURE_TEST\n")
    out = _run(repo)
    assert out.returncode == 0, out.stderr
    assert (repo[2] / "staged.xcconfig").read_text() == f"DEVELOPMENT_TEAM = {TEAM}\nRING_BUNDLE_ID = {BUNDLE}\n"


def test_a_stale_origin_main_is_not_trusted(repo):
    work, _, _, tmp = repo
    _local(work)
    # Main moves on GitHub; this checkout's origin/main is not updated by the fetch.
    other = tmp / "other"
    _git(tmp, "clone", "-q", str(tmp / "origin.git"), str(other))
    (other / "newer.txt").write_text("merged later\n")
    _git(other, "add", "newer.txt")
    _git(other, "commit", "-q", "-m", "newer main")
    _git(other, "push", "-q", "origin", "main")
    _git(work, "config", "--unset-all", "remote.origin.fetch")
    out = _run(repo, "--upload")
    assert out.returncode == 1 and "HEAD is not origin's main" in out.stderr
    assert _calls(repo) == []


def test_build_only_archives_release_and_exports_without_uploading(repo):
    _local(repo[0])
    out = _run(repo)
    assert out.returncode == 0, out.stderr
    assert "BUILT, NOT UPLOADED: app 0.3.0" in out.stdout
    # The full commit is printed with the build number, so the upload can be matched to it exactly.
    head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=repo[0], capture_output=True, text=True).stdout.strip()
    assert f"main {head}," in out.stdout and len(head) == 40
    archive, export = _calls(repo)
    # The arguments xcodebuild really received, one by one: nothing added anywhere. The archive goes into
    # the script's own temporary folder and the build number is the UTC minute. Failures name the rule
    # only: an argument or path (a temporary folder holds the person's user name) is never printed.
    m = re.search(r" in (.+)$", out.stdout, flags=re.M)
    check(m is not None, "the script did not say where it built")
    problems = archive_problems(archive, Path(m.group(1)), repo[3])
    check(not problems, "\n".join(problems))
    assert export[0] == "-exportArchive"
    options = plistlib.loads((repo[2] / "ExportOptions.plist").read_bytes())
    assert options["destination"] == "export" and options["method"] == "app-store-connect"
    assert options["teamID"] == TEAM and options["manageAppVersionAndBuildNumber"] is False
    assert TEAM not in out.stdout + out.stderr


def test_a_settings_file_named_in_the_environment_never_reaches_xcode(repo):
    """Xcode reads XCODE_XCCONFIG_FILE on top of the project's settings, so a test flag could come in that
    way. The script clears it before archiving."""
    _local(repo[0])
    extra = repo[3] / "Extra.xcconfig"
    extra.write_text("OTHER_SWIFT_FLAGS = $(inherited) -DDEBUG\n")
    out = _run(repo, XCODE_XCCONFIG_FILE=str(extra))
    # Fixed messages only: the script's output and the calls folder hold temporary paths.
    check(out.returncode == 0, "the build failed")
    check(len(_calls(repo)) == 2, "expected two xcodebuild calls (archive and export)")
    check(not (repo[2] / "env-xcconfig.txt").exists(), "xcodebuild saw XCODE_XCCONFIG_FILE")


def test_a_temporary_folder_with_spaces_still_archives(repo):
    _local(repo[0])
    spaced = repo[3] / "work with spaces"
    spaced.mkdir()
    out = _run(repo, TMPDIR=str(spaced))
    assert out.returncode == 0, out.stderr
    archive = _calls(repo)[0]
    check("-archivePath" in archive, "the archive has no -archivePath")
    path = Path(archive[archive.index("-archivePath") + 1])
    check(path.parent.parent == spaced and path.name == "App.xcarchive",
          "the archive is not inside the temporary folder with spaces")


def test_upload_only_with_the_upload_option(repo):
    _local(repo[0])
    out = _run(repo, "--upload")
    assert out.returncode == 0, out.stderr
    assert "UPLOADED: app 0.3.0" in out.stdout
    assert plistlib.loads((repo[2] / "ExportOptions.plist").read_bytes())["destination"] == "upload"


def test_a_failed_archive_never_prints_the_team(repo):
    _local(repo[0])
    out = _run(repo, "--upload", STUB_FAIL="1")
    assert out.returncode == 1 and "The archive failed" in out.stderr
    assert TEAM not in out.stdout + out.stderr and "team X" in out.stderr
    assert len(_calls(repo)) == 1            # no export, so no upload


def test_local_config_with_spaces_and_comments_is_read(repo):
    (repo[0] / "ios" / "RingDiary" / "Config" / "Local.xcconfig").write_text(
        f"// made by the tool\r\n  DEVELOPMENT_TEAM = CHANGE-ME\r\n\tDEVELOPMENT_TEAM = {TEAM}   // the paid team\r\n"
        f"RING_BUNDLE_ID = {BUNDLE} // never change\r\n")
    out = _run(repo)
    assert out.returncode == 0, out.stderr
    assert plistlib.loads((repo[2] / "ExportOptions.plist").read_bytes())["teamID"] == TEAM


@pytest.mark.parametrize("repo", ["// no version here\n",
                                  "\tMARKETING_VERSION = 0.3.0;\n\tMARKETING_VERSION = 0.2.0;\n",
                                  "\tMARKETING_VERSION = 0.3;\n"], indirect=True)
def test_a_missing_or_unclear_version_builds_nothing(repo):
    _local(repo[0])
    out = _run(repo, "--upload")
    assert out.returncode == 1 and "MARKETING_VERSION" in out.stderr
    assert _calls(repo) == []


def test_a_failed_export_never_prints_the_team_and_uploads_nothing(repo):
    _local(repo[0])
    out = _run(repo, "--upload", STUB_FAIL_EXPORT="1")
    assert out.returncode == 1 and "The export failed" in out.stderr
    assert TEAM not in out.stdout + out.stderr and "export for X refused" in out.stderr
    assert "UPLOADED" not in out.stdout


def test_the_app_says_it_uses_only_the_systems_encryption():
    # So App Store Connect does not ask the export-compliance question for every build. App target only.
    text = PBXPROJ.read_text()
    assert text.count("INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO;") == 2   # Debug and Release
    blocks = re.findall(r"/\* (?:Debug|Release) \*/ = \{(.*?)name = (?:Debug|Release);", text, re.S)
    for body in blocks:
        if "RingWidget-Info.plist" in body:
            assert "ITSAppUsesNonExemptEncryption" not in body


def test_the_docs_say_how_to_upload():
    iphone = (HERE / "docs" / "IPHONE.md").read_text()
    assert "## TestFlight" in iphone and "tools/testflight_upload.sh --upload" in iphone
    assert "tools/testflight_upload.sh" in (HERE / "README.md").read_text()
