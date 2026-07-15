#!/bin/sh
set -eu

LABEL="com.pomeva.apple-mac-monitor"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
RUNNER="$SCRIPT_DIR/run-mac-monitor.sh"
TEMPLATE="$SCRIPT_DIR/$LABEL.plist"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs/apple-mac-monitor"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$LABEL.plist"
SERVER_URL="${APPLE_MONITOR_SERVER_URL:-http://127.0.0.1:8787}"
TOKEN="${APPLE_MONITOR_LOCAL_SCRIPT_TOKEN:-${LOCAL_SCRIPT_TOKEN:-}}"
INTERVAL_SECONDS="${APPLE_MONITOR_INTERVAL_SECONDS:-10}"
OPEN_BROWSER="${APPLE_MONITOR_OPEN_BROWSER:-true}"
BEEP="${APPLE_MONITOR_BEEP:-true}"
NOTIFICATION="${APPLE_MONITOR_NOTIFICATION:-true}"
USER_DOMAIN="gui/$(id -u)"

if [ -z "$TOKEN" ]; then
  echo "LOCAL_SCRIPT_TOKEN or APPLE_MONITOR_LOCAL_SCRIPT_TOKEN must be configured." >&2
  exit 2
fi

if ! command -v node >/dev/null 2>&1; then
  echo "Node.js was not found. Install Node.js 22 LTS or newer first." >&2
  exit 127
fi

mkdir -p "$LAUNCH_AGENTS_DIR" "$LOG_DIR"
chmod +x "$RUNNER"

export APPLE_MONITOR_TEMPLATE="$TEMPLATE"
export APPLE_MONITOR_PLIST_PATH="$PLIST_PATH"
export APPLE_MONITOR_RUNNER="$RUNNER"
export APPLE_MONITOR_RENDER_SERVER_URL="$SERVER_URL"
export APPLE_MONITOR_RENDER_TOKEN="$TOKEN"
export APPLE_MONITOR_RENDER_INTERVAL_SECONDS="$INTERVAL_SECONDS"
export APPLE_MONITOR_RENDER_OPEN_BROWSER="$OPEN_BROWSER"
export APPLE_MONITOR_RENDER_BEEP="$BEEP"
export APPLE_MONITOR_RENDER_NOTIFICATION="$NOTIFICATION"
export APPLE_MONITOR_RENDER_AGENT_LOG="$LOG_DIR/agent.log"
export APPLE_MONITOR_RENDER_STDOUT_LOG="$LOG_DIR/stdout.log"
export APPLE_MONITOR_RENDER_STDERR_LOG="$LOG_DIR/stderr.log"

node <<'NODE'
const fs = require('node:fs');

function xmlEscape(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

const replacements = {
  __RUNNER_PATH__: process.env.APPLE_MONITOR_RUNNER,
  __SERVER_URL__: process.env.APPLE_MONITOR_RENDER_SERVER_URL,
  __LOCAL_SCRIPT_TOKEN__: process.env.APPLE_MONITOR_RENDER_TOKEN,
  __INTERVAL_SECONDS__: process.env.APPLE_MONITOR_RENDER_INTERVAL_SECONDS,
  __OPEN_BROWSER__: process.env.APPLE_MONITOR_RENDER_OPEN_BROWSER,
  __BEEP__: process.env.APPLE_MONITOR_RENDER_BEEP,
  __NOTIFICATION__: process.env.APPLE_MONITOR_RENDER_NOTIFICATION,
  __AGENT_LOG_FILE__: process.env.APPLE_MONITOR_RENDER_AGENT_LOG,
  __STDOUT_LOG_FILE__: process.env.APPLE_MONITOR_RENDER_STDOUT_LOG,
  __STDERR_LOG_FILE__: process.env.APPLE_MONITOR_RENDER_STDERR_LOG,
};

let plist = fs.readFileSync(process.env.APPLE_MONITOR_TEMPLATE, 'utf8');
for (const [placeholder, value] of Object.entries(replacements)) {
  plist = plist.split(placeholder).join(xmlEscape(value));
}
fs.writeFileSync(process.env.APPLE_MONITOR_PLIST_PATH, plist, { mode: 0o600 });
NODE

chmod 600 "$PLIST_PATH"
launchctl bootout "$USER_DOMAIN/$LABEL" >/dev/null 2>&1 || true
launchctl bootstrap "$USER_DOMAIN" "$PLIST_PATH"
launchctl kickstart -k "$USER_DOMAIN/$LABEL" >/dev/null 2>&1 || true

echo "Installed $LABEL"
echo "Plist: $PLIST_PATH"
echo "Logs: $LOG_DIR"
