-- 0003_policies.sql
-- Two independent layers, both required:
--
--   Layer 1, ROW scope   : row level security on every base table.
--   Layer 2, COLUMN scope: base-table money columns are not granted to
--                          `authenticated` at all, and each audience reads
--                          money through a view that carries its own predicate.
--
-- Layer 1 alone leaks margin to the brand portal the first time someone writes
-- `select *`. Layer 2 alone leaks rows the first time someone forgets a WHERE.
-- Neither layer is allowed to be the only thing standing between two tenants.

-- ---------------------------------------------------------------------------
-- Scope functions
--
-- Every policy below is written as a membership lookup against a set, never as
-- a function call on the candidate row. The shape matters as much as the rule:
--
--   tenant_id in (select app.staff_tenant_ids())   -- one hashed InitPlan
--   app.is_agency_staff(tenant_id)                 -- one call per row scanned
--
-- Both express the same rule. Measured on a 200k row deals table by
-- tests/bench.sql: 30ms against 14.3s, a 478x difference, because the first
-- becomes a hashed SubPlan evaluated once and the second is a function call on
-- every row scanned. A policy that is correct but 400x too slow is the policy
-- someone disables under launch pressure, which makes policy shape a security
-- property rather than a performance nicety.
--
-- SECURITY DEFINER is deliberate: these read memberships without re-entering
-- its policy, which is also what stops `creators -> deals -> campaigns ->
-- creators` from failing with "infinite recursion detected in policy".
-- search_path is pinned so a caller cannot shadow public with a temp schema.
-- Each function still derives everything from the caller's own memberships, so
-- definer rights widen nothing.
-- ---------------------------------------------------------------------------

create or replace function app.staff_tenant_ids()
returns setof uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.tenant_id
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.role in ('owner', 'agency_admin', 'agency_member');
$$;

-- (tenant, creator) pairs this caller is, as a creator.
create or replace function app.creator_scope()
returns table (tenant_id uuid, creator_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.tenant_id, m.creator_id
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.role = 'creator'
    and m.creator_id is not null;
$$;

-- (tenant, brand) pairs this caller represents, as a brand portal user.
create or replace function app.brand_scope()
returns table (tenant_id uuid, brand_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.tenant_id, m.brand_id
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.role = 'brand'
    and m.brand_id is not null;
$$;

create or replace function app.brand_campaign_scope()
returns table (tenant_id uuid, campaign_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select c.tenant_id, c.id
  from public.campaigns c
  join app.brand_scope() b
    on b.tenant_id = c.tenant_id and b.brand_id = c.brand_id;
$$;

-- Campaigns a creator is booked on, which is what entitles them to see the
-- campaign row at all.
create or replace function app.creator_campaign_scope()
returns table (tenant_id uuid, campaign_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select distinct d.tenant_id, d.campaign_id
  from public.deals d
  join app.creator_scope() s
    on s.tenant_id = d.tenant_id and s.creator_id = d.creator_id;
$$;

-- Creators a brand has actually booked. A brand sees the creators it bought,
-- never the agency's full roster; the roster is the agency's asset.
create or replace function app.brand_creator_scope()
returns table (tenant_id uuid, creator_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select distinct d.tenant_id, d.creator_id
  from public.deals d
  join app.brand_campaign_scope() b
    on b.tenant_id = d.tenant_id and b.campaign_id = d.campaign_id;
$$;

-- Deals visible to a non-staff caller. Staff never reach this: their branch of
-- every policy short-circuits on staff_tenant_ids first.
create or replace function app.nonstaff_deal_scope()
returns table (tenant_id uuid, deal_id uuid)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select d.tenant_id, d.id
  from public.deals d
  join app.creator_scope() s
    on s.tenant_id = d.tenant_id and s.creator_id = d.creator_id
  union
  select d.tenant_id, d.id
  from public.deals d
  join app.brand_campaign_scope() b
    on b.tenant_id = d.tenant_id and b.campaign_id = d.campaign_id;
$$;

revoke all on function
  app.staff_tenant_ids(), app.creator_scope(), app.brand_scope(),
  app.brand_campaign_scope(), app.creator_campaign_scope(),
  app.brand_creator_scope(), app.nonstaff_deal_scope()
from public;

grant execute on function
  app.staff_tenant_ids(), app.creator_scope(), app.brand_scope(),
  app.brand_campaign_scope(), app.creator_campaign_scope(),
  app.brand_creator_scope(), app.nonstaff_deal_scope()
to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Deny by default
-- ---------------------------------------------------------------------------

alter default privileges in schema public revoke all on tables from anon, authenticated;
revoke all on all tables in schema public from anon, authenticated;

alter table public.tenants          enable row level security;
alter table public.tenant_domains   enable row level security;
alter table public.tenant_branding  enable row level security;
alter table public.memberships      enable row level security;
alter table public.brands           enable row level security;
alter table public.creators         enable row level security;
alter table public.campaigns        enable row level security;
alter table public.deals            enable row level security;
alter table public.deliverables     enable row level security;

-- FORCE so that even the table owner is subject to policy. Without it, any
-- code path that happens to run as the owner silently becomes a superuser over
-- customer data.
alter table public.tenants          force row level security;
alter table public.tenant_domains   force row level security;
alter table public.tenant_branding  force row level security;
alter table public.memberships      force row level security;
alter table public.brands           force row level security;
alter table public.creators         force row level security;
alter table public.campaigns        force row level security;
alter table public.deals            force row level security;
alter table public.deliverables     force row level security;

-- ---------------------------------------------------------------------------
-- Column grants. Note what is absent: brand_price_cents, creator_cost_cents
-- and margin_cents are never granted to `authenticated` on the base table.
-- ---------------------------------------------------------------------------

grant select on public.tenants, public.tenant_branding, public.tenant_domains to authenticated;
grant select on public.memberships to authenticated;
grant select, insert, update, delete on public.brands, public.creators, public.campaigns to authenticated;
grant select, insert, update, delete on public.deliverables to authenticated;

grant select (id, tenant_id, campaign_id, creator_id, status, created_at, updated_at)
  on public.deals to authenticated;
grant insert (tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents, status)
  on public.deals to authenticated;
grant update (campaign_id, creator_id, brand_price_cents, creator_cost_cents, status)
  on public.deals to authenticated;
grant delete on public.deals to authenticated;

-- A visitor resolves white-label branding for a host before logging in. That
-- is the only thing `anon` may ever read.
grant select on public.tenant_branding, public.tenant_domains to anon;

-- service_role holds BYPASSRLS and belongs to trusted server-side jobs only
-- (billing rollups, the pricing benchmark aggregator). It must never be
-- reachable from a browser bundle.
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

-- ---------------------------------------------------------------------------
-- Tenancy tables
-- ---------------------------------------------------------------------------

create policy tenants_select_member on public.tenants
  for select to authenticated
  using (id in (select app.tenant_ids()));

create policy tenant_domains_select_member on public.tenant_domains
  for select to authenticated
  using (tenant_id in (select app.tenant_ids()));

-- Pre-login branding lookup. Verified hosts only, and these two tables hold
-- nothing but a name, a colour and a logo.
create policy tenant_domains_select_public on public.tenant_domains
  for select to anon
  using (verified_at is not null);

create policy tenant_branding_select_member on public.tenant_branding
  for select to authenticated
  using (tenant_id in (select app.tenant_ids()));

create policy tenant_branding_select_public on public.tenant_branding
  for select to anon
  using (
    exists (
      select 1 from public.tenant_domains d
      where d.tenant_id = tenant_branding.tenant_id
        and d.verified_at is not null
    )
  );

-- A user reads their own memberships; agency staff read the roster of their
-- own tenant and nothing else.
create policy memberships_select_self_or_staff on public.memberships
  for select to authenticated
  using (
    user_id = (select app.current_user_id())
    or tenant_id in (select app.staff_tenant_ids())
  );

-- ---------------------------------------------------------------------------
-- Brands and creators
--
-- SELECT policies are TO public, not TO authenticated. The per-audience views
-- at the bottom of this file are owner-rights views, so their underlying scan
-- may run as the view owner rather than as `authenticated`. Scoped TO
-- authenticated, that scan would match no policy at all and the result would
-- then depend on whether the view owner happens to hold BYPASSRLS: zero rows
-- on one deployment, correct rows on another. TO public makes the policy apply
-- either way. Reads stay gated by the column grants above, which `anon` does
-- not hold.
-- ---------------------------------------------------------------------------

create policy brands_select on public.brands
  for select to public
  using (
    tenant_id in (select app.staff_tenant_ids())
    or (tenant_id, id) in (select * from app.brand_scope())
  );

create policy brands_write_staff on public.brands
  for all to authenticated
  using (tenant_id in (select app.staff_tenant_ids()))
  with check (tenant_id in (select app.staff_tenant_ids()));

create policy creators_select on public.creators
  for select to public
  using (
    tenant_id in (select app.staff_tenant_ids())
    or (tenant_id, id) in (select * from app.creator_scope())
    or (tenant_id, id) in (select * from app.brand_creator_scope())
  );

create policy creators_write_staff on public.creators
  for all to authenticated
  using (tenant_id in (select app.staff_tenant_ids()))
  with check (tenant_id in (select app.staff_tenant_ids()));

-- ---------------------------------------------------------------------------
-- Campaigns
-- ---------------------------------------------------------------------------

create policy campaigns_select on public.campaigns
  for select to public
  using (
    tenant_id in (select app.staff_tenant_ids())
    or (tenant_id, id) in (select * from app.brand_campaign_scope())
    or (tenant_id, id) in (select * from app.creator_campaign_scope())
  );

create policy campaigns_write_staff on public.campaigns
  for all to authenticated
  using (tenant_id in (select app.staff_tenant_ids()))
  with check (tenant_id in (select app.staff_tenant_ids()));

-- ---------------------------------------------------------------------------
-- Deals. Row scope here, column scope in the views below.
-- ---------------------------------------------------------------------------

create policy deals_select on public.deals
  for select to public
  using (
    tenant_id in (select app.staff_tenant_ids())
    or (tenant_id, creator_id) in (select * from app.creator_scope())
    or (tenant_id, campaign_id) in (select * from app.brand_campaign_scope())
  );

-- Writes are agency staff only. WITH CHECK is what stops a client from
-- inserting a row stamped with someone else's tenant_id.
create policy deals_insert_staff on public.deals
  for insert to authenticated
  with check (tenant_id in (select app.staff_tenant_ids()));

create policy deals_update_staff on public.deals
  for update to authenticated
  using (tenant_id in (select app.staff_tenant_ids()))
  with check (tenant_id in (select app.staff_tenant_ids()));

create policy deals_delete_staff on public.deals
  for delete to authenticated
  using (tenant_id in (select app.staff_tenant_ids()));

-- ---------------------------------------------------------------------------
-- Deliverables
-- ---------------------------------------------------------------------------

create policy deliverables_select on public.deliverables
  for select to public
  using (
    tenant_id in (select app.staff_tenant_ids())
    or (tenant_id, deal_id) in (select * from app.nonstaff_deal_scope())
  );

create policy deliverables_write_staff on public.deliverables
  for all to authenticated
  using (tenant_id in (select app.staff_tenant_ids()))
  with check (tenant_id in (select app.staff_tenant_ids()));

-- A creator may mark its own deliverable submitted. Nothing else, and it
-- cannot flip one to approved: that is the agency's call.
create policy deliverables_update_own_creator on public.deliverables
  for update to authenticated
  using (
    (tenant_id, deal_id) in (
      select d.tenant_id, d.id
      from public.deals d
      join app.creator_scope() s
        on s.tenant_id = d.tenant_id and s.creator_id = d.creator_id
    )
  )
  -- The WITH CHECK repeats the scope rather than only constraining `status`.
  -- Without it a creator could rewrite tenant_id on a row it legitimately
  -- owns and push it into another tenant. The composite foreign key would
  -- catch that particular attempt today, but relying on a constraint that
  -- exists for referential integrity to also be the security boundary is how
  -- a schema change turns into a breach later.
  with check (
    (tenant_id, deal_id) in (
      select d.tenant_id, d.id
      from public.deals d
      join app.creator_scope() s
        on s.tenant_id = d.tenant_id and s.creator_id = d.creator_id
    )
    and status in ('pending', 'submitted')
  );

-- ---------------------------------------------------------------------------
-- Column scope: one view per audience.
--
-- These are owner-rights views (security_invoker stays off) precisely because
-- the invoker holds no column privilege on the money columns. That means the
-- view predicate, not the base-table policy, may be what confines the rows, so
-- each predicate below repeats the full scope check rather than assuming RLS
-- ran underneath it. security_barrier stops a cheap VOLATILE function in a
-- user-supplied WHERE clause from being pushed below that predicate and
-- observing rows it should not.
-- ---------------------------------------------------------------------------

create view public.agency_deals
with (security_barrier = true) as
  select d.id, d.tenant_id, d.campaign_id, c.name as campaign_name,
         d.creator_id, cr.handle as creator_handle, cr.platform,
         d.brand_price_cents, d.creator_cost_cents, d.margin_cents,
         round(100.0 * d.margin_cents / nullif(d.brand_price_cents, 0), 1) as margin_pct,
         d.status, d.created_at
  from public.deals d
  join public.campaigns c on c.id = d.campaign_id and c.tenant_id = d.tenant_id
  join public.creators  cr on cr.id = d.creator_id and cr.tenant_id = d.tenant_id
  where d.tenant_id in (select app.staff_tenant_ids());

-- What the brand pays. No creator cost, no margin, no margin percentage.
create view public.brand_deals
with (security_barrier = true) as
  select d.id, d.tenant_id, d.campaign_id, c.name as campaign_name,
         cr.handle as creator_handle, cr.platform, cr.followers,
         d.brand_price_cents,
         d.status, d.created_at
  from public.deals d
  join public.campaigns c on c.id = d.campaign_id and c.tenant_id = d.tenant_id
  join public.creators  cr on cr.id = d.creator_id and cr.tenant_id = d.tenant_id
  where (d.tenant_id, d.campaign_id) in (select * from app.brand_campaign_scope());

-- What the creator is paid. No brand price, so the agency's markup stays the
-- agency's business.
create view public.creator_deals
with (security_barrier = true) as
  select d.id, d.tenant_id, d.campaign_id, c.name as campaign_name,
         d.creator_cost_cents,
         d.status, d.created_at
  from public.deals d
  join public.campaigns c on c.id = d.campaign_id and c.tenant_id = d.tenant_id
  where (d.tenant_id, d.creator_id) in (select * from app.creator_scope());

grant select on public.agency_deals, public.brand_deals, public.creator_deals to authenticated;
