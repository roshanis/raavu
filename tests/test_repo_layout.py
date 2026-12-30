"""Where the Mac's programs live: Python in reference/, shell scripts in scripts/, nothing loose at the top
level, data in the project folder, and the review rules and the documents pointing at the new places."""
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
MAC = ROOT / "reference"
SCRIPTS = ROOT / "scripts"
PROGRAM_ENDINGS = {".py", ".sh", ".c", ".html", ".txt"}
TOP_LEVEL_TEXT = {"requirements.txt", "requirements-dev.txt", "requirements-diagnostics.txt"}


def _tracked() -> list[str]:
    if not (ROOT / ".git").exists() or not shutil.which("git"):
        pytest.skip("needs the git checkout")
    done = subprocess.run(["git", "-C", str(ROOT), "ls-files"], capture_output=True, text=True, check=True)
    return done.stdout.split("\n")


def test_no_program_is_loose_at_the_top_level():
    loose = [f for f in _tracked() if f and "/" not in f and Path(f).suffix in PROGRAM_ENDINGS
             and f not in TOP_LEVEL_TEXT]
    assert loose == [], f"move these into reference/, scripts/ or tools/: {loose}"


def test_python_is_in_mac_and_shell_is_in_scripts():
    assert sorted(p.suffix for p in MAC.iterdir() if p.is_file() and p.suffix in (".sh", ".c")) == []
    assert sorted(p.name for p in SCRIPTS.iterdir() if p.suffix == ".py") == []
    for name in ("ring_sync.py", "ring_guard.py", "store.py", "scores.py", "raavu.py"):
        assert (MAC / name).is_file(), name
    for name in ("ring_sync.sh", "backup_db.sh", "autosync_uninstall.sh"):
        assert (SCRIPTS / name).is_file(), name


def test_every_path_in_codeowners_exists():
    """A rule for a path that is not there matches nothing, and the extra review it asked for stops
    without a word. This happened to every moved file until the rules followed them."""
    rules = []
    for line in (ROOT / ".github" / "CODEOWNERS").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line and line.split()[0] != "*":
            rules.append(line.split()[0])
    assert len(rules) >= 30
    missing = [r for r in rules if not (ROOT / r.strip("/")).exists()]
    assert missing == [], missing
    for must in ("/reference/ring_guard.py", "/reference/read_connected.py", "/reference/ring_sync.py", "/reference/parsers.py",
                 "/reference/store.py", "/reference/ingest.py", "/reference/note_facts.py", "/scripts/backup_db.sh",
                 "/scripts/ring_sync.sh"):
        assert must in rules, must


def test_data_stays_in_the_project_folder():
    """The programs moved one level down; ring.db, the logs and the settings files did not."""
    code = ("import json, sys; sys.path.insert(0, sys.argv[1]); "
            "import ring_guard, store, ring_pin, settings, raavu;"
            "print(json.dumps({'tx': str(ring_guard.LOG), 'battery': str(store.LOG_BATTERY_FILE), "
            "'pin': str(ring_pin.PIN_FILE), "
            "'settings': str(settings.SETTINGS_FILE), 'raavu': str(raavu.HERE)}))")
    done = subprocess.run([sys.executable, "-c", code, str(MAC)], capture_output=True, text=True, cwd="/",
                          timeout=120)
    assert done.returncode == 0, done.stderr
    got = json.loads(done.stdout)
    assert got == {"tx": str(ROOT / "logs" / "ring-tx.log"), "battery": str(ROOT / "archive" / "battery-history.json"),
                   "pin": str(ROOT / "ring-pin.local.json"),
                   "settings": str(ROOT / "settings.local.json"), "raavu": str(ROOT)}


@pytest.mark.skipif(shutil.which("zsh") is None, reason="the scripts are zsh")
@pytest.mark.parametrize("name", ["backup_db.sh", "ring_sync.sh"])
def test_each_script_works_from_the_project_folder(name, tmp_path):
    """Run the script's own first `cd` line from a copy in scripts/, started from elsewhere."""
    text = (SCRIPTS / name).read_text(encoding="utf-8")
    cd_lines = [ln for ln in text.splitlines() if "${0:A:h" in ln or "SCRIPT_DIR" in ln and "cd " in ln]
    assert cd_lines, name
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    head = []
    for ln in text.splitlines():
        if ln.startswith("#") or ln.strip() in ("", "set -e") or "ZSH_VERSION" in ln:  # the restart-with-zsh line
            continue
        head.append(ln)
        if "cd " in ln:
            break
    assert any("cd " in ln for ln in head) and len(head) <= 2, head
    (proj / "scripts" / name).write_text("#!/bin/zsh\n" + "\n".join(head) + "\nprint -r -- \"$PWD\"\n")
    done = subprocess.run([shutil.which("zsh"), str(proj / "scripts" / name)], capture_output=True, text=True,
                          cwd=tmp_path, timeout=30)
    assert done.stdout.strip() == str(proj.resolve()), (done.stdout, done.stderr)


def test_the_launcher_starts_the_program_in_mac():
    text = (ROOT / "raavu").read_text(encoding="utf-8")
    assert '"$HERE/reference/raavu.py"' in text
    done = subprocess.run([sys.executable, str(MAC / "raavu.py"), "--help"], capture_output=True, text=True,
                          cwd="/", timeout=60)
    assert done.returncode == 0 and "sync" in done.stdout and "backup" in done.stdout


def _documents():
    skip = {".git", "__pycache__", ".hypothesis", ".pytest_cache", "node_modules", ".build"}
    return sorted(p for p in ROOT.rglob("*.md") if p.name != "CHANGELOG.md"
                  and not any(part in skip or part.startswith(".venv") for part in p.relative_to(ROOT).parts))


def test_no_document_gives_a_command_with_an_old_path():
    modules = "|".join(re.escape(p.stem) for p in MAC.glob("*.py"))
    shells = "|".join(re.escape(p.stem) for p in SCRIPTS.glob("*.sh"))
    old_python = re.compile(rf"python3?(?:\.\d+)? (?:-[A-Za-z] )?(?:\./)?(?:{modules})\.py\b")
    old_shell = re.compile(rf"(?<![\w/])\./(?:{shells})\.sh\b")
    found = []
    for path in _documents() + sorted(MAC.glob("*.py")) + sorted(SCRIPTS.glob("*.sh")):
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if old_python.search(line) or old_shell.search(line):
                found.append(f"{path.relative_to(ROOT)}:{n}")
    assert found == [], found


def test_the_documents_say_where_things_are():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## Repository layout" in readme and "\nreference/ " in readme and "\nscripts/ " in readme
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    assert "moved from the top level into `mac/`" in changelog and "--rebuild-app" in changelog
    architecture = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    assert "`reference/ring_guard.py`" in architecture and "`scripts/backup_db.sh`" in architecture
    assert "`reference/`" in (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")


def test_the_license_names_the_company():
    text = (ROOT / "LICENSE").read_text(encoding="utf-8")
    assert text.startswith("MIT License\n")
    assert "Copyright (c) 2026 Mission Theory LLC\n" in text
