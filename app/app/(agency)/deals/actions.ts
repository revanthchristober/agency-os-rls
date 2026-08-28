'use server'

import { revalidatePath } from 'next/cache'
import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { requireAgencyStaff } from '@/lib/tenant'

/**
 * A server action is a public HTTP endpoint. Anyone who can reach the app can
 * POST to it with any arguments they like, so every one of them re-derives the
 * caller and the tenant rather than trusting what the form sent.
 *
 * Note what is missing from the input schema: tenant_id. It is never accepted
 * from the client. It comes from the session, and even if this file got it
 * wrong the INSERT policy's WITH CHECK would reject the row.
 */
const CreateDeal = z.object({
  campaignId: z.string().uuid(),
  creatorId: z.string().uuid(),
  brandPriceCents: z.coerce.number().int().min(0),
  creatorCostCents: z.coerce.number().int().min(0),
})

export type ActionResult = { ok: true } | { ok: false; error: string }

export async function createDeal(formData: FormData): Promise<ActionResult> {
  const ctx = await requireAgencyStaff()

  const parsed = CreateDeal.safeParse({
    campaignId: formData.get('campaignId'),
    creatorId: formData.get('creatorId'),
    brandPriceCents: formData.get('brandPriceCents'),
    creatorCostCents: formData.get('creatorCostCents'),
  })
  if (!parsed.success) {
    return { ok: false, error: 'Check the deal figures and try again.' }
  }
  if (parsed.data.creatorCostCents > parsed.data.brandPriceCents) {
    return { ok: false, error: 'Creator cost cannot exceed what the brand pays.' }
  }

  const supabase = await createClient()
  const { error } = await supabase.from('deals').insert({
    tenant_id: ctx.tenantId, // from the session, never from the request body
    campaign_id: parsed.data.campaignId,
    creator_id: parsed.data.creatorId,
    brand_price_cents: parsed.data.brandPriceCents,
    creator_cost_cents: parsed.data.creatorCostCents,
  })

  if (error) {
    // 42501 is the policy refusing the write. Surface a flat message: telling
    // the caller which rule they tripped tells them how the rules are shaped.
    console.error('createDeal failed', { code: error.code, tenant: ctx.tenantId })
    return { ok: false, error: 'That deal could not be created.' }
  }

  revalidatePath('/deals')
  return { ok: true }
}

const UpdateStatus = z.object({
  dealId: z.string().uuid(),
  status: z.enum(['proposed', 'accepted', 'delivered', 'paid', 'cancelled']),
})

export async function updateDealStatus(formData: FormData): Promise<ActionResult> {
  await requireAgencyStaff()

  const parsed = UpdateStatus.safeParse({
    dealId: formData.get('dealId'),
    status: formData.get('status'),
  })
  if (!parsed.success) return { ok: false, error: 'Unknown status.' }

  const supabase = await createClient()

  // No .eq('tenant_id', ...) here, and that is the point: the UPDATE policy
  // already confines this statement to the caller's tenant. Adding a filter in
  // TypeScript would create a second, weaker copy of the rule that can drift.
  const { error } = await supabase
    .from('deals')
    .update({ status: parsed.data.status })
    .eq('id', parsed.data.dealId)

  if (error) return { ok: false, error: 'That deal could not be updated.' }

  revalidatePath('/deals')
  return { ok: true }
}
