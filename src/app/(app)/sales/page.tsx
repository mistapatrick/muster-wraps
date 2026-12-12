'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { addDays, errorText, naira, receiptNo, timeOnly, today } from '@/lib/format'
import type { SaleReceipt, Settings } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, PageTitle, PrintArea, q, useLoad, useToast } from '@/components/ui'
import Receipt from '@/components/Receipt'
import { useProfile } from '@/components/AppShell'

export default function SalesPage() {
  const toast = useToast()
  const profile = useProfile()
  const isAdmin = profile.role === 'admin' || profile.role === 'super_admin'
  const [day, setDay] = useState(today())
  const { data, loading, error, reload } = useLoad(async () => {
    // Kaduna is UTC+1 all year, so a local day runs from 23:00 UTC the day before.
    const from = new Date(day + 'T00:00:00+01:00').toISOString()
    const to = new Date(addDays(day, 1) + 'T00:00:00+01:00').toISOString()
    const [sales, settings] = await Promise.all([
      q<(SaleReceipt & { debtors?: { name: string } | null })[]>(supabase().from('sales')
        .select('id, receipt_no, total, payment_method, amount_tendered, change_due, status, void_reason, created_at, discount, discount_reason, debtors(name), lines:sale_lines(name, quantity, unit_price, line_total, discount, portion)')
        .gte('created_at', from).lt('created_at', to).order('receipt_no', { ascending: false }).limit(500)),
      q<Settings>(supabase().from('settings').select('business_name, address, phone, receipt_footer').eq('id', 1).single()),
    ])
    return { sales: sales.map((s) => ({ ...s, debtor: s.debtors?.name ?? null })), settings }
  }, [day])
  const [view, setView] = useState<SaleReceipt | null>(null)
  const [reason, setReason] = useState('')
  const [asking, setAsking] = useState(false)
  const [busy, setBusy] = useState(false)

  const live = (data?.sales ?? []).filter((s) => s.status !== 'void')
  const total = live.reduce((s, x) => s + Number(x.total), 0)

  async function requestVoid() {
    if (!view) return
    setBusy(true)
    try {
      await q(supabase().rpc('request_void', { p_sale: view.id, p_reason: reason }))
      toast('Void request sent to the admin')
      setAsking(false); setView(null); setReason('')
      reload()
    } catch (e) {
      toast(errorText(e), 'error')
    } finally { setBusy(false) }
  }

  return (
    <>
      <PageTitle title={isAdmin ? 'Sales' : "Today's Sales"} hint={`${live.length} sale${live.length === 1 ? '' : 's'} · ${naira(total)}`}
        action={isAdmin ? <Input type="date" value={day} max={today()} onChange={(e) => e.target.value && setDay(e.target.value)} className="w-40" aria-label="Day" /> : undefined} />
      <Loaded loading={loading} error={error} reload={reload}>
        {data?.sales.length ? (
          <div className="space-y-2">
            {data.sales.map((s) => (
              <Card key={s.id} onClick={() => setView(s)} className="flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-semibold">{receiptNo(s.receipt_no)} <span className="font-normal text-neutral-500">· {timeOnly(s.created_at)}</span></p>
                  <p className="truncate text-sm text-neutral-600">{s.lines.map((l) => (l.name.startsWith(' ') ? l.name.trim() : `${l.quantity} ${l.name}`)).join(', ')}{Number(s.discount ?? 0) > 0 ? ` · less ${naira(s.discount)} (${s.discount_reason})` : ''}</p>
                </div>
                <div className="text-right">
                  <p className={`tabular text-lg font-bold ${s.status === 'void' ? 'text-neutral-400 line-through' : ''}`}>{naira(s.total)}</p>
                  {s.status === 'void' ? <Badge tone="bad">Void</Badge> : s.status === 'void_requested' ? <Badge tone="warn">Void requested</Badge> : <Badge tone={s.payment_method === 'credit' ? 'warn' : 'neutral'}>{s.payment_method === 'credit' ? `CREDIT · ${s.debtor ?? ''}` : s.payment_method.toUpperCase()}</Badge>}
                </div>
              </Card>
            ))}
          </div>
        ) : <Empty>No sales recorded {day === today() ? 'yet today' : 'on this day'}.</Empty>}
      </Loaded>

      <Modal open={!!view && !asking} onClose={() => setView(null)} title={view ? receiptNo(view.receipt_no) : ''}
        footer={<>
          {view?.status === 'completed' ? <Button variant="danger" onClick={() => setAsking(true)}>Request void</Button> : null}
          <Button variant="dark" className="flex-1" onClick={() => window.print()}>Print receipt</Button>
        </>}>
        {view && data ? <div className="rounded-xl border border-neutral-200 py-2"><Receipt sale={view} settings={data.settings} /></div> : null}
        {view?.void_reason ? <p className="text-sm text-neutral-600">Void reason: {view.void_reason}</p> : null}
      </Modal>
      <Modal open={asking} onClose={() => setAsking(false)} title="Request void"
        footer={<Button variant="danger" className="flex-1" busy={busy} onClick={requestVoid} disabled={reason.trim().length < 3}>Send to admin</Button>}>
        <p className="text-sm">The sale stays on record. The admin decides whether to void it.</p>
        <Field label="Reason"><Input value={reason} onChange={(e) => setReason(e.target.value)} maxLength={200} placeholder="Wrong item entered" /></Field>
      </Modal>
      {view && data ? <PrintArea page="receipt"><Receipt sale={view} settings={data.settings} /></PrintArea> : null}
    </>
  )
}
