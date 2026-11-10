-- Fictional seven-day schedule for Maggie's development profile.
-- These are confirmed plans, not evidence that an activity was completed.

with days as (
  select
    day_offset,
    (date_trunc('day', now() at time zone 'America/New_York') +
      make_interval(days => day_offset))::date as local_date,
    extract(isodow from (
      date_trunc('day', now() at time zone 'America/New_York') +
      make_interval(days => day_offset)
    ))::integer as weekday
  from generate_series(1, 7) as day_offset
), routine as (
  select
    days.local_date,
    days.weekday,
    item.slot,
    item.event_type,
    item.start_time,
    item.duration_minutes,
    item.summary,
    item.detail,
    item.location
  from days
  cross join lateral (
    values
      ('wake', 'activity', time '07:20', 10,
        'Your usual wake-up time is 7:20 AM.',
        'A caregiver will confirm the actual wake time.', null::text),
      ('breakfast', 'meal', time '08:00', 45,
        'Breakfast is planned for 8:00 AM.',
        'Breakfast is part of your regular morning routine.', 'Dining room'),
      ('lunch', 'meal', time '12:00', 60,
        'Lunch is planned for 12:00 PM.',
        'Lunch is part of your regular daily routine.', 'Dining room'),
      ('activity', 'activity', time '14:00', 60,
        case days.weekday
          when 1 then 'Chair yoga is planned for 2:00 PM.'
          when 2 then 'The garden club is planned for 2:00 PM.'
          when 3 then 'Music hour is planned for 2:00 PM.'
          when 4 then 'Arts and crafts are planned for 2:00 PM.'
          when 5 then 'Bingo is planned for 2:00 PM.'
          when 6 then 'A family social is planned for 2:00 PM.'
          when 7 then 'The Sunday social is planned for 2:00 PM.'
        end,
        'This is Maggie''s regular afternoon activity.',
        case days.weekday
          when 1 then 'Wellness room'
          when 2 then 'Garden room'
          when 3 then 'Music room'
          when 4 then 'Activity room'
          when 5 then 'Community room'
          else 'Lounge'
        end),
      ('dinner', 'meal', time '18:00', 60,
        'Dinner is planned for 6:00 PM.',
        'Dinner is part of your regular evening routine.', 'Dining room'),
      ('evening', 'activity', time '19:15', 45,
        'A quiet evening activity is planned for 7:15 PM.',
        case when days.weekday in (3, 6)
          then 'A movie is planned in the lounge.'
          else 'Reading and music are planned in the lounge.'
        end,
        'Lounge')
  ) as item(slot, event_type, start_time, duration_minutes, summary, detail, location)
), upserted as (
  insert into public.events (
    id, resident_id, event_type, starts_at, ends_at, timezone_identifier,
    resident_summary, resident_detail, location, state, valid_until,
    resident_visible, completed, revision, provenance_type, provenance_reference
  )
  select
    md5(format('maggie-routine-%s-%s', weekday, slot))::uuid,
    '00000000-0000-0000-0000-000000000001'::uuid,
    event_type,
    (local_date + start_time) at time zone 'America/New_York',
    (local_date + start_time + make_interval(mins => duration_minutes)) at time zone 'America/New_York',
    'America/New_York',
    summary,
    detail,
    location,
    'confirmed',
    (local_date + interval '2 days') at time zone 'America/New_York',
    true,
    false,
    1,
    'caregiver',
    format('maggie-weekly-routine:%s:%s', weekday, slot)
  from routine
  on conflict (id) do update set
    starts_at = excluded.starts_at,
    ends_at = excluded.ends_at,
    timezone_identifier = excluded.timezone_identifier,
    resident_summary = excluded.resident_summary,
    resident_detail = excluded.resident_detail,
    location = excluded.location,
    state = excluded.state,
    valid_until = excluded.valid_until,
    resident_visible = excluded.resident_visible,
    completed = false,
    revision = public.events.revision + 1,
    provenance_type = excluded.provenance_type,
    provenance_reference = excluded.provenance_reference,
    revoked_at = null,
    cancelled_at = null
  returning id, resident_id, revision, provenance_reference
)
insert into public.confirmations (
  id, event_id, resident_id, event_revision, source_type,
  source_display_name, confirmed_at
)
select
  md5('confirmation-' || provenance_reference)::uuid,
  id,
  resident_id,
  revision,
  'caregiver',
  'Erica',
  now()
from upserted
on conflict (id) do update set
  event_revision = excluded.event_revision,
  source_type = excluded.source_type,
  source_display_name = excluded.source_display_name,
  confirmed_at = excluded.confirmed_at,
  revoked_at = null;
