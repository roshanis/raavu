#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# The spare manual Mac sync (AGENTS.md): pull the ring's history into ring.db, then make a verified
# local backup. Run from Terminal.app (needs Bluetooth permission).
#   Run from the project folder: ./scripts/ring_sync.sh (or ./raavu sync)
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
umask 077
if [[ ! -x .venv/bin/python ]]; then
  echo "Set up first: the .venv folder is missing in $PWD. Run: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
  exit 1
fi
LOG="sync-$(date +%Y%m%d-%H%M%S).txt"
PYTHONUNBUFFERED=1 .venv/bin/python reference/ring_sync.py 2>&1 | grep --line-buffered -vE 'Did not expect this packet|^Details:' | tee "$LOG"
SYNC_STATUS=${pipestatus[1]}
if [[ $SYNC_STATUS -eq 3 ]]; then
  # ring_sync.py's NEWER_FORMAT_EXIT: ring.db is from a newer version. Bluetooth has nothing to do with it.
  echo "SYNC NOT RUN. Update Raavu on this Mac, then sync again." | tee -a "$LOG"
  exit 1
fi
if [[ $SYNC_STATUS -ne 0 && $SYNC_STATUS -ne 4 ]]; then
  echo "SYNC FAILED. Put the ring on, keep it near the Mac, and rerun." | tee -a "$LOG"
  exit 1
fi
if [[ $SYNC_STATUS -eq 4 ]]; then
  # ring_sync.py's INCOMPLETE_EXIT: part of the activity did not arrive. What did is in ring.db. It is backed
  # up too, but never in place of a backup already made today.
  if [[ -e "backups/daily/ring-$(date +%F).db.gz" ]]; then
    echo "backup: today's earlier backup is kept" | tee -a "$LOG"
  else
    ./scripts/backup_db.sh | tee -a "$LOG"
  fi
  echo "SYNC INCOMPLETE. Keep the ring near the Mac and sync again." | tee -a "$LOG"
  exit 1
fi
./scripts/backup_db.sh | tee -a "$LOG"
exit ${pipestatus[1]}
