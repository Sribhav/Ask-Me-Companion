-- Establish a service-role-only path for the first resident administrator and
-- keep AI image-question consent separate from ordinary event-photo consent.

alter table public.consent_records
    drop constraint if exists consent_records_consent_type_check;

alter table public.consent_records
    add constraint consent_records_consent_type_check
    check (consent_type in ('photo', 'imageQuestion', 'dataSharing', 'notification', 'caregiverAccess'));

create or replace function public.bootstrap_first_resident_administrator(
    target_resident_id uuid,
    target_user_id uuid,
    target_display_name text
)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
    created_grant_id uuid;
begin
    if nullif(trim(target_display_name), '') is null then
        raise exception 'Administrator display name is required.';
    end if;

    if not exists (select 1 from auth.users where id = target_user_id) then
        raise exception 'The administrator must already be a Supabase Auth user.';
    end if;

    if not exists (select 1 from public.residents where id = target_resident_id) then
        raise exception 'Resident not found.';
    end if;

    if exists (
        select 1 from public.resident_access
        where resident_id = target_resident_id
          and access_role = 'admin'
          and status = 'active'
          and revoked_at is null
    ) then
        raise exception 'An active administrator already exists; use the invitation workflow.';
    end if;

    insert into public.user_profiles (user_id, display_name, account_status)
    values (target_user_id, trim(target_display_name), 'active')
    on conflict (user_id) do update
        set display_name = excluded.display_name,
            account_status = 'active',
            updated_at = now();

    insert into public.resident_access (
        user_id, resident_id, access_role, status, capabilities, accepted_at
    ) values (
        target_user_id,
        target_resident_id,
        'admin',
        'active',
        array['view_timeline', 'prepare_drafts', 'confirm_information', 'manage_help_requests', 'administer_access']::text[],
        now()
    )
    returning id into created_grant_id;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_resident_id,
        target_user_id,
        trim(target_display_name),
        'Bootstrapped first administrator',
        'Created the first resident administrator using the trusted service-role workflow',
        jsonb_build_object('grant_id', created_grant_id)
    );

    return created_grant_id;
end;
$$;

revoke execute on function public.bootstrap_first_resident_administrator(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.bootstrap_first_resident_administrator(uuid, uuid, text) to service_role;

create or replace function public.get_image_question_consent_status(target_resident_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
begin
    if auth.uid() is null
       or not private.has_resident_capability(target_resident_id, 'administer_access') then
        raise exception 'Image-question consent administration is not authorized.';
    end if;

    return exists (
        select 1 from public.consent_records
        where resident_id = target_resident_id
          and consent_type = 'imageQuestion'
          and status = 'granted'
          and revoked_at is null
          and (expires_at is null or expires_at > now())
    );
end;
$$;

create or replace function public.set_image_question_consent(target_resident_id uuid, granted boolean)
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
        raise exception 'Image-question consent administration is not authorized.';
    end if;

    select display_name into actor_name from public.user_profiles where user_id = actor_id;

    update public.consent_records
    set status = 'revoked', revoked_at = now()
    where resident_id = target_resident_id
      and consent_type = 'imageQuestion'
      and status = 'granted'
      and revoked_at is null;

    if granted then
        insert into public.consent_records (
            resident_id, consent_type, status, scope, recorded_by, evidence_reference
        ) values (
            target_resident_id,
            'imageQuestion',
            'granted',
            'image_question_processing',
            actor_id,
            'Resident or authorized representative approval recorded in caregiver app'
        );
    else
        update public.media_authorizations
        set revoked_at = now()
        where resident_id = target_resident_id
          and purpose = 'image_question_processing'
          and revoked_at is null;
    end if;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_resident_id,
        actor_id,
        coalesce(actor_name, 'Authorized administrator'),
        case when granted then 'Granted image-question consent' else 'Revoked image-question consent' end,
        case when granted then 'AI image questions authorized' else 'AI image questions disabled' end,
        jsonb_build_object('consent_type', 'imageQuestion', 'scope', 'image_question_processing')
    );

    return granted;
end;
$$;

revoke execute on function public.get_image_question_consent_status(uuid) from public, anon;
revoke execute on function public.set_image_question_consent(uuid, boolean) from public, anon;
grant execute on function public.get_image_question_consent_status(uuid) to authenticated;
grant execute on function public.set_image_question_consent(uuid, boolean) to authenticated;
