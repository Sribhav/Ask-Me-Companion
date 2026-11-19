-- Milestone 5: revision-safe terminal transitions and correction publishing.

create or replace function public.transition_event_lifecycle(
    target_event_id uuid,
    expected_revision integer,
    target_state text,
    reason text default null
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

    if target_state not in ('cancelled', 'expired', 'revoked') then
        raise exception 'unsupported target state' using errcode = '22023';
    end if;

    select * into target_event
    from public.events
    where id = target_event_id
    for update;

    if not found
       or not private.has_resident_capability(target_event.resident_id, 'confirm_information') then
        raise exception 'event is not available' using errcode = '42501';
    end if;

    if target_event.state not in ('draft', 'confirmed') then
        raise exception 'cannot transition event from current state' using errcode = '22023';
    end if;

    if target_event.revision <> expected_revision then
        raise exception 'stale event revision' using errcode = '40001';
    end if;

    next_revision := target_event.revision + 1;

    update public.events
    set state = target_state,
        revision = next_revision,
        cancellation_reason = case when target_state = 'cancelled' then nullif(trim(reason), '') else null end,
        cancelled_at = case when target_state = 'cancelled' then now() else null end,
        revoked_at = case when target_state = 'revoked' then now() else null end,
        updated_by = actor_id
    where id = target_event.id;

    update public.confirmations
    set revoked_at = now(),
        revoked_by = actor_id,
        revocation_reason = coalesce(nullif(trim(reason), ''), 'Event marked ' || target_state)
    where event_id = target_event.id
      and revoked_at is null;

    select display_name into actor_name
    from public.user_profiles
    where user_id = actor_id;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_event.resident_id,
        actor_id,
        coalesce(actor_name, 'Authorized caregiver'),
        'Event ' || target_state,
        target_event.resident_summary,
        jsonb_build_object(
            'event_id', target_event.id,
            'event_revision', next_revision,
            'reason', nullif(trim(reason), '')
        )
    );

    return next_revision;
end;
$$;

revoke execute on function public.transition_event_lifecycle(uuid, integer, text, text) from public, anon;
grant execute on function public.transition_event_lifecycle(uuid, integer, text, text) to authenticated;

create or replace function public.confirm_event_draft(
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
    original_event public.events%rowtype;
    actor_id uuid := (select auth.uid());
    actor_name text;
    published_revision integer;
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

    if target_event.state <> 'draft' then
        raise exception 'event is not a draft' using errcode = '22023';
    end if;

    if target_event.revision <> expected_revision then
        raise exception 'stale event revision' using errcode = '40001';
    end if;

    if target_event.correction_of_event_id is not null then
        select * into original_event
        from public.events
        where id = target_event.correction_of_event_id
        for update;

        if not found
           or original_event.resident_id <> target_event.resident_id
           or original_event.state <> 'confirmed' then
            raise exception 'correction source is not current confirmed information' using errcode = '22023';
        end if;

        update public.events
        set state = 'revoked',
            revoked_at = now(),
            revision = original_event.revision + 1,
            updated_by = actor_id
        where id = original_event.id;

        update public.confirmations
        set revoked_at = now(),
            revoked_by = actor_id,
            revocation_reason = 'Superseded by correction'
        where event_id = original_event.id
          and revoked_at is null;
    end if;

    published_revision := target_event.revision + 1;

    update public.events
    set state = 'confirmed',
        revision = published_revision,
        updated_by = actor_id
    where id = target_event.id;

    select display_name into actor_name
    from public.user_profiles
    where user_id = actor_id;

    insert into public.confirmations (
        event_id, resident_id, event_revision, source_type, source_display_name, confirmed_by
    ) values (
        target_event.id,
        target_event.resident_id,
        published_revision,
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
        case when target_event.correction_of_event_id is null then 'Confirmed event' else 'Published correction' end,
        target_event.resident_summary,
        jsonb_build_object(
            'event_id', target_event.id,
            'event_revision', published_revision,
            'correction_of_event_id', target_event.correction_of_event_id
        )
    );

    return published_revision;
end;
$$;
