-- LEGACY REFERENCE ONLY. Do not deploy this file.
-- The canonical schema is now the ordered migration at:
-- supabase/migrations/20261029000100_initial_secure_schema.sql
-- That migration adds identity, access grants, RLS policies, event revisions,
-- consent, notification attempts, constraints, and indexes missing here.

create extension if not exists pgcrypto;

create table residents (
    id uuid primary key default gen_random_uuid(),
    display_name text not null,
    timezone_identifier text not null,
    location_summary text not null,
    is_active boolean not null default true
);

create table events (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references residents(id) on delete cascade,
    event_type text not null,
    starts_at timestamptz not null,
    ends_at timestamptz not null,
    timezone_identifier text not null,
    resident_summary text not null,
    resident_detail text,
    location text,
    state text not null check (state in ('draft', 'confirmed', 'revoked')),
    valid_until timestamptz not null,
    resident_visible boolean not null default false,
    completed boolean not null default false,
    revision integer not null default 1,
    revoked_at timestamptz,
    created_at timestamptz not null default now()
);
create index events_resident_time_idx on events (resident_id, starts_at);

create table confirmations (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null references events(id) on delete cascade,
    resident_id uuid not null references residents(id) on delete cascade,
    source_type text not null,
    source_display_name text not null,
    confirmed_at timestamptz not null,
    external_reference text,
    unique (event_id)
);

create table answer_decisions (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid not null references residents(id) on delete cascade,
    question text not null,
    normalized_intent text not null,
    outcome text not null check (outcome in ('confirmed', 'needsHuman')),
    selected_event_id uuid references events(id),
    resident_text text not null,
    internal_reason text not null,
    decided_at timestamptz not null default now(),
    data_as_of timestamptz not null
);

create table decision_checks (
    id uuid primary key default gen_random_uuid(),
    decision_id uuid not null references answer_decisions(id) on delete cascade,
    sequence integer not null,
    verification_type text not null,
    result text not null,
    matched_record_ids uuid[] not null default '{}',
    staff_detail text not null,
    unique (decision_id, sequence)
);

create table help_requests (
    id uuid primary key default gen_random_uuid(),
    idempotency_key uuid not null unique,
    resident_id uuid not null references residents(id) on delete cascade,
    question_summary text not null,
    lifecycle text not null check (lifecycle in ('created', 'sent', 'acknowledged', 'closed', 'failed')),
    created_at timestamptz not null default now(),
    sent_at timestamptz,
    acknowledged_at timestamptz,
    closed_at timestamptz,
    failure_reason text,
    staff_response text,
    updated_at timestamptz not null default now()
);

create table help_recipients (
    id uuid primary key default gen_random_uuid(),
    help_request_id uuid not null references help_requests(id) on delete cascade,
    person_id uuid not null,
    display_name text not null,
    role text not null,
    authorized boolean not null default false,
    notification_status text not null default 'created',
    sent_at timestamptz,
    acknowledged_at timestamptz
);

create table audit_entries (
    id uuid primary key default gen_random_uuid(),
    resident_id uuid references residents(id) on delete cascade,
    occurred_at timestamptz not null default now(),
    actor_id uuid,
    actor_display_name text not null,
    action text not null,
    summary text not null
);

alter table residents enable row level security;
alter table events enable row level security;
alter table confirmations enable row level security;
alter table answer_decisions enable row level security;
alter table decision_checks enable row level security;
alter table help_requests enable row level security;
alter table help_recipients enable row level security;
alter table audit_entries enable row level security;

-- Intentionally no permissive policies are included. Supabase denies access until
-- deployment-specific resident-device, caregiver, and service-role policies exist.
