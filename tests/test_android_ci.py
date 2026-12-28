"""The Android check on GitHub builds with the versions the Android project pins, and can only read."""
import re
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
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


def test_the_workflow_runs_for_the_app_and_the_shared_swift_code_and_only_reads():
    data = _workflow()
    triggers = data.get("on", data.get(True))  # YAML 1.1 reads a bare `on` as true
    wanted = {"android/**", "ios/RingKit/**", "ios/RingDiaryCore/**", ".github/workflows/android.yml"}
    assert set(triggers) == {"pull_request", "push"}
    assert set(triggers["pull_request"]["paths"]) == wanted
    assert set(triggers["push"]["paths"]) == wanted
    assert data["permissions"] == {"contents": "read"}
    assert "secrets." not in WORKFLOW.read_text(encoding="utf-8")


def test_no_android_step_can_be_skipped_or_fail_quietly():
    job = _workflow()["jobs"]["android"]
    assert "if" not in job and not job.get("continue-on-error")
    for step in job["steps"]:
        assert "if" not in step and not step.get("continue-on-error")
    commands = "\n".join(step.get("run", "") for step in job["steps"])
    for task in ("testDebugUnitTest", "assembleRelease", "bundleRelease", "connectedDebugAndroidTest"):
        assert f":app:{task}" in commands
