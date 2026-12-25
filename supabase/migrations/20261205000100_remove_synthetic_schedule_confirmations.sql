-- Routine schedule rows describe plans. They are not evidence that a caregiver
-- verified the plan or that the event happened. The original three-week demo
-- migration inserted deterministic synthetic confirmations for every row;
-- revoke only those generated records and return unsupported rows to draft.

update public.confirmations as confirmation
set revoked_at = coalesce(confirmation.revoked_at, now()),
    revocation_reason = coalesce(
      confirmation.revocation_reason,
      'Removed synthetic routine-schedule confirmation'
    )
from public.events as event
where confirmation.event_id = event.id
  and event.provenance_reference like 'maggie-weekly-routine:%'
  and confirmation.id = md5('confirmation-' || event.provenance_reference)::uuid
  and confirmation.revoked_at is null;

update public.events as event
set state = 'draft',
    completed = false,
    revision = event.revision + 1
where event.provenance_reference like 'maggie-weekly-routine:%'
  and event.state = 'confirmed'
  and not exists (
    select 1
    from public.confirmations as confirmation
    where confirmation.event_id = event.id
      and confirmation.event_revision = event.revision
      and confirmation.revoked_at is null
  );
