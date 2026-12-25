begin;

set local role postgres;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(82);

create temporary table invitation_test_token (token text not null);
grant select, insert on invitation_test_token to authenticated;

select results_eq(
    $$select count(*) from storage.buckets where id = 'event-photos' and not public and file_size_limit = 5242880$$,
    array[1::bigint],
    'event photo bucket is private and limited to 5 MB'
);

insert into auth.users (id, email) values
    ('a0000000-0000-0000-0000-000000000001', 'device-one@test.invalid'),
    ('a0000000-0000-0000-0000-000000000002', 'caregiver-one@test.invalid'),
    ('a0000000-0000-0000-0000-000000000003', 'unrelated@test.invalid'),
    ('a0000000-0000-0000-0000-000000000004', 'revoked@test.invalid'),
    ('a0000000-0000-0000-0000-000000000005', 'expired@test.invalid'),
    ('a0000000-0000-0000-0000-000000000006', 'family@test.invalid'),
    ('a0000000-0000-0000-0000-000000000007', 'admin@test.invalid'),
    ('a0000000-0000-0000-0000-000000000008', 'invited@test.invalid');

insert into public.user_profiles (user_id, display_name) values
    ('a0000000-0000-0000-0000-000000000001', 'Resident device'),
    ('a0000000-0000-0000-0000-000000000002', 'Caregiver'),
    ('a0000000-0000-0000-0000-000000000003', 'Unrelated'),
    ('a0000000-0000-0000-0000-000000000004', 'Revoked caregiver'),
    ('a0000000-0000-0000-0000-000000000005', 'Expired caregiver'),
    ('a0000000-0000-0000-0000-000000000006', 'Family member'),
    ('a0000000-0000-0000-0000-000000000007', 'Administrator'),
    ('a0000000-0000-0000-0000-000000000008', 'Invited family')
on conflict (user_id) do update set display_name = excluded.display_name;

insert into public.residents (id, display_name, timezone_identifier) values
    ('b0000000-0000-0000-0000-000000000001', 'Resident One', 'America/New_York'),
    ('b0000000-0000-0000-0000-000000000002', 'Resident Two', 'America/Chicago');

insert into public.resident_access (
    user_id, resident_id, access_role, status, accepted_at, capabilities
) values
    ('a0000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'resident_device', 'active', now(), array['view_timeline']),
    ('a0000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000001', 'caregiver', 'active', now(), array['view_timeline', 'prepare_drafts', 'confirm_information', 'manage_help_requests']),
    ('a0000000-0000-0000-0000-000000000006', 'b0000000-0000-0000-0000-000000000001', 'family', 'active', now(), array['view_timeline']),
    ('a0000000-0000-0000-0000-000000000007', 'b0000000-0000-0000-0000-000000000001', 'admin', 'active', now(), array['view_timeline', 'prepare_drafts', 'confirm_information', 'manage_help_requests', 'administer_access']);

insert into public.resident_access (
    user_id, resident_id, access_role, status, revoked_at
) values (
    'a0000000-0000-0000-0000-000000000004',
    'b0000000-0000-0000-0000-000000000001',
    'caregiver',
    'revoked',
    now()
);

insert into public.resident_access (
    user_id, resident_id, access_role, status, granted_at, accepted_at, expires_at,
    capabilities
) values (
    'a0000000-0000-0000-0000-000000000005',
    'b0000000-0000-0000-0000-000000000001',
    'caregiver',
    'active',
    now() - interval '2 days',
    now() - interval '2 days',
    now() - interval '1 day',
    array['view_timeline']
);

insert into public.registered_devices (
    auth_user_id, resident_id, device_identifier_hash
) values (
    'a0000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'test-device-one'
);

insert into public.events (
    id, resident_id, event_type, starts_at, ends_at, timezone_identifier,
    resident_summary, state, valid_until, resident_visible, completed, completed_at, revision
) values
(
    'c0000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'meal', now() - interval '2 hours', now() - interval '1 hour',
    'America/New_York', 'Confirmed breakfast', 'confirmed', now() + interval '1 day', true, true, now() - interval '1 hour', 1
),
(
    'c0000000-0000-0000-0000-000000000002',
    'b0000000-0000-0000-0000-000000000001',
    'visit', now() + interval '2 hours', now() + interval '3 hours',
    'America/New_York', 'Draft visit', 'draft', now() + interval '1 day', true, false, null, 1
),
(
    'c0000000-0000-0000-0000-000000000003',
    'b0000000-0000-0000-0000-000000000002',
    'meal', now(), now() + interval '1 hour',
    'America/Chicago', 'Other resident meal', 'confirmed', now() + interval '1 day', true, false, null, 1
),
(
    'c0000000-0000-0000-0000-000000000004',
    'b0000000-0000-0000-0000-000000000001',
    'activity', now() + interval '4 hours', now() + interval '5 hours',
    'America/New_York', 'Activity awaiting confirmation', 'draft', now() + interval '1 day', true, false, null, 1
);

insert into public.confirmations (
    event_id, resident_id, event_revision, source_type, source_display_name
) values
(
    'c0000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    1, 'caregiver', 'Test caregiver'
),
(
    'c0000000-0000-0000-0000-000000000003',
    'b0000000-0000-0000-0000-000000000002',
    1, 'caregiver', 'Other caregiver'
);

insert into public.answer_decisions (
    id, resident_id, question, normalized_intent, outcome,
    resident_text, internal_reason, data_as_of
) values (
    'd0000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'Did I eat?', 'completed_meal', 'confirmed',
    'Confirmed breakfast', 'exactMatch', now()
);

insert into public.decision_checks (
    decision_id, sequence, verification_type, result, staff_detail
) values (
    'd0000000-0000-0000-0000-000000000001',
    1, 'confirmation', 'passed', 'Test-only staff detail'
);

insert into public.help_requests (
    id, idempotency_key, resident_id, question_summary
) values (
    'e0000000-0000-0000-0000-000000000001',
    'e1000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'Please help'
);

insert into public.help_recipients (
    id, help_request_id, person_id, display_name, role, authorized, assignment_status
) values
(
    'e2000000-0000-0000-0000-000000000001',
    'e0000000-0000-0000-0000-000000000001',
    'a0000000-0000-0000-0000-000000000002',
    'Caregiver', 'caregiver', true, 'assigned'
),
(
    'e2000000-0000-0000-0000-000000000002',
    'e0000000-0000-0000-0000-000000000001',
    'a0000000-0000-0000-0000-000000000006',
    'Family member', 'family', false, 'candidate'
);

insert into public.notification_attempts (
    id, help_request_id, help_recipient_id, provider, status, attempt_number
) values (
    'e3000000-0000-0000-0000-000000000001',
    'e0000000-0000-0000-0000-000000000001',
    'e2000000-0000-0000-0000-000000000001',
    'test', 'pending', 1
);

insert into public.consent_records (
    id, resident_id, consent_type, status, scope, recorded_by
) values (
    'f0000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'photo', 'granted', 'test-photo',
    'a0000000-0000-0000-0000-000000000007'
);

insert into public.media_authorizations (
    id, resident_id, consent_record_id, storage_object_path, purpose, resident_visible
) values (
    'f1000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'f0000000-0000-0000-0000-000000000001',
    'test/resident-one/photo.jpg', 'test-photo', true
);

insert into public.audit_entries (
    id, resident_id, actor_id, actor_display_name, action, summary
) values (
    'f3000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-000000000001',
    'a0000000-0000-0000-0000-000000000002',
    'Caregiver', 'test', 'Test audit entry'
);

set local role authenticated;
set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';

select results_eq(
    $$select count(*) from public.user_profiles$$,
    array[1::bigint],
    'resident device reads only its own profile'
);
select results_eq(
    $$select count(*) from public.resident_access$$,
    array[1::bigint],
    'resident device reads only its own access grant'
);
select results_eq(
    $$select count(*) from public.registered_devices$$,
    array[1::bigint],
    'resident device reads only its own registration'
);

select results_eq(
    $$select count(*) from public.residents$$,
    array[1::bigint],
    'resident device reads only its resident'
);
select results_eq(
    $$select count(*) from public.events$$,
    array[0::bigint],
    'resident device cannot read raw events'
);
select results_eq(
    $$select count(*) from public.resident_visible_events$$,
    array[1::bigint],
    'resident device reads only confirmed resident-safe events'
);
select results_eq(
    $$select count(*) from public.confirmations$$,
    array[1::bigint],
    'resident device reads only its safe current confirmation'
);
select results_eq(
    $$select count(*) from public.answer_decisions$$,
    array[0::bigint],
    'resident device cannot read staff decision records'
);
select results_eq(
    $$select count(*) from public.help_requests$$,
    array[1::bigint],
    'resident device reads its help request status'
);
select results_eq(
    $$select count(*) from public.event_revisions$$,
    array[0::bigint],
    'resident device cannot read event history'
);
select results_eq(
    $$select count(*) from public.help_recipients$$,
    array[1::bigint],
    'resident device reads only authorized help recipients'
);
select results_eq(
    $$select count(*) from public.notification_attempts$$,
    array[0::bigint],
    'resident device cannot read notification attempts'
);
select results_eq(
    $$select count(*) from public.consent_records$$,
    array[0::bigint],
    'resident device cannot read consent records'
);
select results_eq(
    $$select count(*) from public.media_authorizations$$,
    array[0::bigint],
    'resident device cannot read media authorizations'
);
select results_eq(
    $$select count(*) from public.audit_entries$$,
    array[0::bigint],
    'resident device cannot read audit entries'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';

select results_eq(
    $$select count(*) from public.user_profiles$$,
    array[1::bigint],
    'caregiver reads only their own profile'
);
select results_eq(
    $$select count(*) from public.resident_access$$,
    array[1::bigint],
    'caregiver reads only their own access grant'
);
select results_eq(
    $$select count(*) from public.registered_devices$$,
    array[0::bigint],
    'caregiver cannot read resident-device registrations'
);

select results_eq(
    $$select count(*) from public.residents$$,
    array[1::bigint],
    'caregiver reads only assigned resident'
);
select results_eq(
    $$select count(*) from public.events$$,
    array[3::bigint],
    'caregiver reads assigned resident drafts and confirmed events'
);
select results_eq(
    $$select count(*) from public.answer_decisions$$,
    array[1::bigint],
    'caregiver reads assigned resident decision records'
);
select results_eq(
    $$select count(*) from public.decision_checks$$,
    array[1::bigint],
    'caregiver reads assigned resident decision checks'
);
select results_eq(
    $$select count(*) from public.event_revisions$$,
    array[3::bigint],
    'caregiver reads assigned resident event history'
);
select results_eq(
    $$select count(*) from public.confirmations$$,
    array[1::bigint],
    'caregiver reads assigned resident confirmations'
);
select results_eq(
    $$select count(*) from public.help_requests$$,
    array[1::bigint],
    'caregiver reads assigned resident help requests'
);
select results_eq(
    $$select count(*) from public.help_recipients$$,
    array[2::bigint],
    'caregiver reads assigned resident help recipients'
);
select results_eq(
    $$select count(*) from public.notification_attempts$$,
    array[1::bigint],
    'caregiver reads assigned resident notification attempts'
);
select results_eq(
    $$select count(*) from public.consent_records$$,
    array[1::bigint],
    'caregiver reads assigned resident consent records'
);
select results_eq(
    $$select count(*) from public.media_authorizations$$,
    array[1::bigint],
    'caregiver reads assigned resident media authorizations'
);
select results_eq(
    $$select count(*) from public.audit_entries$$,
    array[1::bigint],
    'caregiver reads assigned resident audit entries'
);
select ok(
    private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001',
        'prepare_drafts'
    ),
    'caregiver receives explicitly granted draft capability'
);
select ok(
    not private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001',
        'administer_access'
    ),
    'caregiver does not inherit administrator capability from role'
);
select results_eq(
    $$insert into public.events (
        resident_id, event_type, starts_at, ends_at, timezone_identifier,
        resident_summary, state, valid_until, created_by
      ) values (
        'b0000000-0000-0000-0000-000000000001', 'activity', now(), now() + interval '1 hour',
        'America/New_York', 'New draft activity', 'draft', now() + interval '1 day',
        'a0000000-0000-0000-0000-000000000002'
      ) returning state$$,
    array['draft'::text],
    'caregiver creates a draft for assigned resident'
);
select is_empty(
    $$update public.events
      set resident_summary = 'Unauthorized change',
          revision = revision + 1,
          updated_by = 'a0000000-0000-0000-0000-000000000002'
      where resident_id = 'b0000000-0000-0000-0000-000000000002'
      returning 1$$,
    'caregiver cannot update another resident event'
);
select results_eq(
    $$update public.events
      set resident_summary = 'Corrected breakfast',
          revision = revision + 1,
          updated_by = 'a0000000-0000-0000-0000-000000000002'
      where id = 'c0000000-0000-0000-0000-000000000001'
        and revision = 1
      returning revision$$,
    array[2],
    'caregiver updates with optimistic revision check'
);
select throws_ok(
    $$update public.events
      set resident_summary = 'Stale overwrite',
          revision = 2,
          updated_by = 'a0000000-0000-0000-0000-000000000002'
      where id = 'c0000000-0000-0000-0000-000000000001'$$,
    '40001',
    null,
    'stale event revision is rejected'
);
select throws_ok(
    $$insert into public.answer_decisions (
        resident_id, question, normalized_intent, outcome,
        resident_text, internal_reason, data_as_of
      ) values (
        'b0000000-0000-0000-0000-000000000001', 'Forged?', 'forged',
        'needsHuman', 'Forged', 'forged', now()
      )$$,
    '42501',
    null,
    'caregiver cannot forge a server decision'
);
select throws_ok(
    $$insert into public.audit_entries (
        resident_id, actor_display_name, action, summary
      ) values (
        'b0000000-0000-0000-0000-000000000001', 'Forged', 'forged', 'Forged audit'
      )$$,
    '42501',
    null,
    'caregiver cannot forge an audit entry'
);
select results_eq(
    $$select public.confirm_event_draft(
        'c0000000-0000-0000-0000-000000000002',
        1
      )$$,
    array[2],
    'caregiver atomically confirms the exact draft revision'
);
select results_eq(
    $$insert into public.events (
        id, resident_id, event_type, starts_at, ends_at, timezone_identifier,
        resident_summary, state, valid_until, created_by
      ) values (
        'c0000000-0000-0000-0000-000000000005',
        'b0000000-0000-0000-0000-000000000001',
        'call', now() - interval '2 hours', now() - interval '1 hour',
        'America/New_York', 'Expired draft call', 'draft', now() - interval '1 minute',
        'a0000000-0000-0000-0000-000000000002'
      ) returning state$$,
    array['draft'::text],
    'caregiver creates an expired draft for confirmation safety test'
);
select throws_ok(
    $$select public.confirm_event_draft(
        'c0000000-0000-0000-0000-000000000005',
        1
      )$$,
    '22023',
    'event is stale',
    'expired draft cannot be confirmed'
);
select results_eq(
    $$select public.complete_event(
        'c0000000-0000-0000-0000-000000000002',
        2
      )$$,
    array[3],
    'caregiver atomically completes and re-confirms an event'
);
select results_eq(
    $$insert into public.confirmations (
        event_id, resident_id, event_revision, source_type,
        source_display_name, confirmed_by
      ) values (
        'c0000000-0000-0000-0000-000000000004',
        'b0000000-0000-0000-0000-000000000001',
        1, 'caregiver', 'Caregiver',
        'a0000000-0000-0000-0000-000000000002'
      ) returning confirmed_by$$,
    array['a0000000-0000-0000-0000-000000000002'::uuid],
    'caregiver confirms an assigned resident event'
);
select results_eq(
    $$update public.confirmations
      set revoked_at = now(),
          revoked_by = 'a0000000-0000-0000-0000-000000000002',
          revocation_reason = 'Test correction'
      where event_id = 'c0000000-0000-0000-0000-000000000004'
      returning revoked_by$$,
    array['a0000000-0000-0000-0000-000000000002'::uuid],
    'caregiver revokes an assigned resident confirmation'
);
select throws_ok(
    $$insert into public.consent_records (
        resident_id, consent_type, status, scope, recorded_by
      ) values (
        'b0000000-0000-0000-0000-000000000001',
        'notification', 'granted', 'forged',
        'a0000000-0000-0000-0000-000000000002'
      )$$,
    '42501',
    null,
    'caregiver cannot create consent records without admin access'
);
select throws_ok(
    $$insert into public.media_authorizations (
        resident_id, consent_record_id, storage_object_path, purpose
      ) values (
        'b0000000-0000-0000-0000-000000000001',
        'f0000000-0000-0000-0000-000000000001',
        'test/forged.jpg', 'forged'
      )$$,
    '42501',
    null,
    'caregiver cannot create media authorization without admin access'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000003';
select results_eq(
    $$select count(*) from public.residents$$,
    array[0::bigint],
    'unrelated authenticated user reads no residents'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000004';
select results_eq(
    $$select count(*) from public.events$$,
    array[0::bigint],
    'revoked caregiver reads no events'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000005';
select results_eq(
    $$select count(*) from public.events$$,
    array[0::bigint],
    'expired caregiver reads no events'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000006';
select results_eq(
    $$select count(*) from public.residents$$,
    array[1::bigint],
    'family member may read assigned resident identity'
);
select results_eq(
    $$select count(*) from public.events$$,
    array[2::bigint],
    'family timeline capability reads only current confirmed resident-visible events'
);
select results_eq(
    $$select count(*) from public.event_revisions$$,
    array[0::bigint],
    'family timeline capability cannot read raw event revision history'
);
select results_eq(
    $$select count(*) from public.answer_decisions$$,
    array[0::bigint],
    'family timeline grant cannot read staff decision history'
);
select ok(
    not private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001',
        'manage_help_requests'
    ),
    'family timeline grant does not include help-request management'
);
select throws_ok(
    $$insert into public.events (
        resident_id, event_type, starts_at, ends_at, timezone_identifier,
        resident_summary, state, valid_until, created_by
      ) values (
        'b0000000-0000-0000-0000-000000000001',
        'activity', now(), now() + interval '1 hour',
        'America/New_York', 'Unauthorized family event', 'draft',
        now() + interval '1 day',
        'a0000000-0000-0000-0000-000000000006'
      )$$,
    '42501',
    null,
    'family role cannot create event drafts'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000007';
select results_eq(
    $$insert into public.consent_records (
        id, resident_id, consent_type, status, scope, recorded_by
      ) values (
        'f0000000-0000-0000-0000-000000000002',
        'b0000000-0000-0000-0000-000000000001',
        'notification', 'granted', 'care-team',
        'a0000000-0000-0000-0000-000000000007'
      ) returning status$$,
    array['granted'::text],
    'admin creates consent for an assigned resident'
);
select results_eq(
    $$update public.consent_records
      set scope = 'updated-care-team'
      where id = 'f0000000-0000-0000-0000-000000000002'
      returning scope$$,
    array['updated-care-team'::text],
    'admin updates consent for an assigned resident'
);
select results_eq(
    $$insert into public.media_authorizations (
        id, resident_id, event_id, consent_record_id, storage_object_path, purpose
      ) values (
        'f1000000-0000-0000-0000-000000000002',
        'b0000000-0000-0000-0000-000000000001',
        'c0000000-0000-0000-0000-000000000001',
        'f0000000-0000-0000-0000-000000000002',
        'test/admin-photo.jpg', 'care-team'
      ) returning purpose$$,
    array['care-team'::text],
    'admin creates media authorization for an assigned resident'
);
select results_eq(
    $$update public.media_authorizations
      set purpose = 'updated-care-team'
      where id = 'f1000000-0000-0000-0000-000000000002'
      returning purpose$$,
    array['updated-care-team'::text],
    'admin updates media authorization for an assigned resident'
);

select results_eq(
    $$insert into invitation_test_token (token)
      select public.create_access_invitation(
        'b0000000-0000-0000-0000-000000000001',
        'invited@test.invalid',
        'family',
        array['view_timeline'],
        24
      )
      returning length(token)$$,
    array[48],
    'access administrator creates a time-limited family invitation'
);
select throws_ok(
    $$select public.create_access_invitation(
        'b0000000-0000-0000-0000-000000000001',
        'invalid@test.invalid',
        'family',
        array['manage_help_requests'],
        24
      )$$,
    '22023',
    'capabilities are invalid for this relationship',
    'family invitations cannot receive caregiver capabilities'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';
select throws_ok(
    $$select public.create_access_invitation(
        'b0000000-0000-0000-0000-000000000001',
        'other@test.invalid',
        'family',
        array['view_timeline'],
        24
      )$$,
    '42501',
    'access administration is not available',
    'caregiver without access-administration capability cannot invite'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000008';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000008","email":"wrong@test.invalid"}';
select throws_ok(
    $$select public.accept_access_invitation(
        (select token from invitation_test_token limit 1), null
      )$$,
    '42501',
    'invitation belongs to another account',
    'an invitation cannot be accepted by a different email address'
);

set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000008","email":"invited@test.invalid"}';
select ok(
    (select public.accept_access_invitation(
        (select token from invitation_test_token limit 1), null
     )) is not null,
    'invited account accepts the resident-scoped invitation'
);
select results_eq(
    $$select count(*) from public.resident_access
      where resident_id = 'b0000000-0000-0000-0000-000000000001'
        and status = 'active'$$,
    array[1::bigint],
    'invited account sees only its accepted active grant'
);
select ok(
    private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001', 'view_timeline'
    ),
    'accepted family invitation activates its explicit timeline capability'
);
select throws_ok(
    $$select public.update_resident_access(
        (select id from public.resident_access limit 1), 'revoke'
      )$$,
    '42501',
    'access grant is not available',
    'family account cannot administer its own grant'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000007';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000007","email":"admin@test.invalid"}';
select lives_ok(
    $$select public.update_resident_access(
        (select id from public.resident_access
         where user_id = 'a0000000-0000-0000-0000-000000000008'),
        'suspend'
      )$$,
    'access administrator suspends an assigned resident grant'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000008';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000008","email":"invited@test.invalid"}';
select ok(
    not private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001', 'view_timeline'
    ),
    'suspended grant immediately loses its capability'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000007';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000007","email":"admin@test.invalid"}';
select lives_ok(
    $$select public.update_resident_access(
        (select id from public.resident_access
         where user_id = 'a0000000-0000-0000-0000-000000000008'),
        'resume'
      )$$,
    'access administrator resumes a suspended grant'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000008';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000008","email":"invited@test.invalid"}';
select ok(
    private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001', 'view_timeline'
    ),
    'resumed grant restores only its original capability'
);
select lives_ok(
    $$select public.deactivate_my_account()$$,
    'account may deactivate itself through the protected function'
);
select ok(
    not private.has_resident_capability(
        'b0000000-0000-0000-0000-000000000001', 'view_timeline'
    ),
    'account deactivation immediately removes resident capability'
);

select ok(
    not has_function_privilege(
        'authenticated',
        'public.bootstrap_first_resident_administrator(uuid,uuid,text)',
        'EXECUTE'
    ),
    'authenticated clients cannot execute the first-administrator bootstrap'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000007';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000007","email":"admin@test.invalid"}';
select lives_ok(
    $$select public.set_image_question_consent(
        'b0000000-0000-0000-0000-000000000001', true
      )$$,
    'administrator may grant the separate image-question consent'
);
select ok(
    public.get_image_question_consent_status(
        'b0000000-0000-0000-0000-000000000001'
    ),
    'granted image-question consent is reported as active'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000002","email":"caregiver-one@test.invalid"}';
select throws_ok(
    $$select public.set_image_question_consent(
        'b0000000-0000-0000-0000-000000000001', false
      )$$,
    'Image-question consent administration is not authorized.',
    'ordinary caregivers cannot change image-question consent'
);
select ok(
    public.image_questions_are_authorized(
        'b0000000-0000-0000-0000-000000000001'
    ),
    'authorized resident access can read the boolean image-question decision'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000003';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000003","email":"unrelated@test.invalid"}';
select throws_ok(
    $$select public.image_questions_are_authorized(
        'b0000000-0000-0000-0000-000000000001'
      )$$,
    '42501',
    'Image-question authorization is not available.',
    'unrelated accounts cannot read image-question authorization'
);

set local request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000007';
set local request.jwt.claims = '{"sub":"a0000000-0000-0000-0000-000000000007","email":"admin@test.invalid"}';
select lives_ok(
    $$select public.set_image_question_consent(
        'b0000000-0000-0000-0000-000000000001', false
      )$$,
    'administrator may revoke image-question consent'
);
select ok(
    not public.image_questions_are_authorized(
        'b0000000-0000-0000-0000-000000000001'
    ),
    'revocation immediately disables resident image questions'
);

select * from finish();
rollback;
