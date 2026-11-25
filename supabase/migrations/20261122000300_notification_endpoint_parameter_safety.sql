-- Recreate the endpoint RPCs with parameter names that cannot be confused
-- with notification_endpoints column names by PL/pgSQL.
drop function if exists public.register_notification_endpoint(text, text, text);
drop function if exists public.revoke_notification_endpoint(text);

create function public.register_notification_endpoint(
    endpoint_device_token text,
    apns_environment text,
    target_bundle_id text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare endpoint_id uuid; digest text;
begin
    if auth.uid() is null then raise exception 'Authentication required'; end if;
    if length(trim(endpoint_device_token)) < 32 then raise exception 'Invalid device token'; end if;
    if apns_environment not in ('sandbox', 'production') then raise exception 'Invalid APNs environment'; end if;
    if trim(target_bundle_id) = '' then raise exception 'Bundle identifier required'; end if;
    digest := encode(extensions.digest(endpoint_device_token, 'sha256'), 'hex');
    insert into public.notification_endpoints (
        user_id, device_token, token_digest, environment, bundle_id, enabled, last_seen_at, revoked_at
    ) values (
        auth.uid(), endpoint_device_token, digest, apns_environment, target_bundle_id, true, now(), null
    )
    on conflict (user_id, token_digest, environment, bundle_id)
    do update set device_token = excluded.device_token, enabled = true, last_seen_at = now(), revoked_at = null
    returning id into endpoint_id;
    return endpoint_id;
end;
$$;

create function public.revoke_notification_endpoint(endpoint_device_token text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare changed integer;
begin
    update public.notification_endpoints
    set enabled = false, revoked_at = now()
    where user_id = auth.uid()
      and token_digest = encode(extensions.digest(endpoint_device_token, 'sha256'), 'hex')
      and revoked_at is null;
    get diagnostics changed = row_count;
    return changed;
end;
$$;

revoke all on function public.register_notification_endpoint(text, text, text) from public;
revoke all on function public.revoke_notification_endpoint(text) from public;
grant execute on function public.register_notification_endpoint(text, text, text) to authenticated;
grant execute on function public.revoke_notification_endpoint(text) to authenticated;
