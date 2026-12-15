BEGIN;

INSERT INTO auth.users (id, email)
VALUES ('a0000000-0000-4000-8000-000000000021', 'booking-owner@ci.test');

DO $$
DECLARE
    owner_id constant uuid := 'a0000000-0000-4000-8000-000000000021';
    workspace uuid;
    pipeline uuid;
BEGIN
    SELECT account_id INTO STRICT workspace FROM public.profiles WHERE user_id = owner_id;
    PERFORM set_config('ci.booking.workspace', workspace::text, true);
    INSERT INTO public.pipelines (account_id,user_id,name)
        VALUES (workspace,owner_id,'Salon Bookings') RETURNING id INTO pipeline;
    INSERT INTO public.pipeline_stages (pipeline_id,name)
        VALUES (pipeline,'Booking details received'),(pipeline,'Appointment confirmed');
    INSERT INTO public.contacts (account_id,user_id,phone,name)
        VALUES (workspace,owner_id,'916000000021','Name edited by staff');
END;
$$;

SET LOCAL ROLE service_role;

DO $$
DECLARE
    owner_id constant uuid := 'a0000000-0000-4000-8000-000000000021';
    workspace constant uuid := current_setting('ci.booking.workspace')::uuid;
    matched uuid;
    attached uuid;
    output text;
BEGIN
    SELECT id INTO STRICT matched FROM public.contacts
        WHERE account_id=workspace AND phone_normalized='916000000021';
    output := public.royal_glow_sync_booking(workspace,owner_id,'demo-a','BK-DEMO-A','branch-a',
        'pending','2026-12-19','10:00','11:00','2026-12-15 10:00Z','916000000021','Website name');
    IF output <> 'created' OR (SELECT contact_id FROM public.deals
        WHERE account_id=workspace AND royal_glow_booking_id='demo-a') IS DISTINCT FROM matched THEN
        RAISE EXCEPTION 'The booking did not match the existing contact';
    END IF;
    IF (SELECT name FROM public.contacts WHERE id=matched) <> 'Name edited by staff' THEN
        RAISE EXCEPTION 'The booking changed an existing contact name';
    END IF;

    output := public.royal_glow_sync_booking(workspace,owner_id,'demo-a','BK-DEMO-A','branch-a',
        'confirmed','2026-12-20','10:00','11:00','2026-12-15 11:00Z','916000000099','Changed profile');
    IF output <> 'updated' OR (SELECT contact_id FROM public.deals
        WHERE account_id=workspace AND royal_glow_booking_id='demo-a') IS DISTINCT FROM matched THEN
        RAISE EXCEPTION 'The booking reassigned an existing deal contact';
    END IF;

    output := public.royal_glow_sync_booking(workspace,owner_id,'demo-b','BK-DEMO-B','branch-a',
        'pending','2026-12-19','10:00','11:00','2026-12-15 10:00Z');
    IF output <> 'created' OR (SELECT contact_id FROM public.deals
        WHERE account_id=workspace AND royal_glow_booking_id='demo-b') IS NOT NULL THEN
        RAISE EXCEPTION 'A booking without a phone did not sync as an unlinked deal';
    END IF;
    output := public.royal_glow_sync_booking(workspace,owner_id,'demo-b','BK-DEMO-B','branch-a',
        'pending','2026-12-19','10:00','11:00','2026-12-15 10:00Z','916000000022','New contact');
    SELECT contact_id INTO STRICT attached FROM public.deals
        WHERE account_id=workspace AND royal_glow_booking_id='demo-b';
    IF output <> 'updated' OR attached IS NULL OR NOT EXISTS (
        SELECT FROM public.contacts WHERE id=attached AND account_id=workspace
          AND phone_normalized='916000000022' AND name='New contact'
    ) THEN
        RAISE EXCEPTION 'The booking did not create and link a contact';
    END IF;

    output := public.royal_glow_sync_booking(workspace,owner_id,'demo-b','BK-DEMO-B','branch-a',
        'pending','2026-12-19','10:00','11:00','2026-12-15 10:00Z','916000000022','New contact');
    IF output <> 'unchanged' OR (SELECT count(*) FROM public.contacts WHERE account_id=workspace) <> 2 THEN
        RAISE EXCEPTION 'Replaying a booking created an extra contact';
    END IF;
END;
$$;

ROLLBACK;
