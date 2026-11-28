'use client'

import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { dateOnly, dateTime, errorText, naira, receiptNo } from '@/lib/format'
import { debtorSchema, firstError, positive } from '@/lib/schemas'
import { newRef, useRequestRef } from '@/lib/ref'
import type { Debtor, DebtorLedger, PayMethod } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, PrintArea, q, Row, SearchBox, Segmented, Toggle, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

type Filter = 'owing' | 'overdue' | 'all'
const METHOD: Record<string, string> = { cash: 'Cash', transfer: 'Transfer', pos: 'POS' }
interface Paid { id: string; debtor: string; amount: number; method: PayMethod; balance_before: number; balance_after: number; paid_at: string; in_till: boolean; received_by: string | null }
const blank = { name: '', phone: '', credit_limit: '', note: '', active: true }

const running = (days: number) => (days === 0 ? 'today' : days === 1 ? '1 day' : `${days} days`)

export default function DebtorsPage() {
  const toast = useToast()
  const profile = useProfile()
  const office = ['super_admin', 'admin', 'data_entry', 'store_data'].includes(profile.role)
  const isAdmin = profile.role === 'super_admin' || profile.role === 'admin'
  const { data, loading, error, reload } = useLoad(() => q<Debtor[]>(supabase().rpc('debtors_summary')))
  const [filter, setFilter] = useState<Filter>('owing')
  const [search, setSearch] = useState('')
  const [form, setForm] = useState<(typeof blank & { id?: string }) | null>(null)
  const [formRef, setFormRef] = useState(newRef())
  const [open, setOpen] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const list = data ?? []
  const owed = list.reduce((s, d) => s + Math.max(Number(d.balance), 0), 0)
  const overdue = list.filter((d) => Number(d.balance) > 0 && d.days_running > 30)
  const shown = useMemo(() => {
    const s = search.trim().toLowerCase()
    return list.filter((d) => (filter === 'all' || (filter === 'owing' ? Number(d.balance) > 0 : Number(d.balance) > 0 && d.days_running > 30))
      && (!s || d.name.toLowerCase().includes(s) || d.phone.includes(s)))
  }, [list, filter, search])

  function edit(d?: Debtor) {
    setForm(d ? { id: d.id, name: d.name, phone: d.phone, credit_limit: String(d.credit_limit), note: d.note, active: d.active } : { ...blank })
    setFormRef(newRef())
  }
  async function saveDebtor() {
    if (!form) return
    const r = firstError(debtorSchema, { ...form, credit_limit: form.credit_limit === '' ? 0 : form.credit_limit })
    if (r.error || !r.data) return toast(r.error ?? 'Check the form', 'error')
    setBusy(true)
    try {
      if (form.id) await q(supabase().from('debtors').update(r.data).eq('id', form.id))
      else await q(supabase().from('debtors').upsert({ ...r.data, client_ref: formRef }, { onConflict: 'client_ref', ignoreDuplicates: true }))
      toast(form.id ? 'Debtor updated' : `${r.data.name} can now buy on credit up to ${naira(r.data.credit_limit)}`)
      setForm(null); reload()
    } catch (e) { toast(errorText(e) === 'That name already exists.' ? 'A debtor with this name and phone already exists' : errorText(e), 'error') } finally { setBusy(false) }
  }

  return (
    <>
      <PageTitle title="Debtors" hint="Customers allowed to buy now and pay later. Payments clear the oldest credit first."
        action={office ? <Button className="whitespace-nowrap" onClick={() => edit()}>+ Add</Button> : null} />
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="mb-3 grid grid-cols-3 gap-2">
          <Card><p className="text-xs text-neutral-600">Total owed</p><p className="tabular text-lg font-bold">{naira(owed)}</p></Card>
          <Card><p className="text-xs text-neutral-600">Customers owing</p><p className="tabular text-lg font-bold">{list.filter((d) => Number(d.balance) > 0).length}</p></Card>
          <Card className={overdue.length ? 'border-red-200 bg-red-50' : ''}><p className="text-xs text-neutral-600">Over 30 days</p><p className="tabular text-lg font-bold">{overdue.length}</p></Card>
        </div>
        <Segmented value={filter} onChange={setFilter} options={[{ value: 'owing', label: 'Owing' }, { value: 'overdue', label: 'Over 30 days' }, { value: 'all', label: 'All' }]} />
        <div className="my-3"><SearchBox value={search} onChange={setSearch} placeholder="Search name or phone" /></div>
        {shown.length ? (
          <div className="grid gap-2 md:grid-cols-2">
            {shown.map((d) => (
              <Card key={d.id} onClick={() => setOpen(d.id)} className={!d.active ? 'opacity-60' : ''}>
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    <p className="truncate font-semibold">{d.name}</p>
                    <p className="text-xs text-neutral-600">{d.phone || 'No phone'} · limit {naira(d.credit_limit)}{d.active ? '' : ' · stopped'}</p>
                  </div>
                  <p className={`tabular text-lg font-bold ${Number(d.balance) > 0 ? 'text-wrap' : 'text-ring'}`}>{naira(d.balance)}</p>
                </div>
                <div className="mt-2 flex flex-wrap gap-1">
                  {Number(d.balance) > 0 ? <Badge tone={d.days_running > 30 ? 'bad' : d.days_running > 7 ? 'warn' : 'neutral'}>Running {running(d.days_running)}</Badge> : <Badge tone="good">Nothing owed</Badge>}
                  {d.last_paid ? <Badge>Last paid {dateOnly(d.last_paid)}</Badge> : null}
                </div>
              </Card>
            ))}
          </div>
        ) : <Empty>{list.length ? 'No debtor matches.' : office ? 'No debtors yet. Tap + Add debtor to approve a customer for credit.' : 'No debtors yet. The admin or data entry adds them.'}</Empty>}
      </Loaded>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.id ? 'Edit debtor' : 'Add debtor'}
        footer={<><Button variant="secondary" onClick={() => setForm(null)}>Cancel</Button><Button className="flex-1" busy={busy} onClick={saveDebtor}>Save</Button></>}>
        {form ? (
          <>
            <Field label="Customer name"><Input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} maxLength={80} placeholder="Mallam Sani (Barnawa)" /></Field>
            <Field label="Phone"><Input type="tel" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} maxLength={40} placeholder="0803 000 0000" /></Field>
            <Field label="Credit limit (₦)" hint="The most this customer may owe at any time. The till refuses a credit sale that would go over it.">
              <NumberInput value={form.credit_limit} onChange={(e) => setForm({ ...form, credit_limit: e.target.value.replace(/[^\d.]/g, '') })} placeholder="10000" />
            </Field>
            <Field label="Note (optional)"><Input value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} maxLength={200} placeholder="Pays every month end" /></Field>
            <Toggle label="Allowed to buy on credit" checked={form.active} onChange={(v) => setForm({ ...form, active: v })} />
          </>
        ) : null}
      </Modal>

      {open ? <LedgerModal id={open} office={office} isAdmin={isAdmin} onClose={() => setOpen(null)} onChanged={reload}
        onEdit={(d) => { setOpen(null); edit(d) }} /> : null}
    </>
  )
}

function LedgerModal({ id, office, isAdmin, onClose, onChanged, onEdit }:
  { id: string; office: boolean; isAdmin: boolean; onClose: () => void; onChanged: () => void; onEdit: (d: DebtorLedger['debtor']) => void }) {
  const toast = useToast()
  const req = useRequestRef()
  const { data, loading, error, reload } = useLoad(() => q<DebtorLedger>(supabase().rpc('debtor_ledger', { p_debtor: id })), [id])
  const { data: biz } = useLoad(() => q<{ business_name: string }>(supabase().from('settings').select('business_name').eq('id', 1).single()))
  const [paying, setPaying] = useState(false)
  const [amount, setAmount] = useState('')
  const [method, setMethod] = useState<PayMethod>('cash')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [slip, setSlip] = useState<Paid | null>(null)

  const d = data?.debtor
  async function pay() {
    if (!d) return
    const r = firstError(positive('Amount'), amount)
    if (r.error) return toast(r.error, 'error')
    if (Number(r.data) > Number(d.balance)) return toast(`${d.name} owes only ${naira(d.balance)}`, 'error')
    if (/[<>]/.test(note)) return toast('The note cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_debtor: id, p_amount: r.data, p_method: method, p_note: note.trim() }
      const res = await q<Paid>(supabase().rpc('record_repayment', { ...details, p_ref: req.refFor(details) }))
      req.reset()
      setSlip(res); setPaying(false); setAmount(''); setNote('')
      reload(); onChanged()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function remove(rid: string) {
    if (!window.confirm('Remove this payment? Use this only for a payment entered by mistake.')) return
    try {
      await q(supabase().rpc('delete_repayment', { p_id: rid }))
      toast('Payment removed'); reload(); onChanged()
    } catch (e) { toast(errorText(e), 'error') }
  }

  return (
    <Modal open onClose={onClose} title={d?.name ?? 'Debtor'}
      footer={d ? <>
        {office ? <Button variant="secondary" onClick={() => onEdit(d)}>Edit</Button> : null}
        <Button className="flex-1" disabled={Number(d.balance) <= 0} onClick={() => { setPaying(true); setAmount(String(Number(d.balance))) }}>Record payment</Button>
      </> : undefined}>
      <Loaded loading={loading} error={error} reload={reload}>
        {data && d ? (
          <>
            {slip ? (
              <div className="rounded-xl bg-green-50 p-3 text-sm">
                <p className="font-semibold">Payment of {naira(slip.amount)} recorded ({METHOD[slip.method]}).</p>
                <p>{d.name} now owes {naira(slip.balance_after)}.{slip.in_till ? ' The cash is part of your shift: keep it in the till.' : ''}</p>
                <Button size="sm" variant="dark" className="mt-2" onClick={() => window.print()}>Print payment slip</Button>
              </div>
            ) : null}
            <div>
              <Row label="Owes now" value={naira(d.balance)} bold tone={Number(d.balance) > 0 ? 'bad' : 'good'} />
              <Row label="Credit limit" value={naira(d.credit_limit)} />
              <Row label="Can still take" value={naira(d.available)} />
              {Number(d.balance) > 0 ? <Row label="Oldest unpaid credit" value={`${running(d.days_running)}${d.oldest_unpaid ? ` (since ${dateOnly(d.oldest_unpaid)})` : ''}`} /> : null}
              <Row label="Debts cleared" value={String(data.stats.cleared_count)} />
              {data.stats.avg_days_to_clear != null ? <Row label="Average time to clear a debt" value={running(Math.round(Number(data.stats.avg_days_to_clear)))} /> : null}
              {data.stats.longest_days_to_clear != null ? <Row label="Longest time to clear" value={running(Number(data.stats.longest_days_to_clear))} /> : null}
              {d.phone ? <p className="mt-2 text-sm">Phone: <a className="font-semibold underline" href={`tel:${d.phone.replace(/\s/g, '')}`}>{d.phone}</a></p> : null}
            </div>

            <div>
              <h3 className="mb-1 font-bold">Credit sales</h3>
              {data.sales.length ? (
                <ul className="divide-y divide-neutral-100 text-sm">
                  {data.sales.map((s) => (
                    <li key={s.sale_id} className="flex items-start justify-between gap-2 py-2">
                      <div>
                        <p className="font-semibold">{receiptNo(s.receipt_no)} · {dateOnly(s.sold_at)}</p>
                        <p className="text-xs text-neutral-600">
                          {Number(s.outstanding) > 0
                            ? `Owes ${naira(s.outstanding)} · running ${running(Number(s.days_running))}`
                            : `Cleared ${s.cleared_at ? dateOnly(s.cleared_at) : ''} · took ${running(Number(s.days_to_clear ?? 0))}`}
                        </p>
                      </div>
                      <span className="tabular font-semibold">{naira(s.total)}</span>
                    </li>
                  ))}
                </ul>
              ) : <p className="text-sm text-neutral-600">No credit sales yet.</p>}
            </div>

            <div>
              <h3 className="mb-1 font-bold">Payments</h3>
              {data.repayments.length ? (
                <ul className="divide-y divide-neutral-100 text-sm">
                  {data.repayments.map((r) => (
                    <li key={r.id} className="flex items-start justify-between gap-2 py-2">
                      <div>
                        <p className="font-semibold">{dateTime(r.paid_at)} · {METHOD[r.method] ?? r.method}</p>
                        <p className="text-xs text-neutral-600">Received by {r.received_by ?? 'unknown'}{r.note ? ` · ${r.note}` : ''}</p>
                        {isAdmin ? <button type="button" className="text-xs font-semibold text-wrap underline" onClick={() => remove(r.id)}>Remove (mistake)</button> : null}
                      </div>
                      <span className="tabular font-semibold text-ring">{naira(r.amount)}</span>
                    </li>
                  ))}
                </ul>
              ) : <p className="text-sm text-neutral-600">No payments yet.</p>}
            </div>
          </>
        ) : null}
      </Loaded>

      <Modal open={paying} onClose={() => setPaying(false)} title={`Payment from ${d?.name ?? ''}`}
        footer={<><Button variant="secondary" onClick={() => setPaying(false)}>Cancel</Button><Button className="flex-1" busy={busy} onClick={pay}>Save payment</Button></>}>
        <p className="text-sm">Owes <b className="tabular">{naira(d?.balance)}</b>. A payment clears the oldest credit sale first.</p>
        <Field label="Amount paid (₦)"><NumberInput value={amount} onChange={(e) => setAmount(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" autoFocus /></Field>
        <Segmented value={method} onChange={setMethod} options={[{ value: 'cash', label: 'Cash' }, { value: 'transfer', label: 'Transfer' }, { value: 'pos', label: 'POS' }]} />
        {method === 'cash' ? <p className="text-xs text-neutral-600">Cash taken by a cashier during a shift is added to what the till should hold at closing.</p> : <p className="text-xs text-neutral-600">Confirm the bank alert or POS slip before saving.</p>}
        <Field label="Note (optional)"><Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Part payment" /></Field>
      </Modal>

      {slip && d ? (
        <PrintArea page="receipt">
          <div style={{ width: '72mm', margin: '0 auto', padding: '3mm 2mm', fontFamily: 'ui-monospace, Menlo, Consolas, monospace', fontSize: '12px', color: '#000' }}>
            <div style={{ textAlign: 'center', fontSize: '16px', fontWeight: 800 }}>{(biz?.business_name ?? 'Muster Wraps Limited').toUpperCase()}</div>
            <div style={{ textAlign: 'center', fontWeight: 700, margin: '4px 0' }}>DEBT PAYMENT</div>
            <div style={{ borderTop: '1px dashed #000', margin: '6px 0' }} />
            <div>Customer: {slip.debtor}</div>
            <div>Date: {dateTime(slip.paid_at)}</div>
            <div>Paid by: {METHOD[slip.method]}</div>
            <div>Received by: {slip.received_by ?? ''}</div>
            <div style={{ borderTop: '1px dashed #000', margin: '6px 0' }} />
            <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Owed before</span><span>{naira(slip.balance_before)}</span></div>
            <div style={{ display: 'flex', justifyContent: 'space-between', fontWeight: 800, fontSize: '14px' }}><span>PAID</span><span>{naira(slip.amount)}</span></div>
            <div style={{ display: 'flex', justifyContent: 'space-between', fontWeight: 700 }}><span>Still owes</span><span>{naira(slip.balance_after)}</span></div>
            <div style={{ borderTop: '1px dashed #000', margin: '6px 0' }} />
            <div style={{ textAlign: 'center', fontSize: '10px' }}><div>{POWERED_BY}</div><div>{SUPPORT_LINE}</div></div>
            <div style={{ height: '8mm' }} />
          </div>
        </PrintArea>
      ) : null}
    </Modal>
  )
}
