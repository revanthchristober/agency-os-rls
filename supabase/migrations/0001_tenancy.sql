-- 0001_tenancy.sql
-- Tenancy spine: tenants, custom domains, memberships, and the claim helpers
-- every policy in 0003 is built on.
--
-- Design rule enforced here: a request never tells the database which tenant it
-- is. The database derives the tenant set from memberships keyed on auth.uid().
-- A forged or stale `tenant_id` claim in a JWT therefore buys an attacker
-- nothing. See docs/threat-model.md.

create extension if not exists pgcrypto;

create schema if not exists app;
comment on schema app is 'Internal helpers for row level security. Not exposed through PostgREST.';

revoke all on schema app from public, anon, authenticated;
grant usage on schema app to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Tenants and their public surface
-- ---------------------------------------------------------------------------

create table public.tenants (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique
                check (slug = lower(slug) and slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  name        text not null,
  plan        text not null default 'agency' check (plan in ('agency', 'enterprise')),
  created_at  timestamptz not null default now()
);
comment on table public.tenants is 'One row per agency. The unit of isolation.';

-- White label: a tenant may be reached on <slug>.app.example or on a custom
-- domain it owns. Host -> tenant resolution happens in middleware and is
-- treated as untrusted input; it only ever narrows what membership allows.
create table public.tenant_domains (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  domain      text not null unique check (domain = lower(domain)),
  is_primary  boolean not null default false,
  verified_at timestamptz
);
create unique index tenant_domains_one_primary
  on public.tenant_domains (tenant_id) where is_primary;
create index tenant_domains_tenant_idx on public.tenant_domains (tenant_id);

create table public.tenant_branding (
  tenant_id     uuid primary key references public.tenants(id) on delete cascade,
  product_name  text not null,
  logo_url      text,
  primary_color text not null default '#111111'
                  check (primary_color ~* '^#[0-9a-f]{6}$'),
  updated_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Membership: the single source of truth for "who is in which tenant, as what"
-- ---------------------------------------------------------------------------

create type public.member_role as enum (
  'owner',          -- agency owner, sees margin
  'agency_admin',   -- agency staff, sees margin
  'agency_member',  -- agency staff, sees margin
  'brand',          -- brand portal user, must never see margin
  'creator'         -- creator command center, sees own deals only
);

create table public.brands (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  name       text not null,
  created_at timestamptz not null default now()
);
create index brands_tenant_idx on public.brands (tenant_id);

create table public.creators (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  handle     text not null,
  platform   text not null check (platform in ('twitch', 'youtube', 'kick', 'tiktok')),
  niche      text not null,
  followers  integer not null default 0 check (followers >= 0),
  created_at timestamptz not null default now(),
  unique (tenant_id, platform, handle)
);
create index creators_tenant_idx on public.creators (tenant_id);

create table public.memberships (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  user_id    uuid not null,          -- references auth.users(id) on Supabase
  role       public.member_role not null,
  -- Scope pins for the two non-staff roles. Enforced, not advisory.
  brand_id   uuid references public.brands(id) on delete cascade,
  creator_id uuid references public.creators(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (tenant_id, user_id),
  constraint membership_scope_matches_role check (
    case role
      when 'brand'   then brand_id is not null and creator_id is null
      when 'creator' then creator_id is not null and brand_id is null
      else brand_id is null and creator_id is null
    end
  )
);
-- The hot path for every policy: "which tenants does this user belong to".
create index memberships_user_idx on public.memberships (user_id) include (tenant_id, role);
create index memberships_tenant_idx on public.memberships (tenant_id);

-- ---------------------------------------------------------------------------
-- Claim helpers
-- ---------------------------------------------------------------------------
-- All of these are STABLE so the planner evaluates them once per statement as
-- an InitPlan rather than once per row. Policies below wrap them in a scalar
-- subquery for the same reason; on a 100k row deals table that is the
-- difference between an index scan and a sequential scan.

create or replace function app.jwt()
returns jsonb
language sql
stable
as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb);
$$;

create or replace function app.current_user_id()
returns uuid
language sql
stable
as $$
  select nullif(app.jwt() ->> 'sub', '')::uuid;
$$;
comment on function app.current_user_id is
  'Equivalent to auth.uid(). Read from the signed JWT sub claim only. Never from a header, cookie or request body.';

-- SECURITY DEFINER on purpose: policies on other tables need to read
-- memberships without recursing into the memberships policy. search_path is
-- pinned so a caller cannot shadow public with a temp schema.
create or replace function app.tenant_ids()
returns setof uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.tenant_id
  from public.memberships m
  where m.user_id = app.current_user_id();
$$;

create or replace function app.role_in(p_tenant uuid)
returns public.member_role
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.role
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.tenant_id = p_tenant;
$$;

create or replace function app.is_member(p_tenant uuid)
returns boolean
language sql
stable
as $$
  select p_tenant is not null and p_tenant in (select app.tenant_ids());
$$;

create or replace function app.is_agency_staff(p_tenant uuid)
returns boolean
language sql
stable
as $$
  select app.role_in(p_tenant) in ('owner', 'agency_admin', 'agency_member');
$$;

create or replace function app.brand_id_in(p_tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.brand_id
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.tenant_id = p_tenant
    and m.role = 'brand';
$$;

create or replace function app.creator_id_in(p_tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select m.creator_id
  from public.memberships m
  where m.user_id = app.current_user_id()
    and m.tenant_id = p_tenant
    and m.role = 'creator';
$$;

revoke all on function
  app.jwt(), app.current_user_id(), app.tenant_ids(), app.role_in(uuid),
  app.is_member(uuid), app.is_agency_staff(uuid), app.brand_id_in(uuid),
  app.creator_id_in(uuid)
from public;

grant execute on function
  app.jwt(), app.current_user_id(), app.tenant_ids(), app.role_in(uuid),
  app.is_member(uuid), app.is_agency_staff(uuid), app.brand_id_in(uuid),
  app.creator_id_in(uuid)
to authenticated, anon, service_role;
