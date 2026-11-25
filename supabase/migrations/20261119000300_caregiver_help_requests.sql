create or replace function public.update_help_request(
    request_id uuid,
    lifecycle text,
    staff_response text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    target public.help_requests%rowtype;
    caregiver_name text;
begin
    if lifecycle not in ('created', 'routing', 'sent', 'acknowledged', 'responding', 'transferred', 'closed', 'failed') then
        raise exception 'Invalid help request lifecycle';
    end if;

    select * into target
    from public.help_requests
    where id = request_id
    for update;

    if not found then
        raise exception 'Help request not found';
    end if;

    if not private.has_resident_capability(target.resident_id, 'manage_help_requests') then
        raise exception 'Not authorized to manage this help request';
    end if;

    select display_name into caregiver_name
    from public.user_profiles
    where user_id = auth.uid();

    update public.help_requests
    set lifecycle = update_help_request.lifecycle,
        staff_response = update_help_request.staff_response,
        acknowledged_at = case
            when update_help_request.lifecycle = 'acknowledged' then coalesce(acknowledged_at, now())
            else acknowledged_at
        end,
        closed_at = case
            when update_help_request.lifecycle = 'closed' then coalesce(closed_at, now())
            else null
        end,
        failure_reason = case
            when update_help_request.lifecycle = 'failed' then 'Marked as a delivery failure by a caregiver.'
            else null
        end
    where id = request_id;

    insert into public.audit_entries (
        resident_id,
        actor_id,
        actor_display_name,
        action,
        summary
    ) values (
        target.resident_id,
        auth.uid(),
        coalesce(caregiver_name, 'Caregiver'),
        'Updated help request',
        update_help_request.lifecycle
    );

    return 1;
end;
$$;

revoke all on function public.update_help_request(uuid, text, text) from public;
grant execute on function public.update_help_request(uuid, text, text) to authenticated;
