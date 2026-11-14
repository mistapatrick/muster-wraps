'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, naira } from '@/lib/format'
import { Button, Card, Empty, Field, Loaded, NumberInput, PageTitle, q, Row, useLoad, useToast } from '@/components/ui'
import { signOut, useProfile } from '@/components/AppShell'

interface Summary { open: boolean; opened_at?: string; sales_count?: number; total?: number; cash?: number; transfer?: number; pos?: number }
interface Closed { expected_cash: number; counted_cash: number; difference: number }

export default function ShiftPage() {
  const toast = useToast()
  const profile = useProfile()
  const { data, loading, error, reload } = useLoad(() => q<Summary>(supabase().rpc('shift_summary')))
  const [counted, setCounted] = useState('')
  const [busy, setBusy] = useState(false)
  const [closed, setClosed] = useState<Closed | null>(null)

  async function close() {
    setBusy(true)
    try {
      setClosed(await q<Closed>(supabase().rpc('close_shift', { p_counted: Number(counted) })))
    } catch (e) {
      toast(errorText(e), 'error')
    } finally { setBusy(false) }
  }

  if (closed) {
    const d = Number(closed.difference)
    return (
      <>
        <PageTitle title="Shift closed" />
        <Card>
          <Row label="Cash expected" value={naira(closed.expected_cash)} />
          <Row label="Cash counted" value={naira(closed.counted_cash)} />
          <Row label={d === 0 ? 'Difference' : d > 0 ? 'Over' : 'Short'} value={naira(Math.abs(d))} bold tone={d === 0 ? 'good' : 'bad'} />
        </Card>
        <p className="my-4 text-sm text-neutral-600">{d === 0 ? 'The till balances. Well done.' : 'The admin has been notified of the difference.'}</p>
        <Button variant="dark" size="lg" className="w-full" onClick={() => (profile.role === 'cashier' ? signOut() : (setClosed(null), setCounted(''), reload()))}>
          {profile.role === 'cashier' ? 'Sign out' : 'Done'}
        </Button>
      </>
    )
  }

  return (
    <>
      <PageTitle title="Close Shift" hint="Count the cash in the till, then enter the amount." />
      <Loaded loading={loading} error={error} reload={reload}>
        {data?.open ? (
          <div className="space-y-4">
            <Card>
              <p className="mb-2 text-sm text-neutral-600">Shift opened {data.opened_at ? dateTime(data.opened_at) : ''}</p>
              <Row label="Sales recorded" value={String(data.sales_count ?? 0)} />
              <Row label="Transfer" value={naira(data.transfer)} indent />
              <Row label="POS" value={naira(data.pos)} indent />
            </Card>
            <Field label="Cash counted in the till (₦)" hint="Count before looking at any figure. The app compares it with cash sales after you submit.">
              <NumberInput value={counted} onChange={(e) => setCounted(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" />
            </Field>
            <Button size="lg" className="w-full" busy={busy} disabled={counted === ''} onClick={close}>Close Shift</Button>
          </div>
        ) : <Empty>No shift is open. A shift opens automatically with your first sale.</Empty>}
      </Loaded>
    </>
  )
}
