import type { SupabaseClient } from '@supabase/supabase-js'

export const DATABASE_PROBE_TIMEOUT_MS = 2_000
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
  const signal = AbortSignal.timeout(timeoutMs)
  let client: SupabaseClient
  try {
    client = getClient()
  } catch {
    logDatabaseProbeFailure('client_initialization', started)
    return 'unreachable'
  }

  try {
    const { error, status } = await client
      .from('accounts')
      .select('id', { head: true })
      .limit(1)
      .abortSignal(signal)

    if (!error) return 'ok'
    if (signal.aborted) {
      logDatabaseProbeFailure('timeout', started)
    } else if (Number.isInteger(status) && status >= 400 && status <= 599) {
      logDatabaseProbeFailure('upstream_response', started, status)
    } else {
      logDatabaseProbeFailure('transport', started)
    }
  } catch {
    logDatabaseProbeFailure(signal.aborted ? 'timeout' : 'transport', started)
  }
  return 'unreachable'
}

function logDatabaseProbeFailure(
  reason: 'client_initialization' | 'timeout' | 'upstream_response' | 'transport',
  started: number,
  upstreamStatus?: number,
) {
  // Omit the upstream error body and exception. They may contain private details.
  console.warn(JSON.stringify({
    event: 'health.database_probe_failed',
    reason,
    elapsedMs: Math.round(performance.now() - started),
    upstreamStatus,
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
