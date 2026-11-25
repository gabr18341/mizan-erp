-- Task 2 / 1 of 2: extensions and internal schemas (TRD 01 §2, §12).

create extension if not exists pgcrypto with schema extensions;
create extension if not exists pg_trgm with schema extensions;
create extension if not exists pg_stat_statements with schema extensions;

-- private: authorization helpers, internal functions, rate-limit tables. Not exposed to the Data API.
-- audit:   audit.log (created in a later task). Read only through RPC.
create schema if not exists private;
create schema if not exists audit;

revoke all on schema private, audit from public, anon, authenticated;

-- Functions created later in these schemas by the migration role are closed by default.
alter default privileges in schema private revoke execute on functions from public, anon, authenticated;
alter default privileges in schema audit revoke execute on functions from public, anon, authenticated;
