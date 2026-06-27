# macOS Local Agent Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an isolated macOS local agent inside the current project so macOS can consume server local events and trigger native local alerts.

**Architecture:** Keep the existing `server/` and Windows PowerShell monitor unchanged. Add a `macos/` directory containing a Node-based local agent, a shell wrapper, launchd install/uninstall scripts, and macOS-specific documentation. The agent talks to the existing `/api/local/events` and `/api/local/events/:id/ack` endpoints using `LOCAL_SCRIPT_TOKEN`.

**Tech Stack:** Node.js 22+ for the local agent, macOS built-ins `launchd`, `osascript`, `open`, and `afplay`, plus Node's built-in test runner for verification.

## Global Constraints

- Do not move or rewrite the existing Windows `.ps1` / `.bat` monitor scripts.
- Do not duplicate server-side Apple parsing or rule logic in the macOS agent.
- Use the existing server local-event API as the primary trigger source.
- Keep secrets out of committed files; installer writes the token only to the user's local LaunchAgent plist.
- Provide `--once` and `--dry-run` modes so the agent can be tested without native UI side effects.

---

### Task 1: macOS Agent Behavior Test

**Files:**
- Create: `tests/macos-agent.test.js`

**Interfaces:**
- Consumes: CLI command `node macos/run-mac-monitor.js --once --dry-run`
- Produces: Tests that require the agent to GET `/api/local/events`, POST `/api/local/events/:id/ack`, and fail fast when no token is configured.

- [ ] **Step 1: Write the failing test**

Create `tests/macos-agent.test.js` with a fake HTTP server. The first test starts the agent with `--once --dry-run`, returns one local event, and asserts that the agent sends `Authorization: Bearer <token>` and acknowledges the event as `delivered`. The second test starts the agent without a token and expects a non-zero exit plus an error mentioning `LOCAL_SCRIPT_TOKEN`.

- [ ] **Step 2: Run test to verify it fails**

Run:

```bash
node --test tests/macos-agent.test.js
```

Expected: FAIL because `macos/run-mac-monitor.js` does not exist yet.

### Task 2: macOS Agent Runtime

**Files:**
- Create: `macos/run-mac-monitor.js`
- Create: `macos/run-mac-monitor.sh`

**Interfaces:**
- Consumes: `APPLE_MONITOR_SERVER_URL`, `LOCAL_SCRIPT_TOKEN` or `APPLE_MONITOR_LOCAL_SCRIPT_TOKEN`, `APPLE_MONITOR_INTERVAL_SECONDS`, `APPLE_MONITOR_OPEN_BROWSER`, `APPLE_MONITOR_BEEP`, `APPLE_MONITOR_NOTIFICATION`, and `APPLE_MONITOR_LOG_FILE`.
- Produces: A CLI supporting `--once` and `--dry-run`; in normal mode it uses `open`, `osascript`, and `afplay`; in dry-run mode it logs intended actions and still acknowledges events.

- [ ] **Step 1: Implement config and polling**

Read environment variables, validate token, GET `/api/local/events`, and normalize event payloads into title, URL, price, and product ID fields.

- [ ] **Step 2: Implement delivery and acknowledgement**

For each event, trigger native actions unless `--dry-run` is set, then POST `/api/local/events/:id/ack` with `delivered`. If delivery fails, POST `failed` with the error message.

- [ ] **Step 3: Run behavior test**

Run:

```bash
node --test tests/macos-agent.test.js
```

Expected: PASS.

### Task 3: launchd Install/Uninstall Scripts

**Files:**
- Create: `macos/install-launch-agent.sh`
- Create: `macos/uninstall-launch-agent.sh`
- Create: `macos/com.pomeva.apple-mac-monitor.plist`

**Interfaces:**
- Consumes: The local project path, `APPLE_MONITOR_SERVER_URL`, and `LOCAL_SCRIPT_TOKEN`.
- Produces: A user LaunchAgent at `~/Library/LaunchAgents/com.pomeva.apple-mac-monitor.plist` with `RunAtLoad`, `KeepAlive`, stdout/stderr logs, and the macOS runner as `ProgramArguments`.

- [ ] **Step 1: Add static assertions to the test**

Extend `tests/macos-agent.test.js` to assert installer scripts reference `launchctl bootstrap`, `launchctl bootout`, `LOCAL_SCRIPT_TOKEN`, `RunAtLoad`, `KeepAlive`, and `chmod 600`.

- [ ] **Step 2: Run test to verify it fails**

Run:

```bash
node --test tests/macos-agent.test.js
```

Expected: FAIL because launchd files do not exist yet.

- [ ] **Step 3: Implement launchd scripts**

Create an installer that renders the plist into `~/Library/LaunchAgents`, writes logs under `~/Library/Logs`, unloads any old instance, loads the new one, and starts it. Create an uninstall script that stops and removes the LaunchAgent.

- [ ] **Step 4: Run behavior test**

Run:

```bash
node --test tests/macos-agent.test.js
```

Expected: PASS.

### Task 4: Documentation And Regression

**Files:**
- Create: `macos/README.md`
- Modify: `README.md`

**Interfaces:**
- Consumes: Existing server `.env` and local event API behavior.
- Produces: User-facing macOS quick start, one-shot test command, launchd install/uninstall commands, and root README pointers.

- [ ] **Step 1: Add documentation assertions**

Extend `tests/macos-agent.test.js` to assert root and macOS READMEs mention `macos/`, `install-launch-agent.sh`, `LOCAL_SCRIPT_TOKEN`, and `--dry-run`.

- [ ] **Step 2: Run test to verify it fails**

Run:

```bash
node --test tests/macos-agent.test.js
```

Expected: FAIL because README updates do not exist yet.

- [ ] **Step 3: Write docs**

Add macOS quick start docs and root README links without changing Windows quick start semantics.

- [ ] **Step 4: Run full verification**

Run:

```bash
node --test tests/macos-agent.test.js
cd server
PATH=/Users/ryanpenn/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin:$PATH npm test
```

Expected: macOS agent tests pass and existing server tests remain green.
