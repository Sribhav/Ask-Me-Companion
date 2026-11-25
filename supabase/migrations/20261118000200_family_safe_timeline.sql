-- Timeline-only people receive only current resident-visible facts. Event
-- managers retain the raw rows and revision history needed for corrections.

create or replace function private.has_human_resident_capability(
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
          and access.access_role in ('caregiver', 'family', 'admin')
          and required_capability = any(access.capabilities)
          and access.status = 'active'
          and access.accepted_at is not null
          and access.suspended_at is null
          and access.revoked_at is null
          and (access.expires_at is null or access.expires_at > now())
          and profile.account_status = 'active'
    );
$$;

revoke execute on function private.has_human_resident_capability(uuid, text) from public;
grant execute on function private.has_human_resident_capability(uuid, text) to authenticated;

drop policy if exists "human capability holders read events" on public.events;
drop policy if exists "capability holders read events" on public.events;
create policy "human capability holders read events"
on public.events for select to authenticated
using (
    private.has_human_resident_capability(resident_id, 'prepare_drafts')
    or private.has_human_resident_capability(resident_id, 'confirm_information')
    or (
        private.has_human_resident_capability(resident_id, 'view_timeline')
        and state = 'confirmed'
        and resident_visible
        and valid_until > now()
    )
);

drop policy if exists "human timeline capability reads event history" on public.event_revisions;
drop policy if exists "timeline capability reads event history" on public.event_revisions;
drop policy if exists "human event managers read event history" on public.event_revisions;
create policy "human event managers read event history"
on public.event_revisions for select to authenticated
using (
    private.has_human_resident_capability(resident_id, 'prepare_drafts')
    or private.has_human_resident_capability(resident_id, 'confirm_information')
);
