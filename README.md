# agency-os-rls

A working multi-tenant / white-label core for an agency back-office product, on
Next.js 15 and Supabase, with the tenant boundary enforced in Postgres and
proven by an executable test suite.

It models the shape of a creator-agency platform: agencies as tenants, each with
an agency console, a brand portal, and a creator view over the same rows. The
hard part is not tenant A versus tenant B. It is that inside one tenant, three
audiences read the same `deals` table and each must see a different slice of it,
including a different set of **columns**.

One deal row: the brand pays $5,000, the creator is paid $3,000, the agency
keeps $2,000.

| | `brand_price_cents` | `creator_cost_cents` | `margin_cents` |
| --- | --- | --- | --- |
| agency console | visible | visible | visible |
| brand portal | visible | **denied** | **denied** |
| creator view | **denied** | visible | **denied** |

If the brand portal ever renders `creator_cost_cents`, the agency's margin is on
a customer's screen. That is not a bug report, it is a lost account. So the
premise here is that this cannot be prevented by remembering to write the right
`select` in the right React component.

## What it does

- Tenant isolation on nine tables, with RLS enabled **and** `FORCE`d, so the
  table owner is subject to policy too.
- Role-scoped visibility inside a tenant: agency staff, brand, creator.
- Column-scoped money. `brand_price_cents`, `creator_cost_cents` and
  `margin_cents` are never granted to `authenticated` on the base table. Each
  audience reads money through a view that carries its own predicate.
- White-label host resolution: `<slug>.app` or a customer's own domain, with the
  host treated as attacker-controlled input that can only ever narrow access.
- Server actions that re-derive the caller on every call and never accept a
  `tenant_id` from the client.
- 33 assertions, a coverage gate, and a mutation check that proves the suite
  actually fails when the schema is loosened.

## Run it

Any Postgres 16. No Supabase project needed; `supabase/local/00_shim.sql`
recreates the `anon` / `authenticated` / `service_role` roles and `auth.uid()`
so the exact same migration files run in CI.

```bash
./tests/run.sh        # migrate, seed, assert
./tests/mutation.sh   # break it three ways, prove the suite catches each
psql -f tests/bench.sql -d agency_os_rls_test   # policy-shape benchmark
cd app && npm run typecheck
```

## What the suite proves

```
=== tenant isolation ===================================================
pass  agency staff sees only its own roster (2 of 3 creators)
pass  agency staff sees only its own deals (3 of 4)
pass  explicitly querying the neighbour tenant returns nothing

=== writes cannot cross a tenant boundary =============================
pass  cross-tenant UPDATE by id affects zero rows
pass  cross-tenant DELETE affects zero rows
pass  INSERT stamped with a foreign tenant_id is rejected by WITH CHECK

=== margin never reaches the brand portal =============================
pass  brand sees only the 2 deals on its own campaign, not all 3
pass  brand cannot see another brand's campaign in the same agency
pass  creator_cost_cents is absent from the brand view
pass  brand cannot reach the cost column on the base table either

=== the creator sees pay, not markup =================================
pass  creator sees its own pay
pass  creator cannot see what the brand paid
pass  creator cannot browse the agency roster

=== forged claims buy nothing ========================================
pass  forged tenant_id claim from a non-member yields no deals
pass  forged owner role does not widen a brand user beyond its campaign

=== anonymous surface ================================================
pass  anon may read branding for verified hosts, for the login page
pass  anon cannot read deals at all

=== service_role still works for trusted server jobs =================
pass  service_role sees every tenant, as the benchmark job needs
```

And because a passing security suite proves nothing until you have watched it
fail:

```
==> mutation testing the isolation suite
caught    policy widened to any authenticated user
caught    convenience grant exposes the margin column
caught    someone turns off FORCE row level security
```

## Four decisions worth arguing about

**1. The request never names its tenant.**

The obvious design puts `tenant_id` in a JWT claim and filters on it. Then the
claim is the security boundary, and every stale token, every impersonation
feature, every "just let support switch tenants" ticket chips away at it. Here
the tenant set comes from the `memberships` table keyed on `auth.uid()`. A JWT
that claims `tenant_id` and `role: owner` for a tenant the user does not belong
to is worth exactly zero rows, and `tests/rls_spec.sql` asserts that with a
forged token rather than asserting it in a comment.

The related Supabase-specific trap: `user_metadata` is writable by the user.
Anything derived from it is self-issued. Only `app_metadata` and server-side
tables are trustworthy, and this schema uses neither for authorization.

**2. RLS does not do columns, so column scope is a separate mechanism.**

Row level security filters rows. It has nothing to say about `select
creator_cost_cents from deals`. Column privileges do, so the money columns are
simply not granted to `authenticated`, and `agency_deals` / `brand_deals` /
`creator_deals` expose the right projection per audience. Two independent
layers: a bad policy leaks rows but not money, a bad view leaks money but not
rows, and `tests/coverage.sql` fails the build if a convenience `grant select on
public.deals to authenticated` ever reappears.

**3. Policy shape is a security property, not a performance detail.**

Same rule, two spellings, measured on a 200k-row `deals` table in
`tests/bench.sql`:

| policy predicate | plan | time |
| --- | --- | --- |
| `tenant_id in (select app.staff_tenant_ids())` | hashed SubPlan, evaluated once | **29.9 ms** |
| `app.is_agency_staff(tenant_id)` | function call per row scanned | **14,300 ms** |

478x. This matters because the 14-second version is the one someone disables at
2am during a launch. Every policy in `0003_policies.sql` is therefore written as
a membership lookup against a set, never as a function call on the candidate
row.

**4. Cross-table policies need `SECURITY DEFINER`, or Postgres refuses to run.**

The policy on `creators` needs to ask about `deals`; the policy on `deals` needs
to ask about `campaigns`. Written as inline `EXISTS` subqueries they re-enter
each other's policies and the query dies with `infinite recursion detected in
policy for relation "deals"`. Each cross-table question is answered by one
`SECURITY DEFINER` function with a pinned `search_path`, which reads base tables
without re-triggering RLS while still deriving everything from the caller's own
memberships.

## Layout

```
supabase/migrations/0001_tenancy.sql    tenants, domains, memberships, claim helpers
supabase/migrations/0002_domain.sql     campaigns, deals, deliverables
supabase/migrations/0003_policies.sql   scope functions, grants, policies, views
supabase/local/00_shim.sql              local-only Supabase role/auth shim
tests/rls_spec.sql                      33 assertions across 5 personas
tests/coverage.sql                      fails the build on an unprotected table
tests/mutation.sh                       proves the suite can fail
tests/bench.sql                         policy-shape benchmark
app/lib/tenant.ts                       host to tenant, membership intersection
app/lib/supabase/server.ts              request-scoped client, service-role guard
app/app/(agency)/deals/                 console page and server actions
app/app/(brand)/portal/page.tsx         brand portal, margin structurally absent
docs/threat-model.md                    what this stops, and what it does not
```

## What this is not

A schema, not a product. There is no billing, no invite flow, no per-tenant
custom-domain issuance against a CDN, and the app layer is enough files to show
the pattern rather than a full console. The parts that are here are the parts
that are expensive to retrofit once real customer data is in the table.
