import { createServerClient } from '@supabase/ssr'
import { cookies } from 'next/headers'

/**
 * Request-scoped Supabase client. Every query made through it carries the
 * caller's JWT, which means Postgres decides what comes back, not this file.
 *
 * There is no `tenantId` parameter anywhere in this module on purpose. The
 * moment application code can choose a tenant, application code becomes the
 * thing standing between two customers' data, and application code has bugs.
 */
export async function createClient() {
  // Next 15: cookies() is async.
  const cookieStore = await cookies()

  return createServerClient(
    requireEnv('NEXT_PUBLIC_SUPABASE_URL'),
    requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY'),
    {
      cookies: {
        getAll() {
          return cookieStore.getAll()
        },
        setAll(cookiesToSet) {
          try {
            for (const { name, value, options } of cookiesToSet) {
              cookieStore.set(name, value, options)
            }
          } catch {
            // Called from a Server Component, where cookies are read-only.
            // Session refresh is handled in middleware, so this is safe to
            // swallow here and nowhere else.
          }
        },
      },
    },
  )
}

/**
 * BYPASSRLS. Trusted server-side jobs only: billing rollups, the pricing
 * benchmark aggregator, tenant provisioning.
 *
 * The throw below is not defensive styling. A service-role key that reaches a
 * client bundle is a full database compromise across every tenant at once, and
 * the usual way it gets there is an innocuous-looking import from a file that
 * later grows a `'use client'` directive.
 */
export function createServiceRoleClient() {
  if (typeof window !== 'undefined') {
    throw new Error('createServiceRoleClient() was imported into client code')
  }
  const { createClient: createRawClient } = require('@supabase/supabase-js')
  return createRawClient(
    requireEnv('NEXT_PUBLIC_SUPABASE_URL'),
    requireEnv('SUPABASE_SERVICE_ROLE_KEY'),
    { auth: { persistSession: false, autoRefreshToken: false } },
  )
}

function requireEnv(name: string): string {
  const value = process.env[name]
  if (!value) throw new Error(`Missing required environment variable ${name}`)
  return value
}
