-- Milestone 4.5: self-registration remains access-free until an authorized,
-- resident-scoped invitation is accepted.

create table public.access_invitations (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references public.residents(id) on delete cascade,
    invited_email text not null check (length(trim(invited_email)) > 3),
    access_role text not null
        check (access_role in ('resident_device', 'caregiver', 'family', 'admin')),
    capabilities text[] not null default '{}'::text[]
        check (
            capabilities <@ array[
                'view_timeline', 'prepare_drafts', 'confirm_information',
                'manage_help_requests', 'administer_access'
            ]::text[]
        ),
    token_hash bytea not null unique,
    invited_by uuid not null references auth.users(id),
    created_at timestamptz not null default now(),
    expires_at timestamptz not null,
    accepted_at timestamptz,
    accepted_by uuid references auth.users(id),
    revoked_at timestamptz,
    revoked_by uuid references auth.users(id),
    check (expires_at > created_at),
    check ((accepted_at is null) = (accepted_by is null)),
    check (accepted_at is null or revoked_at is null)
);

create index access_invitations_resident_status_idx
    on public.access_invitations (resident_id, expires_at)
    where accepted_at is null and revoked_at is null;

alter table public.access_invitations enable row level security;
revoke all on public.access_invitations from anon, authenticated;
grant select on public.access_invitations to authenticated;
grant all on public.access_invitations to service_role;

create policy "access administrators read invitations"
on public.access_invitations for select to authenticated
using (private.has_resident_capability(resident_id, 'administer_access'));

drop policy if exists "access administrators read resident grants" on public.resident_access;
create policy "access administrators read resident grants"
on public.resident_access for select to authenticated
using (private.has_resident_capability(resident_id, 'administer_access'));

drop policy if exists "access administrators read related profiles" on public.user_profiles;
create policy "access administrators read related profiles"
on public.user_profiles for select to authenticated
using (
    user_id = (select auth.uid())
    or exists (
        select 1
        from public.resident_access managed
        where managed.user_id = user_profiles.user_id
          and private.has_resident_capability(managed.resident_id, 'administer_access')
    )
);

create or replace function private.invitation_capabilities_are_valid(
    invitation_role text,
    invitation_capabilities text[]
)
returns boolean
language sql
immutable
set search_path = ''
as $$
    select case invitation_role
        when 'resident_device' then invitation_capabilities <@ array['view_timeline']::text[]
        when 'family' then invitation_capabilities <@ array['view_timeline']::text[]
        when 'caregiver' then invitation_capabilities <@ array[
            'view_timeline', 'prepare_drafts', 'confirm_information', 'manage_help_requests'
        ]::text[]
        when 'admin' then invitation_capabilities <@ array[
            'view_timeline', 'prepare_drafts', 'confirm_information',
            'manage_help_requests', 'administer_access'
        ]::text[]
        else false
    end;
$$;

create or replace function public.create_access_invitation(
    target_resident_id uuid,
    target_email text,
    target_role text,
    target_capabilities text[],
    lifetime_hours integer default 72
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_id uuid := (select auth.uid());
    normalized_email text := lower(trim(target_email));
    invitation_token text := encode(extensions.gen_random_bytes(24), 'hex');
begin
    if actor_id is null
       or not private.has_resident_capability(target_resident_id, 'administer_access') then
        raise exception 'access administration is not available' using errcode = '42501';
    end if;
    if normalized_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
        raise exception 'valid email required' using errcode = '22023';
    end if;
    if lifetime_hours < 1 or lifetime_hours > 168 then
        raise exception 'invitation lifetime is invalid' using errcode = '22023';
    end if;
    if not private.invitation_capabilities_are_valid(target_role, target_capabilities) then
        raise exception 'capabilities are invalid for this relationship' using errcode = '22023';
    end if;

    update public.access_invitations
    set revoked_at = now(), revoked_by = actor_id
    where resident_id = target_resident_id
      and invited_email = normalized_email
      and access_role = target_role
      and accepted_at is null
      and revoked_at is null;

    insert into public.access_invitations (
        resident_id, invited_email, access_role, capabilities,
        token_hash, invited_by, expires_at
    ) values (
        target_resident_id, normalized_email, target_role, target_capabilities,
        extensions.digest(invitation_token, 'sha256'), actor_id,
        now() + make_interval(hours => lifetime_hours)
    );

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_resident_id,
        actor_id,
        coalesce((select display_name from public.user_profiles where user_id = actor_id), 'Access administrator'),
        'Created access invitation',
        'Invitation created for ' || normalized_email,
        jsonb_build_object('relationship', target_role, 'capabilities', target_capabilities)
    );
    return invitation_token;
end;
$$;

create or replace function public.accept_access_invitation(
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
    if actor_id is null then
        raise exception 'authentication required' using errcode = '42501';
    end if;
    if length(invitation_token) < 32 then
        raise exception 'invitation is invalid' using errcode = '22023';
    end if;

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
            select 1 from public.registered_devices
            where registered_devices.device_identifier_hash = trim(target_device_identifier_hash)
              and auth_user_id <> actor_id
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

create or replace function public.update_resident_access(
    target_grant_id uuid,
    target_action text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_id uuid := (select auth.uid());
    target_grant public.resident_access%rowtype;
begin
    select * into target_grant
    from public.resident_access
    where id = target_grant_id
    for update;
    if not found or actor_id is null
       or not private.has_resident_capability(target_grant.resident_id, 'administer_access') then
        raise exception 'access grant is not available' using errcode = '42501';
    end if;
    if target_grant.user_id = actor_id and target_grant.access_role = 'admin'
       and target_action in ('suspend', 'revoke') then
        raise exception 'administrators cannot remove their own access' using errcode = '22023';
    end if;

    if target_action = 'suspend' then
        update public.resident_access
        set suspended_at = now(), suspension_reason = 'Suspended by access administrator'
        where id = target_grant_id;
    elsif target_action = 'resume' then
        update public.resident_access
        set suspended_at = null, suspension_reason = null
        where id = target_grant_id and status = 'active';
    elsif target_action = 'revoke' then
        update public.resident_access
        set status = 'revoked', revoked_at = now(),
            revocation_reason = 'Revoked by access administrator',
            suspended_at = null, suspension_reason = null
        where id = target_grant_id;
        update public.registered_devices
        set status = 'revoked', revoked_at = now()
        where auth_user_id = target_grant.user_id
          and resident_id = target_grant.resident_id
          and status = 'active';
    else
        raise exception 'unsupported access action' using errcode = '22023';
    end if;

    insert into public.audit_entries (
        resident_id, actor_id, actor_display_name, action, summary, metadata
    ) values (
        target_grant.resident_id,
        actor_id,
        coalesce((select display_name from public.user_profiles where user_id = actor_id), 'Access administrator'),
        'Updated resident access',
        initcap(target_action) || ' ' || target_grant.access_role || ' access',
        jsonb_build_object('grant_id', target_grant.id, 'action', target_action)
    );
end;
$$;

create or replace function public.revoke_access_invitation(target_invitation_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_id uuid := (select auth.uid());
    target_invitation public.access_invitations%rowtype;
begin
    select * into target_invitation
    from public.access_invitations where id = target_invitation_id for update;
    if not found or actor_id is null
       or not private.has_resident_capability(target_invitation.resident_id, 'administer_access') then
        raise exception 'invitation is not available' using errcode = '42501';
    end if;
    if target_invitation.accepted_at is not null then
        raise exception 'accepted invitation cannot be revoked' using errcode = '22023';
    end if;
    update public.access_invitations
    set revoked_at = now(), revoked_by = actor_id
    where id = target_invitation_id and revoked_at is null;
end;
$$;

revoke execute on function public.create_access_invitation(uuid, text, text, text[], integer) from public, anon;
revoke execute on function public.accept_access_invitation(text, text) from public, anon;
revoke execute on function public.update_resident_access(uuid, text) from public, anon;
revoke execute on function public.revoke_access_invitation(uuid) from public, anon;
grant execute on function public.create_access_invitation(uuid, text, text, text[], integer) to authenticated;
grant execute on function public.accept_access_invitation(text, text) to authenticated;
grant execute on function public.update_resident_access(uuid, text) to authenticated;
grant execute on function public.revoke_access_invitation(uuid) to authenticated;

create or replace function private.create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.user_profiles (user_id, display_name, account_status)
    values (
        new.id,
        coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), split_part(new.email, '@', 1)),
        'active'
    )
    on conflict (user_id) do nothing;
    return new;
end;
$$;

drop trigger if exists auth_user_create_profile on auth.users;
create trigger auth_user_create_profile
after insert on auth.users
for each row execute function private.create_profile_for_new_user();
