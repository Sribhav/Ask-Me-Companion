-- Milestone 5: stamp event ownership from the authenticated identity.
-- Clients never submit actor identifiers; RLS checks the server-stamped value.

create or replace function private.stamp_event_creator()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    new.created_by = coalesce((select auth.uid()), new.created_by);
    new.updated_by = coalesce((select auth.uid()), new.updated_by, new.created_by);
    return new;
end;
$$;

drop trigger if exists events_stamp_creator on public.events;
create trigger events_stamp_creator before insert on public.events
for each row execute function private.stamp_event_creator();
