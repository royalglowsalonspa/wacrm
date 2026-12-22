import type { SupabaseClient } from '@supabase/supabase-js'
import { setTimeout as delay } from 'node:timers/promises'

// A Supabase gateway response can take almost 2s before network and TLS time.
// Allow 3s per attempt and one fresh attempt for transport failures, within 6.2s.
export const DATABASE_PROBE_TIMEOUT_MS = 3_000
const DATABASE_PROBE_RETRY_DELAY_MS = 200
export const DATABASE_PROBE_CACHE_MS = 5_000

export type DatabaseStatus = 'ok' | 'unreachable'

export interface HealthReport {
  status: 'ok' | 'degraded'
  version: string
  checks: { database: DatabaseStatus }
}

export async function probeDatabase(
  getClient: () => SupabaseClient,
  timeoutMs: number = DATABASE_PROBE_TIMEOUT_MS,
): Promise<DatabaseStatus> {
  const started = performance.now()
  let client: SupabaseClient
  try {
    client = getClient()
  } catch {
    logDatabaseProbeEvent('health.database_probe_failed', started, { reason: 'client_initialization' })
    return 'unreachable'
  }

  let failure = await attemptDatabaseProbe(client, timeoutMs)
  // Retry only a read-only HEAD probe whose request never completed. An actual
  // HTTP error is surfaced immediately, including credentials and server errors.
  if (failure && failure.reason !== 'upstream_response') {
    logDatabaseProbeEvent('health.database_probe_retry', started, failure)
    await delay(DATABASE_PROBE_RETRY_DELAY_MS)
    failure = await attemptDatabaseProbe(client, timeoutMs)
    if (!failure) {
      console.info(JSON.stringify({
        event: 'health.database_probe_recovered',
        elapsedMs: Math.round(performance.now() - started),
      }))
    }
  }

  if (!failure) return 'ok'
  logDatabaseProbeEvent('health.database_probe_failed', started, failure)
  return 'unreachable'
}

type ProbeFailure = {
  reason: 'client_initialization' | 'timeout' | 'upstream_response' | 'transport'
  upstreamStatus?: number
}

async function attemptDatabaseProbe(
  client: SupabaseClient,
  timeoutMs: number,
): Promise<ProbeFailure | null> {
  const signal = AbortSignal.timeout(timeoutMs)
  try {
    const { error, status } = await client
      .from('accounts')
      .select('id', { head: true })
      .limit(1)
      // PostgREST retries transport errors with exponential backoff, but an
      // aborted signal cannot be reused. Own the bounded retry for this probe.
      .retry(false)
      .abortSignal(signal)

    if (signal.aborted) return { reason: 'timeout' }
    if (!error) return null
    if (Number.isInteger(status) && status >= 400 && status <= 599) {
      return { reason: 'upstream_response', upstreamStatus: status }
    }
    return { reason: 'transport' }
  } catch {
    return { reason: signal.aborted ? 'timeout' : 'transport' }
  }
}

function logDatabaseProbeEvent(
  event: 'health.database_probe_failed' | 'health.database_probe_retry',
  started: number,
  failure: ProbeFailure,
) {
  // Omit the upstream error body and exception. They may contain private details.
  console.warn(JSON.stringify({
    event,
    ...failure,
    elapsedMs: Math.round(performance.now() - started),
  }))
}

export function cacheProbe(
  probe: () => Promise<DatabaseStatus>,
  ttlMs: number,
  now: () => number = Date.now,
): () => Promise<DatabaseStatus> {
  let cached: { status: DatabaseStatus; expiresAt: number } | null = null
  let inFlight: Promise<DatabaseStatus> | null = null

  return () => {
    if (cached && cached.expiresAt > now()) return Promise.resolve(cached.status)
    inFlight ??= probe()
      .then((status) => {
        cached = { status, expiresAt: now() + ttlMs }
        return status
      })
      .finally(() => {
        inFlight = null
      })
    return inFlight
  }
}

export function buildHealthReport(version: string, database: DatabaseStatus): HealthReport {
  return {
    status: database === 'ok' ? 'ok' : 'degraded',
    version,
    checks: { database },
  }
}
