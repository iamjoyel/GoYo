-- Audit 2026-10-31, finding 17 (the part that can be done without a new connection string):
-- take from Supabase's API roles what the backend never gives them.
--
-- GoYo's backend reaches the database as `postgres`, the owner of every table, through the
-- pooler. Neither app uses the Supabase client or its Data API (PostgREST), so `anon` and
-- `authenticated` have no business with the public schema.
--
-- What they held (read from the catalog on 2026-11-01):
--   * TRUNCATE, REFERENCES, TRIGGER and MAINTAIN on all 58 tables, from Supabase's default
--     privileges for objects the `postgres` role creates (174 grants each);
--   * EXECUTE, as every role does by default, on the SECURITY DEFINER trigger function
--     public.rls_auto_enable(), which the Data API serves as /rest/v1/rpc/rls_auto_enable
--     (the advisor's two WARNs).
-- Row Level Security (on, with no policies, on all 58 tables) already refuses them every read
-- and write, so nothing is exposed today. This removes the rest, and stops the tables the
-- backend creates from now on from picking the grants up again.
--
-- Applied to production on 2026-11-01 with the Supabase `apply_migration` tool, as the
-- migration `revoke_unused_api_role_privileges`. Safe to run again.
--
-- Left alone on purpose: `postgres` (the backend); `service_role` (the secret-key role,
-- which bypasses RLS and is used by Supabase's own tooling); and the default privileges of
-- `supabase_admin`, which only govern objects Supabase itself creates.

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
    REVOKE ALL ON TABLES FROM anon, authenticated;

-- From PUBLIC as well: `anon` is a member of it, so revoking from `anon` alone would leave the
-- function callable.
REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated;

-- ROLLBACK (what Supabase's defaults had before):
--   GRANT TRUNCATE, REFERENCES, TRIGGER, MAINTAIN ON ALL TABLES IN SCHEMA public TO anon, authenticated;
--   ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
--       GRANT TRUNCATE, REFERENCES, TRIGGER, MAINTAIN ON TABLES TO anon, authenticated;
--   GRANT EXECUTE ON FUNCTION public.rls_auto_enable() TO PUBLIC;
--
-- NOT DONE HERE (needs the owner, and a rehearsal first; see
-- .claude/workflow/audit-fixes-12-to-28/design.md): a dedicated runtime role in place of
-- `postgres`, and switching the Data API and Auth sign-ups off in the dashboard.
