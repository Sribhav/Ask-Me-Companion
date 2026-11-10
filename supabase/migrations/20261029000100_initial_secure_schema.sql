-- Ask Me Companion secure data foundation.
-- All client access is denied unless an explicit grant and RLS policy allow it.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table public.residents (
    id uuid primary key default gen_random_uuid(),
    display_name text not null check (length(trim(display_name)) > 0),
    timezone_identifier text not null check (length(trim(timezone_identifier)) > 0),
    location_summary text not null default '',
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table public.user_profiles (
    user_id uuid primary key references auth.users(id) on delete cascade,
    display_name text not null check (length(trim(display_name)) > 0),
    account_status text not null default 'active'
        check (account_status in ('active', 'suspended', 'revoked')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table public.resident_access (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    resident_id uuid not null references public.residents(id) on delete cascade,
    access_role text not null
        check (access_role in ('resident_device', 'caregiver', 'family', 'admin')),
    status text not null default 'active'
        check (status in ('active', 'revoked')),
    granted_by uuid references auth.users(id),
    granted_at timestamptz not null default now(),
    expires_at timestamptz,
    revoked_at timestamptz,
    revocation_reason text,
    unique (user_id, resident_id, access_role),
    check (expires_at is null or expires_at > granted_at),
    check (
        (status = 'active' and revoked_at is null)
        or (status = 'revoked' and revoked_at is not null)
    )
);

create table public.registered_devices (
    id uuid primary key default gen_random_uuid(),
    auth_user_id uuid not null references auth.users(id) on delete cascade,
    resident_id uuid not null references public.residents(id) on delete cascade,
    device_identifier_hash text not null unique,
    platform text not null default 'ios' check (platform in ('ios')),
    status text not null default 'active'
        check (status in ('active', 'revoked', 'lost')),
    registered_at timestamptz not null default now(),
    last_seen_at timestamptz,
    revoked_at timestamptz,
    check (
        (status = 'active' and revoked_at is null)
        or (status in ('revoked', 'lost') and revoked_at is not null)
    )
);

create table public.events (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    event_type text not null
        check (event_type in ('meal', 'activity', 'visit', 'call', 'medication', 'currentLocation', 'staffStatus')),
    starts_at timestamptz not null,
    ends_at timestamptz not null,
    timezone_identifier text not null check (length(trim(timezone_identifier)) > 0),
    resident_summary text not null check (length(trim(resident_summary)) > 0),
    resident_detail text,
    location text,
    state text not null default 'draft'
        check (state in ('draft', 'confirmed', 'cancelled', 'expired', 'revoked')),
    valid_until timestamptz not null,
    resident_visible boolean not null default false,
    completed boolean not null default false,
    revision integer not null default 1 check (revision > 0),
    correction_of_event_id uuid references public.events(id),
    provenance_type text not null default 'caregiver'
        check (provenance_type in ('caregiver', 'system', 'import')),
    provenance_reference text,
    cancellation_reason text,
    cancelled_at timestamptz,
    revoked_at timestamptz,
    created_by uuid references auth.users(id),
    updated_by uuid references auth.users(id),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (ends_at >= starts_at),
    check (valid_until >= starts_at),
    check (
        (state = 'cancelled' and cancelled_at is not null)
        or (state <> 'cancelled' and cancelled_at is null)
    ),
    check (
        (state = 'revoked' and revoked_at is not null)
        or (state <> 'revoked' and revoked_at is null)
    )
);

create table public.event_revisions (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null references public.events(id) on delete cascade,
    resident_id uuid not null references public.residents(id) on delete cascade,
    revision integer not null check (revision > 0),
    snapshot jsonb not null,
    changed_by uuid references auth.users(id),
    changed_at timestamptz not null default now(),
    unique (event_id, revision)
);

create table public.confirmations (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null references public.events(id) on delete cascade,
    resident_id uuid not null references public.residents(id) on delete cascade,
    event_revision integer not null check (event_revision > 0),
    source_type text not null check (source_type in ('caregiver', 'system', 'import')),
    source_display_name text not null check (length(trim(source_display_name)) > 0),
    confirmed_by uuid references auth.users(id),
    confirmed_at timestamptz not null default now(),
    external_reference text,
    revoked_at timestamptz,
    revoked_by uuid references auth.users(id),
    revocation_reason text,
    check (
        (revoked_at is null and revoked_by is null and revocation_reason is null)
        or revoked_at is not null
    )
);

create unique index confirmations_one_current_per_event_idx
    on public.confirmations (event_id)
    where revoked_at is null;

create table public.answer_decisions (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    question text not null,
    normalized_intent text not null,
    outcome text not null check (outcome in ('confirmed', 'needsHuman')),
    selected_event_id uuid references public.events(id),
    resident_text text not null,
    internal_reason text not null,
    decided_at timestamptz not null default now(),
    data_as_of timestamptz not null,
    check (data_as_of <= decided_at)
);

create table public.decision_checks (
    id uuid primary key default gen_random_uuid(),
    decision_id uuid not null references public.answer_decisions(id) on delete cascade,
    sequence integer not null check (sequence > 0),
    verification_type text not null,
    result text not null,
    matched_record_ids uuid[] not null default '{}',
    staff_detail text not null,
    unique (decision_id, sequence)
);

create table public.help_requests (
    id uuid primary key default gen_random_uuid(),
    idempotency_key uuid not null unique,
    resident_id uuid not null references public.residents(id) on delete cascade,
    question_summary text not null,
    priority text not null default 'normal' check (priority in ('normal', 'urgent')),
    lifecycle text not null default 'created'
        check (lifecycle in ('created', 'routing', 'sent', 'acknowledged', 'responding', 'transferred', 'closed', 'failed')),
    created_at timestamptz not null default now(),
    sent_at timestamptz,
    acknowledged_at timestamptz,
    closed_at timestamptz,
    failure_reason text,
    staff_response text,
    updated_at timestamptz not null default now(),
    check (sent_at is null or sent_at >= created_at),
    check (acknowledged_at is null or acknowledged_at >= created_at),
    check (closed_at is null or closed_at >= created_at),
    check (lifecycle <> 'acknowledged' or acknowledged_at is not null),
    check (lifecycle <> 'closed' or closed_at is not null),
    check (lifecycle <> 'failed' or failure_reason is not null)
);

create table public.help_recipients (
    id uuid primary key default gen_random_uuid(),
    help_request_id uuid not null references public.help_requests(id) on delete cascade,
    person_id uuid not null references auth.users(id),
    display_name text not null,
    role text not null,
    authorized boolean not null default false,
    assignment_status text not null default 'candidate'
        check (assignment_status in ('candidate', 'assigned', 'transferred', 'removed')),
    assigned_at timestamptz,
    acknowledged_at timestamptz,
    unique (help_request_id, person_id)
);

create table public.notification_attempts (
    id uuid primary key default gen_random_uuid(),
    help_request_id uuid not null references public.help_requests(id) on delete cascade,
    help_recipient_id uuid not null references public.help_recipients(id) on delete cascade,
    provider text not null,
    provider_message_id text,
    status text not null default 'pending'
        check (status in ('pending', 'providerAccepted', 'delivered', 'failed', 'retrying')),
    attempt_number integer not null check (attempt_number > 0),
    attempted_at timestamptz not null default now(),
    delivered_at timestamptz,
    failed_at timestamptz,
    failure_code text,
    failure_detail text,
    unique (help_recipient_id, attempt_number),
    check (delivered_at is null or delivered_at >= attempted_at),
    check (failed_at is null or failed_at >= attempted_at),
    check (status <> 'delivered' or delivered_at is not null),
    check (status <> 'failed' or failed_at is not null)
);

create table public.consent_records (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    consent_type text not null
        check (consent_type in ('photo', 'dataSharing', 'notification', 'caregiverAccess')),
    status text not null check (status in ('granted', 'denied', 'revoked')),
    scope text not null,
    recorded_by uuid references auth.users(id),
    recorded_at timestamptz not null default now(),
    expires_at timestamptz,
    revoked_at timestamptz,
    evidence_reference text,
    check (expires_at is null or expires_at > recorded_at),
    check (status <> 'revoked' or revoked_at is not null)
);

create table public.media_authorizations (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    consent_record_id uuid not null references public.consent_records(id),
    storage_object_path text not null unique,
    purpose text not null,
    resident_visible boolean not null default false,
    authorized_at timestamptz not null default now(),
    expires_at timestamptz,
    revoked_at timestamptz,
    check (expires_at is null or expires_at > authorized_at)
);

create table public.audit_entries (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid references public.residents(id) on delete cascade,
    occurred_at timestamptz not null default now(),
    actor_id uuid references auth.users(id),
    actor_display_name text not null,
    action text not null,
    summary text not null,
    metadata jsonb not null default '{}'
);

create index resident_access_user_active_idx
    on public.resident_access (user_id, resident_id, access_role)
    where status = 'active';
create index registered_devices_user_resident_idx
    on public.registered_devices (auth_user_id, resident_id)
    where status = 'active';
create index events_resident_time_idx on public.events (resident_id, starts_at);
create index events_resident_state_time_idx on public.events (resident_id, state, starts_at);
create index events_resident_visible_completed_idx
    on public.events (resident_id, starts_at)
    where state = 'confirmed' and resident_visible and completed;
create index event_revisions_event_idx on public.event_revisions (event_id, revision desc);
create index confirmations_resident_current_idx
    on public.confirmations (resident_id, event_id)
    where revoked_at is null;
create index answer_decisions_resident_decided_idx
    on public.answer_decisions (resident_id, decided_at desc);
create index help_requests_resident_status_idx
    on public.help_requests (resident_id, lifecycle, updated_at desc);
create index help_recipients_request_idx on public.help_recipients (help_request_id, authorized);
create index notification_attempts_request_idx
    on public.notification_attempts (help_request_id, attempted_at desc);
create index consent_records_resident_type_idx
    on public.consent_records (resident_id, consent_type, recorded_at desc);
create index audit_entries_resident_time_idx
    on public.audit_entries (resident_id, occurred_at desc);

create or replace function private.has_resident_access(
    target_resident_id uuid,
    allowed_roles text[]
)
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
          and access.access_role = any(allowed_roles)
          and access.status = 'active'
          and access.revoked_at is null
          and (access.expires_at is null or access.expires_at > now())
          and profile.account_status = 'active'
    );
$$;

create or replace function private.is_active_resident_device(target_resident_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select private.has_resident_access(target_resident_id, array['resident_device'])
       and exists (
           select 1 from public.registered_devices device
           where device.auth_user_id = (select auth.uid())
             and device.resident_id = target_resident_id
             and device.status = 'active'
             and device.revoked_at is null
       );
$$;

create or replace function private.has_caregiver_access(target_resident_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select private.has_resident_access(target_resident_id, array['caregiver', 'admin'])
$$;

create or replace function private.is_resident_safe_event(
    target_event_id uuid,
    target_resident_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1 from public.events event
        where event.id = target_event_id
          and event.resident_id = target_resident_id
          and event.state = 'confirmed'
          and event.resident_visible
          and event.revoked_at is null
          and event.cancelled_at is null
          and event.valid_until >= now()
    )
$$;

revoke execute on function private.has_resident_access(uuid, text[]) from public;
revoke execute on function private.is_active_resident_device(uuid) from public;
revoke execute on function private.has_caregiver_access(uuid) from public;
revoke execute on function private.is_resident_safe_event(uuid, uuid) from public;
grant usage on schema private to authenticated;
grant execute on function private.has_resident_access(uuid, text[]) to authenticated;
grant execute on function private.is_active_resident_device(uuid) to authenticated;
grant execute on function private.has_caregiver_access(uuid) to authenticated;
grant execute on function private.is_resident_safe_event(uuid, uuid) to authenticated;

create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

create trigger residents_set_updated_at before update on public.residents
for each row execute function private.set_updated_at();
create trigger user_profiles_set_updated_at before update on public.user_profiles
for each row execute function private.set_updated_at();
create trigger help_requests_set_updated_at before update on public.help_requests
for each row execute function private.set_updated_at();

create or replace function private.enforce_event_revision()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.revision <> old.revision + 1 then
        raise exception 'stale event revision: expected %, received %', old.revision + 1, new.revision
            using errcode = '40001';
    end if;
    new.updated_at = now();
    new.updated_by = coalesce((select auth.uid()), new.updated_by);
    return new;
end;
$$;

create trigger events_enforce_revision before update on public.events
for each row execute function private.enforce_event_revision();

create or replace function private.capture_event_revision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.event_revisions (
        event_id,
        resident_id,
        revision,
        snapshot,
        changed_by
    ) values (
        new.id,
        new.resident_id,
        new.revision,
        to_jsonb(new),
        coalesce((select auth.uid()), new.updated_by, new.created_by)
    );
    return new;
end;
$$;

create trigger events_capture_revision after insert or update on public.events
for each row execute function private.capture_event_revision();

alter table public.residents enable row level security;
alter table public.user_profiles enable row level security;
alter table public.resident_access enable row level security;
alter table public.registered_devices enable row level security;
alter table public.events enable row level security;
alter table public.event_revisions enable row level security;
alter table public.confirmations enable row level security;
alter table public.answer_decisions enable row level security;
alter table public.decision_checks enable row level security;
alter table public.help_requests enable row level security;
alter table public.help_recipients enable row level security;
alter table public.notification_attempts enable row level security;
alter table public.consent_records enable row level security;
alter table public.media_authorizations enable row level security;
alter table public.audit_entries enable row level security;

revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on public.user_profiles, public.resident_access, public.registered_devices,
    public.residents, public.events, public.event_revisions, public.confirmations,
    public.answer_decisions, public.decision_checks, public.help_requests,
    public.help_recipients, public.notification_attempts, public.consent_records,
    public.media_authorizations, public.audit_entries to authenticated;
grant insert, update on public.events, public.confirmations, public.consent_records,
    public.media_authorizations to authenticated;
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

create policy "users read own profile"
on public.user_profiles for select to authenticated
using ((select auth.uid()) = user_id);

create policy "users read own access grants"
on public.resident_access for select to authenticated
using ((select auth.uid()) = user_id);

create policy "users read own registered devices"
on public.registered_devices for select to authenticated
using ((select auth.uid()) = auth_user_id);

create policy "authorized users read residents"
on public.residents for select to authenticated
using (private.has_resident_access(id, array['resident_device', 'caregiver', 'family', 'admin']));

create policy "caregivers read events"
on public.events for select to authenticated
using (private.has_caregiver_access(resident_id));

create policy "caregivers create event drafts"
on public.events for insert to authenticated
with check (
    private.has_caregiver_access(resident_id)
    and state = 'draft'
    and revision = 1
    and created_by = (select auth.uid())
);

create policy "caregivers update events"
on public.events for update to authenticated
using (private.has_caregiver_access(resident_id))
with check (
    private.has_caregiver_access(resident_id)
    and updated_by = (select auth.uid())
);

create policy "caregivers read event history"
on public.event_revisions for select to authenticated
using (private.has_caregiver_access(resident_id));

create policy "authorized users read confirmations"
on public.confirmations for select to authenticated
using (
    private.has_caregiver_access(resident_id)
    or (
        private.is_active_resident_device(resident_id)
        and revoked_at is null
        and private.is_resident_safe_event(event_id, resident_id)
    )
);

create policy "caregivers create confirmations"
on public.confirmations for insert to authenticated
with check (
    private.has_caregiver_access(resident_id)
    and confirmed_by = (select auth.uid())
    and revoked_at is null
);

create policy "caregivers revoke confirmations"
on public.confirmations for update to authenticated
using (private.has_caregiver_access(resident_id))
with check (
    private.has_caregiver_access(resident_id)
    and revoked_at is not null
    and revoked_by = (select auth.uid())
);

create policy "caregivers read answer decisions"
on public.answer_decisions for select to authenticated
using (private.has_caregiver_access(resident_id));

create policy "caregivers read decision checks"
on public.decision_checks for select to authenticated
using (
    exists (
        select 1 from public.answer_decisions decision
        where decision.id = decision_checks.decision_id
          and private.has_caregiver_access(decision.resident_id)
    )
);

create policy "authorized users read help requests"
on public.help_requests for select to authenticated
using (
    private.is_active_resident_device(resident_id)
    or private.has_caregiver_access(resident_id)
);

create policy "authorized users read help recipients"
on public.help_recipients for select to authenticated
using (
    exists (
        select 1 from public.help_requests request
        where request.id = help_recipients.help_request_id
          and (
              private.has_caregiver_access(request.resident_id)
              or (authorized and private.is_active_resident_device(request.resident_id))
          )
    )
);

create policy "caregivers read notification attempts"
on public.notification_attempts for select to authenticated
using (
    exists (
        select 1 from public.help_requests request
        where request.id = notification_attempts.help_request_id
          and private.has_caregiver_access(request.resident_id)
    )
);

create policy "caregivers read consent records"
on public.consent_records for select to authenticated
using (private.has_caregiver_access(resident_id));

create policy "admins create consent records"
on public.consent_records for insert to authenticated
with check (
    private.has_resident_access(resident_id, array['admin'])
    and recorded_by = (select auth.uid())
);

create policy "admins update consent records"
on public.consent_records for update to authenticated
using (private.has_resident_access(resident_id, array['admin']))
with check (
    private.has_resident_access(resident_id, array['admin'])
    and recorded_by = (select auth.uid())
);

create policy "caregivers read media authorizations"
on public.media_authorizations for select to authenticated
using (private.has_caregiver_access(resident_id));

create policy "admins create media authorizations"
on public.media_authorizations for insert to authenticated
with check (private.has_resident_access(resident_id, array['admin']));

create policy "admins update media authorizations"
on public.media_authorizations for update to authenticated
using (private.has_resident_access(resident_id, array['admin']))
with check (private.has_resident_access(resident_id, array['admin']));

create policy "caregivers read audit entries"
on public.audit_entries for select to authenticated
using (resident_id is not null and private.has_caregiver_access(resident_id));

-- This view is the only event collection resident devices may query directly.
-- Its owner evaluates the base query, while the explicit helper limits rows to
-- the authenticated device's resident and the projection omits staff metadata.
create view public.resident_visible_events
with (security_barrier = true)
as
select
    event.id,
    event.resident_id,
    event.event_type,
    event.starts_at,
    event.ends_at,
    event.timezone_identifier,
    event.resident_summary,
    event.resident_detail,
    event.location,
    event.valid_until,
    event.completed,
    confirmation.source_display_name as confirmation_source,
    confirmation.confirmed_at
from public.events event
join public.confirmations confirmation
  on confirmation.event_id = event.id
 and confirmation.event_revision = event.revision
 and confirmation.revoked_at is null
where event.state = 'confirmed'
  and event.resident_visible
  and event.revoked_at is null
  and event.cancelled_at is null
  and event.valid_until >= now()
  and (
      private.is_active_resident_device(event.resident_id)
      or private.has_caregiver_access(event.resident_id)
  );

revoke all on public.resident_visible_events from public, anon, authenticated;
grant select on public.resident_visible_events to authenticated;

comment on view public.resident_visible_events is
    'Resident-safe projection. Raw events remain caregiver-only.';
