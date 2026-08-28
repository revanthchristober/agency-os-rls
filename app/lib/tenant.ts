import { notFound, redirect } from 'next/navigation'
import { headers } from 'next/headers'
import { createClient } from '@/lib/supabase/server'

export type MemberRole =
  | 'owner'
  | 'agency_admin'
  | 'agency_member'
  | 'brand'
  | 'creator'

export type TenantContext = {
  tenantId: string
  slug: string
  role: MemberRole
  branding: { productName: string; primaryColor: string; logoUrl: string | null }
}

/**
 * Resolves the white-label host to a tenant and confirms the signed-in user
 * belongs to it.
 *
 * The host is attacker-controlled input. It is used to *narrow* what the user
 * may see, never to grant. Two rules follow from that:
 *
 *  1. The tenant is looked up from the host, then intersected with the user's
 *     own memberships. A user who is a member of nothing sees nothing, whatever
 *     Host header they send.
 *  2. A signed-in user visiting a tenant they do not belong to gets a 404, not
 *     a redirect to their own workspace. A redirect confirms the tenant exists
 *     and turns the login page into a customer-list oracle for competitors.
 */
export async function requireTenant(): Promise<TenantContext> {
  const supabase = await createClient()
  const host = normalizeHost((await headers()).get('host'))

  // getUser() revalidates the JWT with the auth server. getSession() only
  // decodes the cookie, which is why it must not be trusted for authorization.
  const {
    data: { user },
  } = await supabase.auth.getUser()
  if (!user) redirect('/login')

  const { data: domain } = await supabase
    .from('tenant_domains')
    .select('tenant_id')
    .eq('domain', host)
    .maybeSingle()

  if (!domain) notFound()

  const { data: membership } = await supabase
    .from('memberships')
    .select('tenant_id, role, tenants(slug), tenant_branding(product_name, primary_color, logo_url)')
    .eq('tenant_id', domain.tenant_id)
    .eq('user_id', user.id)
    .maybeSingle()

  // Not a member of the tenant that owns this host. Indistinguishable from a
  // host that does not exist, by design.
  if (!membership) notFound()

  const tenant = first(membership.tenants)
  const branding = first(membership.tenant_branding)

  return {
    tenantId: membership.tenant_id,
    slug: tenant?.slug ?? '',
    role: membership.role as MemberRole,
    branding: {
      productName: branding?.product_name ?? 'Agency OS',
      primaryColor: branding?.primary_color ?? '#111111',
      logoUrl: branding?.logo_url ?? null,
    },
  }
}

const AGENCY_ROLES: MemberRole[] = ['owner', 'agency_admin', 'agency_member']

export async function requireAgencyStaff(): Promise<TenantContext> {
  const ctx = await requireTenant()
  if (!AGENCY_ROLES.includes(ctx.role)) notFound()
  return ctx
}

/**
 * Public, pre-login branding lookup. `anon` may read verified hosts only, which
 * is the single row of tenant data that exists before authentication.
 */
export async function brandingForHost(host: string | null) {
  const supabase = await createClient()
  const { data } = await supabase
    .from('tenant_domains')
    .select('tenant_id, tenant_branding(product_name, primary_color, logo_url)')
    .eq('domain', normalizeHost(host))
    .not('verified_at', 'is', null)
    .maybeSingle()

  return data ? first(data.tenant_branding) : null
}

function normalizeHost(host: string | null): string {
  // Strip the port, lowercase, drop a trailing dot. A Host header of
  // "Northlight.AgencyOS.app:3000" and "northlight.agencyos.app" must resolve
  // to the same row or the lookup becomes a bypass.
  return (host ?? '').split(':')[0]!.trim().toLowerCase().replace(/\.$/, '')
}

// PostgREST returns an embedded one-to-one relation as either an object or a
// single-element array depending on how it infers the relationship.
function first<T>(relation: T | T[] | null): T | null {
  if (relation === null) return null
  return Array.isArray(relation) ? (relation[0] ?? null) : relation
}
