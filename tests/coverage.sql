-- coverage.sql
-- The leak is almost never in the table you thought about. It is in the table
-- someone adds six months from now and forgets to protect. This check fails
-- the build for any table in `public` that has no RLS, no FORCE, or no policy,
-- so the omission is caught at CI time rather than by a customer.

\set ON_ERROR_STOP on

do $$
declare
  bad text;
begin
  select string_agg(format('  %s (%s)', c.relname, reason), e'\n')
  into bad
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral (
    select case
      when not c.relrowsecurity        then 'row level security is not enabled'
      when not c.relforcerowsecurity   then 'row level security is not FORCEd'
      when not exists (select 1 from pg_policy p where p.polrelid = c.oid)
                                       then 'no policy defined'
    end as reason
  ) r
  where n.nspname = 'public'
    and c.relkind = 'r'
    and reason is not null;

  if bad is not null then
    raise exception e'tables missing row level security:\n%', bad;
  end if;

  raise notice 'pass  every table in public has RLS enabled, FORCEd, and at least one policy';
end
$$;

-- Money columns must never be granted to the browser-facing roles. This is the
-- assertion that would have failed the day someone ran a convenience
-- `grant select on public.deals to authenticated`.
do $$
declare
  leaked text;
begin
  select string_agg(format('  %s.%s -> %s', table_name, column_name, grantee), e'\n')
  into leaked
  from information_schema.column_privileges cp
  where table_schema = 'public'
    and privilege_type = 'SELECT'
    and grantee in ('anon', 'authenticated')
    and column_name in ('creator_cost_cents', 'brand_price_cents', 'margin_cents')
    -- Base tables only. The per-audience views are the sanctioned way to read
    -- a money column, and each carries its own predicate.
    and exists (
      select 1
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relname = cp.table_name and c.relkind = 'r'
    );

  if leaked is not null then
    raise exception e'money columns are granted to a browser-facing role:\n%', leaked;
  end if;

  raise notice 'pass  no money column is readable by anon or authenticated on the base table';
end
$$;
