'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, naira } from '@/lib/format'
import { amountSchema, firstError } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import { Button, Card, Field, Input, Loaded, NumberInput, PageTitle, q, Row, useLoad, useToast } from '@/components/ui'
import OpenShift, { type ShiftSummary } from '@/components/OpenShift'
import { signOut, useProfile } from '@/components/AppShell'

interface Closed { opening_float: number; expected_cash: number; counted_cash: number; difference: number; cash_left: number; cash_removed: number }

export default function ShiftPage() {
  const toast = useToast()
  const profile = useProfile()
  const req = useRequestRef()
  const { data, loading, error, reload } = useLoad(() => q<ShiftSummary>(supabase().rpc('shift_summary')))
  const [counted, setCounted] = useState('')
  const [left, setLeft] = useState<string | null>(null)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [closed, setClosed] = useState<Closed | null>(null)

  // Default float for the next shift = the float this shift started with.
  const leftValue = left ?? (data?.open ? String(Number(data.opening_float ?? 0)) : '0')
  const toAdmin = counted !== '' ? Number(counted) - Number(leftValue || 0) : null

  async function close() {
    const a = firstError(amountSchema, counted === '' ? undefined : counted)
    const b = firstError(amountSchema, leftValue === '' ? '0' : leftValue)
    if (counted === '' || a.error) return toast(a.error ?? 'Enter the cash you counted', 'error')
    if (b.error) return toast(b.error, 'error')
    if (Number(b.data) > Number(a.data)) return toast('Cash left in the till cannot be more than the cash you counted', 'error')
    if (/[<>]/.test(note)) return toast('The note cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_counted: a.data, p_left: b.data, p_note: note.trim() }
      setClosed(await q<Closed>(supabase().rpc('close_shift', { ...details, p_ref: req.refFor(details) })))
      req.reset()
    } catch (e) {
      toast(errorText(e), 'error')
    } finally { setBusy(false) }
  }

  if (closed) {
    const d = Number(closed.difference)
    return (
      <div className="max-w-xl">
        <PageTitle title="Shift closed" />
        <Card>
          <Row label="Cash expected in the till" value={naira(closed.expected_cash)} />
          <Row label="Cash counted" value={naira(closed.counted_cash)} />
          <Row label={d === 0 ? 'Difference' : d > 0 ? 'Over' : 'Short'} value={naira(Math.abs(d))} bold tone={d === 0 ? 'good' : 'bad'} />
        </Card>
        <Card className="mt-3 border-brand bg-orange-50">
          <p className="font-semibold">Handover</p>
          <Row label="Leave in the till for the next shift" value={naira(closed.cash_left)} bold />
          <Row label="Hand to the admin" value={naira(closed.cash_removed)} bold />
        </Card>
        <p className="my-4 text-sm text-neutral-600">{d === 0 ? 'The till balances. Well done.' : 'The admin has been notified of the difference.'}</p>
        <Button variant="dark" size="lg" className="w-full" onClick={() => (profile.role === 'cashier' ? signOut() : (setClosed(null), setCounted(''), setLeft(null), setNote(''), reload()))}>
          {profile.role === 'cashier' ? 'Sign out' : 'Done'}
        </Button>
      </div>
    )
  }

  return (
    <Loaded loading={loading} error={error} reload={reload}>
      {data && !data.open ? <OpenShift summary={data} onOpened={reload} /> : null}
      {data?.open ? (
        <div className="max-w-xl space-y-4">
          <PageTitle title="Close Shift" hint="At the end of your shift: count the cash, decide what stays in the till, hand the rest to the admin." />
          <Card>
            <p className="mb-2 text-sm text-neutral-600">Shift opened {data.opened_at ? dateTime(data.opened_at) : ''}</p>
            <Row label="Cash in the till when you opened" value={naira(data.opening_float)} />
            {data.handover_difference ? <Row label="Handover difference at opening" value={naira(data.handover_difference)} tone="bad" /> : null}
            <Row label="Sales recorded" value={String(data.sales_count ?? 0)} />
            <Row label="Transfer" value={naira(data.transfer)} indent />
            <Row label="POS" value={naira(data.pos)} indent />
            {Number(data.credit ?? 0) > 0 ? <Row label="On credit (no money received)" value={naira(data.credit)} indent /> : null}
            {Number(data.repayments_cash ?? 0) > 0 ? <Row label="Debt payments in cash (in the till)" value={naira(data.repayments_cash)} indent /> : null}
            {Number(data.repayments_other ?? 0) > 0 ? <Row label="Debt payments by transfer or POS" value={naira(data.repayments_other)} indent /> : null}
          </Card>
          <Field label="1. Cash counted in the till now (₦)" hint="Count everything in the till, including the float you started with and any cash debtors paid. The app compares it after you submit.">
            <NumberInput value={counted} onChange={(e) => setCounted(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" />
          </Field>
          <Field label="2. Cash to leave in the till for the next shift (₦)" hint="Usually the same float you started with, so the next cashier has change.">
            <NumberInput value={leftValue} onChange={(e) => setLeft(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" />
          </Field>
          {toAdmin != null ? (
            <p className={`rounded-xl p-3 text-sm font-semibold ${toAdmin < 0 ? 'bg-red-50 text-wrap' : 'bg-orange-50'}`}>
              {toAdmin < 0 ? 'You cannot leave more than you counted.' : <>3. Hand <span className="tabular">{naira(toAdmin)}</span> to the admin.</>}
            </p>
          ) : null}
          <Field label="Note (optional)"><Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Gave ₦48,000 to Mrs Yahaya in an envelope" /></Field>
          <Button size="lg" className="w-full" busy={busy} disabled={counted === '' || (toAdmin != null && toAdmin < 0)} onClick={close}>Close Shift</Button>
        </div>
      ) : null}
    </Loaded>
  )
}
