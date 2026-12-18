# Security 1.1 — admin UUID migration

1. Merge PR. Confirm Admin login works using existing UUID allowlist.
2. Run sql/security_1_1_admin_uuid.sql in Supabase SQL Editor. Transactional; 15 policies and 10 existing functions only. No customer data changes.
3. Deploy both supplied Edge Functions retaining JWT verification and existing environment secrets. Do not replace webhook secret or change automatic email settings.
4. Verify admin and non-admin role access, activity/registration management, manual email and automatic confirmation using controlled test data. Do not send actual customer mail in a test.

Rollback: run sql/security_1_1_rollback.sql if database access regresses; restore previous Edge Function versions separately if needed. Admin UI now requires UUID allowlist already used by CMS. No public booking or lookup RPC changes.

SQL is based on live catalog definitions. No SQL or Edge Functions deployed by this PR. Browser and actual sending tests pending.
