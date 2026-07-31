#!/usr/bin/env bash
set -euo pipefail

APPLICATIONS_DIR="${APPLICATIONS_DIR:-$HOME/Applications}"
USER_DOMAIN="gui/$(id -u)"

for label in \
  com.localwhisperdictation.server \
  com.localwhisperdictation.app \
  com.localwhisperdictation.activity-analysis; do
  /bin/launchctl bootout "$USER_DOMAIN/$label" 2>/dev/null || true
  /bin/rm -f "$HOME/Library/LaunchAgents/$label.plist"
done

echo "Launch agents removed. Apps and local data were left in place."
echo "Remove '$APPLICATIONS_DIR/WhisperDictation.app', '$APPLICATIONS_DIR/Dictation Control.app', and ~/Library/Application Support/WhisperDictation manually if you no longer need them."
