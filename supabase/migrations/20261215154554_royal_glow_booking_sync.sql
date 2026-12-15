CREATE TABLE public.royal_glow_booking_sync (
    account_id uuid NOT NULL REFERENCES public.accounts(id) ON DELETE CASCADE,
    booking_id text NOT NULL,
    booking_reference text NOT NULL,
    deal_id uuid UNIQUE REFERENCES public.deals(id) ON DELETE SET NULL,
    source_revision timestamptz NOT NULL,
    snapshot jsonb NOT NULL,
    PRIMARY KEY (account_id, booking_id),
    UNIQUE (account_id, booking_reference)
);

ALTER TABLE public.royal_glow_booking_sync ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.royal_glow_booking_sync FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.royal_glow_booking_sync TO service_role;

CREATE FUNCTION public.royal_glow_sync_booking(
    p_account_id uuid, p_user_id uuid, p_booking_id text, p_reference text,
    p_branch_id text, p_status text, p_booking_date date, p_start time,
    p_end time, p_revision timestamptz
) RETURNS text
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
DECLARE
    previous public.royal_glow_booking_sync%ROWTYPE;
    current_snapshot jsonb;
    pipeline uuid;
    stage uuid;
    saved_deal uuid;
    deal_title text;
    deal_status text;
    stage_name text;
BEGIN
    IF NOT EXISTS (
        SELECT FROM public.profiles
        WHERE user_id = p_user_id AND account_id = p_account_id
          AND account_role IN ('owner', 'admin')
    ) THEN
        RETURN 'forbidden';
    END IF;

    IF p_status IS NULL OR p_status NOT IN (
        'pending', 'confirmed', 'rejected', 'in_progress', 'completed', 'cancelled',
        'no_show', 'rescheduled'
    ) THEN
        RETURN 'conflict';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_account_id::text || ':' || p_booking_id, 0));
    current_snapshot := jsonb_build_object(
        'branch_id', p_branch_id, 'status', p_status,
        'booking_date', p_booking_date, 'start_time', p_start, 'end_time', p_end
    );
    SELECT * INTO previous FROM public.royal_glow_booking_sync
    WHERE account_id = p_account_id AND booking_id = p_booking_id;

    IF FOUND THEN
        IF previous.booking_reference <> p_reference OR previous.snapshot->>'branch_id' <> p_branch_id THEN
            RETURN 'conflict';
        END IF;
        IF previous.source_revision > p_revision THEN RETURN 'stale'; END IF;
        IF previous.source_revision = p_revision THEN
            RETURN CASE WHEN previous.snapshot = current_snapshot THEN 'unchanged' ELSE 'conflict' END;
        END IF;
        IF previous.deal_id IS NULL THEN RETURN 'removed'; END IF;
    END IF;

    deal_status := CASE
        WHEN p_status IN ('confirmed', 'in_progress', 'completed') THEN 'won'
        WHEN p_status IN ('rejected', 'cancelled', 'no_show') THEN 'lost'
        ELSE 'open'
    END;
    stage_name := CASE WHEN deal_status = 'won' THEN 'Appointment confirmed'
        ELSE 'Booking details received' END;
    SELECT (array_agg(id))[1] INTO pipeline FROM public.pipelines
    WHERE account_id = p_account_id AND name = 'Salon Bookings'
    HAVING count(*) = 1;
    SELECT (array_agg(id))[1] INTO stage FROM public.pipeline_stages
    WHERE pipeline_id = pipeline AND name = stage_name
    HAVING count(*) = 1;
    IF stage IS NULL THEN RETURN 'configuration_missing'; END IF;

    deal_title := format('Booking %s · %s %s IST', p_reference,
        to_char(p_booking_date, 'YYYY-MM-DD'), left(p_start::text, 5));
    IF previous.deal_id IS NULL THEN
        INSERT INTO public.deals (
            account_id, user_id, pipeline_id, stage_id, title, currency, status, expected_close_date
        ) VALUES (
            p_account_id, p_user_id, pipeline, stage, deal_title, 'INR', deal_status, p_booking_date
        ) RETURNING id INTO saved_deal;
        INSERT INTO public.royal_glow_booking_sync (
            account_id, booking_id, booking_reference, deal_id, source_revision, snapshot
        ) VALUES (p_account_id, p_booking_id, p_reference, saved_deal, p_revision, current_snapshot);
        RETURN 'created';
    END IF;

    UPDATE public.deals SET title = deal_title, stage_id = stage,
        status = deal_status, expected_close_date = p_booking_date
    WHERE id = previous.deal_id AND account_id = p_account_id AND pipeline_id = pipeline;
    IF NOT FOUND THEN RETURN 'conflict'; END IF;

    UPDATE public.royal_glow_booking_sync SET source_revision = p_revision, snapshot = current_snapshot
    WHERE account_id = p_account_id AND booking_id = p_booking_id;
    RETURN 'updated';
END;
$$;

REVOKE ALL ON FUNCTION public.royal_glow_sync_booking(uuid,uuid,text,text,text,text,date,time,time,timestamptz)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.royal_glow_sync_booking(uuid,uuid,text,text,text,text,date,time,time,timestamptz)
    TO service_role;
