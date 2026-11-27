'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, num } from '@/lib/format'
import type { IssueBatch } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, q, useLoad, useToast } from './ui'

const STATUS = {
  pending: { label: 'Waiting for the kitchen', tone: 'warn' },
  confirmed: { label: 'Kitchen confirmed', tone: 'good' },
  disputed: { label: 'Kitchen reported a shortfall', tone: 'bad' },
} as const

/**
 * Issues from the store to the kitchen. The kitchen confirms each one, or reports what was short.
 * With canConfirm the buttons show (kitchen screens); without, it is a read-only status list (store screens).
 */
export default function IssueList({ canConfirm, refreshKey = 0 }: { canConfirm: boolean; refreshKey?: number }) {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(() => q<IssueBatch[]>(supabase().rpc('kitchen_issues', { p_days: 3 })), [refreshKey])
  const [short, setShort] = useState<IssueBatch | null>(null)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState<string | null>(null)

  async function decide(b: IssueBatch, ok: boolean, text = '') {
    if (!ok && text.trim().length < 3) return toast('Say what was short or wrong', 'error')
    if (/[<>]/.test(text)) return toast('The note cannot contain < or >', 'error')
    setBusy(b.id)
    try {
      await q(supabase().rpc('confirm_issue', { p_batch: b.id, p_ok: ok, p_note: text.trim() }))
      toast(ok ? 'Confirmed. Thank you.' : 'Shortfall reported to the admin')
      setShort(null); setNote(''); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(null) }
  }

  const list = data ?? []
  const pending = list.filter((b) => b.status === 'pending')
  const done = list.filter((b) => b.status !== 'pending')

  const card = (b: IssueBatch) => (
    <Card key={b.id} className={b.status === 'pending' && canConfirm ? 'border-brand' : ''}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p className="font-semibold">{dateTime(b.issued_at)}</p>
          <p className="text-sm text-neutral-600">From {b.issued_by ?? 'the store'}{b.note ? ` · ${b.note}` : ''}</p>
        </div>
        <Badge tone={STATUS[b.status].tone}>{STATUS[b.status].label}</Badge>
      </div>
      <ul className="mt-2 divide-y divide-neutral-100 text-sm">
        {b.lines.map((l, i) => (
          <li key={i} className="flex justify-between py-1.5"><span>{l.name}</span><span className="tabular font-semibold">{num(l.quantity)} {l.base_unit}</span></li>
        ))}
      </ul>
      {b.status !== 'pending' ? (
        <p className="mt-2 text-xs text-neutral-600">{b.decided_by ?? ''}{b.decided_at ? `, ${dateTime(b.decided_at)}` : ''}{b.kitchen_note ? `: "${b.kitchen_note}"` : ''}</p>
      ) : canConfirm ? (
        b.mine ? <p className="mt-2 text-sm text-neutral-600">You issued this, so someone else in the kitchen must confirm it.</p> : (
          <div className="mt-3 flex gap-2">
            <Button variant="secondary" onClick={() => { setShort(b); setNote('') }} disabled={!!busy}>Something is short</Button>
            <Button className="flex-1" busy={busy === b.id} onClick={() => decide(b, true)}>All received</Button>
          </div>
        )
      ) : null}
    </Card>
  )

  return (
    <Loaded loading={loading} error={error} reload={reload}>
      <div className="space-y-3">
        {canConfirm ? <h2 className="font-bold">To confirm ({pending.length})</h2> : <h2 className="font-bold">Recent issues and kitchen confirmation</h2>}
        {canConfirm && !pending.length ? <Empty>Nothing waiting. When the store issues items to you, they appear here.</Empty> : null}
        {(canConfirm ? pending : list).map(card)}
        {canConfirm && done.length ? <><h2 className="pt-2 font-bold">Last 3 days</h2>{done.map(card)}</> : null}
        {!canConfirm && !list.length ? <Empty>No issues in the last 3 days.</Empty> : null}
      </div>
      <Modal open={!!short} onClose={() => setShort(null)} title="Report a shortfall"
        footer={<><Button variant="secondary" onClick={() => setShort(null)}>Cancel</Button>
          <Button variant="danger" className="flex-1" busy={!!busy} onClick={() => short && decide(short, false, note)}>Report to admin</Button></>}>
        <p className="text-sm">Say exactly what was missing or wrong. The admin sees it on the dashboard.</p>
        <Field label="What was short?"><Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Rice: only 4 kg arrived, not 5 kg" autoFocus /></Field>
      </Modal>
    </Loaded>
  )
}
