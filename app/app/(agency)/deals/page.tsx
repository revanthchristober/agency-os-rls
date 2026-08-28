import { createClient } from '@/lib/supabase/server'
import { requireAgencyStaff } from '@/lib/tenant'

export const dynamic = 'force-dynamic'

type AgencyDeal = {
  id: string
  campaign_name: string
  creator_handle: string
  platform: string
  brand_price_cents: number
  creator_cost_cents: number
  margin_cents: number
  margin_pct: number | null
  status: string
}

export default async function AgencyDealsPage() {
  const ctx = await requireAgencyStaff()
  const supabase = await createClient()

  // agency_deals is the only view that carries margin. There is no
  // .eq('tenant_id', ...) here because the view and the policy behind it
  // already constrain the rows; writing the filter twice invites the day the
  // two disagree.
  const { data, error } = await supabase
    .from('agency_deals')
    .select('id, campaign_name, creator_handle, platform, brand_price_cents, creator_cost_cents, margin_cents, margin_pct, status')
    .order('created_at', { ascending: false })
    .limit(100)

  if (error) throw new Error('Could not load deals')
  const deals = (data ?? []) as AgencyDeal[]

  const totalMargin = deals.reduce((sum, d) => sum + d.margin_cents, 0)

  return (
    <main style={{ ['--brand' as string]: ctx.branding.primaryColor }}>
      <header>
        <h1>{ctx.branding.productName} deals</h1>
        <p>
          {deals.length} deals - {money(totalMargin)} margin
        </p>
      </header>

      <table>
        <thead>
          <tr>
            <th>Campaign</th>
            <th>Creator</th>
            <th>Brand pays</th>
            <th>Creator gets</th>
            <th>Margin</th>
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
              <td>{money(deal.brand_price_cents)}</td>
              <td>{money(deal.creator_cost_cents)}</td>
              <td>
                {money(deal.margin_cents)}
                {deal.margin_pct !== null ? ` (${deal.margin_pct}%)` : ''}
              </td>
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
