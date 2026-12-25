-- Add deterministic event categories used by the resident appointment and
-- personal-item question paths. These records remain protected by the existing
-- events RLS policies, confirmation requirements, and resident-visible view.

alter table public.events
    drop constraint if exists events_event_type_check;

alter table public.events
    add constraint events_event_type_check
    check (
        event_type in (
            'meal',
            'activity',
            'visit',
            'call',
            'medication',
            'appointment',
            'personalItem',
            'sleep',
            'dailyCare',
            'currentLocation',
            'staffStatus'
        )
    );
