import os
import sys
import types

import pytest

# A value unique to this test run, put into the sleep times of test children, so that a check for
# leftover children never mistakes those of another run started at the same time.
RUN_MARK = str(os.getpid())


def _install_corebluetooth_standin() -> None:
    """read_connected.py does `from CoreBluetooth import CBUUID` at import time.
    CoreBluetooth (pyobjc) exists only on macOS. When it cannot be imported, put a
    minimal stand-in into sys.modules so the pure-Python parts of read_connected
    can be tested on Linux. On macOS the real framework is imported and used."""
    try:
        import CoreBluetooth  # noqa: F401
    except ImportError:
        pass
    else:
        return

    standin = types.ModuleType("CoreBluetooth")
    standin.__doc__ = "Test stand-in for CoreBluetooth (installed by tests/conftest.py)."
    standin.IS_TEST_STANDIN = True

    class CBUUID:
        """Name imported by read_connected; no test calls it."""

    standin.CBUUID = CBUUID
    sys.modules["CoreBluetooth"] = standin


# Runs when pytest loads this file, before any test module imports read_connected.
_install_corebluetooth_standin()


@pytest.fixture(autouse=True)
def _private_tx_log(tmp_path, monkeypatch):
    """Tests must never write to the real logs/ring-tx.log."""
    import ring_guard
    monkeypatch.setattr(ring_guard, "LOG", tmp_path / "ring-tx.log")


@pytest.fixture(autouse=True)
def _no_real_mac_settings_or_clock_note(tmp_path, monkeypatch):
    """Tests must never read the real settings.local.json or write the real .ring-clock.local.json."""
    import ring_sync
    import settings
    monkeypatch.setattr(settings, "SETTINGS_FILE", tmp_path / "settings.local.json")
    monkeypatch.setattr(ring_sync, "CLOCK_FILE", tmp_path / ".ring-clock.local.json")


@pytest.fixture(autouse=True)
def _no_real_link_log(tmp_path, monkeypatch):
    """Tests must never read the real link logger CSV in ~/Library."""
    import store
    monkeypatch.setattr(store, "LINK_CSV", tmp_path / "no-link-log.csv")


@pytest.fixture(autouse=True)
def _no_real_battery_history(tmp_path, monkeypatch):
    """Tests must never read the real archive/battery-history.json."""
    import store
    monkeypatch.setattr(store, "LOG_BATTERY_FILE", tmp_path / "no-battery-history.json")
