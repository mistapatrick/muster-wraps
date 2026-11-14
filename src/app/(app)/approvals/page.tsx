'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, naira, receiptNo } from '@/lib/format'
import { Button, Card, Empty, Loaded, PageTitle, q, useLoad, useToast } from '@/components/ui'

interface Pending { id: string; receipt_no: number; total: number; void_reason: string; created_at: string; lines: { name: string; quantity: number }[] }
interface Shift { id: string; closed_at: string; expected_cash: number; counted_cash: number; difference: number; cashier: { full_name: string } | null }

export default function ApprovalsPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [voids, shifts] = await Promise.all([
      q<Pending[]>(supabase().from('sales').select('id, receipt_no, total, void_reason, created_at, lines:sale_lines(name, quantity)').eq('status', 'void_requested').order('created_at')),
      q<Shift[]>(supabase().from('shifts').select('id, closed_at, expected_cash, counted_cash, difference, cashier:profiles(full_name)').not('closed_at', 'is', null).order('closed_at', { ascending: false }).limit(15)),
    ])
    return { voids, shifts }
  })
  const [busy, setBusy] = useState<string | null>(null)

  async function decide(id: string, approve: boolean) {
    setBusy(id)
    try {
      await q(supabase().rpc('decide_void', { p_sale: id, p_approve: approve }))
      toast(approve ? 'Sale voided' : 'Request rejected; the sale stands')
      reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(null) }
  }

  return (
    <>
      <PageTitle title="Approvals" hint="Void requests and till differences." />
      <Loaded loading={loading} error={error} reload={reload}>
        <h2 className="mb-2 font-bold">Void requests</h2>
        {data?.voids.length ? (
          <div className="mb-6 space-y-2">
            {data.voids.map((v) => (
              <Card key={v.id}>
                <div className="flex items-start justify-between gap-2">
                  <div>
                    <p className="font-semibold">{receiptNo(v.receipt_no)} <span className="font-normal text-neutral-500">· {dateTime(v.created_at)}</span></p>
                    <p className="text-sm text-neutral-600">{v.lines.map((l) => `${l.quantity} ${l.name}`).join(', ')}</p>
                    <p className="mt-1 text-sm">Reason: <b>{v.void_reason}</b></p>
                  </div>
                  <p className="tabular text-lg font-bold">{naira(v.total)}</p>
                </div>
                <div className="mt-3 flex gap-2">
                  <Button variant="secondary" className="flex-1" busy={busy === v.id} onClick={() => decide(v.id, false)}>Reject</Button>
                  <Button variant="danger" className="flex-1" busy={busy === v.id} onClick={() => decide(v.id, true)}>Approve void</Button>
                </div>
              </Card>
            ))}
          </div>
        ) : <div className="mb-6"><Empty>No void requests are waiting.</Empty></div>}

        <h2 className="mb-2 font-bold">Recent shift closes</h2>
        {data?.shifts.length ? (
          <div className="space-y-2">
            {data.shifts.map((s) => {
              const d = Number(s.difference)
              return (
                <Card key={s.id} className="flex items-center justify-between gap-3">
                  <div>
                    <p className="font-semibold">{s.cashier?.full_name || 'Cashier'}</p>
                    <p className="tabular text-sm text-neutral-600">{dateTime(s.closed_at)} · expected {naira(s.expected_cash)}, counted {naira(s.counted_cash)}</p>
                  </div>
                  <p className={`tabular whitespace-nowrap font-bold ${d === 0 ? 'text-ring' : 'text-wrap'}`}>{d === 0 ? '✓ Balanced' : `${d < 0 ? '▼ Short' : '▲ Over'} ${naira(Math.abs(d))}`}</p>
                </Card>
              )
            })}
          </div>
        ) : <Empty>No shifts have been closed yet.</Empty>}
      </Loaded>
    </>
  )
}
