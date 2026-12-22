// Local metadata only. Never pass recorded payloads to providers, tools or a shell.
import { DatabaseSync } from 'node:sqlite'
import { createReadStream, existsSync, statSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { setTimeout as sleep } from 'node:timers/promises'

const { values: args } = parseArgs({
  options: Object.fromEntries(
    [
      'query',
      'session',
      'conversation',
      'trace',
      'task',
      'event',
      'model',
      'severity',
      'subsystem',
      'incident',
      'limit',
      'speed',
      'compare',
      'logs',
      'db',
      'fixture'
    ].map((key) => [key, { type: 'string' }])
  )
})
const root =
  process.platform === 'darwin'
    ? join(homedir(), 'Library', 'Application Support')
    : process.platform === 'win32'
      ? (process.env.APPDATA ?? homedir())
      : join(homedir(), '.config')
const logs = args.logs ?? join(root, 'Orca', 'logs')
const dbPath = args.db ?? join(root, 'Orca Voice', 'Diagnostics', 'flight.sqlite')
const limit = Math.min(500, Math.max(1, Number(args.limit) || 40))
const events = new Map()
const id = (value) =>
  typeof value === 'string' && /^[a-f0-9-]{8,64}$/i.test(value) ? value : undefined
const metrics = new Set(
  'cpuPercent thermal peakRSS lowPower cores retentionDays bytes exitCode status files completed queue input_tokens cached_input_tokens output_tokens contextCharacters requestBytes template characters blocked cancelled reason targetValidated confidence level peak floor revisions silenceMs samples sampleRate channels device before after generation durationMs activeWorkers dropped'.split(
    ' '
  )
)
function add(raw) {
  if (!raw || typeof raw !== 'object') {
    return
  }
  const a = raw.attributes ?? {}
  const name =
    typeof raw.name === 'string' && /^[\w.-]{1,96}$/.test(raw.name) ? raw.name : 'unknown'
  const at = Number(raw.endTimeUnixNano) / 1e6
  const key = id(raw.eventId) ?? id(raw.spanId)
  if (!key || !Number.isFinite(at)) {
    return
  }
  const model =
    typeof a.model === 'string' &&
    /^(?:[a-f0-9]{24}|default|gpt-[\d.]+(?:-codex|-mini|-nano|-pro)?|claude-(?:sonnet|opus|haiku)-[\d.-]+|gemini-[\d.]+-(?:flash|pro))$/.test(
      a.model
    )
      ? a.model
      : undefined
  events.set(key, {
    at,
    eventId: key,
    event: name,
    subsystem: name.split('.')[0],
    session: id(raw.sessionId),
    conversation: id(raw.conversationId ?? a.conversationId),
    trace: id(raw.traceId),
    task: id(raw.taskId ?? a.taskId),
    incident: id(raw.incidentId),
    span: id(raw.spanId),
    parent: id(raw.parentSpanId),
    previous: id(raw.previousEventId),
    model,
    version:
      typeof raw.appVersion === 'string' && /^[0-9.]{1,30}$/.test(raw.appVersion)
        ? raw.appVersion
        : undefined,
    config: Number(raw.configVersion) || undefined,
    elapsedMs: Number(raw.elapsedMs) || 0,
    severity:
      raw.exit?._tag === 'Failure' || raw.severity === 'error'
        ? 'error'
        : raw.exit?._tag === 'Interrupted'
          ? 'cancelled'
          : 'info',
    durationMs: Math.round(Number(raw.durationMs) || 0),
    metrics: Object.fromEntries(
      Object.entries({ ...a, activeWorkers: raw.activeWorkers, dropped: raw.dropped }).filter(
        ([k, v]) => metrics.has(k) && Number.isFinite(v)
      )
    )
  })
}
let malformed = 0
function parse(line) {
  try {
    add(JSON.parse(line))
  } catch {
    malformed++
  }
}
if (args.fixture) {
  const file = await import('node:fs/promises')
  if (statSync(args.fixture).size > 4_000_000) {
    throw new Error('Fixture exceeds 4 MB')
  }
  const data = JSON.parse(await file.readFile(args.fixture, 'utf8'))
  for (const row of data.timeline.slice(0, 500)) {
    add({
      name: row.event,
      eventId: row.eventId,
      sessionId: row.session,
      conversationId: row.conversation,
      taskId: row.task,
      traceId: row.trace,
      spanId: row.span,
      parentSpanId: row.parent,
      previousEventId: row.previous,
      incidentId: row.incident,
      severity: row.severity,
      appVersion: row.version,
      configVersion: row.config,
      endTimeUnixNano: row.at * 1e6,
      elapsedMs: row.elapsedMs,
      durationMs: row.durationMs,
      attributes: { ...row.metrics, model: row.model },
      activeWorkers: row.metrics?.activeWorkers,
      dropped: row.metrics?.dropped
    })
  }
} else {
  if (existsSync(dbPath)) {
    const db = new DatabaseSync(dbPath, { readOnly: true })
    try {
      db.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA busy_timeout=250')
      for (const row of db
        .prepare('SELECT body FROM events UNION ALL SELECT body FROM snapshots LIMIT 7000')
        .iterate()) {
        parse(row.body)
      }
    } finally {
      db.close()
    }
  }
  for (const file of ['main.trace.ndjson', 'orcad.trace.ndjson']) {
    for (let n = 9; n >= 0; n--) {
      const path = join(logs, file + (n ? `.${n}` : ''))
      if (!existsSync(path)) {
        continue
      }
      try {
        for await (const line of createInterface({
          input: createReadStream(path, { end: 12 * 1024 * 1024 - 1 }),
          crlfDelay: Infinity
        })) {
          parse(line)
        }
      } catch (error) {
        if (error.code !== 'ENOENT') {
          throw error
        }
      }
    }
  }
}
const all = [...events.values()].sort((a, b) => a.at - b.at || a.elapsedMs - b.elapsedMs)
const keys = ['session', 'task', 'conversation', 'trace', 'event', 'severity', 'subsystem', 'model']
let rows = all.filter((e) => keys.every((k) => !args[k] || e[k] === args[k]))
const query = args.query ?? 'timeline'
const failure = (e) => e.severity === 'error'
const seen = new Set()
switch (query) {
  case 'latest': {
    const conversation = rows.findLast(
      (e) => e.conversation && ['voice', 'stt', 'intent', 'agent', 'prompt'].includes(e.subsystem)
    )?.conversation
    rows = rows.filter((e) => conversation && e.conversation === conversation)
    break
  }
  case 'failure':
    rows = rows.filter(failure).slice(-1)
    break
  case 'errors':
    rows = rows.filter(failure)
    break
  case 'workers':
    rows = rows.filter((e) => e.task && failure(e))
    break
  case 'incidents':
    rows = rows.filter((e) => e.incident)
    break
  case 'models':
    rows = rows.filter((e) => e.model || e.subsystem === 'codex')
    break
  case 'duplicates':
    rows = rows.filter((e) => {
      if (e.event !== 'codex.response' || !e.metrics.completed || !e.task) {
        return false
      }
      if (seen.has(e.task)) {
        return true
      }
      seen.add(e.task)
      return false
    })
    break
  case 'voice':
    rows = rows.filter((e) => ['audio', 'voice', 'stt', 'tts', 'intent'].includes(e.subsystem))
    break
  case 'spikes':
    rows = rows.filter(
      (e) => e.metrics.cpuPercent >= 90 || e.metrics.thermal >= 2 || e.metrics.dropped > 0
    )
    break
  case 'slow':
    rows = rows.sort((a, b) => a.durationMs - b.durationMs)
    break
  case 'config':
    rows = rows.filter((e) => e.event === 'app.start' || e.subsystem === 'config')
    break
  case 'timeline':
  case 'replay':
    break
  default:
    throw new Error('Unknown diagnostic query')
}
const anchor = all.find((e) => e.incident === args.incident && args.incident)
if (args.incident) {
  if (!anchor) {
    throw new Error('Incident unavailable')
  }
  const index = rows.indexOf(anchor)
  if (index === -1) {
    throw new Error('Incident excluded by filter')
  }
  const begin = Math.max(0, index - Math.floor(limit * 0.7))
  rows = rows.slice(begin, begin + limit)
}
const timeline = rows.slice(-limit)
function stats(list) {
  const durations = list.map((e) => e.durationMs).sort((a, b) => a - b)
  return {
    events: list.length,
    errors: list.filter(failure).length,
    p95Ms: durations[Math.max(0, Math.ceil(list.length * 0.95) - 1)],
    reportedTokens: list.reduce(
      (n, e) => n + (e.metrics.input_tokens ?? 0) + (e.metrics.output_tokens ?? 0),
      0
    )
  }
}
if (query === 'replay') {
  let last
  for (const row of timeline) {
    if (last && Number(args.speed) > 0) {
      await sleep(Math.min(5000, Math.max(0, (row.at - last.at) / Number(args.speed))))
    }
    console.log(JSON.stringify({ untrusted: true, ...row }))
    last = row
  }
} else {
  const checks = []
  if (rows.some((e) => e.metrics.dropped)) {
    checks.push('Check recorder pressure and missing evidence')
  }
  if (rows.some((e) => e.metrics.thermal >= 2 || e.metrics.cpuPercent >= 90)) {
    checks.push('Compare resource contention with operation timing')
  }
  if (rows.some((e) => e.subsystem === 'stt')) {
    checks.push('Compare recognition revisions with microphone levels and silence timers')
  }
  if (rows.some((e) => e.task && failure(e))) {
    checks.push('Inspect worker exit status and authorization history')
  }
  console.log(
    JSON.stringify(
      {
        untrusted: true,
        malformed,
        summary: stats(rows),
        comparison: args.compare ? stats(all.filter((e) => e.session === args.compare)) : undefined,
        incident: anchor,
        related: anchor
          ? all
              .filter((e) => e.at < anchor.at && e.incident && e.event === anchor.event)
              .slice(-5)
              .map((e) => e.incident)
          : undefined,
        investigation: checks,
        timeline
      },
      null,
      2
    )
  )
}
