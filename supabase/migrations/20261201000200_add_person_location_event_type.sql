-- Add timestamped, resident-visible observations about another person's
-- location. Authorization and consent are enforced before an observation is
-- written; resident answers still require a current confirmation.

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
            'personLocation',
            'currentLocation',
            'staffStatus'
        )
    );
