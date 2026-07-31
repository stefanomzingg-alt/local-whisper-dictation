#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_BIN="${PYTHON_BIN:-python3}"
VENV_DIR="${VENV_DIR:-$PROJECT_DIR/.venv}"
APPLICATIONS_DIR="${APPLICATIONS_DIR:-$HOME/Applications}"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
MODEL_CACHE="${WHISPER_STORAGE:-$HOME/Library/Application Support/WhisperDictation/model-cache}"
ENABLE_ACTIVITY_ANALYSIS="${INSTALL_ACTIVITY_ANALYSIS:-0}"
USER_DOMAIN="gui/$(id -u)"

escape_sed() {
  printf '%s' "$1" | /usr/bin/sed -e 's/[\\&|]/\\&/g'
}

render_template() {
  local source="$1"
  local destination="$2"
  /usr/bin/sed \
    -e "s|__PYTHON__|$(escape_sed "$VENV_DIR/bin/python")|g" \
    -e "s|__PROJECT_DIR__|$(escape_sed "$PROJECT_DIR")|g" \
    -e "s|__APPLICATIONS_DIR__|$(escape_sed "$APPLICATIONS_DIR")|g" \
    -e "s|__MODEL_CACHE__|$(escape_sed "$MODEL_CACHE")|g" \
    "$source" > "$destination"
  /usr/bin/plutil -lint "$destination" >/dev/null
}

install_agent() {
  local label="$1"
  local template="$2"
  local destination="$LAUNCH_AGENTS_DIR/$label.plist"
  render_template "$template" "$destination"
  /bin/launchctl bootout "$USER_DOMAIN/$label" 2>/dev/null || true
  /bin/launchctl bootstrap "$USER_DOMAIN" "$destination"
}

"$PYTHON_BIN" -m venv "$VENV_DIR"
"$VENV_DIR/bin/python" -m pip install --upgrade pip
"$VENV_DIR/bin/python" -m pip install -r "$PROJECT_DIR/requirements.txt"

mkdir -p "$APPLICATIONS_DIR" "$LAUNCH_AGENTS_DIR" "$MODEL_CACHE" "$PROJECT_DIR/logs"
APPLICATIONS_DIR="$APPLICATIONS_DIR" "$PROJECT_DIR/build.sh"

install_agent "com.localwhisperdictation.server" "$PROJECT_DIR/launchd/com.localwhisperdictation.server.plist.template"
install_agent "com.localwhisperdictation.app" "$PROJECT_DIR/launchd/com.localwhisperdictation.app.plist.template"

if [[ "$ENABLE_ACTIVITY_ANALYSIS" == "1" ]]; then
  install_agent "com.localwhisperdictation.activity-analysis" "$PROJECT_DIR/launchd/com.localwhisperdictation.activity-analysis.plist.template"
else
  /bin/launchctl bootout "$USER_DOMAIN/com.localwhisperdictation.activity-analysis" 2>/dev/null || true
fi

/usr/bin/open -a "$APPLICATIONS_DIR/WhisperDictation.app"
echo "Installed Local Whisper Dictation in $APPLICATIONS_DIR"
