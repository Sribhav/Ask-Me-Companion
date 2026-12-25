-- Expose only the boolean authorization decision needed by the resident app.
-- Raw consent evidence remains limited to access administrators.

create or replace function public.image_questions_are_authorized(target_resident_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public, private, pg_temp
as $$
begin
    if auth.uid() is null
       or not private.has_resident_capability(target_resident_id, 'view_timeline') then
        raise exception 'Image-question authorization is not available.' using errcode = '42501';
    end if;

    return exists (
        select 1
        from public.consent_records
        where resident_id = target_resident_id
          and consent_type = 'imageQuestion'
          and scope = 'image_question_processing'
          and status = 'granted'
          and revoked_at is null
          and (expires_at is null or expires_at > now())
    );
end;
$$;

revoke execute on function public.image_questions_are_authorized(uuid) from public, anon;
grant execute on function public.image_questions_are_authorized(uuid) to authenticated;
