#!/usr/bin/env bash
# Example unattended nightly real-device regression script for cron / launchd.
# Usage:
#   PEREGRINE_SUITE_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/..." \
#   DEVELOPMENT_TEAM="YOUR_TEAM_ID" \
#   bash tools/launch/suites/nightly-schedule.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$REPO_ROOT"

CONFIG="${PEREGRINE_SUITE_CONFIG:-tools/launch/suites/nightly-8apps.json}"
MAX_DAYS="${PEREGRINE_MAX_ROUNDS_DAYS:-14}"
STAMP="$(date +%Y%m%d-%H%M%S)"
REPORT_DIR="tools/launch/.local/rounds"

# Single-instance guard: a slow night must not overlap the next scheduled run.
LOCK_DIR="${TMPDIR:-/tmp}/peregrine-nightly.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  echo "another nightly run is active ($LOCK_DIR); exiting" >&2
  exit 75
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

case "$MAX_DAYS" in ''|*[!0-9]*) echo "invalid PEREGRINE_MAX_ROUNDS_DAYS=$MAX_DAYS, using 14" >&2; MAX_DAYS=14 ;; esac

echo "=== Peregrine Nightly Disk Hygiene (keep <= ${MAX_DAYS}d) ==="
if [ -d "$REPORT_DIR" ]; then
  find "$REPORT_DIR" -maxdepth 1 -name "run-*" -type d -mtime +"$MAX_DAYS" -exec rm -rf {} + 2>/dev/null || true
  find "$REPORT_DIR" -maxdepth 1 -name "suite-report-*.html" -type f -mtime +"$MAX_DAYS" -delete 2>/dev/null || true
fi

echo "=== Peregrine Nightly Doctor ($STAMP) ==="
python3 tools/launch/cli.py doctor || true

echo "=== Peregrine Nightly Suite ($CONFIG) ==="
SUITE_ARGS=(
  tools/launch/cli.py suite
  --config "$CONFIG"
  --retries 1
  --keep 0
  --report-out "$REPORT_DIR/suite-report-$STAMP.md"
  --html-out "$REPORT_DIR/suite-report-$STAMP.html"
)
if [ -n "${PEREGRINE_UDID:-}" ]; then
  SUITE_ARGS+=(--udid "$PEREGRINE_UDID")
else
  SUITE_ARGS+=(--all-devices)
fi
if [ -n "${PEREGRINE_DSYM_DIR:-}" ]; then
  SUITE_ARGS+=(--dsym-dir "$PEREGRINE_DSYM_DIR")
fi
if [ -n "${PEREGRINE_IPA_DIR:-}" ]; then
  SUITE_ARGS+=(--ipa-dir "$PEREGRINE_IPA_DIR")
fi
if [ -n "${PEREGRINE_SUITE_WEBHOOK:-}" ]; then
  SUITE_ARGS+=(--webhook "$PEREGRINE_SUITE_WEBHOOK")
fi
if [ "${PEREGRINE_GITLAB_AUTO_SYNC:-0}" = "1" ]; then
  SUITE_ARGS+=(--gitlab-sync)
fi
if [ "${PEREGRINE_VLM_AUDIT:-0}" = "1" ]; then
  SUITE_ARGS+=(--vlm-audit)
fi

python3 "${SUITE_ARGS[@]}" && SUITE_RC=0 || SUITE_RC=$?

echo "=== Refresh Trend Dashboard ==="
python3 tools/launch/cli.py trend --rounds-dir "$REPORT_DIR" --out "$REPORT_DIR/trend-report.html" || true

# Surface the suite verdict to launchd (non-zero when any app FAILed or the suite itself broke).
exit "${SUITE_RC:-0}"
