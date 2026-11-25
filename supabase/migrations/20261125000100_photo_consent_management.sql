create or replace function public.get_photo_consent_status(target_resident_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
begin
    if auth.uid() is null
       or not private.has_resident_capability(target_resident_id, 'administer_access') then
        raise exception 'Photo consent administration is not authorized.';
    end if;

    return exists (
        select 1
        from public.consent_records consent
        where consent.resident_id = target_resident_id
          and consent.consent_type = 'photo'
          and consent.status = 'granted'
          and consent.revoked_at is null
          and (consent.expires_at is null or consent.expires_at > now())
    );
end;
$$;

create or replace function public.set_photo_consent(
    target_resident_id uuid,
    granted boolean
)
returns boolean
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
    actor_id uuid := auth.uid();
    actor_name text;
begin
    if actor_id is null
       or not private.has_resident_capability(target_resident_id, 'administer_access') then
        raise exception 'Photo consent administration is not authorized.';
    end if;

    select display_name into actor_name
    from public.user_profiles
    where user_id = actor_id;

    update public.consent_records
    set status = 'revoked',
        revoked_at = now()
    where resident_id = target_resident_id
      and consent_type = 'photo'
      and status = 'granted'
      and revoked_at is null;

    if granted then
        insert into public.consent_records (
            resident_id,
            consent_type,
            status,
            scope,
            recorded_by,
            evidence_reference
        ) values (
            target_resident_id,
            'photo',
            'granted',
            'event_photos',
            actor_id,
            'Resident or authorized representative approval recorded in caregiver app'
        );
    else
        update public.media_authorizations
        set revoked_at = now()
        where resident_id = target_resident_id
          and revoked_at is null;
    end if;

    insert into public.audit_entries (
        resident_id,
        actor_id,
        actor_display_name,
        action,
        summary,
        metadata
    ) values (
        target_resident_id,
        actor_id,
        coalesce(actor_name, 'Authorized administrator'),
        case when granted then 'Granted photo consent' else 'Revoked photo consent' end,
        case when granted then 'Event photo uploads enabled' else 'Event photo uploads disabled' end,
        jsonb_build_object('consent_type', 'photo', 'scope', 'event_photos')
    );

    return granted;
end;
$$;

revoke execute on function public.get_photo_consent_status(uuid) from public, anon;
revoke execute on function public.set_photo_consent(uuid, boolean) from public, anon;
grant execute on function public.get_photo_consent_status(uuid) to authenticated;
grant execute on function public.set_photo_consent(uuid, boolean) to authenticated;
