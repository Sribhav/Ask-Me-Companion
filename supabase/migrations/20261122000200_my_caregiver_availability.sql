create or replace function public.get_my_caregiver_availability(target_resident_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare available boolean;
begin
    if not private.has_resident_capability(target_resident_id, 'manage_help_requests') then
        raise exception 'Not authorized to manage help requests';
    end if;
    select is_available into available
    from public.caregiver_availability
    where resident_id = target_resident_id and user_id = auth.uid();
    return coalesce(available, true);
end;
$$;

revoke all on function public.get_my_caregiver_availability(uuid) from public;
grant execute on function public.get_my_caregiver_availability(uuid) to authenticated;
