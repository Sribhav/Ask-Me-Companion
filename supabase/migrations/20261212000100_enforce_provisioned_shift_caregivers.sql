-- Shifts represent accountable caregiver assignments, so a display-only name is
-- not sufficient. Every row must reference an active account that currently has
-- caregiver or administrator access to the resident.

delete from public.shifts shift
where shift.caregiver_user_id is null
   or not exists (
       select 1
       from public.user_profiles profile
       join public.resident_access access
         on access.user_id = profile.user_id
        and access.resident_id = shift.resident_id
       where profile.user_id = shift.caregiver_user_id
         and profile.account_status = 'active'
         and access.access_role in ('caregiver', 'admin')
         and access.status = 'active'
         and access.accepted_at is not null
         and access.suspended_at is null
         and access.revoked_at is null
         and (access.expires_at is null or access.expires_at > now())
   );

update public.shifts shift
set caregiver_display_name = profile.display_name
from public.user_profiles profile
where profile.user_id = shift.caregiver_user_id
  and shift.caregiver_display_name is distinct from profile.display_name;

alter table public.shifts
    alter column caregiver_user_id set not null;

create or replace function private.validate_shift_caregiver()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    canonical_display_name text;
begin
    select profile.display_name
    into canonical_display_name
    from public.user_profiles profile
    join public.resident_access access
      on access.user_id = profile.user_id
     and access.resident_id = new.resident_id
    where profile.user_id = new.caregiver_user_id
      and profile.account_status = 'active'
      and access.access_role in ('caregiver', 'admin')
      and access.status = 'active'
      and access.accepted_at is not null
      and access.suspended_at is null
      and access.revoked_at is null
      and (access.expires_at is null or access.expires_at > now())
    order by access.granted_at
    limit 1;

    if canonical_display_name is null then
        raise exception 'shift caregiver must be an active authorized account'
            using errcode = '23514';
    end if;

    new.caregiver_display_name := canonical_display_name;
    return new;
end;
$$;

revoke all on function private.validate_shift_caregiver() from public;

drop trigger if exists validate_shift_caregiver on public.shifts;
create trigger validate_shift_caregiver
before insert or update of resident_id, caregiver_user_id, caregiver_display_name
on public.shifts
for each row execute function private.validate_shift_caregiver();

-- Refresh Maggie's demonstration window without inventing an unprovisioned
-- second caregiver. A future Alex assignment can be added after Alex has an
-- active profile and an accepted resident_access grant for Maggie.
delete from public.shifts
where resident_id = '00000000-0000-0000-0000-000000000001';

with erica as (
    select access.user_id
    from public.resident_access access
    join public.user_profiles profile on profile.user_id = access.user_id
    where access.resident_id = '00000000-0000-0000-0000-000000000001'
      and access.access_role in ('caregiver', 'admin')
      and access.status = 'active'
      and access.accepted_at is not null
      and access.suspended_at is null
      and access.revoked_at is null
      and (access.expires_at is null or access.expires_at > now())
      and profile.account_status = 'active'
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
    md5('maggie-provisioned-caregiver-shift-' || slots.slot::text)::uuid,
    '00000000-0000-0000-0000-000000000001',
    erica.user_id,
    'Erica',
    slots.starts_at,
    slots.ends_at
from slots
cross join erica;

comment on column public.shifts.caregiver_user_id is
    'Required Auth-backed caregiver identity with active access to the resident.';
