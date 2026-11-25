-- Milestone 6: secure notification endpoints, caregiver availability,
-- fallback routing, and action-specific help request transitions.

create table if not exists public.notification_endpoints (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    device_token text not null,
    token_digest text not null,
    environment text not null check (environment in ('sandbox', 'production')),
    bundle_id text not null,
    enabled boolean not null default true,
    last_seen_at timestamptz not null default now(),
    revoked_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (user_id, token_digest, environment, bundle_id)
);

create table if not exists public.caregiver_availability (
    resident_id uuid not null references public.residents(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    is_available boolean not null default true,
    unavailable_until timestamptz,
    updated_at timestamptz not null default now(),
    primary key (resident_id, user_id)
);

create table if not exists public.help_fallback_queue (
    id uuid primary key default gen_random_uuid(),
    help_request_id uuid not null unique references public.help_requests(id) on delete cascade,
    resident_id uuid not null references public.residents(id) on delete cascade,
    reason text not null check (reason in ('no_eligible_caregiver', 'retries_exhausted', 'provider_unavailable', 'manual_transfer')),
    status text not null default 'queued' check (status in ('queued', 'claimed', 'resolved')),
    claimed_by uuid references auth.users(id),
    queued_at timestamptz not null default now(),
    claimed_at timestamptz,
    resolved_at timestamptz
);

alter table public.help_recipients
    add column if not exists transferred_at timestamptz,
    add column if not exists transferred_by uuid references auth.users(id),
    add column if not exists transfer_reason text;

alter table public.notification_attempts
    add column if not exists notification_endpoint_id uuid references public.notification_endpoints(id) on delete set null,
    add column if not exists next_attempt_at timestamptz,
    add column if not exists retryable boolean not null default false;

create index if not exists notification_endpoints_user_enabled_idx
    on public.notification_endpoints (user_id, enabled) where revoked_at is null;
create index if not exists help_fallback_queue_resident_status_idx
    on public.help_fallback_queue (resident_id, status, queued_at);
create index if not exists notification_attempts_retry_idx
    on public.notification_attempts (next_attempt_at)
    where retryable and status in ('failed', 'retrying');

create trigger notification_endpoints_set_updated_at
before update on public.notification_endpoints
for each row execute function private.set_updated_at();

create trigger caregiver_availability_set_updated_at
before update on public.caregiver_availability
for each row execute function private.set_updated_at();

alter table public.notification_endpoints enable row level security;
alter table public.caregiver_availability enable row level security;
alter table public.help_fallback_queue enable row level security;

-- Device tokens are intentionally unavailable through table SELECT. Clients
-- can only register or revoke their own token through the RPCs below.
revoke all on public.notification_endpoints from anon, authenticated;
grant insert, update, select on public.caregiver_availability to authenticated;
grant select on public.help_fallback_queue to authenticated;

create policy "caregivers read availability"
on public.caregiver_availability for select to authenticated
using (private.has_resident_capability(resident_id, 'manage_help_requests'));

create policy "caregivers set own availability"
on public.caregiver_availability for insert to authenticated
with check (
    user_id = (select auth.uid())
    and private.has_resident_capability(resident_id, 'manage_help_requests')
);

create policy "caregivers update own availability"
on public.caregiver_availability for update to authenticated
using (
    user_id = (select auth.uid())
    and private.has_resident_capability(resident_id, 'manage_help_requests')
)
with check (
    user_id = (select auth.uid())
    and private.has_resident_capability(resident_id, 'manage_help_requests')
);

create policy "caregivers read fallback queue"
on public.help_fallback_queue for select to authenticated
using (private.has_resident_capability(resident_id, 'manage_help_requests'));

create or replace function public.register_notification_endpoint(
    endpoint_device_token text,
    apns_environment text,
    target_bundle_id text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    endpoint_id uuid;
    digest text;
begin
    if auth.uid() is null then raise exception 'Authentication required'; end if;
    if length(trim(endpoint_device_token)) < 32 then raise exception 'Invalid device token'; end if;
    if apns_environment not in ('sandbox', 'production') then raise exception 'Invalid APNs environment'; end if;
    if trim(target_bundle_id) = '' then raise exception 'Bundle identifier required'; end if;

    digest := encode(extensions.digest(endpoint_device_token, 'sha256'), 'hex');
    insert into public.notification_endpoints (
        user_id, device_token, token_digest, environment, bundle_id, enabled, last_seen_at, revoked_at
    ) values (
        auth.uid(), endpoint_device_token, digest, apns_environment, target_bundle_id, true, now(), null
    )
    on conflict (user_id, token_digest, environment, bundle_id)
    do update set
        device_token = excluded.device_token,
        enabled = true,
        last_seen_at = now(),
        revoked_at = null
    returning id into endpoint_id;
    return endpoint_id;
end;
$$;

create or replace function public.revoke_notification_endpoint(endpoint_device_token text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    changed integer;
begin
    update public.notification_endpoints
    set enabled = false, revoked_at = now()
    where user_id = auth.uid()
      and token_digest = encode(extensions.digest(endpoint_device_token, 'sha256'), 'hex')
      and revoked_at is null;
    get diagnostics changed = row_count;
    return changed;
end;
$$;

create or replace function public.set_caregiver_availability(
    target_resident_id uuid,
    available boolean
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not private.has_resident_capability(target_resident_id, 'manage_help_requests') then
        raise exception 'Not authorized to manage help requests';
    end if;
    insert into public.caregiver_availability (resident_id, user_id, is_available)
    values (target_resident_id, auth.uid(), available)
    on conflict (resident_id, user_id)
    do update set is_available = excluded.is_available, unavailable_until = null;
    return available;
end;
$$;

create or replace function private.help_request_actor_name()
returns text
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce((select display_name from public.user_profiles where user_id = auth.uid()), 'Caregiver')
$$;

create or replace function public.acknowledge_help_request(request_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare target public.help_requests%rowtype;
begin
    select * into target from public.help_requests where id = request_id for update;
    if not found then raise exception 'Help request not found'; end if;
    if not private.has_resident_capability(target.resident_id, 'manage_help_requests') then raise exception 'Not authorized'; end if;
    if target.lifecycle not in ('created', 'routing', 'sent', 'transferred') then raise exception 'Cannot acknowledge from current state'; end if;
    update public.help_requests set lifecycle = 'acknowledged', acknowledged_at = coalesce(acknowledged_at, now()), failure_reason = null where id = request_id;
    update public.help_recipients set acknowledged_at = coalesce(acknowledged_at, now()) where help_request_id = request_id and person_id = auth.uid() and authorized;
    insert into public.audit_entries (resident_id, actor_id, actor_display_name, action, summary)
    values (target.resident_id, auth.uid(), private.help_request_actor_name(), 'Acknowledged help request', target.question_summary);
    return 1;
end;
$$;

create or replace function public.respond_to_help_request(request_id uuid, response text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare target public.help_requests%rowtype; cleaned text;
begin
    cleaned := trim(response);
    if cleaned = '' or length(cleaned) > 1000 then raise exception 'A response of 1 to 1000 characters is required'; end if;
    select * into target from public.help_requests where id = request_id for update;
    if not found then raise exception 'Help request not found'; end if;
    if not private.has_resident_capability(target.resident_id, 'manage_help_requests') then raise exception 'Not authorized'; end if;
    if target.lifecycle not in ('acknowledged', 'responding') then raise exception 'A request must be acknowledged before responding'; end if;
    update public.help_requests set lifecycle = 'responding', staff_response = cleaned where id = request_id;
    insert into public.audit_entries (resident_id, actor_id, actor_display_name, action, summary)
    values (target.resident_id, auth.uid(), private.help_request_actor_name(), 'Responded to help request', 'A caregiver response was added.');
    return 1;
end;
$$;

create or replace function public.close_help_request(request_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare target public.help_requests%rowtype;
begin
    select * into target from public.help_requests where id = request_id for update;
    if not found then raise exception 'Help request not found'; end if;
    if not private.has_resident_capability(target.resident_id, 'manage_help_requests') then raise exception 'Not authorized'; end if;
    if target.lifecycle not in ('acknowledged', 'responding', 'transferred') then raise exception 'Cannot close from current state'; end if;
    update public.help_requests set lifecycle = 'closed', closed_at = now(), failure_reason = null where id = request_id;
    update public.help_fallback_queue set status = 'resolved', resolved_at = now() where help_request_id = request_id and status <> 'resolved';
    insert into public.audit_entries (resident_id, actor_id, actor_display_name, action, summary)
    values (target.resident_id, auth.uid(), private.help_request_actor_name(), 'Closed help request', target.question_summary);
    return 1;
end;
$$;

create or replace function public.transfer_help_request_to_care_team(request_id uuid, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare target public.help_requests%rowtype;
begin
    select * into target from public.help_requests where id = request_id for update;
    if not found then raise exception 'Help request not found'; end if;
    if not private.has_resident_capability(target.resident_id, 'manage_help_requests') then raise exception 'Not authorized'; end if;
    if target.lifecycle = 'closed' then raise exception 'A closed request cannot be transferred'; end if;
    update public.help_recipients
       set assignment_status = 'transferred', transferred_at = now(), transferred_by = auth.uid(), transfer_reason = nullif(trim(reason), '')
     where help_request_id = request_id and assignment_status in ('candidate', 'assigned');
    insert into public.help_fallback_queue (help_request_id, resident_id, reason)
    values (request_id, target.resident_id, 'manual_transfer')
    on conflict (help_request_id) do update set status = 'queued', reason = 'manual_transfer', queued_at = now(), claimed_by = null, claimed_at = null, resolved_at = null;
    update public.help_requests set lifecycle = 'transferred', failure_reason = null where id = request_id;
    insert into public.audit_entries (resident_id, actor_id, actor_display_name, action, summary)
    values (target.resident_id, auth.uid(), private.help_request_actor_name(), 'Transferred help request', 'Transferred to the care team queue.');
    return 1;
end;
$$;

-- The previous generic RPC allowed callers to choose any lifecycle value.
-- Keep its signature unavailable after clients migrate to the action RPCs.
revoke all on function public.update_help_request(uuid, text, text) from authenticated;
revoke all on function private.help_request_actor_name() from public;
grant execute on function public.register_notification_endpoint(text, text, text) to authenticated;
grant execute on function public.revoke_notification_endpoint(text) to authenticated;
grant execute on function public.set_caregiver_availability(uuid, boolean) to authenticated;
grant execute on function public.acknowledge_help_request(uuid) to authenticated;
grant execute on function public.respond_to_help_request(uuid, text) to authenticated;
grant execute on function public.close_help_request(uuid) to authenticated;
grant execute on function public.transfer_help_request_to_care_team(uuid, text) to authenticated;

-- Postgres Changes is used as a small invalidation signal. RLS on each table
-- still controls which resident changes an authenticated caregiver can receive.
do $$
begin
    alter publication supabase_realtime add table public.help_requests;
exception when duplicate_object then null;
end $$;
do $$
begin
    alter publication supabase_realtime add table public.audit_entries;
exception when duplicate_object then null;
end $$;
