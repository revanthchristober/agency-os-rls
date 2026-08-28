-- seed.sql
-- Two agencies on one database. Northlight is the tenant under test; Redline
-- exists to be the neighbour that must never be visible.

insert into public.tenants (id, slug, name, plan) values
  ('11111111-1111-1111-1111-111111111111', 'northlight', 'Northlight Creator Group', 'agency'),
  ('22222222-2222-2222-2222-222222222222', 'redline',    'Redline Talent',           'agency');

insert into public.tenant_domains (tenant_id, domain, is_primary, verified_at) values
  ('11111111-1111-1111-1111-111111111111', 'northlight.agencyos.app', true, now()),
  ('11111111-1111-1111-1111-111111111111', 'ops.northlight.gg',       false, now()),
  ('22222222-2222-2222-2222-222222222222', 'redline.agencyos.app',    true, now());

insert into public.tenant_branding (tenant_id, product_name, logo_url, primary_color) values
  ('11111111-1111-1111-1111-111111111111', 'Northlight OS', 'https://cdn.example/nl.svg', '#2f6f4f'),
  ('22222222-2222-2222-2222-222222222222', 'Redline HQ',    'https://cdn.example/rl.svg', '#a11d2b');

insert into public.brands (id, tenant_id, name) values
  ('a0000001-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Novacore Games'),
  ('a0000002-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111', 'PixelForge Studio'),
  ('b0000001-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222', 'Ironhold Interactive');

insert into public.creators (id, tenant_id, handle, platform, niche, followers) values
  ('a1000001-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'shroudlite', 'twitch',  'fps',      412000),
  ('a1000002-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111', 'kaykaygg',   'youtube', 'cozy sim', 188000),
  ('b1000001-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222', 'vaultrunner','twitch',  'extraction', 96000);

insert into public.campaigns (id, tenant_id, brand_id, name, status, starts_on, ends_on) values
  ('a2000001-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111',
   'a0000001-0000-0000-0000-000000000001', 'Novacore Season 4 Launch', 'live', '2026-09-01', '2026-09-30'),
  ('a2000002-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111',
   'a0000002-0000-0000-0000-000000000002', 'PixelForge Early Access',  'live', '2026-09-10', '2026-10-15'),
  ('b2000001-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222',
   'b0000001-0000-0000-0000-000000000001', 'Ironhold Beta Push',       'live', '2026-09-05', '2026-09-25');

insert into public.deals (id, tenant_id, campaign_id, creator_id, brand_price_cents, creator_cost_cents, status) values
  ('a3000001-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111',
   'a2000001-0000-0000-0000-000000000001', 'a1000001-0000-0000-0000-000000000001', 500000, 300000, 'accepted'),
  ('a3000002-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111',
   'a2000001-0000-0000-0000-000000000001', 'a1000002-0000-0000-0000-000000000002', 250000, 150000, 'accepted'),
  ('a3000003-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111',
   'a2000002-0000-0000-0000-000000000002', 'a1000001-0000-0000-0000-000000000001', 400000, 250000, 'proposed'),
  ('b3000001-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222',
   'b2000001-0000-0000-0000-000000000001', 'b1000001-0000-0000-0000-000000000001', 180000, 120000, 'accepted');

insert into public.deliverables (tenant_id, deal_id, kind, due_on, status) values
  ('11111111-1111-1111-1111-111111111111', 'a3000001-0000-0000-0000-000000000001', 'stream', '2026-09-12', 'pending'),
  ('11111111-1111-1111-1111-111111111111', 'a3000002-0000-0000-0000-000000000002', 'video',  '2026-09-18', 'pending'),
  ('22222222-2222-2222-2222-222222222222', 'b3000001-0000-0000-0000-000000000001', 'short',  '2026-09-15', 'pending');

-- Users. On Supabase these ids are auth.users(id).
--   a-staff   : Northlight agency admin, sees margin
--   a-brand   : Novacore's login on the Northlight brand portal
--   a-creator : shroudlite's login on the creator command center
--   b-staff   : Redline owner, the neighbouring tenant
insert into public.memberships (tenant_id, user_id, role, brand_id, creator_id) values
  ('11111111-1111-1111-1111-111111111111', 'aaaa0001-0000-0000-0000-000000000001', 'agency_admin', null, null),
  ('11111111-1111-1111-1111-111111111111', 'aaaa0002-0000-0000-0000-000000000002', 'brand',
     'a0000001-0000-0000-0000-000000000001', null),
  ('11111111-1111-1111-1111-111111111111', 'aaaa0003-0000-0000-0000-000000000003', 'creator',
     null, 'a1000001-0000-0000-0000-000000000001'),
  ('22222222-2222-2222-2222-222222222222', 'bbbb0001-0000-0000-0000-000000000001', 'owner', null, null);
