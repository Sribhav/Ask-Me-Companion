begin;

set local role postgres;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(16);

insert into auth.users (id, email) values
    ('96000000-0000-0000-0000-000000000001', 'milestone6-caregiver@test.invalid'),
    ('96000000-0000-0000-0000-000000000002', 'milestone6-unrelated@test.invalid'),
    ('96000000-0000-0000-0000-000000000003', 'milestone6-backup@test.invalid');

insert into public.user_profiles (user_id, display_name) values
    ('96000000-0000-0000-0000-000000000001', 'Milestone Six Caregiver'),
    ('96000000-0000-0000-0000-000000000002', 'Unrelated User'),
    ('96000000-0000-0000-0000-000000000003', 'Backup Caregiver')
on conflict (user_id) do update set display_name = excluded.display_name;

insert into public.residents (id, display_name, timezone_identifier)
values ('96000000-0000-0000-0000-000000000010', 'Milestone Six Resident', 'America/New_York');

insert into public.resident_access (
    user_id, resident_id, access_role, status, accepted_at, capabilities
) values (
    '96000000-0000-0000-0000-000000000001',
    '96000000-0000-0000-0000-000000000010',
    'caregiver', 'active', now(), array['manage_help_requests']
), (
    '96000000-0000-0000-0000-000000000003',
    '96000000-0000-0000-0000-000000000010',
    'caregiver', 'active', now(), array['manage_help_requests']
);

insert into public.help_requests (
    id, idempotency_key, resident_id, question_summary, lifecycle, sent_at
) values (
    '96000000-0000-0000-0000-000000000020',
    '96000000-0000-0000-0000-000000000021',
    '96000000-0000-0000-0000-000000000010',
    'Please check on me', 'sent', now()
);

insert into public.help_recipients (
    help_request_id, person_id, display_name, role, authorized, assignment_status, assigned_at
) values (
    '96000000-0000-0000-0000-000000000020',
    '96000000-0000-0000-0000-000000000001',
    'Milestone Six Caregiver', 'caregiver', true, 'assigned', now()
);

set local role authenticated;
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000001';
set local request.jwt.claims = '{"sub":"96000000-0000-0000-0000-000000000001","email":"milestone6-caregiver@test.invalid"}';

select is(
    public.get_my_caregiver_availability('96000000-0000-0000-0000-000000000010'),
    true,
    'eligible caregivers are available by default'
);
select is(
    public.set_caregiver_availability('96000000-0000-0000-0000-000000000010', false),
    false,
    'caregiver can become unavailable'
);
select is(
    public.set_caregiver_availability('96000000-0000-0000-0000-000000000010', true),
    true,
    'caregiver can become available again'
);
select ok(
    public.register_notification_endpoint(
        repeat('a', 64), 'sandbox', 'com.example.AskMeCompanion'
    ) is not null,
    'caregiver can register an APNs endpoint through the protected RPC'
);
select throws_ok(
    $$select device_token from public.notification_endpoints$$,
    '42501',
    'permission denied for table notification_endpoints',
    'authenticated clients cannot select raw device tokens'
);
select lives_ok(
    $$select public.acknowledge_help_request('96000000-0000-0000-0000-000000000020')$$,
    'authorized caregiver acknowledges a sent request'
);
select results_eq(
    $$select lifecycle from public.help_requests where id = '96000000-0000-0000-0000-000000000020'$$,
    array['acknowledged'::text],
    'acknowledgement changes only the caregiver action state'
);
select lives_ok(
    $$select public.respond_to_help_request('96000000-0000-0000-0000-000000000020', 'I am checking now.')$$,
    'acknowledged request accepts a resident-safe response'
);
select results_eq(
    $$select display_name from public.eligible_help_transfer_targets('96000000-0000-0000-0000-000000000010')$$,
    array['Backup Caregiver'::text],
    'only another eligible caregiver is offered as a transfer target'
);
select lives_ok(
    $$select public.transfer_help_request_to_caregiver(
        '96000000-0000-0000-0000-000000000020',
        '96000000-0000-0000-0000-000000000003',
        'Shift handoff'
    )$$,
    'caregiver transfers the request to a specific eligible caregiver'
);
select results_eq(
    $$select assignment_status from public.help_recipients
      where help_request_id = '96000000-0000-0000-0000-000000000020'
        and person_id = '96000000-0000-0000-0000-000000000001'$$,
    array['transferred'::text],
    'targeted transfer marks the previous assignment transferred'
);
select results_eq(
    $$select assignment_status from public.help_recipients
      where help_request_id = '96000000-0000-0000-0000-000000000020'
        and person_id = '96000000-0000-0000-0000-000000000003'$$,
    array['assigned'::text],
    'targeted transfer creates the new caregiver assignment'
);
select results_eq(
    $$select count(*) from public.audit_entries
      where resident_id = '96000000-0000-0000-0000-000000000010'
        and action = 'Transferred help request'
        and summary = 'Transferred to Backup Caregiver.'$$,
    array[1::bigint],
    'targeted transfer writes a named audit entry'
);
select lives_ok(
    $$select public.transfer_help_request_to_care_team('96000000-0000-0000-0000-000000000020', 'Shift handoff')$$,
    'caregiver transfers the request to the shared queue'
);
select results_eq(
    $$select count(*) from public.help_fallback_queue
      where help_request_id = '96000000-0000-0000-0000-000000000020'
        and status = 'queued'$$,
    array[1::bigint],
    'transfer creates exactly one queued fallback entry'
);
select lives_ok(
    $$select public.close_help_request('96000000-0000-0000-0000-000000000020')$$,
    'transferred request can be closed by an authorized caregiver'
);

select * from finish();
rollback;
