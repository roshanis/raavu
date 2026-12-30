# SPDX-License-Identifier: MIT
"""Checks that docs/IPHONE.md, docs/PRIVACY.md, and ios/RingKit/README.md stay aligned
with the shipped iPhone app and RingKit Package.swift."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_iphone_doc_matches_current_sync_restore_and_owner_mode():
    iphone = (ROOT / "docs" / "IPHONE.md").read_text(encoding="utf-8")
    assert "still sets the clock right after connecting" not in iphone
    assert "the screen for that comes later" not in iphone
    assert "Not built yet: owner mode" not in iphone
    assert "The only thing it writes is the ring's clock" not in iphone
    assert "steps-only syncs never write the clock or any setting" in iphone
    assert "RingLoggingPreferences" in iphone
    # What the backup holds comes before the yes; after the yes, iOS asks for Face ID or the passcode.
    assert "choose the folder, or a single backup file, see from when to when it goes, and tap \"Yes, bring it back\"" in iphone
    assert "After Face ID, Touch ID or the passcode, the add-only restore starts" in iphone
    assert "opens the file picker for a `ring-phone-` copy, asks for confirmation" not in iphone
    assert "Export sleep" in iphone and "Export steps" in iphone


def test_privacy_doc_covers_early_warning_notice_and_per_kind_health():
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert "early-warning notice" in privacy
    assert "Export sleep" in privacy and "Export steps" in privacy
    assert "plain daily data export" in privacy
    assert "that the Claude note uses" not in privacy


def test_ringkit_readme_lists_all_package_products_and_linux_deps():
    pkg = (ROOT / "ios" / "RingKit" / "Package.swift").read_text(encoding="utf-8")
    readme = (ROOT / "ios" / "RingKit" / "README.md").read_text(encoding="utf-8")
    products = re.findall(r'\.library\(name:\s*"(\w+)"', pkg)
    assert products, "expected library products in Package.swift"
    for name in products:
        assert f"`{name}`" in readme, f"{name} missing from ios/RingKit/README.md"
    assert "CZlib" in readme and "zlib1g-dev" in readme
    assert "DataExport" in readme and "TempExport" in readme
    assert "`RingSync`, `RingHealth` and `RingReport` are separate products" in readme
    assert "lowest night heart rate" not in readme
    assert "RingReport` → `RingScores`, `RingTime`" in readme
    assert "IPHONE-PLAN.md" not in readme
