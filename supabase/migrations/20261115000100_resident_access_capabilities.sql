-- Milestone 4.5: resident-scoped capabilities and grant lifecycle.
-- Roles describe the relationship; capabilities authorize each operation.

alter table public.resident_access
    add column if not exists capabilities text[] not null default '{}'::text[],
    add column if not exists accepted_at timestamptz,
    add column if not exists suspended_at timestamptz,
    add column if not exists suspension_reason text;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'resident_access_capabilities_check'
          and conrelid = 'public.resident_access'::regclass
    ) then
        alter table public.resident_access
            add constraint resident_access_capabilities_check
                check (
                    capabilities <@ array[
                        'view_timeline',
                        'prepare_drafts',
                        'confirm_information',
                        'manage_help_requests',
                        'administer_access'
                    ]::text[]
                );
    end if;
end;
$$;

-- Existing grants predate invitation acceptance and capability storage. Preserve
-- their effective access while making future authorization explicit.
update public.resident_access
set accepted_at = granted_at,
    capabilities = case access_role
        when 'resident_device' then array['view_timeline']::text[]
        when 'caregiver' then array[
            'view_timeline', 'prepare_drafts', 'confirm_information', 'manage_help_requests'
        ]::text[]
        when 'family' then array['view_timeline']::text[]
        when 'admin' then array[
            'view_timeline', 'prepare_drafts', 'confirm_information',
            'manage_help_requests', 'administer_access'
        ]::text[]
    end
where status = 'active';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'resident_access_lifecycle_check'
          and conrelid = 'public.resident_access'::regclass
    ) then
        alter table public.resident_access
            add constraint resident_access_lifecycle_check
                check (suspended_at is null or accepted_at is not null);
    end if;
end;
$$;

create or replace function private.has_resident_capability(
    target_resident_id uuid,
    required_capability text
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
          and required_capability = any(access.capabilities)
          and access.status = 'active'
          and access.accepted_at is not null
          and access.suspended_at is null
          and access.revoked_at is null
          and (access.expires_at is null or access.expires_at > now())
          and profile.account_status = 'active'
    );
$$;

revoke execute on function private.has_resident_capability(uuid, text) from public;
grant execute on function private.has_resident_capability(uuid, text) to authenticated;

drop policy if exists "caregivers read events" on public.events;
drop policy if exists "capability holders read events" on public.events;
create policy "capability holders read events"
on public.events for select to authenticated
using (private.has_resident_capability(resident_id, 'view_timeline'));

drop policy if exists "caregivers create event drafts" on public.events;
drop policy if exists "capability holders create event drafts" on public.events;
create policy "capability holders create event drafts"
on public.events for insert to authenticated
with check (
    private.has_resident_capability(resident_id, 'prepare_drafts')
    and state = 'draft'
    and revision = 1
    and created_by = (select auth.uid())
);

drop policy if exists "caregivers update events" on public.events;
drop policy if exists "capability holders update events" on public.events;
create policy "capability holders update events"
on public.events for update to authenticated
using (
    private.has_resident_capability(resident_id, 'prepare_drafts')
    or private.has_resident_capability(resident_id, 'confirm_information')
)
with check (
    (
        private.has_resident_capability(resident_id, 'prepare_drafts')
        or private.has_resident_capability(resident_id, 'confirm_information')
    )
    and updated_by = (select auth.uid())
);

drop policy if exists "caregivers read event history" on public.event_revisions;
drop policy if exists "timeline capability reads event history" on public.event_revisions;
create policy "timeline capability reads event history"
on public.event_revisions for select to authenticated
using (private.has_resident_capability(resident_id, 'view_timeline'));

drop policy if exists "authorized users read confirmations" on public.confirmations;
create policy "authorized users read confirmations"
on public.confirmations for select to authenticated
using (
    private.has_resident_capability(resident_id, 'confirm_information')
    or (
        private.is_active_resident_device(resident_id)
        and revoked_at is null
        and private.is_resident_safe_event(event_id, resident_id)
    )
);

drop policy if exists "caregivers create confirmations" on public.confirmations;
drop policy if exists "confirmation capability creates confirmations" on public.confirmations;
create policy "confirmation capability creates confirmations"
on public.confirmations for insert to authenticated
with check (
    private.has_resident_capability(resident_id, 'confirm_information')
    and confirmed_by = (select auth.uid())
    and revoked_at is null
);

drop policy if exists "caregivers revoke confirmations" on public.confirmations;
drop policy if exists "confirmation capability revokes confirmations" on public.confirmations;
create policy "confirmation capability revokes confirmations"
on public.confirmations for update to authenticated
using (private.has_resident_capability(resident_id, 'confirm_information'))
with check (
    private.has_resident_capability(resident_id, 'confirm_information')
    and revoked_at is not null
    and revoked_by = (select auth.uid())
);

drop policy if exists "caregivers read answer decisions" on public.answer_decisions;
drop policy if exists "confirmation capability reads answer decisions" on public.answer_decisions;
create policy "confirmation capability reads answer decisions"
on public.answer_decisions for select to authenticated
using (private.has_resident_capability(resident_id, 'confirm_information'));

drop policy if exists "caregivers read decision checks" on public.decision_checks;
drop policy if exists "confirmation capability reads decision checks" on public.decision_checks;
create policy "confirmation capability reads decision checks"
on public.decision_checks for select to authenticated
using (
    exists (
        select 1 from public.answer_decisions decision
        where decision.id = decision_checks.decision_id
          and private.has_resident_capability(decision.resident_id, 'confirm_information')
    )
);

drop policy if exists "authorized users read help requests" on public.help_requests;
create policy "authorized users read help requests"
on public.help_requests for select to authenticated
using (
    private.is_active_resident_device(resident_id)
    or private.has_resident_capability(resident_id, 'manage_help_requests')
);

drop policy if exists "authorized users read help recipients" on public.help_recipients;
create policy "authorized users read help recipients"
on public.help_recipients for select to authenticated
using (
    exists (
        select 1 from public.help_requests request
        where request.id = help_recipients.help_request_id
          and (
              private.has_resident_capability(request.resident_id, 'manage_help_requests')
              or (authorized and private.is_active_resident_device(request.resident_id))
          )
    )
);

drop policy if exists "caregivers read notification attempts" on public.notification_attempts;
drop policy if exists "help capability reads notification attempts" on public.notification_attempts;
create policy "help capability reads notification attempts"
on public.notification_attempts for select to authenticated
using (
    exists (
        select 1 from public.help_requests request
        where request.id = notification_attempts.help_request_id
          and private.has_resident_capability(request.resident_id, 'manage_help_requests')
    )
);

drop policy if exists "caregivers read audit entries" on public.audit_entries;
drop policy if exists "authorized capability holders read audit entries" on public.audit_entries;
create policy "authorized capability holders read audit entries"
on public.audit_entries for select to authenticated
using (
    resident_id is not null
    and (
        private.has_resident_capability(resident_id, 'confirm_information')
        or private.has_resident_capability(resident_id, 'manage_help_requests')
        or private.has_resident_capability(resident_id, 'administer_access')
    )
);
