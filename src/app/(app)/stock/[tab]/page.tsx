'use client'

import Link from 'next/link'
import { useParams } from 'next/navigation'
import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, num } from '@/lib/format'
import { amountSchema, firstError, qtySchema } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Account, StockLevel } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, NumberInput, PageTitle, q, SearchBox, Select, useLoad, useToast } from '@/components/ui'
import IssueList from '@/components/IssueList'

const TABS = [
  { key: 'levels', label: 'Stock' }, { key: 'receive', label: 'Receive' }, { key: 'issue', label: 'Issue' },
  { key: 'count', label: 'Count' }, { key: 'history', label: 'History' },
]
const KIND = { ingredient: 'Ingredient', consumable: 'Consumable', resale: 'Resale' } as const
const TYPE: Record<string, string> = { opening: 'Opening stock', receive: 'Received', issue: 'Issued to kitchen', sale: 'Sold', adjust: 'Count adjustment', void_return: 'Returned (void)' }

/** Shows a base-unit quantity with its purchase-unit equivalent, e.g. "12,500 g (0.25 × 50kg Bag)". */
function qtyLabel(m: StockLevel) {
  const units = Number(m.stock_qty) / Number(m.units_per_purchase)
  return `${num(m.stock_qty)} ${m.base_unit}` + (Number(m.units_per_purchase) !== 1 ? ` (${num(Math.round(units * 100) / 100)} × ${m.purchase_unit})` : '')
}

export default function StockPage() {
  const tab = String(useParams().tab ?? 'levels')
  const { data, loading, error, reload } = useLoad(() =>
    q<StockLevel[]>(supabase().from('stock_levels').select('*').eq('active', true).order('name')))
  const items = data ?? []
  return (
    <>
      <div className="no-print -mx-3 mb-4 flex gap-1 overflow-x-auto px-3 md:mx-0 md:px-0">
        {TABS.map((t) => (
          <Link key={t.key} href={`/stock/${t.key}`} className={`min-h-11 whitespace-nowrap rounded-full px-4 py-2.5 text-sm font-semibold ${tab === t.key ? 'bg-ink text-white' : 'border border-neutral-300 bg-white'}`}>{t.label}</Link>
        ))}
      </div>
      <Loaded loading={loading} error={error} reload={reload}>
        {tab === 'receive' ? <Receive items={items} done={reload} />
          : tab === 'issue' ? <Issue items={items} done={reload} />
          : tab === 'count' ? <Count items={items} done={reload} />
          : tab === 'history' ? <History />
          : <Levels items={items} />}
      </Loaded>
    </>
  )
}

function Levels({ items }: { items: StockLevel[] }) {
  const [search, setSearch] = useState('')
  const list = useMemo(() => {
    const s = search.trim().toLowerCase()
    const low = (m: StockLevel) => Number(m.reorder_level) > 0 && Number(m.stock_qty) <= Number(m.reorder_level)
    return items.filter((m) => !s || m.name.toLowerCase().includes(s)).sort((a, b) => Number(low(b)) - Number(low(a)) || a.name.localeCompare(b.name))
  }, [items, search])
  return (
    <>
      <PageTitle title="Stock" hint={`${items.length} items. Low stock is shown first.`} />
      <div className="mb-3"><SearchBox value={search} onChange={setSearch} placeholder="Search items" /></div>
      <div className="grid gap-2 md:grid-cols-2">
        {list.map((m) => {
          const qty = Number(m.stock_qty), re = Number(m.reorder_level)
          const low = re > 0 && qty <= re
          const fill = re > 0 ? Math.min(100, (qty / (re * 3)) * 100) : qty > 0 ? 100 : 0
          return (
            <Card key={m.id}>
              <div className="flex items-start justify-between gap-2">
                <p className="font-semibold">{m.name}</p>
                {qty <= 0 ? <Badge tone="bad">Out</Badge> : low ? <Badge tone="warn">Low</Badge> : <Badge tone="good">OK</Badge>}
              </div>
              <p className="tabular mt-1 text-sm text-neutral-700">{qtyLabel(m)}</p>
              <div className="mt-2 h-2 overflow-hidden rounded-full bg-neutral-200" aria-hidden="true">
                <div className={`h-full rounded-full ${qty <= 0 ? 'bg-wrap' : low ? 'bg-amber' : 'bg-ring'}`} style={{ width: `${Math.max(fill, qty > 0 ? 4 : 0)}%` }} />
              </div>
              <p className="mt-1 text-xs text-neutral-500">{KIND[m.kind]}{re > 0 ? ` · reorder at ${num(re)} ${m.base_unit}` : ''}</p>
            </Card>
          )
        })}
      </div>
      {!list.length ? <Empty>No items match.</Empty> : null}
    </>
  )
}

function ItemSelect({ items, value, onChange }: { items: StockLevel[]; value: string; onChange: (v: string) => void }) {
  return (
    <Select value={value} onChange={(e) => onChange(e.target.value)}>
      <option value="">Choose an item</option>
      {items.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
    </Select>
  )
}

function Receive({ items, done }: { items: StockLevel[]; done: () => void }) {
  const toast = useToast()
  const req = useRequestRef()
  const [id, setId] = useState(''); const [units, setUnits] = useState(''); const [amount, setAmount] = useState('')
  const [account, setAccount] = useState<Account>('cash'); const [supplier, setSupplier] = useState(''); const [busy, setBusy] = useState(false)
  const item = items.find((m) => m.id === id)
  async function save() {
    const a = firstError(qtySchema, units), b = firstError(amountSchema, amount)
    if (!item) return toast('Choose an item', 'error')
    if (a.error || b.error) return toast(a.error ?? b.error!, 'error')
    setBusy(true)
    try {
      const details = { p_material: id, p_purchase_units: a.data, p_amount: b.data, p_account: account, p_supplier: supplier.trim() }
      const added = await q<number>(supabase().rpc('receive_stock', { ...details, p_ref: req.refFor(details) }))
      req.reset()
      toast(`Received ${num(added)} ${item.base_unit} of ${item.name}`)
      setUnits(''); setAmount(''); setId(''); done()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  return (
    <div className="max-w-xl space-y-4">
      <PageTitle title="Goods Received" hint="Record what came in and what was paid." />
      <Field label="Item"><ItemSelect items={items} value={id} onChange={setId} /></Field>
      <Field label={item ? `Quantity (${item.purchase_unit})` : 'Quantity'} hint={item && units ? `= ${num(Number(units) * Number(item.units_per_purchase))} ${item.base_unit}` : 'In purchase units, for example 2 bags'}>
        <NumberInput value={units} onChange={(e) => setUnits(e.target.value)} placeholder="0" />
      </Field>
      <Field label="Total amount paid (₦)"><NumberInput value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="0" /></Field>
      <Field label="Paid from">
        <Select value={account} onChange={(e) => setAccount(e.target.value as Account)}><option value="cash">Cash</option><option value="bank">Bank (transfer or POS)</option></Select>
      </Field>
      <Field label="Supplier (optional)"><Input value={supplier} onChange={(e) => setSupplier(e.target.value)} maxLength={80} /></Field>
      <Button size="lg" className="w-full" busy={busy} onClick={save}>Save goods received</Button>
    </div>
  )
}

function Issue({ items, done }: { items: StockLevel[]; done: () => void }) {
  const toast = useToast()
  const req = useRequestRef()
  const [lines, setLines] = useState<{ id: string; qty: string }[]>([{ id: '', qty: '' }])
  const [note, setNote] = useState(''); const [busy, setBusy] = useState(false); const [sent, setSent] = useState(0)
  const set = (i: number, patch: Partial<{ id: string; qty: string }>) => setLines((l) => l.map((x, j) => (j === i ? { ...x, ...patch } : x)))
  async function save() {
    const filled = lines.filter((l) => l.id && l.qty)
    if (!filled.length) return toast('Add at least one item and quantity', 'error')
    for (const l of filled) { const r = firstError(qtySchema, l.qty); if (r.error) return toast(r.error, 'error') }
    setBusy(true)
    try {
      const details = { p_items: filled.map((l) => ({ material_id: l.id, quantity: Number(l.qty) })), p_note: note.trim() }
      const n = await q<number>(supabase().rpc('issue_stock', { ...details, p_ref: req.refFor(details) }))
      req.reset()
      toast(`${n} item${n === 1 ? '' : 's'} issued. The kitchen will confirm.`)
      setLines([{ id: '', qty: '' }]); setNote(''); setSent((x) => x + 1); done()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  return (
    <div className="max-w-xl space-y-4">
      <PageTitle title="Issue to Kitchen" hint="Record what leaves the store for cooking. The kitchen then confirms it received everything." />
      {lines.map((l, i) => {
        const item = items.find((m) => m.id === l.id)
        return (
          <Card key={i} className="space-y-2">
            <ItemSelect items={items} value={l.id} onChange={(v) => set(i, { id: v })} />
            <div className="flex items-center gap-2">
              <NumberInput value={l.qty} onChange={(e) => set(i, { qty: e.target.value })} placeholder={item ? `Quantity in ${item.base_unit}` : 'Quantity'} aria-label="Quantity" />
              {lines.length > 1 ? <Button variant="ghost" onClick={() => setLines((x) => x.filter((_, j) => j !== i))} aria-label="Remove line">✕</Button> : null}
            </div>
            {item ? <p className="tabular text-xs text-neutral-500">In stock: {qtyLabel(item)}</p> : null}
          </Card>
        )
      })}
      <Button variant="secondary" className="w-full" onClick={() => setLines((l) => [...l, { id: '', qty: '' }])}>+ Add another item</Button>
      <Field label="Note (optional)"><Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Morning cooking" /></Field>
      <Button size="lg" className="w-full" busy={busy} onClick={save}>Issue to kitchen</Button>
      <div className="pt-4"><IssueList canConfirm={false} refreshKey={sent} /></div>
    </div>
  )
}

function Count({ items, done }: { items: StockLevel[]; done: () => void }) {
  const toast = useToast()
  const [id, setId] = useState(''); const [counted, setCounted] = useState(''); const [note, setNote] = useState(''); const [busy, setBusy] = useState(false)
  const item = items.find((m) => m.id === id)
  const diff = item && counted !== '' ? Number(counted) - Number(item.stock_qty) : null
  async function save() {
    const r = firstError(amountSchema, counted)
    if (!item) return toast('Choose an item', 'error')
    if (r.error || counted === '') return toast('Enter the quantity you counted', 'error')
    setBusy(true)
    try {
      const d = await q<number>(supabase().rpc('count_stock', { p_material: id, p_counted: r.data, p_note: note.trim() }))
      toast(Number(d) === 0 ? 'Count matches the record' : `Adjusted by ${num(d)} ${item.base_unit}. The admin will see this.`)
      setCounted(''); setNote(''); setId(''); done()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  return (
    <div className="max-w-xl space-y-4">
      <PageTitle title="Stock Count" hint="Enter what is physically in the store." />
      <Field label="Item"><ItemSelect items={items} value={id} onChange={setId} /></Field>
      {item ? <p className="tabular text-sm text-neutral-600">Record shows: {qtyLabel(item)}</p> : null}
      <Field label={item ? `Quantity counted (${item.base_unit})` : 'Quantity counted'}><NumberInput value={counted} onChange={(e) => setCounted(e.target.value)} placeholder="0" /></Field>
      {diff != null && diff !== 0 ? (
        <p className={`rounded-xl p-3 text-sm font-semibold ${diff < 0 ? 'bg-red-50 text-wrap' : 'bg-amber-50 text-amber-900'}`}>
          {diff < 0 ? '▼ Shortage' : '▲ Surplus'} of {num(Math.abs(diff))} {item!.base_unit}
        </p>
      ) : null}
      <Field label="Note (optional)"><Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Spoilt, spilled, weekly count" /></Field>
      <Button size="lg" className="w-full" busy={busy} onClick={save}>Save count</Button>
    </div>
  )
}

interface Move { id: number; material_name: string; base_unit: string; type: string; quantity: number; note: string; supplier: string; created_at: string; by_name: string | null }
function History() {
  const { data, loading, error, reload } = useLoad(() =>
    q<Move[]>(supabase().from('stock_history').select('*').order('created_at', { ascending: false }).limit(100)))
  return (
    <>
      <PageTitle title="Stock History" hint="The latest 100 movements." />
      <Loaded loading={loading} error={error} reload={reload}>
        {data?.length ? (
          <div className="space-y-2">
            {data.map((m) => (
              <Card key={m.id} className="flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-semibold">{m.material_name}</p>
                  <p className="truncate text-sm text-neutral-600">{TYPE[m.type] ?? m.type} · {dateTime(m.created_at)}{m.by_name ? ` · ${m.by_name}` : ''}</p>
                  {m.note || m.supplier ? <p className="truncate text-xs text-neutral-500">{[m.supplier, m.note].filter(Boolean).join(' · ')}</p> : null}
                </div>
                <p className={`tabular whitespace-nowrap font-bold ${Number(m.quantity) < 0 ? 'text-wrap' : 'text-ring'}`}>{Number(m.quantity) > 0 ? '+' : ''}{num(m.quantity)} {m.base_unit}</p>
              </Card>
            ))}
          </div>
        ) : <Empty>No stock movements yet.</Empty>}
      </Loaded>
    </>
  )
}
