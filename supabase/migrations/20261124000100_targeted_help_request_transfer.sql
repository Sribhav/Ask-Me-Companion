create or replace function public.eligible_help_transfer_targets(target_resident_id uuid)
returns table (
    user_id uuid,
    display_name text,
    role text,
    is_available boolean
)
language plpgsql
security definer
set search_path = ''
stable
as $$
begin
    if not private.has_resident_capability(target_resident_id, 'manage_help_requests') then
        raise exception 'Not authorized';
    end if;

    return query
    select access.user_id,
           profile.display_name,
           access.access_role,
           coalesce(availability.is_available, true)
               and (availability.unavailable_until is null or availability.unavailable_until <= now())
    from public.resident_access access
    join public.user_profiles profile on profile.user_id = access.user_id
    left join public.caregiver_availability availability
      on availability.resident_id = access.resident_id
     and availability.user_id = access.user_id
    where access.resident_id = target_resident_id
      and access.user_id <> auth.uid()
      and access.status = 'active'
      and access.accepted_at is not null
      and access.suspended_at is null
      and access.revoked_at is null
      and (access.expires_at is null or access.expires_at > now())
      and access.capabilities @> array['manage_help_requests']::text[]
      and profile.account_status = 'active'
    order by profile.display_name;
end;
$$;

create or replace function public.transfer_help_request_to_caregiver(
    request_id uuid,
    target_user_id uuid,
    reason text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    target_request public.help_requests%rowtype;
    target_access public.resident_access%rowtype;
    target_name text;
begin
    select * into target_request
      from public.help_requests
     where id = request_id
     for update;

    if not found then raise exception 'Help request not found'; end if;
    if not private.has_resident_capability(target_request.resident_id, 'manage_help_requests') then
        raise exception 'Not authorized';
    end if;
    if target_request.lifecycle = 'closed' then
        raise exception 'A closed request cannot be transferred';
    end if;
    if target_user_id = auth.uid() then
        raise exception 'Choose another caregiver';
    end if;

    select access.* into target_access
      from public.resident_access access
      join public.user_profiles profile on profile.user_id = access.user_id
     where access.resident_id = target_request.resident_id
       and access.user_id = target_user_id
       and access.status = 'active'
       and access.accepted_at is not null
       and access.suspended_at is null
       and access.revoked_at is null
       and (access.expires_at is null or access.expires_at > now())
       and access.capabilities @> array['manage_help_requests']::text[]
       and profile.account_status = 'active'
     order by access.granted_at desc
     limit 1;

    if not found then raise exception 'Target caregiver is not eligible'; end if;

    select profile.display_name into target_name
      from public.user_profiles profile
     where profile.user_id = target_user_id;

    update public.help_recipients
       set assignment_status = 'transferred',
           transferred_at = now(),
           transferred_by = auth.uid(),
           transfer_reason = nullif(trim(reason), '')
     where help_request_id = request_id
       and assignment_status in ('candidate', 'assigned');

    insert into public.help_recipients (
        help_request_id,
        person_id,
        display_name,
        role,
        authorized,
        assignment_status,
        assigned_at,
        acknowledged_at,
        transferred_at,
        transferred_by,
        transfer_reason
    ) values (
        request_id,
        target_user_id,
        target_name,
        target_access.access_role,
        true,
        'assigned',
        now(),
        null,
        null,
        null,
        null
    )
    on conflict (help_request_id, person_id) do update set
        display_name = excluded.display_name,
        role = excluded.role,
        authorized = true,
        assignment_status = 'assigned',
        assigned_at = now(),
        acknowledged_at = null,
        transferred_at = null,
        transferred_by = null,
        transfer_reason = null;

    update public.help_fallback_queue
       set status = 'resolved', resolved_at = now()
     where help_request_id = request_id
       and status <> 'resolved';

    update public.help_requests
       set lifecycle = 'transferred', failure_reason = null
     where id = request_id;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary
    ) values (
        target_request.resident_id,
        auth.uid(),
        private.help_request_actor_name(),
        'Transferred help request',
        'Transferred to ' || target_name || '.'
    );

    return 1;
end;
$$;

grant execute on function public.eligible_help_transfer_targets(uuid) to authenticated;
grant execute on function public.transfer_help_request_to_caregiver(uuid, uuid, text) to authenticated;
