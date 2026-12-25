-- Keep the fictional shift demonstration useful for three weeks. The first
-- shift is active at migration time and assignments alternate every 8 hours.

delete from public.shifts
where resident_id = '00000000-0000-0000-0000-000000000001';

with erica as (
    select access.user_id
    from public.resident_access access
    join public.user_profiles profile on profile.user_id = access.user_id
    where access.resident_id = '00000000-0000-0000-0000-000000000001'
      and access.access_role in ('caregiver', 'admin')
      and access.status = 'active'
      and access.revoked_at is null
      and profile.display_name = 'Erica'
    order by access.granted_at
    limit 1
), slots as (
    select
        slot,
        now() - interval '4 hours' + (slot * interval '8 hours') as starts_at,
        now() + interval '4 hours' + (slot * interval '8 hours') as ends_at
    from generate_series(0, 63) slot
)
insert into public.shifts (
    id,
    resident_id,
    caregiver_user_id,
    caregiver_display_name,
    starts_at,
    ends_at
)
select
    md5('maggie-caregiver-shift-' || slots.slot::text)::uuid,
    '00000000-0000-0000-0000-000000000001',
    case when slots.slot % 2 = 0 then erica.user_id else null end,
    case when slots.slot % 2 = 0 then 'Erica' else 'Alex' end,
    slots.starts_at,
    slots.ends_at
from slots
cross join public.residents resident
left join erica on true
where resident.id = '00000000-0000-0000-0000-000000000001';
