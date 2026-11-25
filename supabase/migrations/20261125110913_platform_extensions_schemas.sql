-- Task 2 / 1 of 2: extensions and internal schemas (TRD 01 §2, §12).

create extension if not exists pgcrypto with schema extensions;
create extension if not exists pg_trgm with schema extensions;
create extension if not exists pg_stat_statements with schema extensions;

-- private: authorization helpers, internal functions, rate-limit tables. Not exposed to the Data API.
-- audit:   audit.log (created in a later task). Read only through RPC.
create schema if not exists private;
create schema if not exists audit;

revoke all on schema private, audit from public, anon, authenticated;

-- NOTE: per-schema default privileges cannot remove the global default EXECUTE-to-PUBLIC on functions,
-- so nothing is set here. Every migration that creates functions in private/audit MUST end with
--   revoke execute on all functions in schema private, audit from public, anon, authenticated;
-- (TRD 01 §2). Invariant tests.test_invariants_08_private_no_execute enforces it.
