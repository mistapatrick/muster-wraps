'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, naira, timeOnly } from '@/lib/format'
import { amountSchema, firstError } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import { Button, Card, Field, Input, NumberInput, q, useToast } from './ui'

export interface ShiftSummary {
  open: boolean
  opened_at?: string
  opening_float?: number
  expected_float?: number | null
  handover_difference?: number | null
  handover_from?: string | null
  sales_count?: number
  transport_paid?: number
  attendance_done?: boolean
  total?: number
  cash?: number
  transfer?: number
  pos?: number
  credit?: number
  repayments_cash?: number
  repayments_other?: number
  last_close?: { cashier: string; closed_at: string; cash_left: number } | null
  others_open?: { cashier: string; opened_at: string }[]
}

interface Opened { opening_float: number; expected_float: number | null; handover_difference: number | null; handover_from: string | null }

/**
 * Start of shift: the cashier counts the cash already in the till (the float).
 * When the previous cashier recorded what they left, the two figures are compared: that is the handover.
 */
export default function OpenShift({ summary, onOpened }: { summary: ShiftSummary; onOpened: () => void }) {
  const toast = useToast()
  const req = useRequestRef()
  const [counted, setCounted] = useState('')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const last = summary.last_close ?? null
  const others = summary.others_open ?? []
  const diff = last && counted !== '' ? Number(counted) - Number(last.cash_left) : null

  async function open() {
    const r = firstError(amountSchema, counted === '' ? undefined : counted)
    if (counted === '' || r.error) return toast(r.error ?? 'Count the cash in the till first. Enter 0 if it is empty.', 'error')
    if (/[<>]/.test(note)) return toast('The note cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_float: r.data, p_note: note.trim() }
      const res = await q<Opened>(supabase().rpc('open_shift', { ...details, p_ref: req.refFor(details) }))
      req.reset()
      const d = Number(res.handover_difference ?? 0)
      toast(d === 0 ? 'Shift opened. You can start selling.' : `Shift opened. The ${naira(Math.abs(d))} ${d < 0 ? 'shortage' : 'surplus'} on handover has been sent to the admin.`)
      onOpened()
    } catch (e) {
      toast(errorText(e), 'error')
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="max-w-xl space-y-4">
      <div>
        <h1 className="text-xl font-bold md:text-2xl">Open Shift</h1>
        <p className="mt-0.5 text-sm text-neutral-600">Count the cash in the till before your first sale.</p>
      </div>

      {last ? (
        <Card className="border-brand bg-orange-50">
          <p className="text-sm font-semibold">Handover from {last.cashier || 'the last cashier'}</p>
          <p className="text-sm text-neutral-700">Closed {dateTime(last.closed_at)}. They left <b className="tabular">{naira(last.cash_left)}</b> in the till.</p>
          <p className="mt-1 text-xs text-neutral-600">Count it yourself. Do not just copy their figure.</p>
        </Card>
      ) : (
        <Card><p className="text-sm text-neutral-700">No handover is waiting. Count whatever cash is in the till, even if it is 0.</p></Card>
      )}

      {others.length ? (
        <p className="rounded-xl bg-amber-50 p-3 text-sm text-amber-900">
          {others.map((o) => `${o.cashier || 'Another user'} (open since ${timeOnly(o.opened_at)})`).join(', ')} still {others.length === 1 ? 'has a shift' : 'have shifts'} open.
          {' '}If they have left, ask the admin to close it from Approvals before you count.
        </p>
      ) : null}

      <Field label="Cash counted in the till (₦)" hint="Notes and coins only. Do not include transfers or POS.">
        <NumberInput value={counted} onChange={(e) => setCounted(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" />
      </Field>

      {diff != null ? (
        <p className={`rounded-xl p-3 text-sm font-semibold ${diff === 0 ? 'bg-green-50 text-ring' : 'bg-red-50 text-wrap'}`}>
          {diff === 0 ? '✓ Matches the handover' : `${diff < 0 ? '▼' : '▲'} ${naira(Math.abs(diff))} ${diff < 0 ? 'less' : 'more'} than was handed over. Count again; if it is still different, open the shift and the admin will see it.`}
        </p>
      ) : null}

      <Field label="Note (optional)">
        <Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Received the till from Amina" />
      </Field>

      <Button size="lg" className="w-full" busy={busy} disabled={counted === ''} onClick={open}>Open Shift</Button>
    </div>
  )
}
