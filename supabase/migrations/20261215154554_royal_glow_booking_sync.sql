ALTER TABLE public.deals
    ADD COLUMN royal_glow_booking_id text,
    ADD COLUMN royal_glow_booking_reference text,
    ADD COLUMN royal_glow_booking_revision timestamptz,
    ADD COLUMN royal_glow_booking_snapshot jsonb,
    ADD CONSTRAINT deals_complete_royal_glow_booking CHECK (
        num_nonnulls(royal_glow_booking_id, royal_glow_booking_reference,
            royal_glow_booking_revision, royal_glow_booking_snapshot) IN (0, 4)
    );

CREATE UNIQUE INDEX deals_royal_glow_booking_id
    ON public.deals(account_id, royal_glow_booking_id) WHERE royal_glow_booking_id IS NOT NULL;
CREATE UNIQUE INDEX deals_royal_glow_booking_reference
    ON public.deals(account_id, royal_glow_booking_reference) WHERE royal_glow_booking_reference IS NOT NULL;

CREATE FUNCTION public.protect_royal_glow_booking_fields() RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
BEGIN
    IF current_user IN ('postgres', 'service_role', 'supabase_admin') THEN RETURN NEW; END IF;
    IF TG_OP = 'INSERT' THEN
        IF NEW.royal_glow_booking_id IS NOT NULL THEN
            RAISE EXCEPTION 'Booking fields are assigned by the booking service' USING ERRCODE = '42501';
        END IF;
    ELSIF (NEW.royal_glow_booking_id, NEW.royal_glow_booking_reference,
        NEW.royal_glow_booking_revision, NEW.royal_glow_booking_snapshot) IS DISTINCT FROM
        (OLD.royal_glow_booking_id, OLD.royal_glow_booking_reference,
        OLD.royal_glow_booking_revision, OLD.royal_glow_booking_snapshot) THEN
        RAISE EXCEPTION 'Booking fields are assigned by the booking service' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER deals_protect_royal_glow_booking
BEFORE INSERT OR UPDATE ON public.deals
FOR EACH ROW EXECUTE FUNCTION public.protect_royal_glow_booking_fields();
REVOKE ALL ON FUNCTION public.protect_royal_glow_booking_fields() FROM PUBLIC, anon, authenticated;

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
    previous public.deals%ROWTYPE;
    current_snapshot jsonb;
    pipeline uuid;
    stage uuid;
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
    SELECT * INTO previous FROM public.deals
    WHERE account_id = p_account_id AND royal_glow_booking_id = p_booking_id;

    IF FOUND THEN
        IF previous.royal_glow_booking_reference <> p_reference
            OR previous.royal_glow_booking_snapshot->>'branch_id' <> p_branch_id THEN
            RETURN 'conflict';
        END IF;
        IF previous.royal_glow_booking_revision > p_revision THEN RETURN 'stale'; END IF;
        IF previous.royal_glow_booking_revision = p_revision THEN
            RETURN CASE WHEN previous.royal_glow_booking_snapshot = current_snapshot
                THEN 'unchanged' ELSE 'conflict' END;
        END IF;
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
    IF previous.id IS NULL THEN
        INSERT INTO public.deals (
            account_id, user_id, pipeline_id, stage_id, title, currency, status, expected_close_date,
            royal_glow_booking_id, royal_glow_booking_reference, royal_glow_booking_revision,
            royal_glow_booking_snapshot
        ) VALUES (
            p_account_id, p_user_id, pipeline, stage, deal_title, 'INR', deal_status, p_booking_date,
            p_booking_id, p_reference, p_revision, current_snapshot
        );
        RETURN 'created';
    END IF;

    UPDATE public.deals SET title = deal_title, stage_id = stage,
        status = deal_status, expected_close_date = p_booking_date,
        royal_glow_booking_revision = p_revision, royal_glow_booking_snapshot = current_snapshot
    WHERE id = previous.id AND account_id = p_account_id AND pipeline_id = pipeline;
    IF NOT FOUND THEN RETURN 'conflict'; END IF;

    RETURN 'updated';
END;
$$;

REVOKE ALL ON FUNCTION public.royal_glow_sync_booking(uuid,uuid,text,text,text,text,date,time,time,timestamptz)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.royal_glow_sync_booking(uuid,uuid,text,text,text,text,date,time,time,timestamptz)
    TO service_role;
