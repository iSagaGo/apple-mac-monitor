#!/usr/bin/env node

const childProcess = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const DEFAULT_SERVER_URL = 'http://127.0.0.1:8787';
const DEFAULT_INTERVAL_SECONDS = 10;
const DEFAULT_SOUND = '/System/Library/Sounds/Ping.aiff';

function parseArgs(argv) {
  const args = {
    once: false,
    dryRun: false,
  };

  for (const arg of argv) {
    if (arg === '--once') {
      args.once = true;
    } else if (arg === '--dry-run') {
      args.dryRun = true;
    } else if (arg === '--help' || arg === '-h') {
      args.help = true;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  return args;
}

function parseBool(value, fallback) {
  if (value === undefined || value === null || value === '') {
    return fallback;
  }
  return ['1', 'true', 'yes', 'on'].includes(String(value).trim().toLowerCase());
}

function parsePositiveInt(value, fallback) {
  const parsed = Number.parseInt(String(value || ''), 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

function trimTrailingSlash(value) {
  return String(value || '').replace(/\/+$/, '');
}

function loadConfig(env, args) {
  const token = env.APPLE_MONITOR_LOCAL_SCRIPT_TOKEN || env.LOCAL_SCRIPT_TOKEN || '';
  if (!token) {
    throw new Error('LOCAL_SCRIPT_TOKEN or APPLE_MONITOR_LOCAL_SCRIPT_TOKEN must be configured');
  }

  return {
    serverUrl: trimTrailingSlash(env.APPLE_MONITOR_SERVER_URL || DEFAULT_SERVER_URL),
    token,
    intervalSeconds: parsePositiveInt(env.APPLE_MONITOR_INTERVAL_SECONDS, DEFAULT_INTERVAL_SECONDS),
    openBrowser: parseBool(env.APPLE_MONITOR_OPEN_BROWSER, true),
    beep: parseBool(env.APPLE_MONITOR_BEEP, true),
    notification: parseBool(env.APPLE_MONITOR_NOTIFICATION, true),
    logFile: env.APPLE_MONITOR_LOG_FILE || '',
    dryRun: args.dryRun,
    once: args.once,
    soundPath: env.APPLE_MONITOR_SOUND_PATH || DEFAULT_SOUND,
  };
}

function usage() {
  return [
    'Usage: run-mac-monitor.js [--once] [--dry-run]',
    '',
    'Required env:',
    '  LOCAL_SCRIPT_TOKEN or APPLE_MONITOR_LOCAL_SCRIPT_TOKEN',
    '',
    'Optional env:',
    `  APPLE_MONITOR_SERVER_URL       default ${DEFAULT_SERVER_URL}`,
    `  APPLE_MONITOR_INTERVAL_SECONDS default ${DEFAULT_INTERVAL_SECONDS}`,
    '  APPLE_MONITOR_OPEN_BROWSER     default true',
    '  APPLE_MONITOR_BEEP             default true',
    '  APPLE_MONITOR_NOTIFICATION     default true',
    '  APPLE_MONITOR_LOG_FILE',
  ].join('\n');
}

function appendLog(config, line) {
  const text = `${new Date().toISOString()} ${line}`;
  process.stdout.write(`${text}\n`);
  if (!config.logFile) {
    return;
  }
  fs.mkdirSync(path.dirname(config.logFile), { recursive: true });
  fs.appendFileSync(config.logFile, `${text}${os.EOL}`, 'utf8');
}

async function requestJson(config, pathname, options = {}) {
  const response = await fetch(`${config.serverUrl}${pathname}`, {
    method: options.method || 'GET',
    headers: {
      authorization: `Bearer ${config.token}`,
      accept: 'application/json',
      ...(options.body ? { 'content-type': 'application/json; charset=utf-8' } : {}),
    },
    body: options.body ? JSON.stringify(options.body) : undefined,
  });

  let body = {};
  const text = await response.text();
  if (text) {
    body = JSON.parse(text);
  }

  if (!response.ok) {
    throw new Error(`Server request failed ${response.status}: ${body.error || pathname}`);
  }

  return body;
}

function normalizeEvent(event) {
  const payload = event?.payload || {};
  const url = payload.canonicalUrl || payload.url || '';
  const title = payload.title || payload.productLabel || 'Apple Mac';
  const price = payload.price === undefined || payload.price === null ? '' : String(payload.price);
  const productId = payload.productId || '';

  return {
    id: Number(event.id),
    url: String(url),
    title: String(title),
    price,
    productId: String(productId),
  };
}

function runCommand(config, command, args) {
  if (config.dryRun) {
    appendLog(config, `[dry-run] ${command} ${args.map((item) => JSON.stringify(item)).join(' ')}`);
    return;
  }

  const result = childProcess.spawnSync(command, args, {
    stdio: 'ignore',
  });
  if (result.error) {
    throw result.error;
  }
  if (result.status !== 0) {
    throw new Error(`${command} exited with ${result.status}`);
  }
}

function appleScriptString(value) {
  return String(value)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\r?\n/g, ' ');
}

function notifyEvent(config, event) {
  const parts = [event.title, event.price, event.productId, event.url].filter(Boolean);
  const message = parts.join(' | ');
  appendLog(config, `${config.dryRun ? '[dry-run] ' : ''}local event ${event.id}: ${message}`);

  if (config.openBrowser && event.url) {
    runCommand(config, 'open', [event.url]);
  }

  if (config.beep) {
    if (fs.existsSync(config.soundPath)) {
      runCommand(config, 'afplay', [config.soundPath]);
    } else {
      runCommand(config, 'osascript', ['-e', 'beep 3']);
    }
  }

  if (config.notification) {
    runCommand(config, 'osascript', [
      '-e',
      `display notification "${appleScriptString(message)}" with title "Apple Mac Monitor" subtitle "${appleScriptString(
        event.title,
      )}"`,
    ]);
  }
}

async function ackEvent(config, eventId, status, errorMessage = '') {
  const body = { status };
  if (errorMessage) {
    body.error = errorMessage;
  }
  await requestJson(config, `/api/local/events/${eventId}/ack`, {
    method: 'POST',
    body,
  });
}

async function processEvent(config, rawEvent) {
  const event = normalizeEvent(rawEvent);
  if (!Number.isFinite(event.id)) {
    throw new Error('Local event is missing a numeric id');
  }

  try {
    notifyEvent(config, event);
    await ackEvent(config, event.id, 'delivered');
  } catch (error) {
    try {
      await ackEvent(config, event.id, 'failed', error.message);
    } catch (ackError) {
      appendLog(config, `failed to ack local event ${event.id}: ${ackError.message}`);
    }
    throw error;
  }
}

async function runOnce(config) {
  const response = await requestJson(config, '/api/local/events');
  const events = Array.isArray(response.events) ? response.events : [];
  if (events.length === 0) {
    appendLog(config, `${config.dryRun ? '[dry-run] ' : ''}no local events`);
    return 0;
  }

  for (const event of events) {
    await processEvent(config, event);
  }
  return events.length;
}

function sleep(ms) {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

async function run(config) {
  do {
    await runOnce(config);
    if (!config.once) {
      await sleep(config.intervalSeconds * 1000);
    }
  } while (!config.once);
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) {
    process.stdout.write(`${usage()}\n`);
    return;
  }
  const config = loadConfig(process.env, args);
  await run(config);
}

if (require.main === module) {
  main().catch((error) => {
    process.stderr.write(`${error.message}\n`);
    process.exitCode = error.message.includes('LOCAL_SCRIPT_TOKEN') ? 2 : 1;
  });
}

module.exports = {
  loadConfig,
  normalizeEvent,
  runOnce,
};
