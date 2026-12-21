'use strict';

/**
 * Read-only ZCode usage projection.
 *
 * Inputs are the local ZCode SQLite database. `model_usage.input_tokens`
 * already includes cache reads/writes, so `total = input + output`; cache
 * fields are exposed separately and must not be added again.
 */

const { DatabaseSync } = require('node:sqlite');

// "Today" and "project" totals cover every usage row in range, which on a large
// database costs far more than the single-session queries. A snapshot reuses
// them until a usage row is added or this interval elapses; the session numbers
// are always recomputed.
const SNAPSHOT_TTL_MS = 30_000;
const snapshotCaches = new WeakMap();

function integer(value) {
  return typeof value === 'number' && Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : 0;
}

function bucket(row) {
  const input = integer(row.input_tokens);
  const output = integer(row.output_tokens);
  const cacheRead = integer(row.cache_read_input_tokens);
  const cacheWrite = integer(row.cache_creation_input_tokens);
  return {
    input,
    output,
    cacheRead,
    cacheWrite,
    uncached: Math.max(0, input - cacheRead - cacheWrite),
    total: input + output,
  };
}

function emptySummary() {
  return {
    requests: 0,
    input: 0,
    output: 0,
    cacheRead: 0,
    cacheWrite: 0,
    uncached: 0,
    total: 0,
    ttftMs: null,
    ttftSamples: 0,
  };
}

function summarize(rows) {
  const result = emptySummary();
  let ttftSum = 0;
  let ttftSamples = 0;
  for (const row of rows) {
    const value = bucket(row);
    result.requests += 1;
    result.input += value.input;
    result.output += value.output;
    result.cacheRead += value.cacheRead;
    result.cacheWrite += value.cacheWrite;
    result.uncached += value.uncached;
    result.total += value.total;
    const ttft = integer(row.time_to_first_token_ms);
    if (ttft > 0) {
      ttftSum += ttft;
      ttftSamples += 1;
    }
  }
  result.ttftSamples = ttftSamples;
  result.ttftMs = ttftSamples > 0 ? Math.round(ttftSum / ttftSamples) : null;
  return result;
}

// Same result as summarize(rows), reduced inside SQLite so a large range never
// has to be materialised in JavaScript. `prefix` qualifies the usage columns
// when the query joins another table.
function aggregateSummary(db, prefix, from, where, params) {
  const value = column => `MAX(CAST(COALESCE(${prefix}${column}, 0) AS INTEGER), 0)`;
  const input = value('input_tokens');
  const output = value('output_tokens');
  const cacheRead = value('cache_read_input_tokens');
  const cacheWrite = value('cache_creation_input_tokens');
  const ttft = value('time_to_first_token_ms');
  const row = db.prepare(`
    SELECT COUNT(*) AS requests,
           COALESCE(SUM(${input}), 0) AS input,
           COALESCE(SUM(${output}), 0) AS output,
           COALESCE(SUM(${cacheRead}), 0) AS cacheRead,
           COALESCE(SUM(${cacheWrite}), 0) AS cacheWrite,
           COALESCE(SUM(MAX(${input} - ${cacheRead} - ${cacheWrite}, 0)), 0) AS uncached,
           COALESCE(SUM(CASE WHEN ${ttft} > 0 THEN ${ttft} ELSE 0 END), 0) AS ttftSum,
           COALESCE(SUM(CASE WHEN ${ttft} > 0 THEN 1 ELSE 0 END), 0) AS ttftSamples
    FROM ${from}
    WHERE ${where}
  `).get(...params);
  const requests = integer(row.requests);
  const inputTotal = integer(row.input);
  const outputTotal = integer(row.output);
  const ttftSamples = integer(row.ttftSamples);
  return {
    requests,
    input: inputTotal,
    output: outputTotal,
    cacheRead: integer(row.cacheRead),
    cacheWrite: integer(row.cacheWrite),
    uncached: integer(row.uncached),
    total: inputTotal + outputTotal,
    ttftMs: ttftSamples > 0 ? Math.round(integer(row.ttftSum) / ttftSamples) : null,
    ttftSamples,
  };
}

function openDb(dbPath) {
  return new DatabaseSync(dbPath, { readOnly: true });
}

function readSession(db, sessionId) {
  return db.prepare(`
    SELECT id, parent_id, directory, project_id, title
    FROM session WHERE id = ?
  `).get(sessionId) ?? null;
}

function modelRows(db, where, params) {
  return db.prepare(`
    SELECT session_id, turn_id, query_source, status, started_at,
           time_to_first_token_ms, input_tokens, output_tokens,
           reasoning_tokens, cache_creation_input_tokens,
           cache_read_input_tokens, computed_total_tokens
    FROM model_usage
    WHERE ${where}
    ORDER BY started_at ASC, id ASC
  `).all(...params);
}

function sessionUsage(db, sessionId, contextWindow = null) {
  const session = readSession(db, sessionId);
  const rows = modelRows(db, 'session_id = ?', [sessionId]);
  return {
    session,
    ...summarize(rows),
    context: contextFromRows(rows, contextWindow),
  };
}

function contextFromRows(rows, window = null) {
  const last = rows.at(-1);
  if (!last) return { used: 0, window: null, ratio: null };
  const used = integer(last.input_tokens);
  const size = integer(window);
  return { used, window: size > 0 ? size : null, ratio: size > 0 ? used / size : null };
}

function sessionActivity(db, sessionId) {
  const turns = db.prepare('SELECT COUNT(*) AS count FROM turn_usage WHERE session_id = ?').get(sessionId);
  const tools = db.prepare(`
    SELECT COUNT(*) AS count,
           COALESCE(SUM(duration_ms), 0) AS durationMs,
           COALESCE(SUM(CASE WHEN status = 'error' THEN 1 ELSE 0 END), 0) AS errors
    FROM tool_usage WHERE session_id = ?
  `).get(sessionId);
  const models = db.prepare(`
    SELECT COUNT(*) AS count, COALESCE(SUM(duration_ms), 0) AS durationMs
    FROM model_usage WHERE session_id = ?
  `).get(sessionId);
  return {
    turns: integer(turns?.count),
    steps: integer(models?.count),
    modelMs: integer(models?.durationMs),
    toolMs: integer(tools?.durationMs),
    toolCalls: integer(tools?.count),
    toolErrors: integer(tools?.errors),
  };
}

function localDayRange(now = new Date()) {
  const start = new Date(now);
  start.setHours(0, 0, 0, 0);
  const end = new Date(start);
  end.setDate(end.getDate() + 1);
  return { start: start.getTime(), end: end.getTime() };
}

function todayUsage(db, now = new Date()) {
  const range = localDayRange(now);
  return aggregateSummary(db, '', 'model_usage', 'started_at >= ? AND started_at < ?', [range.start, range.end]);
}

function projectUsage(db, directory) {
  return aggregateSummary(db, 'mu.', 'model_usage mu JOIN session s ON s.id = mu.session_id', 's.directory = ?', [directory]);
}

// New usage rows always take the greatest rowid, so one indexed lookup tells
// whether anything was added since the last snapshot. An update to a row that
// is already counted (a request finishing) is picked up by the TTL instead.
function usageFingerprint(db) {
  try {
    return integer(db.prepare('SELECT MAX(rowid) AS last FROM model_usage').get()?.last);
  } catch {
    return null;
  }
}

function scopedTotals(db, now, directory) {
  let cache = snapshotCaches.get(db);
  if (!cache) {
    cache = { fingerprint: null, at: 0, dayStart: null, today: null, projects: new Map() };
    snapshotCaches.set(db, cache);
  }
  const dayStart = localDayRange(now).start;
  const fingerprint = usageFingerprint(db);
  if (cache.fingerprint !== fingerprint || now.getTime() - cache.at >= SNAPSHOT_TTL_MS || cache.dayStart !== dayStart) {
    cache.today = todayUsage(db, now);
    cache.projects = new Map();
    cache.fingerprint = fingerprint;
    cache.at = now.getTime();
    cache.dayStart = dayStart;
  }
  let project = null;
  if (directory) {
    if (!cache.projects.has(directory)) cache.projects.set(directory, projectUsage(db, directory));
    project = cache.projects.get(directory);
  }
  return { today: cache.today, project };
}

function usageSnapshot(db, sessionId, now = new Date(), contextWindow = null) {
  const session = sessionUsage(db, sessionId, contextWindow);
  const totals = scopedTotals(db, now, session.session?.directory);
  return {
    session: session.session,
    sessionUsage: session,
    activity: sessionActivity(db, sessionId),
    today: totals.today,
    project: totals.project,
  };
}

module.exports = {
  openDb,
  summarize,
  sessionUsage,
  sessionActivity,
  todayUsage,
  projectUsage,
  usageSnapshot,
  localDayRange,
  bucket,
  SNAPSHOT_TTL_MS,
};
