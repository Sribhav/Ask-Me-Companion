-- Fictional development data only. Do not use real resident information.

insert into public.residents (
    id,
    display_name,
    timezone_identifier,
    location_summary
) values (
    '00000000-0000-0000-0000-000000000001',
    'Maggie',
    'America/New_York',
    'You are in your room. Everything is calm.'
) on conflict (id) do update set
    display_name = excluded.display_name,
    timezone_identifier = excluded.timezone_identifier,
    location_summary = excluded.location_summary;

insert into public.events (
    id,
    resident_id,
    event_type,
    starts_at,
    ends_at,
    timezone_identifier,
    resident_summary,
    resident_detail,
    location,
    state,
    valid_until,
    resident_visible,
    completed,
    revision,
    provenance_type
) values
(
    '20000000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000001',
    'meal',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '8 hours') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '9 hours') at time zone 'America/New_York',
    'America/New_York',
    'You had breakfast this morning.',
    'Oatmeal, berries, and tea.',
    'Dining room',
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    true,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000002',
    '00000000-0000-0000-0000-000000000001',
    'meal',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '12 hours') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '13 hours') at time zone 'America/New_York',
    'America/New_York',
    'Lunch is at noon.',
    'Soup and a sandwich are planned.',
    'Dining room',
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    false,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000003',
    '00000000-0000-0000-0000-000000000001',
    'visit',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '15 hours') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '16 hours') at time zone 'America/New_York',
    'America/New_York',
    'Beth may visit this afternoon.',
    null,
    null,
    'draft',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    false,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000004',
    '00000000-0000-0000-0000-000000000001',
    'meal',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '18 hours 15 minutes') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '18 hours 45 minutes') at time zone 'America/New_York',
    'America/New_York',
    'You had dinner at 6:15 PM in the dining room.',
    'You had soup and a sandwich.',
    'Dining room',
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    true,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000005',
    '00000000-0000-0000-0000-000000000001',
    'activity',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '7 hours 20 minutes') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '7 hours 25 minutes') at time zone 'America/New_York',
    'America/New_York',
    'You woke up at 7:20 AM.',
    'That was close to your usual time.',
    null,
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    true,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000006',
    '00000000-0000-0000-0000-000000000001',
    'call',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '10 hours 30 minutes') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '10 hours 45 minutes') at time zone 'America/New_York',
    'America/New_York',
    'Beth called today at 10:30 AM.',
    'You spoke for about 15 minutes.',
    null,
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    true,
    1,
    'caregiver'
),
(
    '20000000-0000-0000-0000-000000000007',
    '00000000-0000-0000-0000-000000000001',
    'medication',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '8 hours 5 minutes') at time zone 'America/New_York',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '8 hours 10 minutes') at time zone 'America/New_York',
    'America/New_York',
    'The medication record shows that your morning medicine was given at 8:05 AM.',
    'It was scheduled for 8:00 AM.',
    null,
    'confirmed',
    (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
    true,
    true,
    1,
    'caregiver'
) on conflict (id) do update set
    starts_at = excluded.starts_at,
    ends_at = excluded.ends_at,
    timezone_identifier = excluded.timezone_identifier,
    resident_summary = excluded.resident_summary,
    resident_detail = excluded.resident_detail,
    location = excluded.location,
    state = excluded.state,
    valid_until = excluded.valid_until,
    resident_visible = excluded.resident_visible,
    completed = excluded.completed,
    revision = public.events.revision + 1,
    provenance_type = excluded.provenance_type,
    revoked_at = null,
    cancelled_at = null;

insert into public.confirmations (
    id,
    event_id,
    resident_id,
    event_revision,
    source_type,
    source_display_name,
    confirmed_at
) values
(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
),
(
    '30000000-0000-0000-0000-000000000002',
    '20000000-0000-0000-0000-000000000002',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
),
(
    '30000000-0000-0000-0000-000000000003',
    '20000000-0000-0000-0000-000000000004',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
),
(
    '30000000-0000-0000-0000-000000000004',
    '20000000-0000-0000-0000-000000000005',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
),
(
    '30000000-0000-0000-0000-000000000005',
    '20000000-0000-0000-0000-000000000006',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
),
(
    '30000000-0000-0000-0000-000000000006',
    '20000000-0000-0000-0000-000000000007',
    '00000000-0000-0000-0000-000000000001',
    1,
    'caregiver',
    'Erica',
    now()
) on conflict (id) do update set
    event_revision = (
        select revision
        from public.events
        where id = excluded.event_id
    ),
    source_type = excluded.source_type,
    source_display_name = excluded.source_display_name,
    confirmed_at = excluded.confirmed_at,
    revoked_at = null;
