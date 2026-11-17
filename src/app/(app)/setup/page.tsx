'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateOnly, errorText, naira, num, today } from '@/lib/format'
import { amountSchema, capitalSchema, firstError, qtySchema } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Account, Material } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, NumberInput, PageTitle, q, Select, useLoad, useToast } from '@/components/ui'

type CapType = 'opening_balance' | 'owner_in' | 'owner_out' | 'equipment' | 'equipment_opening'
interface Entry { id: string; entry_date: string; type: CapType; account: Account | null; amount: number; description: string }
const LABEL: Record<CapType, string> = {
  opening_balance: 'Opening balance (cash or bank on day one)', owner_in: 'Owner puts money in', owner_out: 'Owner takes money out',
  equipment: 'Equipment bought now', equipment_opening: 'Equipment already owned on day one',
}

export default function SetupPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [entries, materials] = await Promise.all([
      q<Entry[]>(supabase().from('capital_entries').select('*').order('entry_date', { ascending: false }).limit(100)),
      q<Material[]>(supabase().from('materials').select('*').eq('active', true).order('name')),
    ])
    return { entries, materials }
  })
  const [f, setF] = useState({ type: 'opening_balance' as CapType, account: 'cash' as Account, amount: '', description: '', entry_date: today() })
  const [s, setS] = useState({ id: '', units: '', value: '' })
  const [busy, setBusy] = useState(false)
  const req = useRequestRef()
  const stockReq = useRequestRef()

  async function saveEntry() {
    const { data: v, error: invalid } = firstError(capitalSchema, { ...f, account: f.type === 'equipment_opening' ? null : f.account })
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try { await q(supabase().from('capital_entries').upsert({ ...v, client_ref: req.refFor(v) }, { onConflict: 'client_ref', ignoreDuplicates: true })); req.reset(); toast('Recorded'); setF({ ...f, amount: '', description: '' }); reload() }
    catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function saveStock() {
    const a = firstError(qtySchema, s.units), b = firstError(amountSchema, s.value)
    if (!s.id || a.error || b.error) return toast(a.error ?? b.error ?? 'Choose an item', 'error')
    setBusy(true)
    try {
      const details = { p_material: s.id, p_purchase_units: a.data, p_amount: b.data, p_account: 'cash', p_supplier: '', p_opening: true }
      await q(supabase().rpc('receive_stock', { ...details, p_ref: stockReq.refFor(details) }))
      stockReq.reset()
      toast('Opening stock recorded'); setS({ id: '', units: '', value: '' }); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function remove(id: string) {
    if (!window.confirm('Delete this entry? The deletion is recorded in the audit log.')) return
    try { await q(supabase().from('capital_entries').delete().eq('id', id)); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  const item = data?.materials.find((m) => m.id === s.id)

  return (
    <>
      <PageTitle title="Opening Balances and Capital" hint="Enter these once when you start, so the statement of financial position is complete." />
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-4 lg:grid-cols-2">
          <Card className="space-y-3">
            <h2 className="font-bold">Cash, bank, equipment and owner&apos;s money</h2>
            <Field label="What is this?"><Select value={f.type} onChange={(e) => setF({ ...f, type: e.target.value as CapType })}>{(Object.keys(LABEL) as CapType[]).map((k) => <option key={k} value={k}>{LABEL[k]}</option>)}</Select></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Amount (₦)"><NumberInput value={f.amount} onChange={(e) => setF({ ...f, amount: e.target.value })} /></Field>
              <Field label="Date"><Input type="date" value={f.entry_date} max={today()} onChange={(e) => setF({ ...f, entry_date: e.target.value })} /></Field>
            </div>
            {f.type !== 'equipment_opening' ? <Field label="Account"><Select value={f.account} onChange={(e) => setF({ ...f, account: e.target.value as Account })}><option value="cash">Cash</option><option value="bank">Bank</option></Select></Field> : null}
            <Field label="Description"><Input value={f.description} onChange={(e) => setF({ ...f, description: e.target.value })} maxLength={200} placeholder="Gas cooker, freezer, bank balance" /></Field>
            <Button className="w-full" busy={busy} onClick={saveEntry}>Record</Button>
          </Card>
          <Card className="space-y-3">
            <h2 className="font-bold">Opening stock</h2>
            <p className="text-sm text-neutral-600">Stock already in the store on day one. After that, use Goods Received.</p>
            <Field label="Item"><Select value={s.id} onChange={(e) => setS({ ...s, id: e.target.value })}><option value="">Choose an item</option>{data?.materials.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label={item ? `Quantity (${item.purchase_unit})` : 'Quantity'} hint={item ? `In stock now: ${num(item.stock_qty)} ${item.base_unit}` : undefined}><NumberInput value={s.units} onChange={(e) => setS({ ...s, units: e.target.value, value: item && e.target.value ? String(Math.round(Number(e.target.value) * Number(item.purchase_price))) : s.value })} /></Field>
              <Field label="Value (₦)"><NumberInput value={s.value} onChange={(e) => setS({ ...s, value: e.target.value })} /></Field>
            </div>
            <Button className="w-full" variant="dark" busy={busy} onClick={saveStock}>Record opening stock</Button>
          </Card>
        </div>
        <h2 className="mb-2 mt-6 font-bold">Entries</h2>
        {data?.entries.length ? (
          <div className="space-y-2">
            {data.entries.map((e) => (
              <Card key={e.id} className="flex items-center justify-between gap-3">
                <div className="min-w-0"><p className="font-semibold">{LABEL[e.type].split(' (')[0]}</p><p className="truncate text-sm text-neutral-600">{dateOnly(e.entry_date)}{e.description ? ` · ${e.description}` : ''}</p>{e.account ? <Badge>{e.account === 'cash' ? 'Cash' : 'Bank'}</Badge> : null}</div>
                <div className="text-right"><p className="tabular font-bold">{naira(e.amount)}</p><button type="button" className="min-h-10 text-sm text-neutral-500 underline" onClick={() => remove(e.id)}>Delete</button></div>
              </Card>
            ))}
          </div>
        ) : <Empty>No entries yet.</Empty>}
      </Loaded>
    </>
  )
}
