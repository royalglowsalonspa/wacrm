import { requireApiKey } from '@/lib/auth/api-context';
import { badRequest, fail, ok, toApiErrorResponse } from '@/lib/api/v1/respond';

const statuses = new Set([
  'pending', 'confirmed', 'rejected', 'in_progress', 'completed', 'cancelled', 'no_show',
  'rescheduled',
]);
const identifier = /^[A-Za-z0-9_-]{1,100}$/;
const bookingReference = /^BK-[A-Z0-9-]{1,79}$/;
const calendarDate = /^\d{4}-\d{2}-\d{2}$/;
const localTime = /^([01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?$/;
const utcTimestamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/;
const bookingMobile = /^\+91[6-9]\d{9}$/;

function isValidDate(value: string) {
  const date = new Date(value);
  return Number.isFinite(date.getTime()) && date.toISOString().startsWith(value.slice(0, 10));
}

export async function POST(request: Request) {
  try {
    const { accountId, createdBy, supabase } = await requireApiKey(request, 'bookings:sync');
    if (!createdBy) return fail('forbidden', 'This key needs an active workspace member.', 403);

    const text = await request.text();
    if (text.length > 4096) throw badRequest('The booking snapshot is too large.');
    let body: unknown;
    try {
      body = JSON.parse(text);
    } catch {
      throw badRequest('A JSON booking snapshot is required.');
    }
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      throw badRequest('A JSON booking snapshot is required.');
    }

    const { booking_id, booking_reference, branch_id, status, booking_date_ist,
      start_time_ist, end_time_ist, updated_at_utc, customer_phone, customer_name } = body as Record<string, unknown>;
    if (
      typeof booking_id !== 'string' || !identifier.test(booking_id) ||
      typeof booking_reference !== 'string' || !bookingReference.test(booking_reference) ||
      typeof branch_id !== 'string' || !identifier.test(branch_id) ||
      typeof status !== 'string' || !statuses.has(status) ||
      typeof booking_date_ist !== 'string' || !calendarDate.test(booking_date_ist) ||
      !isValidDate(booking_date_ist) ||
      typeof start_time_ist !== 'string' || !localTime.test(start_time_ist) ||
      typeof end_time_ist !== 'string' || !localTime.test(end_time_ist) ||
      typeof updated_at_utc !== 'string' || !utcTimestamp.test(updated_at_utc) ||
      !isValidDate(updated_at_utc)
    ) {
      throw badRequest('The booking snapshot has invalid fields.');
    }

    const phone = typeof customer_phone === 'string' && bookingMobile.test(customer_phone)
      ? customer_phone.slice(1) : null;
    const name = phone && typeof customer_name === 'string'
      ? Array.from(customer_name.replace(/\p{Cc}/gu, ' ').trim()).slice(0, 120).join('') || null
      : null;

    const { data, error } = await supabase.rpc('royal_glow_sync_booking', {
      p_account_id: accountId,
      p_user_id: createdBy,
      p_booking_id: booking_id,
      p_reference: booking_reference,
      p_branch_id: branch_id,
      p_status: status,
      p_booking_date: booking_date_ist,
      p_start: start_time_ist,
      p_end: end_time_ist,
      p_revision: updated_at_utc,
      p_phone: phone,
      p_name: name,
    });
    if (error) return fail('internal', 'The booking could not be synchronized.', 500);
    if (data === 'conflict') return fail('booking_conflict', 'The booking revision conflicts with a saved snapshot.', 409);
    if (data === 'configuration_missing') return fail('unavailable', 'The Salon Bookings pipeline needs attention.', 503);
    if (data === 'forbidden') return fail('forbidden', 'This key needs an active workspace member.', 403);
    if (!['created', 'updated', 'unchanged', 'stale'].includes(data)) {
      return fail('internal', 'The booking could not be synchronized.', 500);
    }
    return ok({ result: data }, data === 'created' ? 201 : 200);
  } catch (error) {
    return toApiErrorResponse(error);
  }
}
