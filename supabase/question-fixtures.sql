-- Additional fictional records for resident-question development testing.
-- The main seed also contains these rows for clean local resets. This separate,
-- idempotent file lets an already-seeded linked development project add them.

insert into public.events (
  id, resident_id, event_type, starts_at, ends_at, timezone_identifier,
  resident_summary, resident_detail, location, state, valid_until,
  resident_visible, completed, completed_at, revision, provenance_type
)
values
(
  '20000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 'meal',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '18 hours 15 minutes') at time zone 'America/New_York',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '18 hours 45 minutes') at time zone 'America/New_York',
  'America/New_York', 'You had dinner at 6:15 PM in the dining room.',
  'You had soup and a sandwich.', 'Dining room', 'confirmed',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
  true, true, now(), 1, 'caregiver'
),
(
  '20000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000001', 'activity',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '7 hours 20 minutes') at time zone 'America/New_York',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '7 hours 25 minutes') at time zone 'America/New_York',
  'America/New_York', 'You woke up at 7:20 AM.', 'That was close to your usual time.',
  null, 'confirmed',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
  true, true, now(), 1, 'caregiver'
),
(
  '20000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000001', 'call',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '10 hours 30 minutes') at time zone 'America/New_York',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '10 hours 45 minutes') at time zone 'America/New_York',
  'America/New_York', 'Beth called today at 10:30 AM.', 'You spoke for about 15 minutes.',
  null, 'confirmed',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
  true, true, now(), 1, 'caregiver'
),
(
  '20000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000001', 'medication',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '8 hours 5 minutes') at time zone 'America/New_York',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '8 hours 10 minutes') at time zone 'America/New_York',
  'America/New_York', 'The medication record shows that your morning medicine was given at 8:05 AM.',
  'It was scheduled for 8:00 AM.', null, 'confirmed',
  (date_trunc('day', now() at time zone 'America/New_York') + interval '1 day') at time zone 'America/New_York',
  true, true, now(), 1, 'caregiver'
)
on conflict (id) do nothing;

insert into public.confirmations (
  id, event_id, resident_id, event_revision, source_type, source_display_name, confirmed_at
)
values
('30000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 1, 'caregiver', 'Erica', now()),
('30000000-0000-0000-0000-000000000004', '20000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000001', 1, 'caregiver', 'Erica', now()),
('30000000-0000-0000-0000-000000000005', '20000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000001', 1, 'caregiver', 'Erica', now()),
('30000000-0000-0000-0000-000000000006', '20000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000001', 1, 'caregiver', 'Erica', now())
on conflict (id) do nothing;
