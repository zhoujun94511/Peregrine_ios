#!/usr/bin/env bash
# Turn any macOS machine into an unattended Peregrine real-device patrol station.
# Installs two user-level LaunchAgents:
#   1) com.peregrine.webui   — persistent LAN Web UI & HTML report server
#   2) com.peregrine.nightly — daily scheduled regression suite + Feishu card + trend refresh
#
# Usage:
#   PEREGRINE_SUITE_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/..." \
#   DEVELOPMENT_TEAM="YOUR_TEAM_ID" \
#   bash tools/launch/suites/install_nightly.sh install
#
#   bash tools/launch/suites/install_nightly.sh status
#   bash tools/launch/suites/install_nightly.sh uninstall
#   bash tools/launch/suites/install_nightly.sh install --dry-run
set -euo pipefail
# Generated plists may hold secrets (GitLab token, webhook): never create them world-readable.
umask 077

ACTION="${1:-status}"
DRY_RUN="${2:-}"

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
AGENTS_DIR="${PEREGRINE_LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
LOG_DIR="${PEREGRINE_AGENT_LOG_DIR:-$REPO_ROOT/tools/launch/.local/logs}"
WEB_LABEL="com.peregrine.webui"
NIGHTLY_LABEL="com.peregrine.nightly"
WEB_PLIST="$AGENTS_DIR/${WEB_LABEL}.plist"
NIGHTLY_PLIST="$AGENTS_DIR/${NIGHTLY_LABEL}.plist"

WEB_PORT="${PEREGRINE_WEB_PORT:-8080}"
WEB_HOST="${PEREGRINE_WEB_HOST:-0.0.0.0}"
NIGHTLY_HOUR="${PEREGRINE_NIGHTLY_HOUR:-2}"
NIGHTLY_MINUTE="${PEREGRINE_NIGHTLY_MINUTE:-0}"
SUITE_CONFIG="${PEREGRINE_SUITE_CONFIG:-tools/launch/suites/nightly-8apps.json}"
PYTHON_BIN="${PEREGRINE_PYTHON:-$(command -v python3 || echo /usr/bin/python3)}"

require_int() {
  # $1 name, $2 value, $3 min, $4 max
  case "$2" in
    ''|*[!0-9]*) echo "error: $1 must be an integer (got '$2')" >&2; exit 2 ;;
  esac
  if [ "$2" -lt "$3" ] || [ "$2" -gt "$4" ]; then
    echo "error: $1 must be within $3..$4 (got $2)" >&2
    exit 2
  fi
}

validate_settings() {
  require_int PEREGRINE_WEB_PORT "$WEB_PORT" 1024 65535
  require_int PEREGRINE_NIGHTLY_HOUR "$NIGHTLY_HOUR" 0 23
  require_int PEREGRINE_NIGHTLY_MINUTE "$NIGHTLY_MINUTE" 0 59
}

detect_lan_ip() {
  local ip=""
  ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    ip="127.0.0.1"
  fi
  echo "$ip"
}

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

render_env_entries() {
  local base_url="$1"
  cat <<EOF
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>PEREGRINE_SUITE_CONFIG</key>
    <string>$(xml_escape "$SUITE_CONFIG")</string>
    <key>PEREGRINE_REPORT_BASE_URL</key>
    <string>$(xml_escape "$base_url")</string>
EOF
  if [ -n "${PEREGRINE_SUITE_WEBHOOK:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_SUITE_WEBHOOK</key>
    <string>$(xml_escape "$PEREGRINE_SUITE_WEBHOOK")</string>
EOF
  fi
  if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    cat <<EOF
    <key>DEVELOPMENT_TEAM</key>
    <string>$(xml_escape "$DEVELOPMENT_TEAM")</string>
EOF
  fi
  if [ -n "${PEREGRINE_UDID:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_UDID</key>
    <string>$(xml_escape "$PEREGRINE_UDID")</string>
EOF
  fi
  if [ -n "${PEREGRINE_DSYM_DIR:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_DSYM_DIR</key>
    <string>$(xml_escape "$PEREGRINE_DSYM_DIR")</string>
EOF
  fi
  if [ -n "${PEREGRINE_IPA_DIR:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_IPA_DIR</key>
    <string>$(xml_escape "$PEREGRINE_IPA_DIR")</string>
EOF
  fi
  if [ -n "${PGYER_API_KEY:-}" ]; then
    cat <<EOF
    <key>PGYER_API_KEY</key>
    <string>$(xml_escape "$PGYER_API_KEY")</string>
EOF
  fi
  if [ -n "${PEREGRINE_BUILD_AUTH_HEADER:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_BUILD_AUTH_HEADER</key>
    <string>$(xml_escape "$PEREGRINE_BUILD_AUTH_HEADER")</string>
EOF
  fi
  if [ -n "${PEREGRINE_VLM_AUDIT:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_VLM_AUDIT</key>
    <string>$(xml_escape "$PEREGRINE_VLM_AUDIT")</string>
EOF
  fi
  if [ -n "${PEREGRINE_VLM_API_KEY:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_VLM_API_KEY</key>
    <string>$(xml_escape "$PEREGRINE_VLM_API_KEY")</string>
EOF
  fi
  if [ -n "${PEREGRINE_VLM_BASE_URL:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_VLM_BASE_URL</key>
    <string>$(xml_escape "$PEREGRINE_VLM_BASE_URL")</string>
EOF
  fi
  if [ -n "${PEREGRINE_VLM_MODEL:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_VLM_MODEL</key>
    <string>$(xml_escape "$PEREGRINE_VLM_MODEL")</string>
EOF
  fi
  if [ -n "${PEREGRINE_GITLAB_AUTO_SYNC:-}" ]; then
    cat <<EOF
    <key>PEREGRINE_GITLAB_AUTO_SYNC</key>
    <string>$(xml_escape "$PEREGRINE_GITLAB_AUTO_SYNC")</string>
EOF
  fi
  if [ -n "${GITLAB_URL:-}" ]; then
    cat <<EOF
    <key>GITLAB_URL</key>
    <string>$(xml_escape "$GITLAB_URL")</string>
EOF
  fi
  if [ -n "${GITLAB_PROJECT_ID:-}" ]; then
    cat <<EOF
    <key>GITLAB_PROJECT_ID</key>
    <string>$(xml_escape "$GITLAB_PROJECT_ID")</string>
EOF
  fi
  if [ -n "${GITLAB_TOKEN:-}" ]; then
    cat <<EOF
    <key>GITLAB_TOKEN</key>
    <string>$(xml_escape "$GITLAB_TOKEN")</string>
EOF
  fi
}

do_install() {
  local lan_ip base_url
  validate_settings
  lan_ip="$(detect_lan_ip)"
  base_url="${PEREGRINE_REPORT_BASE_URL:-http://${lan_ip}:${WEB_PORT}}"

  mkdir -p "$AGENTS_DIR" "$LOG_DIR"

  cat > "$WEB_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${WEB_LABEL}</string>
  <key>WorkingDirectory</key>
  <string>$(xml_escape "$REPO_ROOT")</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml_escape "$PYTHON_BIN")</string>
    <string>tools/launch/server.py</string>
    <string>--host</string>
    <string>$(xml_escape "$WEB_HOST")</string>
    <string>--port</string>
    <string>${WEB_PORT}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PEREGRINE_LAUNCH_NO_BROWSER</key>
    <string>1</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$(xml_escape "$LOG_DIR/webui.stdout.log")</string>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$LOG_DIR/webui.stderr.log")</string>
</dict>
</plist>
EOF

  cat > "$NIGHTLY_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${NIGHTLY_LABEL}</string>
  <key>WorkingDirectory</key>
  <string>$(xml_escape "$REPO_ROOT")</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>tools/launch/suites/nightly-schedule.sh</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
$(render_env_entries "$base_url")
  </dict>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>${NIGHTLY_HOUR}</integer>
    <key>Minute</key>
    <integer>${NIGHTLY_MINUTE}</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>$(xml_escape "$LOG_DIR/nightly.stdout.log")</string>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$LOG_DIR/nightly.stderr.log")</string>
</dict>
</plist>
EOF

  chmod 600 "$WEB_PLIST" "$NIGHTLY_PLIST"
  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$WEB_PLIST" "$NIGHTLY_PLIST" >/dev/null || { echo "error: generated plist failed plutil -lint; existing agents left untouched" >&2; exit 1; }
  fi

  echo "Generated LaunchAgents:"
  echo "  - $WEB_PLIST (LAN URL: $base_url)"
  echo "  - $NIGHTLY_PLIST (daily at $(printf '%02d:%02d' "$NIGHTLY_HOUR" "$NIGHTLY_MINUTE"))"

  if [ "$DRY_RUN" = "--dry-run" ]; then
    echo "[dry-run] skipped launchctl load"
    return 0
  fi

  launchctl unload "$WEB_PLIST" 2>/dev/null || true
  launchctl unload "$NIGHTLY_PLIST" 2>/dev/null || true
  launchctl load -w "$WEB_PLIST"
  launchctl load -w "$NIGHTLY_PLIST"
  echo "Peregrine patrol station installed and started."
}

do_uninstall() {
  if [ "$DRY_RUN" != "--dry-run" ]; then
    launchctl unload "$WEB_PLIST" 2>/dev/null || true
    launchctl unload "$NIGHTLY_PLIST" 2>/dev/null || true
  fi
  rm -f "$WEB_PLIST" "$NIGHTLY_PLIST"
  echo "Peregrine patrol station LaunchAgents removed."
}

do_status() {
  echo "Web UI plist : $WEB_PLIST ($( [ -f "$WEB_PLIST" ] && echo installed || echo missing ))"
  echo "Nightly plist: $NIGHTLY_PLIST ($( [ -f "$NIGHTLY_PLIST" ] && echo installed || echo missing ))"
  launchctl list 2>/dev/null | grep -E "${WEB_LABEL}|${NIGHTLY_LABEL}" || echo "(no active peregrine LaunchAgents loaded)"
}

case "$ACTION" in
  install) do_install ;;
  uninstall) do_uninstall ;;
  status) do_status ;;
  *)
    echo "Usage: $0 {install|status|uninstall} [--dry-run]" >&2
    exit 2
    ;;
esac
