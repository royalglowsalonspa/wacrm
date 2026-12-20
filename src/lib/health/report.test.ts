import { describe, expect, it, vi } from 'vitest'
import type { SupabaseClient } from '@supabase/supabase-js'

import { buildHealthReport, cacheProbe, probeDatabase } from './report'

function fakeClient(result: Promise<{ error: unknown; status?: number }>) {
  const calls: Array<[string, ...unknown[]]> = []
  const builder = {
    select: (...args: unknown[]) => {
      calls.push(['select', ...args])
      return builder
    },
    limit: (n: number) => {
      calls.push(['limit', n])
      return builder
    },
    abortSignal: (signal: AbortSignal) => {
      calls.push(['abortSignal', signal])
      return result
    },
  }
  const client = {
    from: (table: string) => {
      calls.push(['from', table])
      return builder
    },
  } as unknown as SupabaseClient
  return { client, calls }
}

describe('probeDatabase', () => {
  it('reports ok when the head query succeeds', async () => {
    const { client, calls } = fakeClient(Promise.resolve({ error: null }))
    await expect(probeDatabase(() => client)).resolves.toBe('ok')
    expect(calls).toContainEqual(['select', 'id', { head: true }])
    expect(calls).toContainEqual(['limit', 1])
  })

  it('reports unreachable when the query returns an error', async () => {
    const { client } = fakeClient(Promise.resolve({ error: { message: 'boom' } }))
    await expect(probeDatabase(() => client)).resolves.toBe('unreachable')
  })

  it('reports unreachable when the query rejects', async () => {
    const { client } = fakeClient(Promise.reject(new Error('fetch failed')))
    await expect(probeDatabase(() => client)).resolves.toBe('unreachable')
  })

  it('reports unreachable when the client cannot be built', async () => {
    const failingFactory = () => {
      throw new Error('supabaseKey is required')
    }
    await expect(probeDatabase(failingFactory)).resolves.toBe('unreachable')
  })

  it('bounds the query with a timeout signal', async () => {
    const { client, calls } = fakeClient(Promise.resolve({ error: null }))
    await probeDatabase(() => client, 50)
    const signalCall = calls.find(([kind]) => kind === 'abortSignal')
    expect(signalCall?.[1]).toBeInstanceOf(AbortSignal)
  })

  it('logs an upstream status without logging the upstream error body', async () => {
    const warning = vi.spyOn(console, 'warn').mockImplementation(() => {})
    try {
      const { client } = fakeClient(Promise.resolve({
        error: { message: 'private upstream details' },
        status: 503,
      }))
      await expect(probeDatabase(() => client)).resolves.toBe('unreachable')
      expect(warning).toHaveBeenCalledOnce()
      expect(JSON.parse(warning.mock.calls[0][0])).toEqual({
        event: 'health.database_probe_failed',
        reason: 'upstream_response',
        elapsedMs: expect.any(Number),
        upstreamStatus: 503,
      })
    } finally {
      warning.mockRestore()
    }
  })

  it('distinguishes a timeout from an SDK transport error', async () => {
    const warning = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const timeout = vi.spyOn(AbortSignal, 'timeout').mockReturnValue(
      AbortSignal.abort(new DOMException('Deadline exceeded', 'TimeoutError')),
    )
    try {
      const { client } = fakeClient(Promise.resolve({
        error: { message: 'private transport details' },
        status: 0,
      }))
      await expect(probeDatabase(() => client, 5)).resolves.toBe('unreachable')
      expect(warning).toHaveBeenCalledOnce()
      expect(JSON.parse(warning.mock.calls[0][0])).toEqual({
        event: 'health.database_probe_failed',
        reason: 'timeout',
        elapsedMs: expect.any(Number),
      })
    } finally {
      timeout.mockRestore()
      warning.mockRestore()
    }
  })
})

describe('cacheProbe', () => {
  it('reuses the last result inside the window', async () => {
    let clock = 0
    const probe = vi.fn(async () => 'ok' as const)
    const check = cacheProbe(probe, 5_000, () => clock)
    await check()
    clock = 4_999
    await check()
    expect(probe).toHaveBeenCalledTimes(1)
    clock = 5_000
    await check()
    expect(probe).toHaveBeenCalledTimes(2)
  })

  it('shares one probe between concurrent callers', async () => {
    let release: (status: 'ok') => void = () => {}
    const probe = vi.fn(
      () =>
        new Promise<'ok'>((resolve) => {
          release = resolve
        }),
    )
    const check = cacheProbe(probe, 5_000, () => 0)
    const first = check()
    const second = check()
    release('ok')
    await expect(Promise.all([first, second])).resolves.toEqual(['ok', 'ok'])
    expect(probe).toHaveBeenCalledTimes(1)
  })

  it('caches an unreachable result too, so an outage is not hammered', async () => {
    const probe = vi.fn(async () => 'unreachable' as const)
    const check = cacheProbe(probe, 5_000, () => 0)
    await check()
    await check()
    expect(probe).toHaveBeenCalledTimes(1)
  })
})

describe('buildHealthReport', () => {
  it('is ok when the database is reachable', () => {
    expect(buildHealthReport('1.2.3', 'ok')).toEqual({
      status: 'ok',
      version: '1.2.3',
      checks: { database: 'ok' },
    })
  })

  it('is degraded when the database is unreachable', () => {
    expect(buildHealthReport('1.2.3', 'unreachable').status).toBe('degraded')
  })
})
