-- Milestone 5: atomically mark a confirmed event complete and re-confirm
-- the resulting revision so it remains eligible for resident-safe answers.

create or replace function public.complete_event(
    target_event_id uuid,
    expected_revision integer
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    target_event public.events%rowtype;
    actor_id uuid := (select auth.uid());
    actor_name text;
    next_revision integer;
begin
    if actor_id is null then
        raise exception 'authentication required' using errcode = '42501';
    end if;

    select * into target_event
    from public.events
    where id = target_event_id
    for update;

    if not found
       or not private.has_resident_capability(target_event.resident_id, 'confirm_information') then
        raise exception 'event is not available' using errcode = '42501';
    end if;

    if target_event.state <> 'confirmed' or target_event.completed then
        raise exception 'event cannot be completed from its current state' using errcode = '22023';
    end if;

    if target_event.revision <> expected_revision then
        raise exception 'stale event revision' using errcode = '40001';
    end if;

    next_revision := target_event.revision + 1;

    update public.confirmations
    set revoked_at = now(),
        revoked_by = actor_id,
        revocation_reason = 'Reconfirmed after completion was recorded'
    where event_id = target_event.id
      and revoked_at is null;

    update public.events
    set completed = true,
        revision = next_revision,
        updated_by = actor_id
    where id = target_event.id;

    select display_name into actor_name
    from public.user_profiles
    where user_id = actor_id;

    insert into public.confirmations (
        event_id, resident_id, event_revision, source_type,
        source_display_name, confirmed_by
    ) values (
        target_event.id,
        target_event.resident_id,
        next_revision,
        'caregiver',
        coalesce(actor_name, 'Authorized caregiver'),
        actor_id
    );

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_event.resident_id,
        actor_id,
        coalesce(actor_name, 'Authorized caregiver'),
        'Completed event',
        target_event.resident_summary,
        jsonb_build_object(
            'event_id', target_event.id,
            'previous_revision', target_event.revision,
            'event_revision', next_revision
        )
    );

    return next_revision;
end;
$$;

revoke execute on function public.complete_event(uuid, integer) from public, anon;
grant execute on function public.complete_event(uuid, integer) to authenticated;
