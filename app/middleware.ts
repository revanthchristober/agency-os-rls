import { NextResponse, type NextRequest } from 'next/server'
import { createServerClient } from '@supabase/ssr'

/**
 * Two jobs, in this order:
 *
 *  1. Refresh the Supabase session so Server Components always see a live JWT.
 *     Server Components cannot write cookies, so if this does not happen here
 *     it does not happen at all and users get logged out mid-session.
 *  2. Attach the resolved host to a request header for logging and for the
 *     branding fetch on the login page.
 *
 * What it deliberately does NOT do is authorize anything. Middleware runs on
 * the edge, before the route knows what it is rendering, and a check written
 * here is one `matcher` typo away from silently not running. Authorization
 * lives in the database.
 */
export async function middleware(request: NextRequest) {
  let response = NextResponse.next({ request })

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll()
        },
        setAll(cookiesToSet) {
          for (const { name, value } of cookiesToSet) {
            request.cookies.set(name, value)
          }
          response = NextResponse.next({ request })
          for (const { name, value, options } of cookiesToSet) {
            response.cookies.set(name, value, options)
          }
        },
      },
    },
  )

  // Do not remove: this call is what refreshes the token.
  await supabase.auth.getUser()

  const host = (request.headers.get('host') ?? '').split(':')[0]!.toLowerCase()
  response.headers.set('x-tenant-host', host)

  return response
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)'],
}
