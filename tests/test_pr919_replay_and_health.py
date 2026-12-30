"""Tests for PR 919: historical score replay CLI and RHR estimator benchmark."""

import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
REPLAY = REPO / "tools" / "replay_scores.py"


def test_replay_scores_cli_and_rhr_dropout_resilience():
    out = subprocess.check_output(
        [sys.executable, str(REPLAY), "--days", "180", "--seed", "7", "--json"],
        text=True,
    )
    report = json.loads(out)
    assert report["days"] == 180
    assert report["current"]["avg_readiness"] is not None
    assert report["current"]["avg_sleep"] is not None
    # Withholding activity-only Readiness means missing_readiness_pct >= legacy_v2
    assert report["current"]["missing_readiness_pct"] >= report["legacy_v2"]["missing_readiness_pct"]
    # Median-of-lowest-3 RHR cuts single-reading loose-fit dropout MAE substantially vs single-min
    bench = report["rhr_dropout_benchmark"]
    assert bench["dropout_nights"] >= 3
    assert bench["median_low3_mae_bpm"] < bench["single_min_mae_bpm"]
