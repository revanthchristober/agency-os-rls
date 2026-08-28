-- 00_shim.sql
-- LOCAL ONLY. Recreates the parts of a Supabase database that the migrations
-- assume already exist, so the exact same migration files can be run against a
-- bare Postgres 16 in CI. Do not apply this to a Supabase project.

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    -- Supabase grants BYPASSRLS to service_role. Server-side jobs use it; it
    -- must never be reachable from the browser.
    create role service_role nologin noinherit bypassrls;
  end if;
end
$$;

grant usage on schema public to anon, authenticated, service_role;

-- Supabase exposes auth.uid(); the app schema wraps it so the same SQL runs in
-- both places.
create schema if not exists auth;
create or replace function auth.uid()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')::uuid;
$$;
grant usage on schema auth to anon, authenticated, service_role;
