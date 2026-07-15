# macOS local agent

The macOS local agent consumes server local events from `server/` and turns them into native macOS actions:

- open the Apple product URL with `open`
- play a sound with `afplay`
- show a macOS notification with `osascript`
- acknowledge the event through `/api/local/events/:id/ack`

It does not parse Apple pages or own alert rules. The server remains the source of truth for scanning, rules, reminder windows, and delivery records.

## Requirements

- macOS logged-in user session
- Node.js 22 LTS or newer
- A running Apple Mac Monitor server
- `LOCAL_SCRIPT_TOKEN` from the server `.env`

## One-shot dry run

Use `--dry-run` before installing launchd. Dry-run mode still calls the server and acknowledges claimed events, but it only logs native actions instead of calling `open`, `afplay`, or `osascript`.

```bash
cd /path/to/apple-mac-monitor
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="your_local_script_token" \
node macos/run-mac-monitor.js --once --dry-run
```

If the server has no pending local events, the command prints `no local events`.

## Run in the foreground

```bash
cd /path/to/apple-mac-monitor
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="your_local_script_token" \
macos/run-mac-monitor.sh
```

Optional environment variables:

```bash
APPLE_MONITOR_INTERVAL_SECONDS=10
APPLE_MONITOR_OPEN_BROWSER=true
APPLE_MONITOR_BEEP=true
APPLE_MONITOR_NOTIFICATION=true
APPLE_MONITOR_LOG_FILE="$HOME/Library/Logs/apple-mac-monitor/agent.log"
```

## Install as a LaunchAgent

The installer writes a user LaunchAgent plist to `~/Library/LaunchAgents/com.pomeva.apple-mac-monitor.plist`. The plist contains `LOCAL_SCRIPT_TOKEN`, so the file is written with `chmod 600`.

```bash
cd /path/to/apple-mac-monitor
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="your_local_script_token" \
macos/install-launch-agent.sh
```

Logs are written to:

```text
~/Library/Logs/apple-mac-monitor/
```

## Uninstall

```bash
cd /path/to/apple-mac-monitor
macos/uninstall-launch-agent.sh
```

This stops the user LaunchAgent and removes its plist. It does not remove logs.
