-- bench.sql
-- The README claims two things about policy shape. This measures both instead
-- of asserting them.
--
--   1. `tenant_id in (select app.tenant_ids())` is evaluated once per statement
--      as an InitPlan, so the tenant index is still usable.
--   2. `app.is_member(tenant_id)`, which reads exactly the same data, is a
--      per-row function call, so the planner loses the index and the query
--      degrades with tenant size.
--
-- Run after tests/run.sh has built the database.

\set ON_ERROR_STOP on
\timing off

\echo '==> generating 100k deals for tenant Northlight'

insert into public.creators (tenant_id, handle, platform, niche, followers)
select '11111111-1111-1111-1111-111111111111',
       'bench_' || g, 'twitch', 'fps', 1000 + g
from generate_series(1, 200) g;

insert into public.campaigns (tenant_id, brand_id, name, status)
select '11111111-1111-1111-1111-111111111111',
       'a0000001-0000-0000-0000-000000000001',
       'Bench campaign ' || g, 'live'
from generate_series(1, 50) g;

insert into public.deals (tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents, status)
select '11111111-1111-1111-1111-111111111111',
       c.id, cr.id, p.bp, (p.bp * 0.6)::bigint, 'accepted'
from (select id from public.campaigns
       where tenant_id = '11111111-1111-1111-1111-111111111111'
         and name like 'Bench%') c
cross join (select id from public.creators
             where tenant_id = '11111111-1111-1111-1111-111111111111'
               and handle like 'bench%' limit 200) cr
cross join generate_series(1, 10)
cross join lateral (select (100000 + random() * 400000)::bigint as bp) p;

-- A neighbour of comparable size, so "correct" cannot mean "the table only
-- holds one tenant".
insert into public.creators (tenant_id, handle, platform, niche, followers)
select '22222222-2222-2222-2222-222222222222',
       'rl_bench_' || g, 'twitch', 'fps', 1000 + g
from generate_series(1, 200) g;

insert into public.campaigns (tenant_id, brand_id, name, status)
select '22222222-2222-2222-2222-222222222222',
       'b0000001-0000-0000-0000-000000000001',
       'RL bench campaign ' || g, 'live'
from generate_series(1, 50) g;

insert into public.deals (tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents, status)
select '22222222-2222-2222-2222-222222222222',
       c.id, cr.id, p.bp, (p.bp * 0.6)::bigint, 'accepted'
from (select id from public.campaigns
       where tenant_id = '22222222-2222-2222-2222-222222222222'
         and name like 'RL bench%') c
cross join (select id from public.creators
             where tenant_id = '22222222-2222-2222-2222-222222222222'
               and handle like 'rl_bench%' limit 200) cr
cross join generate_series(1, 10)
cross join lateral (select (100000 + random() * 400000)::bigint as bp) p;

analyze public.deals;
analyze public.creators;
analyze public.campaigns;

select count(*) as total_deals_in_table from public.deals;

-- The same rule, written the slow way, on a copy of the table.
create table public.deals_perrow (like public.deals including all);
insert into public.deals_perrow
  (id, tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents,
   status, created_at, updated_at)
  select id, tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents,
         status, created_at, updated_at
  from public.deals;
alter table public.deals_perrow enable row level security;
alter table public.deals_perrow force row level security;
grant select on public.deals_perrow to authenticated;
create policy deals_perrow_select on public.deals_perrow
  for select to public
  using (app.is_member(tenant_id) and app.is_agency_staff(tenant_id));
analyze public.deals_perrow;

select set_config('request.jwt.claims',
  json_build_object('sub', 'aaaa0001-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  false);
set role authenticated;

\echo ''
\echo '==> set form: tenant_id in (select app.staff_tenant_ids())'
explain (analyze, timing off, costs off, summary on)
  select count(*) from public.deals;

\echo ''
\echo '==> per-row form: app.is_member(tenant_id)'
explain (analyze, timing off, costs off, summary on)
  select count(*) from public.deals_perrow;

reset role;
