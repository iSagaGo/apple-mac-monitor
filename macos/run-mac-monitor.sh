#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
export PATH

if ! command -v node >/dev/null 2>&1; then
  echo "Node.js was not found. Install Node.js 22 LTS or newer first." >&2
  exit 127
fi

exec node "$SCRIPT_DIR/run-mac-monitor.js" "$@"
