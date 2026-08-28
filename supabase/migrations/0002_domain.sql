-- 0002_domain.sql
-- The commercial core: campaigns, deals, deliverables.
--
-- The sensitive fact in this schema is margin. An agency sells a creator to a
-- brand for brand_price_cents and pays the creator creator_cost_cents. The
-- brand must never learn creator_cost_cents, and the creator must never learn
-- brand_price_cents. That is a column-scope problem, and row level security
-- does not solve column scope. 0003 solves it with revoked base-table grants
-- plus per-audience views.

create table public.campaigns (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  brand_id   uuid not null references public.brands(id) on delete restrict,
  name       text not null,
  status     text not null default 'draft'
               check (status in ('draft', 'live', 'closed')),
  starts_on  date,
  ends_on    date,
  created_at timestamptz not null default now(),
  -- Composite target for the FK below: guarantees a campaign and its brand
  -- live in the same tenant. Cross-tenant references become impossible at the
  -- schema level rather than being policed by application code.
  unique (id, tenant_id)
);
create index campaigns_tenant_idx on public.campaigns (tenant_id);
create index campaigns_brand_idx on public.campaigns (tenant_id, brand_id);

alter table public.brands add constraint brands_id_tenant_key unique (id, tenant_id);
alter table public.creators add constraint creators_id_tenant_key unique (id, tenant_id);

alter table public.campaigns
  add constraint campaigns_brand_same_tenant
  foreign key (brand_id, tenant_id) references public.brands (id, tenant_id) on delete restrict;

create table public.deals (
  id                 uuid primary key default gen_random_uuid(),
  tenant_id          uuid not null references public.tenants(id) on delete cascade,
  campaign_id        uuid not null,
  creator_id         uuid not null,
  brand_price_cents  bigint not null check (brand_price_cents >= 0),
  creator_cost_cents bigint not null check (creator_cost_cents >= 0),
  margin_cents       bigint generated always as (brand_price_cents - creator_cost_cents) stored,
  status             text not null default 'proposed'
                       check (status in ('proposed', 'accepted', 'delivered', 'paid', 'cancelled')),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (id, tenant_id),
  constraint deals_campaign_same_tenant
    foreign key (campaign_id, tenant_id) references public.campaigns (id, tenant_id) on delete cascade,
  constraint deals_creator_same_tenant
    foreign key (creator_id, tenant_id) references public.creators (id, tenant_id) on delete restrict,
  constraint deals_margin_not_negative check (brand_price_cents >= creator_cost_cents)
);
create index deals_tenant_idx on public.deals (tenant_id);
create index deals_campaign_idx on public.deals (tenant_id, campaign_id);
create index deals_creator_idx on public.deals (tenant_id, creator_id);

create table public.deliverables (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  deal_id    uuid not null,
  kind       text not null check (kind in ('stream', 'video', 'short', 'post')),
  due_on     date,
  status     text not null default 'pending'
               check (status in ('pending', 'submitted', 'approved', 'rejected')),
  proof_url  text,
  unique (id, tenant_id),
  constraint deliverables_deal_same_tenant
    foreign key (deal_id, tenant_id) references public.deals (id, tenant_id) on delete cascade
);
create index deliverables_tenant_idx on public.deliverables (tenant_id);
create index deliverables_deal_idx on public.deliverables (tenant_id, deal_id);

create or replace function app.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger deals_touch_updated_at
  before update on public.deals
  for each row execute function app.touch_updated_at();
