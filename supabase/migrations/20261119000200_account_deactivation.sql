-- Account deactivation is explicit, auditable, and immediately removes every
-- resident-scoped grant and resident-device registration for the caller.

create or replace function public.deactivate_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    actor_id uuid := (select auth.uid());
    actor_name text;
    access_record record;
begin
    if actor_id is null then
        raise exception 'authentication required' using errcode = '42501';
    end if;

    select display_name into actor_name
    from public.user_profiles where user_id = actor_id;

    for access_record in
        select id, resident_id, access_role
        from public.resident_access
        where user_id = actor_id and status = 'active'
    loop
        insert into public.audit_entries (
            resident_id, actor_id, actor_display_name, action, summary, metadata
        ) values (
            access_record.resident_id,
            actor_id,
            coalesce(actor_name, 'Deactivated account'),
            'Deactivated account access',
            'Account deactivated its ' || access_record.access_role || ' access',
            jsonb_build_object('grant_id', access_record.id)
        );
    end loop;

    update public.resident_access
    set status = 'revoked', revoked_at = now(),
        revocation_reason = 'Account deactivated',
        suspended_at = null, suspension_reason = null
    where user_id = actor_id and status = 'active';

    update public.registered_devices
    set status = 'revoked', revoked_at = now()
    where auth_user_id = actor_id and status = 'active';

    update public.user_profiles
    set account_status = 'revoked', updated_at = now()
    where user_id = actor_id;
end;
$$;

revoke execute on function public.deactivate_my_account() from public, anon;
grant execute on function public.deactivate_my_account() to authenticated;
