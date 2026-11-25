drop function if exists public.accept_access_invitation(text, text);

create function public.accept_access_invitation(
    invitation_token text,
    target_device_identifier_hash text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_id uuid := (select auth.uid());
    actor_email text := lower(coalesce((select auth.jwt() ->> 'email'), ''));
    invitation public.access_invitations%rowtype;
    grant_id uuid;
begin
    if actor_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
    if length(invitation_token) < 32 then raise exception 'invitation is invalid' using errcode = '22023'; end if;

    select * into invitation
    from public.access_invitations
    where token_hash = extensions.digest(invitation_token, 'sha256')
    for update;

    if not found or invitation.revoked_at is not null
       or invitation.accepted_at is not null or invitation.expires_at <= now() then
        raise exception 'invitation is unavailable' using errcode = '22023';
    end if;
    if actor_email = '' or actor_email <> invitation.invited_email then
        raise exception 'invitation belongs to another account' using errcode = '42501';
    end if;
    if invitation.access_role = 'resident_device'
       and coalesce(length(trim(target_device_identifier_hash)), 0) < 16 then
        raise exception 'device identifier required' using errcode = '22023';
    end if;

    insert into public.user_profiles (user_id, display_name, account_status)
    values (actor_id, split_part(actor_email, '@', 1), 'active')
    on conflict (user_id) do nothing;

    insert into public.resident_access (
        user_id, resident_id, access_role, status, capabilities,
        granted_by, granted_at, accepted_at, expires_at
    ) values (
        actor_id, invitation.resident_id, invitation.access_role, 'active',
        invitation.capabilities, invitation.invited_by, now(), now(), null
    )
    on conflict (user_id, resident_id, access_role) do update set
        status = 'active', capabilities = excluded.capabilities,
        granted_by = excluded.granted_by, granted_at = excluded.granted_at,
        accepted_at = excluded.accepted_at, expires_at = null,
        suspended_at = null, suspension_reason = null,
        revoked_at = null, revocation_reason = null
    returning id into grant_id;

    if invitation.access_role = 'resident_device' then
        if exists (
            select 1 from public.registered_devices registered
            where registered.device_identifier_hash = trim(target_device_identifier_hash)
              and registered.auth_user_id <> actor_id
        ) then
            raise exception 'device is already registered' using errcode = '23505';
        end if;
        insert into public.registered_devices (
            auth_user_id, resident_id, device_identifier_hash, status
        ) values (
            actor_id, invitation.resident_id, trim(target_device_identifier_hash), 'active'
        )
        on conflict (device_identifier_hash) do update set
            resident_id = excluded.resident_id, status = 'active', revoked_at = null;
    end if;

    update public.access_invitations
    set accepted_at = now(), accepted_by = actor_id
    where id = invitation.id;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        invitation.resident_id,
        actor_id,
        coalesce((select display_name from public.user_profiles where user_id = actor_id), 'Invited account'),
        'Accepted access invitation',
        'Accepted ' || invitation.access_role || ' access',
        jsonb_build_object('grant_id', grant_id, 'relationship', invitation.access_role)
    );
    return grant_id;
end;
$$;

revoke all on function public.accept_access_invitation(text, text) from public;
grant execute on function public.accept_access_invitation(text, text) to authenticated;
