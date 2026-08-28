-- rls_spec.sql
-- Executable proof that the policies in 0003 do what the README claims.
-- Run with psql -v ON_ERROR_STOP=1: any failed assertion raises and the script
-- exits non-zero, so this is CI-usable as written.
--
-- Every test impersonates a real end user by setting request.jwt.claims and
-- switching to the `authenticated` role, which is exactly what PostgREST does
-- on a Supabase request. Nothing here runs as a superuser except the harness
-- itself.

\set ON_ERROR_STOP on
\set QUIET on
\pset pager off

create schema if not exists test;

create or replace function test.login(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    false
  );
  execute 'set role authenticated';
end;
$$;

-- A caller who lies. The claims are well formed and signed as far as the
-- database can tell; they simply assert a tenant the user is not a member of.
create or replace function test.login_forged(p_user uuid, p_claimed_tenant uuid)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', p_user,
      'role', 'authenticated',
      'tenant_id', p_claimed_tenant,
      'app_metadata', json_build_object('tenant_id', p_claimed_tenant, 'role', 'owner')
    )::text,
    false
  );
  execute 'set role authenticated';
end;
$$;

create or replace function test.logout()
returns void
language plpgsql
as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', false);
end;
$$;

create or replace function test.eq(p_actual bigint, p_expected bigint, p_label text)
returns void
language plpgsql
as $$
begin
  if p_actual is distinct from p_expected then
    raise exception 'FAIL  %  (expected %, got %)', p_label, p_expected, p_actual;
  end if;
  raise notice 'pass  %', p_label;
end;
$$;

create or replace function test.denied(p_sql text, p_label text)
returns void
language plpgsql
as $$
begin
  execute p_sql;
  raise exception 'FAIL  %  (statement succeeded but should have been denied)', p_label;
exception
  when insufficient_privilege then
    raise notice 'pass  %  (denied: insufficient privilege)', p_label;
  when undefined_column then
    raise notice 'pass  %  (denied: column not exposed)', p_label;
end;
$$;

grant usage on schema test to public;
grant execute on all functions in schema test to public;

\echo ''
\echo '=== tenant isolation ==================================================='

do $$
declare n bigint;
begin
  perform test.login('aaaa0001-0000-0000-0000-000000000001');   -- Northlight staff
  select count(*) into n from public.creators;
  perform test.eq(n, 2, 'agency staff sees only its own roster (2 of 3 creators)');

  select count(*) into n from public.deals;
  perform test.eq(n, 3, 'agency staff sees only its own deals (3 of 4)');

  select count(*) into n from public.tenants;
  perform test.eq(n, 1, 'agency staff sees only its own tenant row');

  select count(*) into n from public.deals
   where tenant_id = '22222222-2222-2222-2222-222222222222';
  perform test.eq(n, 0, 'explicitly querying the neighbour tenant returns nothing');

  perform test.logout();
end
$$;

do $$
declare n bigint;
begin
  perform test.login('bbbb0001-0000-0000-0000-000000000001');   -- Redline owner
  select count(*) into n from public.deals;
  perform test.eq(n, 1, 'the neighbouring agency sees only its own single deal');
  perform test.logout();
end
$$;

\echo ''
\echo '=== writes cannot cross a tenant boundary ============================='

do $$
declare n bigint;
begin
  perform test.login('aaaa0001-0000-0000-0000-000000000001');

  update public.deals set status = 'cancelled'
   where id = 'b3000001-0000-0000-0000-000000000001';          -- Redline's deal
  get diagnostics n = row_count;
  perform test.eq(n, 0, 'cross-tenant UPDATE by id affects zero rows');

  delete from public.deals where tenant_id = '22222222-2222-2222-2222-222222222222';
  get diagnostics n = row_count;
  perform test.eq(n, 0, 'cross-tenant DELETE affects zero rows');

  perform test.logout();
end
$$;

do $$
begin
  perform test.login('aaaa0001-0000-0000-0000-000000000001');
  begin
    -- The classic mass-assignment attempt: a client-supplied tenant_id.
    insert into public.deals (tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents)
    values ('22222222-2222-2222-2222-222222222222',
            'b2000001-0000-0000-0000-000000000001',
            'b1000001-0000-0000-0000-000000000001', 1, 1);
    raise exception 'FAIL  INSERT stamped with a foreign tenant_id was accepted';
  exception
    when insufficient_privilege then
      raise notice 'pass  INSERT stamped with a foreign tenant_id is rejected by WITH CHECK';
  end;
  perform test.logout();
end
$$;

\echo ''
\echo '=== margin never reaches the brand portal ============================='

do $$
declare n bigint; total bigint;
begin
  perform test.login('aaaa0002-0000-0000-0000-000000000002');   -- Novacore brand user

  select count(*) into n from public.brand_deals;
  perform test.eq(n, 2, 'brand sees only the 2 deals on its own campaign, not all 3');

  select count(*) into n from public.brand_deals
   where campaign_id = 'a2000002-0000-0000-0000-000000000002';
  perform test.eq(n, 0, 'brand cannot see another brand''s campaign in the same agency');

  select sum(brand_price_cents) into total from public.brand_deals;
  perform test.eq(total, 750000, 'brand does see what it is being charged');

  perform test.denied(
    'select creator_cost_cents from public.brand_deals',
    'creator_cost_cents is absent from the brand view');
  perform test.denied(
    'select margin_cents from public.brand_deals',
    'margin_cents is absent from the brand view');
  perform test.denied(
    'select creator_cost_cents from public.deals',
    'brand cannot reach the cost column on the base table either');
  -- The agency view exists and is selectable, so this one does not raise: it
  -- simply has nothing in it for a brand user. Asserting the row count rather
  -- than an error is the honest test, and it is the assertion that would catch
  -- someone loosening the view predicate later.
  select count(*) into n from public.agency_deals;
  perform test.eq(n, 0, 'the agency margin view returns no rows to a brand user');

  select coalesce(sum(margin_cents), -1) into total from public.agency_deals;
  perform test.eq(total, -1, 'no margin figure is readable through the agency view');

  -- The base table is still readable for its non-money columns, and RLS keeps
  -- that read inside the brand's own campaign.
  select count(*) into n from public.deals;
  perform test.eq(n, 2, 'base-table rows visible to the brand stay scoped to its campaign');

  perform test.logout();
end
$$;

\echo ''
\echo '=== the creator sees pay, not markup ================================='

do $$
declare n bigint; total bigint;
begin
  perform test.login('aaaa0003-0000-0000-0000-000000000003');   -- shroudlite

  select count(*) into n from public.creator_deals;
  perform test.eq(n, 2, 'creator sees its own 2 deals across both campaigns');

  select sum(creator_cost_cents) into total from public.creator_deals;
  perform test.eq(total, 550000, 'creator sees its own pay');

  perform test.denied(
    'select brand_price_cents from public.creator_deals',
    'creator cannot see what the brand paid');

  select count(*) into n from public.creators;
  perform test.eq(n, 1, 'creator cannot browse the agency roster');

  -- A creator may report its own work as submitted.
  update public.deliverables set status = 'submitted'
   where deal_id = 'a3000001-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  perform test.eq(n, 1, 'creator can mark its own deliverable submitted');

  -- But not sign it off as approved. That is the agency's call, and money
  -- follows approval.
  begin
    update public.deliverables set status = 'approved'
     where deal_id = 'a3000001-0000-0000-0000-000000000001';
    raise exception 'FAIL  creator was allowed to approve its own deliverable';
  exception
    when insufficient_privilege then
      raise notice 'pass  creator cannot approve its own deliverable';
  end;

  -- And cannot push a row it owns into another tenant.
  begin
    update public.deliverables
       set tenant_id = '22222222-2222-2222-2222-222222222222'
     where deal_id = 'a3000001-0000-0000-0000-000000000001';
    raise exception 'FAIL  creator moved a row into another tenant';
  exception
    when insufficient_privilege or foreign_key_violation then
      raise notice 'pass  creator cannot move a row into another tenant';
  end;

  perform test.logout();
end
$$;

\echo ''
\echo '=== forged claims buy nothing ========================================'

do $$
declare n bigint;
begin
  -- A user with no membership at all, presenting a JWT that claims to be the
  -- owner of Northlight. Tenant comes from the memberships table, so this is
  -- worth exactly zero rows.
  perform test.login_forged('cccc0001-0000-0000-0000-000000000001',
                            '11111111-1111-1111-1111-111111111111');
  select count(*) into n from public.deals;
  perform test.eq(n, 0, 'forged tenant_id claim from a non-member yields no deals');

  select count(*) into n from public.creators;
  perform test.eq(n, 0, 'forged tenant_id claim yields no creators');
  perform test.logout();
end
$$;

do $$
declare n bigint;
begin
  -- A real member of Northlight who forges an owner role claim to try to widen
  -- scope. Role also comes from memberships, so the brand user stays a brand.
  perform test.login_forged('aaaa0002-0000-0000-0000-000000000002',
                            '11111111-1111-1111-1111-111111111111');
  select count(*) into n from public.deals;
  perform test.eq(n, 2, 'forged owner role does not widen a brand user beyond its campaign');
  perform test.denied(
    'select margin_cents from public.deals',
    'forged owner role still cannot read the margin column');
  perform test.logout();
end
$$;

\echo ''
\echo '=== anonymous surface ================================================'

do $$
declare n bigint;
begin
  execute 'set role anon';
  select count(*) into n from public.tenant_branding;
  perform test.eq(n, 2, 'anon may read branding for verified hosts, for the login page');

  perform test.denied('select count(*) from public.deals', 'anon cannot read deals at all');
  perform test.denied('select count(*) from public.creators', 'anon cannot read creators at all');
  perform test.denied('select count(*) from public.memberships', 'anon cannot read memberships');
  execute 'reset role';
end
$$;

\echo ''
\echo '=== service_role still works for trusted server jobs ================='

do $$
declare n bigint;
begin
  execute 'set role service_role';
  select count(*) into n from public.deals;
  perform test.eq(n, 4, 'service_role sees every tenant, as the benchmark job needs');
  execute 'reset role';
end
$$;

\echo ''
\echo 'ALL ASSERTIONS PASSED'
