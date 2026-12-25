-- Caregiver shifts are intentionally queried with the caller's JWT. Resident
-- devices may see only the shift that is active now; assigned caregivers may
-- see the full schedule for residents they support.

create table public.shifts (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    caregiver_user_id uuid references public.user_profiles(user_id) on delete set null,
    caregiver_display_name text not null check (length(trim(caregiver_display_name)) > 0),
    starts_at timestamptz not null,
    ends_at timestamptz not null,
    created_at timestamptz not null default now(),
    constraint shifts_time_order_check check (ends_at > starts_at)
);

create index shifts_resident_time_idx
    on public.shifts (resident_id, starts_at, ends_at);

alter table public.shifts enable row level security;

revoke all on public.shifts from public, anon, authenticated;
grant select on public.shifts to authenticated;
grant all on public.shifts to service_role;

create or replace function private.is_assigned_caregiver(target_resident_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.resident_access access
        join public.user_profiles profile on profile.user_id = access.user_id
        where access.user_id = (select auth.uid())
          and access.resident_id = target_resident_id
          and access.access_role in ('caregiver', 'admin')
          and access.status = 'active'
          and access.accepted_at is not null
          and access.suspended_at is null
          and access.revoked_at is null
          and (access.expires_at is null or access.expires_at > now())
          and profile.account_status = 'active'
    );
$$;

revoke execute on function private.is_assigned_caregiver(uuid) from public;
grant execute on function private.is_assigned_caregiver(uuid) to authenticated;

create policy "resident devices read current shift"
on public.shifts for select to authenticated
using (
    private.is_active_resident_device(resident_id)
    and starts_at <= now()
    and ends_at > now()
);

create policy "assigned caregivers read resident shifts"
on public.shifts for select to authenticated
using (private.is_assigned_caregiver(resident_id));

-- Fictional development shifts. Erica's existing Auth account is linked when
-- present; Alex remains a display-only future assignment until provisioned.
insert into public.shifts (
    id, resident_id, caregiver_user_id, caregiver_display_name, starts_at, ends_at
)
select
    '71000000-0000-0000-0000-000000000001',
    resident.id,
    erica.user_id,
    'Erica',
    now() - interval '4 hours',
    now() + interval '4 hours'
from public.residents resident
left join lateral (
    select access.user_id
    from public.resident_access access
    join public.user_profiles profile on profile.user_id = access.user_id
    where access.resident_id = resident.id
      and access.access_role in ('caregiver', 'admin')
      and access.status = 'active'
      and access.revoked_at is null
      and profile.display_name = 'Erica'
    order by access.granted_at
    limit 1
) erica on true
where resident.id = '00000000-0000-0000-0000-000000000001'
on conflict (id) do update set
    caregiver_user_id = excluded.caregiver_user_id,
    caregiver_display_name = excluded.caregiver_display_name,
    starts_at = excluded.starts_at,
    ends_at = excluded.ends_at;

insert into public.shifts (
    id, resident_id, caregiver_display_name, starts_at, ends_at
)
select
    '71000000-0000-0000-0000-000000000002',
    resident.id,
    'Alex',
    now() + interval '4 hours',
    now() + interval '12 hours'
from public.residents resident
where resident.id = '00000000-0000-0000-0000-000000000001'
on conflict (id) do update set
    caregiver_display_name = excluded.caregiver_display_name,
    starts_at = excluded.starts_at,
    ends_at = excluded.ends_at;

comment on table public.shifts is
    'Resident caregiver assignments. RLS exposes only the current row to resident devices and the schedule to assigned caregivers.';
