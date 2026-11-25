# One-minute notification retry setup

The notification retry runs in hosted Supabase, not inside either iPhone app.

## Current hosted status

Configured on November 24, 2026 as the active job
`retry-help-notifications-every-minute`. It runs every minute, reads
`HELP_RETRY_CRON_SECRET` from Vault, and uses a 120-second HTTP timeout.
An immediate verification call returned HTTP 200 with `{"processed":0}`.

## Setup

1. Generate a strong random secret.
2. Add it to the Supabase Edge Function secrets as `HELP_RETRY_CRON_SECRET`.
3. Store the same value securely in Supabase Vault.
4. In the Supabase Dashboard, open **Integrations → Cron → Create job**.
5. Set the schedule to:

   ```text
   * * * * *
   ```

   This runs once per minute.

6. Configure the job to send a `POST` request to:

   ```text
   https://nusyutdixfpfaiprvxow.supabase.co/functions/v1/retry-help-notifications
   ```

7. Add this HTTP header, using the secret stored in Vault:

   ```text
   Authorization: Bearer <HELP_RETRY_CRON_SECRET>
   ```

## What it does

Every minute, Supabase calls the deployed `retry-help-notifications` function.
The function finds notification attempts that are due, retries temporary
failures, and moves unresolved requests to the care-team fallback queue after
the allowed attempts are exhausted.

The caregiver request remains available in the authenticated caregiver inbox
even if an external notification fails.

## Security

- Keep the secret in Supabase Edge Function secrets and Vault.
- Do not add the secret to either iPhone app.
- Do not commit the secret to Git.
- Do not use a publishable or anonymous key as the retry secret.

## References

- [Scheduling Edge Functions](https://supabase.com/docs/guides/functions/schedule-functions)
- [Supabase Cron quickstart](https://supabase.com/docs/guides/cron/quickstart)
