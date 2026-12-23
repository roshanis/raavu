"""The Mac's settings file (settings.local.json) and ./raavu settings: the ring's logging profile and
the iCloud Drive copy of the backups, changed without editing code."""
import asyncio
import json
import os
import shutil
import sqlite3
import subprocess
from datetime import datetime
from pathlib import Path

import pytest

import read_connected
import ring_sync as S
import settings
import raavu
from ring_standin import RingStandIn

HERE = Path(__file__).resolve().parent.parent
needs_zsh = pytest.mark.skipif(not (shutil.which("zsh") and shutil.which("sqlite3")),
                               reason="zsh and sqlite3 are needed (both are on macOS)")


@pytest.fixture
def cfg(tmp_path, monkeypatch):
    path = tmp_path / "settings.local.json"
    monkeypatch.setattr(settings, "SETTINGS_FILE", path)
    return path


# ---------- the names and limits match the Bluetooth code ----------
def test_setting_names_and_intervals_match_read_connected():
    assert settings.LOGGING_NAMES == tuple(read_connected.PREFS)
    assert list(settings.HR_INTERVALS_OK) == list(read_connected.HR_INTERVALS_OK)
    assert settings.DEFAULT_LOGGING["heart_rate"]["interval_min"] == read_connected.HR_INTERVAL_MIN


def test_settings_file_is_ignored_by_git():
    out = subprocess.run(["git", "check-ignore", "-q", "settings.local.json"], cwd=HERE)
    assert out.returncode == 0


# ---------- no file: the defaults ----------
def test_without_a_file_the_defaults_are_used(cfg):
    assert settings.logging_profile() == settings.DEFAULT_LOGGING
    assert "defaults" in settings.show()


# ---------- ./raavu settings NAME VALUE ----------
def test_heart_rate_minutes_on_and_off(cfg):
    assert raavu.main(["settings", "heart-rate", "15"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": True, "interval_min": 15}
    assert raavu.main(["settings", "heart-rate", "off"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": False, "interval_min": 15}
    assert raavu.main(["settings", "heart-rate", "on"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": True, "interval_min": 15}


def test_other_settings_take_on_and_off_and_keep_the_rest(cfg):
    assert settings.main(["spo2", "off"]) == 0
    assert settings.main(["STRESS", "OFF"]) == 0
    profile = settings.logging_profile()
    assert profile["spo2"] == {"enabled": False} and profile["stress"] == {"enabled": False}
    assert profile["hrv"] == {"enabled": True} and profile["heart_rate"]["interval_min"] == 30


@pytest.mark.parametrize("args, said", [
    (["heart-rate", "7"], "5, 10, ... 60"),
    (["heart-rate", "90"], "5, 10, ... 60"),
    (["heart-rate", "fast"], "5, 10, ... 60"),
    (["spo2", "15"], "on or off"),
    (["icloud", "off"], "is not a setting"),  # the iCloud copy was removed
    (["steps", "on"], "is not a setting"),
])
def test_wrong_values_are_refused_and_nothing_is_written(cfg, capsys, args, said):
    assert settings.main(args) == settings.BROKEN
    err = capsys.readouterr().err
    assert said in err and "Nothing was changed" in err
    assert "reset" not in err  # a typo is answered with the accepted values, never with a reset
    assert not cfg.exists()


def test_reset_goes_back_to_the_defaults(cfg):
    settings.main(["spo2", "off"])
    settings.main(["heart-rate", "15"])
    assert settings.main(["reset"]) == 0
    assert settings.logging_profile() == settings.DEFAULT_LOGGING


def test_reset_of_a_damaged_file_goes_back_to_the_defaults(cfg, capsys):
    cfg.write_text("{not json")
    assert settings.main(["spo2", "off"]) == settings.BROKEN
    assert "./raavu settings reset" in capsys.readouterr().err  # a damaged file is where reset is offered
    assert settings.main(["reset"]) == 0
    assert settings.logging_profile() == settings.DEFAULT_LOGGING


def test_an_old_file_with_the_icloud_switch_still_works(cfg):
    """A settings file written before the iCloud copy was removed keeps its logging choices."""
    cfg.write_text('{"schema": 1, "icloud_backup": false, "logging": {"spo2": {"enabled": false}}}')
    cfg.chmod(0o600)
    assert settings.logging_profile()["spo2"] == {"enabled": False}
    assert settings.main(["stress", "off"]) == 0


def test_show_lists_every_setting(cfg, capsys):
    settings.main(["heart-rate", "20"])
    capsys.readouterr()
    assert raavu.main(["settings"]) == 0
    out = capsys.readouterr().out
    assert "every 20 minutes" in out and "icloud" not in out and "settings.local.json" in out
    for typed in ("heart-rate", "spo2", "stress", "hrv", "temperature"):
        assert typed in out


def test_settings_is_listed_in_raavu_help(capsys):
    raavu.main(["--help"])
    assert "settings" in capsys.readouterr().out


# ---------- a broken file is reported, never guessed at or overwritten ----------
@pytest.mark.parametrize("text, said", [
    ("{not json", "not valid JSON"),
    ("[1, 2]", "does not hold settings"),
    ('{"schema": 2}', "not 1"),
    ('{"colour": "red"}', "is not a setting"),
    ('{"logging": {"heart_rate": {"enabled": true, "interval_min": 7}}}', "5, 10, ... 60"),
    ('{"logging": {"spo2": {"enabled": true, "interval_min": 30}}}', "only for heart_rate"),
])
def test_a_broken_file_is_reported(cfg, capsys, text, said):
    cfg.write_text(text)
    with pytest.raises(settings.SettingsProblem, match=r".*"):
        settings.read_file()
    assert settings.main(["show"]) == settings.BROKEN
    assert said in capsys.readouterr().err
    assert settings.main(["spo2", "off"]) == settings.BROKEN  # a change never overwrites a broken file
    assert cfg.read_text() == text


# ---------- the sync uses the file ----------
def test_the_sync_writes_the_settings_from_the_file(cfg, tmp_path, monkeypatch, capsys):
    settings.main(["heart-rate", "15"])
    monkeypatch.setattr(S, "HERE", tmp_path)
    ring = RingStandIn(enabled=True, interval_min=30)
    asyncio.run(S.keep_profile(None, ring, datetime(2026, 3, 14, 8, 0, 5)))
    assert (0x16, [0x02, 0x01, 15]) in ring.sent
    assert "verified" in capsys.readouterr().out


def test_a_broken_file_leaves_the_ring_alone(cfg, tmp_path, monkeypatch, capsys):
    cfg.write_text("{not json")
    monkeypatch.setattr(S, "HERE", tmp_path)
    ring = RingStandIn(enabled=False, interval_min=10)
    asyncio.run(S.keep_profile(None, ring, datetime(2026, 3, 14, 8, 0, 5)))
    assert ring.sent == []
    out = capsys.readouterr().out
    assert "not valid JSON" in out and "left as they are" in out


# ---------- backup_db.sh and ring_sync.sh stay on this Mac ----------
def _project(tmp_path, sync_exit=0):
    """A copy of the scripts in a made-up project folder, with a stand-in for the ring sync (a
    .venv/bin/python that only records how it was called) and a HOME with an iCloud Drive folder,
    so a test can see that nothing goes there."""
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    (proj / "reference").mkdir()
    for name in ("backup_db.sh", "ring_sync.sh"):
        shutil.copy(HERE / "scripts" / name, proj / "scripts" / name)
    db = sqlite3.connect(proj / "ring.db")
    db.execute("CREATE TABLE samples (kind TEXT, ts TEXT, value REAL)")  # one made-up reading
    db.execute("INSERT INTO samples VALUES ('hr', '2026-11-18T08:00:00', 61)")
    db.commit()
    db.close()
    (proj / ".venv" / "bin").mkdir(parents=True)
    py = proj / ".venv" / "bin" / "python"
    py.write_text(f"#!/bin/sh\necho \"$@\" >> {proj}/python-calls.txt\nexit {sync_exit}\n")
    py.chmod(0o755)
    home = tmp_path / "home"
    cloud = home / "Library" / "Mobile Documents" / "com~apple~CloudDocs"
    cloud.mkdir(parents=True)
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    for tool in ("osascript", "open"):
        (stubs / tool).write_text(f"#!/bin/sh\necho {tool} >> {proj}/opened.txt\nexit 0\n")
        (stubs / tool).chmod(0o755)
    env = {**os.environ, "HOME": str(home), "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", "")}
    return proj, cloud, env


def _run(proj, env, script):
    return subprocess.run([shutil.which("zsh"), str(proj / "scripts" / script)], cwd=proj, env=env,
                          capture_output=True, text=True, timeout=60)


@needs_zsh
def test_backup_stays_on_the_mac(tmp_path):
    proj, cloud, env = _project(tmp_path)
    r = _run(proj, env, "backup_db.sh")
    assert r.returncode == 0, r.stdout + r.stderr
    assert list((proj / "backups" / "daily").glob("ring-*.db.gz"))
    assert list(cloud.iterdir()) == []  # nothing in iCloud Drive
    assert "local-ok" in (proj / "logs" / "backup-status.txt").read_text()
    assert not (proj / "opened.txt").exists()


@needs_zsh
def test_manual_sync_pulls_history_then_backs_up_and_nothing_else(tmp_path):
    """Codex review on PR 59: the kept ./raavu sync works without the removed dashboard and cloud steps."""
    proj, cloud, env = _project(tmp_path)
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 0, r.stdout + r.stderr
    assert (proj / "python-calls.txt").read_text().splitlines() == ["reference/ring_sync.py"]
    assert list((proj / "backups" / "daily").glob("ring-*.db.gz"))
    assert not (proj / "dashboard.html").exists() and not (proj / "today.json").exists()
    assert list(cloud.iterdir()) == []
    assert not (proj / "opened.txt").exists()  # no page opened, no notification


@needs_zsh
def test_a_failed_save_after_a_good_sync_fails_the_sync(tmp_path):
    """Codex review on PR 64: ./raavu sync must not report success when the backup could not be saved."""
    proj, cloud, env = _project(tmp_path)
    (tmp_path / "stub-bin" / "mv").write_text("#!/bin/sh\nexit 9\n")
    (tmp_path / "stub-bin" / "mv").chmod(0o755)
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "could not save" in r.stdout and "local-ok" not in r.stdout
    assert list((proj / "backups" / "daily").iterdir()) == []


@needs_zsh
def test_a_failed_sync_makes_no_backup(tmp_path):
    proj, cloud, env = _project(tmp_path, sync_exit=1)
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 1
    assert "SYNC FAILED" in r.stdout
    assert not (proj / "backups").exists()


@needs_zsh
def test_an_incomplete_sync_backs_up_what_arrived_and_says_to_sync_again(tmp_path):
    """ring_sync.py's incomplete exit (4): what arrived is in ring.db, so it is backed up, but it is no success."""
    proj, cloud, env = _project(tmp_path, sync_exit=4)
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 1
    assert "SYNC INCOMPLETE" in r.stdout and "SYNC FAILED" not in r.stdout
    assert list((proj / "backups" / "daily").glob("ring-*.db.gz"))
    assert r.stdout.rstrip().endswith("sync again.")  # the last line says what to do
    assert list(cloud.iterdir()) == []


@needs_zsh
def test_an_incomplete_sync_never_replaces_todays_backup(tmp_path):
    """Codex on PR 217: ring.db was lost, and an empty sync's new one took the place of today's good copy."""
    proj, cloud, env = _project(tmp_path, sync_exit=4)
    assert _run(proj, env, "backup_db.sh").returncode == 0
    saved, = (proj / "backups" / "daily").glob("ring-*.db.gz")
    before = saved.read_bytes()
    with sqlite3.connect(proj / "ring.db") as db:
        db.execute("UPDATE samples SET value = 99")
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 1
    assert "today's earlier backup is kept" in r.stdout and "SYNC INCOMPLETE" in r.stdout
    assert saved.read_bytes() == before


@needs_zsh
def test_a_newer_format_says_to_update_not_to_wear_the_ring(tmp_path):
    """Codex on PR 185: ring_sync.py's newer-format exit (3) gets the update line, no Bluetooth advice."""
    proj, cloud, env = _project(tmp_path, sync_exit=3)
    r = _run(proj, env, "ring_sync.sh")
    assert r.returncode == 1
    assert "Update Raavu on this Mac" in r.stdout and "SYNC FAILED" not in r.stdout
    assert "Put the ring on" not in r.stdout
    assert not (proj / "backups").exists()


# ---------- review fixes: links, loose permissions, unknown keys, a broken file is not "off" ----------
def test_a_linked_settings_file_is_not_used(cfg, tmp_path):
    real = tmp_path / "elsewhere.json"
    real.write_text('{"logging": {"spo2": {"enabled": false}}}')
    real.chmod(0o600)
    cfg.symlink_to(real)
    with pytest.raises(settings.SettingsProblem, match="link"):
        settings.read_file()


def test_a_settings_file_others_can_change_is_not_used(cfg):
    cfg.write_text('{"logging": {"spo2": {"enabled": false}}}')
    cfg.chmod(0o666)
    with pytest.raises(settings.SettingsProblem, match="chmod 600"):
        settings.read_file()
    cfg.chmod(0o600)
    assert settings.logging_profile()["spo2"] == {"enabled": False}


def test_written_settings_are_private_and_leave_no_temp_file(cfg, tmp_path):
    settings.main(["spo2", "off"])
    assert cfg.stat().st_mode & 0o077 == 0
    assert [p.name for p in tmp_path.iterdir() if p.name.startswith(".tmp-")] == []


def test_a_failed_write_leaves_no_temp_file(cfg, tmp_path, monkeypatch):
    def boom(*_a):
        raise OSError("disk full")
    monkeypatch.setattr(settings.os, "replace", boom)
    with pytest.raises(OSError):
        settings.write_file({"schema": 1})
    assert [p.name for p in tmp_path.iterdir() if p.name.startswith(".tmp-")] == []


@pytest.mark.parametrize("text, said", [
    ('{"logging": {"heart_rate": {"enabled": true, "interval": 15}}}', "'interval' is not part of this setting"),
    ('{"logging": {"spo2": {"enabled": true, "every": 5}}}', "'every' is not part of this setting"),
])
def test_a_mistyped_key_inside_a_setting_is_reported(cfg, text, said):
    cfg.write_text(text)
    with pytest.raises(settings.SettingsProblem, match=said):
        settings.logging_profile()
