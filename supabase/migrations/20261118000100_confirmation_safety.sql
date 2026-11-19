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

    if target_event.valid_until <= now() then
        raise exception 'event is stale' using errcode = '22023';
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
