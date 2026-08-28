# Threat model

Scope: a shared-database, shared-schema multi-tenant back office where agencies,
their brand clients, and their creators all hold logins against the same rows.

## Assets, in the order a customer would care

1. **Margin.** What the agency pays a creator versus what it charges the brand.
   A leak here does not need to be exploited to be fatal; a brand seeing it once
   ends the commercial relationship.
2. **Roster.** Which creators an agency represents, and on what terms. This is
   the agency's book of business and it is directly useful to a competitor.
3. **Deal flow.** Campaigns, prices, and status across tenants.
4. **Contact and identity data** attached to memberships.

## Boundaries

| Boundary | Enforced by | Asserted in |
| --- | --- | --- |
| Tenant A vs tenant B | RLS on all 9 tables, `FORCE`d | `rls_spec.sql`, tenant isolation |
| Agency vs its own brand client | `deals_select` + `brand_deals` view | margin section |
| Agency vs its own creator | `deals_select` + `creator_deals` view | creator section |
| Brand vs another brand, same agency | `brand_campaign_scope()` | margin section |
| Money columns vs everyone but staff | column grants, not RLS | `coverage.sql` |
| Anonymous vs everything but branding | grants to `anon` | anonymous section |

## Attacks considered

**Forged or stale JWT claims.** The token is signed, so an attacker cannot mint
one, but a legitimate token can carry stale or self-issued claims: an old tenant,
a role that was revoked, or anything the user wrote into `user_metadata`, which
is user-writable by design in Supabase. Mitigation: no authorization decision
reads a claim other than `sub`. Tenant and role both come from `memberships`.
Asserted with a forged `tenant_id` + `app_metadata.role: owner` token that
returns zero rows.

**Client-supplied `tenant_id` on write.** The mass-assignment case: post a
create-deal action with someone else's tenant. Mitigated twice: server actions
never read `tenant_id` from input, and every INSERT/UPDATE policy has a `WITH
CHECK` that rejects the row regardless. Asserted.

**Host header manipulation.** `northlight.agencyos.app` versus a spoofed Host
for another tenant. The host is only ever used to narrow: it resolves to a
tenant, which is then intersected with the caller's memberships. A non-member
gets `notFound()`, not a redirect, because a redirect confirms the tenant exists
and turns the login page into a customer-list oracle.

**`select *` in the brand portal.** The realistic accident, not an attack. A
developer adds a column to a query, or a generated type pulls the whole row.
Mitigated by column grants: the money columns are not readable by the role the
browser session runs as, so the query errors rather than rendering. Asserted
against both the view and the base table.

**Policy recursion turning into a workaround.** When cross-table policies
deadlock with `infinite recursion detected in policy`, the tempting fix under
deadline pressure is to disable RLS on the table and filter in application code.
The `SECURITY DEFINER` scope functions exist so that fix is never needed, and
`coverage.sql` fails the build if a table ends up without RLS anyway.

**Slow policies getting disabled.** See the benchmark: the naive spelling is
478x slower. A policy that makes the deals page take 14 seconds gets removed, so
performance is treated as part of the control rather than a follow-up ticket.

**Service-role key leaking to the browser.** `service_role` holds `BYPASSRLS`;
one leaked key is every tenant at once. `createServiceRoleClient()` throws if
evaluated in a browser context, and the key is read from a non-`NEXT_PUBLIC_`
variable so it cannot be inlined into a client bundle by accident.

## Explicitly out of scope here

- **Storage.** Supabase Storage has its own policy language; media kits and
  campaign proof assets need the same tenant scoping applied to buckets, and
  none of it is in this repo.
- **Realtime.** Subscriptions respect RLS only when configured to; an unscoped
  channel is a live cross-tenant feed.
- **Backups, exports, and the pricing benchmark job.** Anything running as
  `service_role` is outside every boundary above by construction. Aggregate
  benchmark data derived across tenants also needs a k-anonymity threshold
  before it is shown to anyone, or the benchmark becomes a way to read a
  competitor's rate card.
- **Audit trail.** No `who read what` log. For a product whose sensitive asset
  is margin, that is the next thing worth building.
- **Rate limiting and enumeration timing.** `notFound()` for a non-member is
  correct, but response timing still differs measurably between a host that does
  not exist and one the caller cannot access.
