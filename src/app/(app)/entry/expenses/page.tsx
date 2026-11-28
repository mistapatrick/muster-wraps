'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { addDays, dateOnly, errorText, monthStart, naira, num, today } from '@/lib/format'
import { expenseSchema, firstError, positive, qtySchema } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Account, Expense, Material } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, PrintArea, q, Segmented, Select, Toggle, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

type Kind = 'stock' | 'production' | 'operating'
type Tab = 'recent' | 'all'
const PRODUCTION = ['Gas refill', 'Firewood and charcoal', 'Grinding and milling', 'Water for cooking', 'Transport for food stuff', 'Kitchen labour (casual)', 'Takeaway packs not kept in stock', 'Other production cost']
const RUNNING = ['Fuel', 'Repairs', 'Transport', 'Cleaning', 'Bank charges', 'Miscellaneous']
const GROUP: Record<string, { label: string; tone: 'brand' | 'warn' | 'good' | 'neutral' | 'bad' }> = {
  ingredients: { label: 'Food stuff and ingredients', tone: 'good' },
  resale: { label: 'Drinks and items for resale', tone: 'good' },
  packaging: { label: 'Packaging and kitchen supplies', tone: 'good' },
  production: { label: 'Production costs', tone: 'warn' },
  running: { label: 'Running costs', tone: 'neutral' },
  salaries: { label: 'Salaries and advances', tone: 'brand' },
}
const KIND_LABEL: Record<Material['kind'], string> = { ingredient: 'Food stuff and ingredients', resale: 'Drinks and items for resale', consumable: 'Packaging and kitchen supplies' }
interface Spending {
  total: number
  groups: { group: string; amount: number }[]
  categories: { group: string; category: string; amount: number; count: number }[]
  entries: { d: string; grp: string; category: string; description: string; amount: number; account: string; by: string | null }[]
}
type Line = { material_id: string; units: string; amount: string }
const blankExpense = (kind: 'production' | 'operating') => ({ kind, expense_date: today(), category: '', description: '', amount: '', account: 'cash' as Account, period: false, covers_from: today(), covers_to: today() })
const blankPurchase = () => ({ date: today(), supplier: '', account: 'cash' as Account, lines: [{ material_id: '', units: '', amount: '' }] as Line[] })

export default function ExpensesPage() {
  const toast = useToast()
  const profile = useProfile()
  const isAdmin = profile.role === 'admin' || profile.role === 'super_admin'
  const [tab, setTab] = useState<Tab>('recent')
  const { data, loading, error, reload } = useLoad(async () => {
    const [expenses, fixed, materials] = await Promise.all([
      q<Expense[]>(supabase().from('expenses').select('*').order('expense_date', { ascending: false }).order('created_at', { ascending: false }).limit(100)),
      q<{ name: string }[]>(supabase().from('fixed_costs').select('name').order('name')),
      q<Material[]>(supabase().from('materials').select('id, name, kind, purchase_unit, purchase_price, units_per_purchase, base_unit, active').eq('active', true).order('name')),
    ])
    return { expenses, running: [...new Set([...fixed.map((f) => f.name), ...RUNNING])], materials }
  })

  // ----- choosing what was paid for -----
  const [choose, setChoose] = useState(false)
  const [busy, setBusy] = useState(false)

  // ----- production or running cost -----
  const [form, setForm] = useState<ReturnType<typeof blankExpense> | null>(null)
  const req = useRequestRef()
  const set = (patch: Partial<ReturnType<typeof blankExpense>>) => setForm((f) => (f ? { ...f, ...patch } : f))
  async function saveExpense() {
    if (!form) return
    const { data: v, error: invalid } = firstError(expenseSchema, {
      expense_date: form.expense_date, category: form.category, description: form.description, amount: form.amount, account: form.account,
      covers_from: form.period ? form.covers_from : null, covers_to: form.period ? form.covers_to : null, cost_type: form.kind,
    })
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      // A repeat of the same expense with the same reference is ignored by the database.
      await q(supabase().from('expenses').upsert({ ...v, client_ref: req.refFor(v) }, { onConflict: 'client_ref', ignoreDuplicates: true }))
      req.reset()
      toast(form.kind === 'production' ? 'Production cost recorded' : 'Running cost recorded'); setForm(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  // ----- food stuff, ingredients, packaging, drinks for resale -----
  const [buy, setBuy] = useState<ReturnType<typeof blankPurchase> | null>(null)
  const buyReq = useRequestRef()
  const mat = (id: string) => data?.materials.find((m) => m.id === id)
  const setLine = (i: number, patch: Partial<Line>) => setBuy((b) => (b ? { ...b, lines: b.lines.map((l, n) => (n === i ? { ...l, ...patch } : l)) } : b))
  const buyTotal = (buy?.lines ?? []).reduce((s, l) => s + Number(l.amount || 0), 0)
  async function savePurchase() {
    if (!buy) return
    const lines = buy.lines.filter((l) => l.material_id || l.units || l.amount)
    if (!lines.length) return toast('Add at least one item', 'error')
    const items = []
    for (const l of lines) {
      const m = mat(l.material_id)
      if (!m) return toast('Choose the item on every line', 'error')
      const u = firstError(qtySchema, l.units); if (u.error) return toast(`${m.name}: ${u.error}`, 'error')
      const a = firstError(positive('Amount paid'), l.amount); if (a.error) return toast(`${m.name}: ${a.error}`, 'error')
      items.push({ material_id: m.id, purchase_units: u.data, amount: a.data })
    }
    if (/[<>]/.test(buy.supplier)) return toast('The supplier cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_items: items, p_account: buy.account, p_supplier: buy.supplier.trim(), p_date: buy.date }
      const n = await q<number>(supabase().rpc('record_purchase', { ...details, p_ref: buyReq.refFor(details) }))
      buyReq.reset()
      toast(`${n} item${n === 1 ? '' : 's'} recorded and added to the store`); setBuy(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  async function remove(id: string) {
    if (!window.confirm('Delete this expense? The deletion is recorded in the Activity Log.')) return
    try { await q(supabase().from('expenses').delete().eq('id', id)); toast('Deleted'); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  async function switchType(x: Expense) {
    const to = x.cost_type === 'production' ? 'operating' : 'production'
    try { await q(supabase().from('expenses').update({ cost_type: to }).eq('id', x.id)); toast(to === 'production' ? 'Now a production cost' : 'Now a running cost'); reload() }
    catch (e) { toast(errorText(e), 'error') }
  }

  const byKind = (k: Material['kind']) => (data?.materials ?? []).filter((m) => m.kind === k)

  return (
    <>
      <PageTitle title="Expenses and Spending" hint="Record everything you spend. Food stuff and drinks for resale go into the store; everything else is a production cost or a running cost."
        action={<Button className="whitespace-nowrap" onClick={() => setChoose(true)}>+ Add</Button>} />
      <Segmented value={tab} onChange={setTab} options={[{ value: 'recent', label: 'Recent expenses' }, { value: 'all', label: 'All spending' }]} />
      <div className="mt-4">
        {tab === 'all' ? <AllSpending /> : (
          <Loaded loading={loading} error={error} reload={reload}>
            <p className="mb-2 text-sm text-neutral-600">Purchases of food stuff and drinks are listed under <b>All spending</b> and in the store records.</p>
            {data?.expenses.length ? (
              <div className="space-y-2">
                {data.expenses.map((x) => (
                  <Card key={x.id} className="flex items-center justify-between gap-3">
                    <div className="min-w-0">
                      <p className="font-semibold">{x.category}</p>
                      <p className="truncate text-sm text-neutral-600">{dateOnly(x.expense_date)}{x.description ? ` · ${x.description}` : ''}</p>
                      <div className="mt-1 flex flex-wrap gap-1">
                        <Badge tone={x.cost_type === 'production' ? 'warn' : 'neutral'}>{x.cost_type === 'production' ? 'Production cost' : 'Running cost'}</Badge>
                        <Badge>{x.account === 'cash' ? 'Cash' : 'Bank'}</Badge>
                        {x.covers_from ? <Badge tone="brand">Covers {dateOnly(x.covers_from)} to {dateOnly(x.covers_to!)}</Badge> : null}
                      </div>
                    </div>
                    <div className="text-right">
                      <p className="tabular text-lg font-bold text-wrap">{naira(x.amount)}</p>
                      {isAdmin ? (
                        <div className="flex flex-col items-end">
                          <button type="button" className="min-h-9 text-xs text-neutral-600 underline" onClick={() => switchType(x)}>{x.cost_type === 'production' ? 'Make running cost' : 'Make production cost'}</button>
                          <button type="button" className="min-h-9 text-xs text-neutral-500 underline" onClick={() => remove(x.id)}>Delete</button>
                        </div>
                      ) : null}
                    </div>
                  </Card>
                ))}
              </div>
            ) : <Empty>No expenses recorded yet.</Empty>}
          </Loaded>
        )}
      </div>

      <Modal open={choose} onClose={() => setChoose(false)} title="What did you pay for?">
        {([
          ['stock', 'Food stuff, ingredients, packaging or drinks for resale', 'Rice, oil, pepper, flour, meat, takeaway packs, Coke, water. Goes into the store and into recipe costs.'],
          ['production', 'A production cost not kept in stock', 'Gas refill, firewood, charcoal, grinding, water for cooking, transport to the market. Counted in the cost of food sold.'],
          ['operating', 'A running cost', 'Rent, electricity, generator fuel, repairs, cleaning, bank charges, permits.'],
        ] as [Kind, string, string][]).map(([k, title, hint]) => (
          <button key={k} type="button" onClick={() => { setChoose(false); if (k === 'stock') { setBuy(blankPurchase()); buyReq.reset() } else { setForm(blankExpense(k)); req.reset() } }}
            className="w-full rounded-2xl border-2 border-neutral-200 bg-white p-4 text-left hover:border-brand">
            <p className="font-semibold">{title}</p>
            <p className="text-sm text-neutral-600">{hint}</p>
          </button>
        ))}
      </Modal>

      <Modal open={!!buy} onClose={() => setBuy(null)} title="Food stuff and items for resale"
        footer={<Button className="flex-1" size="lg" busy={busy} onClick={savePurchase}>Save · {naira(buyTotal)}</Button>}>
        {buy ? (
          <>
            <p className="rounded-xl bg-amber-50 p-3 text-sm text-amber-900">Record each purchase once. If the storekeeper has already entered it under Stock &gt; Receive, it is already counted; check <b>All spending</b>.</p>
            {buy.lines.map((l, i) => {
              const m = mat(l.material_id)
              return (
                <Card key={i} className="space-y-2">
                  <Field label={`Item ${i + 1}`}>
                    <Select value={l.material_id} onChange={(e) => setLine(i, { material_id: e.target.value })}>
                      <option value="">Choose</option>
                      {(['ingredient', 'resale', 'consumable'] as Material['kind'][]).map((k) => (
                        <optgroup key={k} label={KIND_LABEL[k]}>{byKind(k).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</optgroup>
                      ))}
                    </Select>
                  </Field>
                  <div className="grid grid-cols-2 gap-2">
                    <Field label={m ? `How many ${m.purchase_unit}?` : 'Quantity'} hint={m ? `1 ${m.purchase_unit} = ${num(m.units_per_purchase)} ${m.base_unit}` : undefined}>
                      <NumberInput value={l.units} onChange={(e) => setLine(i, { units: e.target.value.replace(/[^\d.]/g, '') })} placeholder="1" />
                    </Field>
                    <Field label="Amount paid (₦)" hint={m && l.units ? `Last price ${naira(Number(m.purchase_price) * Number(l.units))}` : undefined}>
                      <NumberInput value={l.amount} onChange={(e) => setLine(i, { amount: e.target.value.replace(/[^\d.]/g, '') })} placeholder="0" />
                    </Field>
                  </div>
                  {buy.lines.length > 1 ? <button type="button" className="text-xs font-semibold text-wrap underline" onClick={() => setBuy({ ...buy, lines: buy.lines.filter((_, n) => n !== i) })}>Remove this item</button> : null}
                </Card>
              )
            })}
            <Button variant="secondary" onClick={() => setBuy({ ...buy, lines: [...buy.lines, { material_id: '', units: '', amount: '' }] })}>+ Another item</Button>
            <p className="text-xs text-neutral-600">Not on the list? Add it first in Data Entry &gt; Raw Material Prices.</p>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Paid from"><Select value={buy.account} onChange={(e) => setBuy({ ...buy, account: e.target.value as Account })}><option value="cash">Cash</option><option value="bank">Bank</option></Select></Field>
              <Field label="Date bought"><Input type="date" value={buy.date} min={addDays(today(), -31)} max={today()} onChange={(e) => e.target.value && setBuy({ ...buy, date: e.target.value })} /></Field>
            </div>
            <Field label="Bought from (optional)"><Input value={buy.supplier} onChange={(e) => setBuy({ ...buy, supplier: e.target.value })} maxLength={80} placeholder="Kasuwa market" /></Field>
          </>
        ) : null}
      </Modal>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.kind === 'production' ? 'Production cost' : 'Running cost'}
        footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveExpense}>Save</Button>}>
        {form ? (
          <>
            <Field label="What for?">
              <Select value={form.category} onChange={(e) => set({ category: e.target.value })}>
                <option value="">Choose</option>
                {(form.kind === 'production' ? PRODUCTION : data?.running ?? []).map((c) => <option key={c}>{c}</option>)}
              </Select>
            </Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Amount (₦)"><NumberInput value={form.amount} onChange={(e) => set({ amount: e.target.value })} placeholder="0" /></Field>
              <Field label="Date paid"><Input type="date" value={form.expense_date} max={today()} onChange={(e) => set({ expense_date: e.target.value })} /></Field>
            </div>
            <Field label="Paid from"><Select value={form.account} onChange={(e) => set({ account: e.target.value as Account })}><option value="cash">Cash</option><option value="bank">Bank</option></Select></Field>
            <Field label="Description (optional)"><Input value={form.description} onChange={(e) => set({ description: e.target.value })} maxLength={200} placeholder={form.kind === 'production' ? '12.5 kg cylinder' : 'Generator service'} /></Field>
            {form.kind === 'operating' ? <Toggle label="This payment covers a period (rent, annual permit)" checked={form.period} onChange={(v) => set({ period: v })} /> : null}
            {form.period ? (
              <div className="grid grid-cols-2 gap-3">
                <Field label="Covers from"><Input type="date" value={form.covers_from} onChange={(e) => set({ covers_from: e.target.value })} /></Field>
                <Field label="Covers to"><Input type="date" value={form.covers_to} onChange={(e) => set({ covers_to: e.target.value })} /></Field>
              </div>
            ) : null}
            {form.period ? <p className="text-xs text-neutral-500">The profit report spreads the cost evenly over the period. The cash report shows it on the date paid.</p> : null}
          </>
        ) : null}
      </Modal>
    </>
  )
}

/** Everything spent in a period, grouped, with each payment listed. */
function AllSpending() {
  const t = today()
  const [from, setFrom] = useState(monthStart(t))
  const [to, setTo] = useState(t)
  const { data, loading, error, reload } = useLoad(() => q<Spending>(supabase().rpc('spending_report', { p_from: from, p_to: to })), [from, to])
  const preset = (k: string) => {
    if (k === 'today') { setFrom(t); setTo(t) }
    if (k === '7d') { setFrom(addDays(t, -6)); setTo(t) }
    if (k === 'month') { setFrom(monthStart(t)); setTo(t) }
    if (k === 'last') { const end = addDays(monthStart(t), -1); setFrom(monthStart(end)); setTo(end) }
  }
  const body = data ? (
    <div className="space-y-4">
      <Card>
        <div className="flex items-baseline justify-between"><h2 className="font-bold">Total spent</h2><p className="tabular text-2xl font-bold">{naira(data.total)}</p></div>
        <div className="mt-2 space-y-1">
          {data.groups.map((g) => (
            <div key={g.group} className="flex items-center justify-between gap-2 text-sm">
              <span>{GROUP[g.group]?.label ?? g.group}</span>
              <span className="flex items-center gap-2">
                <span className="hidden h-2 rounded bg-brand sm:inline-block" style={{ width: `${Math.max(4, (Number(g.amount) / Math.max(Number(data.total), 1)) * 160)}px` }} />
                <span className="tabular font-semibold">{naira(g.amount)}</span>
              </span>
            </div>
          ))}
        </div>
      </Card>
      {data.groups.map((g) => (
        <Card key={g.group}>
          <h3 className="mb-1 font-bold">{GROUP[g.group]?.label ?? g.group}</h3>
          <ul className="divide-y divide-neutral-100 text-sm">
            {data.categories.filter((c) => c.group === g.group).map((c) => (
              <li key={c.category} className="flex justify-between gap-2 py-1.5"><span>{c.category} <span className="text-xs text-neutral-500">({c.count})</span></span><span className="tabular font-semibold">{naira(c.amount)}</span></li>
            ))}
          </ul>
        </Card>
      ))}
      <Card>
        <h3 className="mb-1 font-bold">Every payment</h3>
        {data.entries.length ? (
          <ul className="divide-y divide-neutral-100 text-sm">
            {data.entries.map((e, i) => (
              <li key={i} className="flex items-start justify-between gap-2 py-2">
                <div className="min-w-0">
                  <p className="font-semibold">{e.category}</p>
                  <p className="text-xs text-neutral-600">{dateOnly(e.d)} · {GROUP[e.grp]?.label ?? e.grp}{e.description ? ` · ${e.description}` : ''}{e.by ? ` · ${e.by}` : ''} · {e.account === 'bank' ? 'Bank' : 'Cash'}</p>
                </div>
                <span className="tabular whitespace-nowrap font-semibold">{naira(e.amount)}</span>
              </li>
            ))}
          </ul>
        ) : <Empty>Nothing spent in this period.</Empty>}
        {data.entries.length >= 500 ? <p className="mt-2 text-xs text-neutral-500">Showing the latest 500 payments. Choose a shorter period to see the rest; the totals above include everything.</p> : null}
      </Card>
    </div>
  ) : null
  return (
    <>
      <div className="mb-3 flex flex-wrap items-center gap-2">
        {[['today', 'Today'], ['7d', '7 days'], ['month', 'This month'], ['last', 'Last month']].map(([k, l]) => (
          <button key={k} type="button" onClick={() => preset(k)} className="min-h-10 rounded-full border border-neutral-300 bg-white px-3 text-sm font-semibold">{l}</button>
        ))}
        <span className="flex-1" />
        <Button variant="dark" size="sm" onClick={() => window.print()}>Print</Button>
      </div>
      <div className="mb-4 grid grid-cols-2 gap-3">
        <Field label="From"><Input type="date" value={from} max={to} onChange={(e) => e.target.value && setFrom(e.target.value)} /></Field>
        <Field label="To"><Input type="date" value={to} min={from} onChange={(e) => e.target.value && setTo(e.target.value)} /></Field>
      </div>
      <Loaded loading={loading} error={error} reload={reload}>{body}</Loaded>
      <PrintArea page="a4">
        <div style={{ fontFamily: 'Arial, sans-serif', color: '#000', fontSize: '11px' }}>
          <h1 style={{ fontSize: '18px', fontWeight: 800 }}>Spending: {dateOnly(from)} to {dateOnly(to)}</h1>
          {body}
          <p style={{ fontSize: '10px', marginTop: '16px' }}>{POWERED_BY}. {SUPPORT_LINE}.</p>
        </div>
      </PrintArea>
    </>
  )
}
