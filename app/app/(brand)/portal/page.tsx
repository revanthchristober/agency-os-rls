import { createClient } from '@/lib/supabase/server'
import { requireTenant } from '@/lib/tenant'
import { notFound } from 'next/navigation'

export const dynamic = 'force-dynamic'

type BrandDeal = {
  id: string
  campaign_name: string
  creator_handle: string
  platform: string
  followers: number
  brand_price_cents: number
  status: string
}

/**
 * The brand portal. The interesting property of this file is what it cannot do:
 * there is no query it could be rewritten to make, and no bug it could contain,
 * that would show a brand the agency's margin. `creator_cost_cents` and
 * `margin_cents` are not granted to this connection's role at all, so asking
 * for them returns a permission error rather than a number.
 */
export default async function BrandPortalPage() {
  const ctx = await requireTenant()
  if (ctx.role !== 'brand') notFound()

  const supabase = await createClient()

  const { data, error } = await supabase
    .from('brand_deals')
    .select('id, campaign_name, creator_handle, platform, followers, brand_price_cents, status')
    .order('created_at', { ascending: false })

  if (error) throw new Error('Could not load campaign')
  const deals = (data ?? []) as BrandDeal[]

  const committed = deals.reduce((sum, d) => sum + d.brand_price_cents, 0)

  return (
    <main style={{ ['--brand' as string]: ctx.branding.primaryColor }}>
      <header>
        <h1>{ctx.branding.productName}</h1>
        <p>
          {deals.length} placements - {money(committed)} committed
        </p>
      </header>

      <table>
        <thead>
          <tr>
            <th>Campaign</th>
            <th>Creator</th>
            <th>Audience</th>
            <th>Price</th>
            <th>Status</th>
          </tr>
        </thead>
        <tbody>
          {deals.map((deal) => (
            <tr key={deal.id}>
              <td>{deal.campaign_name}</td>
              <td>
                {deal.creator_handle} <span>{deal.platform}</span>
              </td>
              <td>{new Intl.NumberFormat('en-US').format(deal.followers)}</td>
              <td>{money(deal.brand_price_cents)}</td>
              <td>{deal.status}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </main>
  )
}

function money(cents: number): string {
  return new Intl.NumberFormat('en-US', {
    style: 'currency',
    currency: 'USD',
    maximumFractionDigits: 0,
  }).format(cents / 100)
}
