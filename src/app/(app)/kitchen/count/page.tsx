'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, num } from '@/lib/format'
import { amountSchema, firstError } from '@/lib/schemas'
import type { Prepared } from '@/lib/types'
import { Button, Card, Empty, Loaded, NumberInput, PageTitle, q, useLoad, useToast } from '@/components/ui'
import KitchenTabs from '@/components/KitchenTabs'

/** End of day: count what is really left, so tomorrow starts from the right number. */
export default function KitchenCountPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(() => q<Prepared[]>(supabase().rpc('prepared_balances')))
  const [counts, setCounts] = useState<Record<string, string>>({})
  const [busy, setBusy] = useState(false)
  const items = (data ?? []).filter((p) => p.on_menu || p.kind === 'resale' || Number(p.ready_qty) !== 0)
  const entered = items.filter((p) => (counts[p.id] ?? '') !== '')

  async function save() {
    if (!entered.length) return toast('Enter at least one count', 'error')
    for (const p of entered) {
      const r = firstError(amountSchema, counts[p.id])
      if (r.error) return toast(`${p.name}: ${r.error}`, 'error')
    }
    setBusy(true)
    let changed = 0
    try {
      for (const p of entered) {
        const d = await q<number>(supabase().rpc('count_prepared', { p_recipe: p.id, p_counted: Number(counts[p.id]), p_note: 'End of day count' }))
        if (Number(d) !== 0) changed++
      }
      toast(changed ? `Saved. ${changed} item${changed === 1 ? '' : 's'} corrected; the admin will see the difference.` : 'Saved. Every count matched.')
      setCounts({}); reload()
    } catch (e) { toast(errorText(e) + ' Counts saved before this item are kept.', 'error'); reload() } finally { setBusy(false) }
  }

  return (
    <>
      <KitchenTabs />
      <div className="max-w-xl">
        <PageTitle title="End of Day Count" hint="Count the food still good to sell tomorrow and the drinks still with the cashier. Leave a box empty to skip it. Anything thrown away goes under Spoiled first." />
        <Loaded loading={loading} error={error} reload={reload}>
          {items.length ? (
            <div className="space-y-2">
              {items.map((p) => {
                const v = counts[p.id] ?? ''
                const diff = v !== '' ? Number(v) - Number(p.ready_qty) : null
                return (
                  <Card key={p.id} className="flex items-center gap-3">
                    <div className="min-w-0 flex-1">
                      <p className="font-semibold leading-tight">{p.name}</p>
                      <p className="tabular text-xs text-neutral-600">App says {num(Number(p.ready_qty))} {p.yield_unit}</p>
                      {diff != null && diff !== 0 ? <p className={`tabular text-xs font-semibold ${diff < 0 ? 'text-wrap' : 'text-ring'}`}>{diff < 0 ? 'Missing' : 'Extra'} {num(Math.abs(diff))}</p> : null}
                    </div>
                    <NumberInput className="w-28 text-right" value={v} placeholder="Count" aria-label={`Count of ${p.name}`}
                      onChange={(e) => setCounts((c) => ({ ...c, [p.id]: e.target.value.replace(/[^\d.]/g, '') }))} />
                  </Card>
                )
              })}
              <Button size="lg" className="w-full" busy={busy} onClick={save}>Save count ({entered.length})</Button>
            </div>
          ) : <Empty>Nothing to count yet.</Empty>}
        </Loaded>
      </div>
    </>
  )
}
