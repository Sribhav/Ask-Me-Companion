begin;

set local role postgres;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(8);

insert into auth.users (id, email) values
    ('aa000000-0000-0000-0000-000000000001', 'shift-device@test.invalid'),
    ('aa000000-0000-0000-0000-000000000002', 'shift-caregiver@test.invalid'),
    ('aa000000-0000-0000-0000-000000000003', 'shift-unrelated@test.invalid');

insert into public.user_profiles (user_id, display_name) values
    ('aa000000-0000-0000-0000-000000000001', 'Shift resident device'),
    ('aa000000-0000-0000-0000-000000000002', 'Shift caregiver'),
    ('aa000000-0000-0000-0000-000000000003', 'Unrelated caregiver')
on conflict (user_id) do update set display_name = excluded.display_name;

insert into public.residents (id, display_name, timezone_identifier)
values ('bb000000-0000-0000-0000-000000000001', 'Shift Resident', 'America/New_York');

insert into public.resident_access (
    user_id, resident_id, access_role, status, accepted_at, capabilities
) values
    ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'resident_device', 'active', now(), array['view_timeline']),
    ('aa000000-0000-0000-0000-000000000002', 'bb000000-0000-0000-0000-000000000001', 'caregiver', 'active', now(), array['view_timeline']);

insert into public.registered_devices (
    auth_user_id, resident_id, device_identifier_hash
) values (
    'aa000000-0000-0000-0000-000000000001',
    'bb000000-0000-0000-0000-000000000001',
    'shift-test-device'
);

insert into public.shifts (
    id, resident_id, caregiver_user_id, caregiver_display_name, starts_at, ends_at
) values
    ('cc000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000002', 'Erica', now() - interval '1 hour', now() + interval '1 hour'),
    ('cc000000-0000-0000-0000-000000000002', 'bb000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000002', 'Erica', now() + interval '1 hour', now() + interval '9 hours');

set local role authenticated;
set local request.jwt.claim.sub = 'aa000000-0000-0000-0000-000000000001';
set local request.jwt.claims = '{"sub":"aa000000-0000-0000-0000-000000000001"}';

select results_eq(
    $$select caregiver_display_name from public.shifts order by starts_at$$,
    array['Shift caregiver'::text],
    'resident device sees only the current caregiver with the canonical profile name'
);
select is(
    (select count(*) from public.shifts where starts_at > now()),
    0::bigint,
    'resident device cannot see the next shift'
);
select ok(
    not has_table_privilege('authenticated', 'public.shifts', 'INSERT'),
    'resident device cannot create a shift'
);

set local request.jwt.claim.sub = 'aa000000-0000-0000-0000-000000000002';
set local request.jwt.claims = '{"sub":"aa000000-0000-0000-0000-000000000002"}';

select is((select count(*) from public.shifts), 2::bigint, 'assigned caregiver sees current and future shifts');
select ok(private.is_assigned_caregiver('bb000000-0000-0000-0000-000000000001'), 'caregiver is recognized as assigned');

set local request.jwt.claim.sub = 'aa000000-0000-0000-0000-000000000003';
set local request.jwt.claims = '{"sub":"aa000000-0000-0000-0000-000000000003"}';

select is((select count(*) from public.shifts), 0::bigint, 'unrelated caregiver sees no shifts');
select ok(not private.is_assigned_caregiver('bb000000-0000-0000-0000-000000000001'), 'unrelated caregiver is not assigned');
select ok(has_table_privilege('authenticated', 'public.shifts', 'SELECT'), 'authenticated users have select privilege constrained by RLS');

select * from finish();
rollback;
