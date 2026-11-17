'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, naira, receiptNo } from '@/lib/format'
import { amountSchema, firstError } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import { Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, useLoad, useToast } from '@/components/ui'

interface Pending { id: string; receipt_no: number; total: number; void_reason: string; created_at: string; lines: { name: string; quantity: number }[] }
interface Shift {
  id: string; opened_at: string; closed_at: string | null; opening_float: number; handover_difference: number | null
  expected_cash: number | null; counted_cash: number | null; difference: number | null; cash_left: number | null; cash_removed: number | null
  opening_note: string; closing_note: string; cashier: { full_name: string } | null
}

// shifts links to profiles twice (cashier and closed_by), so the join names the cashier link explicitly.
const SHIFT_COLS = 'id, opened_at, closed_at, opening_float, handover_difference, expected_cash, counted_cash, difference, cash_left, cash_removed, opening_note, closing_note, cashier:profiles!shifts_cashier_id_fkey(full_name)'

export default function ApprovalsPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [voids, open, shifts] = await Promise.all([
      q<Pending[]>(supabase().from('sales').select('id, receipt_no, total, void_reason, created_at, lines:sale_lines(name, quantity)').eq('status', 'void_requested').order('created_at')),
      q<Shift[]>(supabase().from('shifts').select(SHIFT_COLS).is('closed_at', null).order('opened_at')),
      q<Shift[]>(supabase().from('shifts').select(SHIFT_COLS).not('closed_at', 'is', null).order('closed_at', { ascending: false }).limit(15)),
    ])
    return { voids, open, shifts }
  })
  const [busy, setBusy] = useState<string | null>(null)
  const req = useRequestRef()
  const [closing, setClosing] = useState<Shift | null>(null)
  const [form, setForm] = useState({ counted: '', left: '', note: '' })

  async function decide(id: string, approve: boolean) {
    setBusy(id)
    try {
      await q(supabase().rpc('decide_void', { p_sale: id, p_approve: approve }))
      toast(approve ? 'Sale voided' : 'Request rejected; the sale stands')
      reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(null) }
  }

  async function closeForThem() {
    if (!closing) return
    const a = firstError(amountSchema, form.counted === '' ? undefined : form.counted)
    const b = firstError(amountSchema, form.left === '' ? '0' : form.left)
    if (form.counted === '' || a.error) return toast(a.error ?? 'Enter the cash counted in the till', 'error')
    if (b.error) return toast(b.error, 'error')
    if (/[<>]/.test(form.note)) return toast('The note cannot contain < or >', 'error')
    setBusy(closing.id)
    try {
      const details = { p_shift: closing.id, p_counted: a.data, p_left: b.data, p_note: form.note.trim() }
      const r = await q<{ difference: number }>(supabase().rpc('admin_close_shift', { ...details, p_ref: req.refFor(details) }))
      req.reset()
      const d = Number(r.difference)
      toast(d === 0 ? 'Shift closed. The till balances.' : `Shift closed. Till ${d < 0 ? 'short' : 'over'} by ${naira(Math.abs(d))}.`)
      setClosing(null)
      reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(null) }
  }

  return (
    <>
      <PageTitle title="Approvals" hint="Void requests, open tills and shift handovers." />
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

        <h2 className="mb-2 font-bold">Shifts open now</h2>
        {data?.open.length ? (
          <div className="mb-6 space-y-2">
            {data.open.map((s) => (
              <Card key={s.id} className="flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-semibold">{s.cashier?.full_name || 'Cashier'}</p>
                  <p className="tabular text-sm text-neutral-600">Since {dateTime(s.opened_at)} · started with {naira(s.opening_float)}</p>
                  {s.handover_difference ? <p className="tabular text-sm font-semibold text-wrap">Handover {Number(s.handover_difference) < 0 ? 'short' : 'over'} by {naira(Math.abs(Number(s.handover_difference)))}</p> : null}
                </div>
                <Button variant="secondary" size="sm" onClick={() => { setClosing(s); setForm({ counted: '', left: String(Number(s.opening_float)), note: '' }) }}>Close for them</Button>
              </Card>
            ))}
          </div>
        ) : <div className="mb-6"><Empty>No till is open.</Empty></div>}

        <h2 className="mb-2 font-bold">Recent shift closes</h2>
        {data?.shifts.length ? (
          <div className="space-y-2">
            {data.shifts.map((s) => {
              const d = Number(s.difference)
              return (
                <Card key={s.id}>
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <p className="font-semibold">{s.cashier?.full_name || 'Cashier'}</p>
                      <p className="text-sm text-neutral-600">{dateTime(s.opened_at)} to {s.closed_at ? dateTime(s.closed_at) : ''}</p>
                    </div>
                    <p className={`tabular whitespace-nowrap font-bold ${d === 0 ? 'text-ring' : 'text-wrap'}`}>{d === 0 ? '✓ Balanced' : `${d < 0 ? '▼ Short' : '▲ Over'} ${naira(Math.abs(d))}`}</p>
                  </div>
                  <p className="tabular mt-1 text-sm text-neutral-700">
                    Opened with {naira(s.opening_float)} · expected {naira(s.expected_cash)} · counted {naira(s.counted_cash)}
                  </p>
                  <p className="tabular text-sm text-neutral-700">Left in till {naira(s.cash_left)} · handed to admin {naira(s.cash_removed)}</p>
                  {s.handover_difference ? <p className="tabular text-sm font-semibold text-wrap">Handover at opening {Number(s.handover_difference) < 0 ? 'short' : 'over'} by {naira(Math.abs(Number(s.handover_difference)))}</p> : null}
                  {s.closing_note ? <p className="text-sm text-neutral-600">Note: {s.closing_note}</p> : null}
                </Card>
              )
            })}
          </div>
        ) : <Empty>No shifts have been closed yet.</Empty>}
      </Loaded>

      <Modal open={!!closing} onClose={() => setClosing(null)} title={`Close ${closing?.cashier?.full_name || 'this'} shift`}
        footer={<Button className="flex-1" size="lg" busy={busy === closing?.id} onClick={closeForThem}>Close shift</Button>}>
        <p className="text-sm">Use this when a cashier left without closing. Count the till yourself first.</p>
        <Field label="Cash counted in the till (₦)"><NumberInput value={form.counted} onChange={(e) => setForm({ ...form, counted: e.target.value.replace(/[^\d.]/g, '') })} placeholder="0" /></Field>
        <Field label="Cash to leave in the till for the next shift (₦)"><NumberInput value={form.left} onChange={(e) => setForm({ ...form, left: e.target.value.replace(/[^\d.]/g, '') })} placeholder="0" /></Field>
        <Field label="Note (optional)"><Input value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} maxLength={200} placeholder="Amina forgot to close" /></Field>
      </Modal>
    </>
  )
}
