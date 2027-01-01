import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ForbiddenError, requireRole, UnauthorizedError } from '@/lib/auth/account'
import { supabaseAdmin } from '@/lib/flows/admin-client'
import { sendTemplateMessage } from '@/lib/whatsapp/meta-api'
import { resolveTemplateRow } from '@/lib/whatsapp/template-body'
import { POST } from './route'

vi.mock('@/lib/auth/account', async (importOriginal) => ({
  ...await importOriginal<typeof import('@/lib/auth/account')>(),
  requireRole: vi.fn(),
}))
vi.mock('@/lib/whatsapp/meta-api', () => ({ sendTemplateMessage: vi.fn() }))
vi.mock('@/lib/flows/admin-client', () => ({ supabaseAdmin: vi.fn() }))
vi.mock('@/lib/whatsapp/encryption', () => ({ decrypt: () => 'test-access-token' }))
vi.mock('@/lib/whatsapp/template-body', () => ({ resolveTemplateRow: vi.fn() }))
vi.mock('@/lib/rate-limit', () => ({
  checkRateLimit: vi.fn(() => ({ success: true })),
  rateLimitResponse: vi.fn(),
  RATE_LIMITS: { broadcast: {} },
}))

type TestAuth = Awaited<ReturnType<typeof requireRole>>
const first = '+1 202 555 0100'
const second = '+1 202 555 0101'

function broadcastRequest() {
  return new Request('http://localhost/api/whatsapp/broadcast', {
    method: 'POST',
    body: JSON.stringify({
      recipients: [{ phone: first }, { phone: second }],
      template_name: 'appointment_reminder',
      template_language: 'en',
    }),
  })
}

beforeEach(() => {
  vi.resetAllMocks()
  vi.mocked(supabaseAdmin).mockReturnValue({
    from: () => ({
      select: () => ({
        eq: () => ({
          single: async () => ({
            data: { phone_number_id: 'phone-id', access_token: 'ciphertext' },
            error: null,
          }),
        }),
      }),
    }),
  } as unknown as ReturnType<typeof supabaseAdmin>)
  vi.mocked(requireRole).mockResolvedValue({
    accountId: 'account-1',
    userId: 'user-1',
    supabase: {},
  } as unknown as TestAuth)
  vi.mocked(resolveTemplateRow).mockResolvedValue({
    row: null,
    malformed: false,
    language: 'en',
  })
})

afterEach(() => {
  vi.restoreAllMocks()
})

describe('POST /api/whatsapp/broadcast server logging', () => {
  it('logs only a structured failure count and keeps per-recipient results', async () => {
    const warning = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const errorLog = vi.spyOn(console, 'error').mockImplementation(() => {})
    const vendorError = 'Meta could not deliver this template'
    vi.mocked(sendTemplateMessage)
      .mockRejectedValueOnce(new Error(vendorError))
      .mockResolvedValueOnce({ messageId: 'wamid.SENT' })

    const response = await POST(broadcastRequest())

    expect(response.status).toBe(200)
    expect(await response.json()).toEqual({
      success: true, total: 2, sent: 1, failed: 1,
      results: [
        { phone: first, status: 'failed', error: vendorError },
        { phone: second, status: 'sent', whatsapp_message_id: 'wamid.SENT' },
      ],
    })
    expect(warning.mock.calls).toEqual([
      ['[whatsapp.broadcast]', { event: 'delivery_failed', count: 1 }],
    ])
    expect(errorLog).not.toHaveBeenCalled()
  })

  it('logs unexpected failures without recording raw errors', async () => {
    const errorLog = vi.spyOn(console, 'error').mockImplementation(() => {})
    vi.mocked(resolveTemplateRow).mockRejectedValueOnce(new Error('private vendor details'))

    const response = await POST(broadcastRequest())

    expect(response.status).toBe(500)
    expect(errorLog.mock.calls).toEqual([
      ['[whatsapp.broadcast]', { event: 'request_failed' }],
    ])
    expect(await response.text()).not.toContain('private vendor details')
  })

  it.each([
    [new UnauthorizedError(), 401],
    [new ForbiddenError(), 403],
  ])('keeps the established authentication status', async (error, status) => {
    const errorLog = vi.spyOn(console, 'error').mockImplementation(() => {})
    vi.mocked(requireRole).mockRejectedValueOnce(error)

    expect((await POST(broadcastRequest())).status).toBe(status)
    expect(sendTemplateMessage).not.toHaveBeenCalled()
    expect(errorLog).not.toHaveBeenCalled()
  })
})
