-- Caregiver clients subscribe to resident-filtered Postgres Changes and use
-- them only as invalidation signals. Table RLS remains the authorization gate.
do $$
declare table_name text;
begin
    foreach table_name in array array[
        'events',
        'confirmations',
        'answer_decisions',
        'help_requests',
        'audit_entries',
        'resident_access',
        'access_invitations'
    ] loop
        begin
            execute format('alter publication supabase_realtime add table public.%I', table_name);
        exception when duplicate_object then
            null;
        end;
        execute format('alter table public.%I replica identity full', table_name);
    end loop;
end $$;
