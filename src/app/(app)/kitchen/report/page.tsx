'use client'

import { useState, type ReactNode } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { addDays, dateOnly, monthStart, naira, num, today } from '@/lib/format'
import { Button, Card, Empty, Field, Input, Loaded, PageTitle, PrintArea, q, useLoad } from '@/components/ui'
import KitchenTabs from '@/components/KitchenTabs'

interface Food { id: string; name: string; unit: string; unit_cost: number; opening: number; produced: number; sold: number; written_off: number; count_change: number; closing: number }
interface Resale { id: string; name: string; unit: string; unit_cost: number; opening: number; received: number; sold: number; issued: number; count_change: number; closing: number }
interface Ingredient { id: string; name: string; unit: string; issued: number; issued_cost: number; expected: number; expected_cost: number; difference: number; difference_cost: number }
interface Report {
  from: string; to: string; food: Food[]; resale: Resale[]; ingredients: Ingredient[]
  totals: { issued_cost: number; expected_cost: number; difference_cost: number; produced_value: number; sold_value: number
    written_off_value: number; food_sales: number; issues_pending: number; issues_disputed: number }
}

const signed = (v: number) => (Number(v) > 0 ? '+' : '') + num(v)

function Table({ head, rows }: { head: string[]; rows: ReactNode[][] }) {
  return (
    <div className="-mx-4 overflow-x-auto px-4">
      <table className="w-full min-w-[560px] text-sm">
        <thead><tr className="border-b border-neutral-300 text-left text-xs text-neutral-600">{head.map((h, i) => <th key={h} className={`py-2 pr-2 font-semibold ${i ? 'text-right' : ''}`}>{h}</th>)}</tr></thead>
        <tbody>{rows.map((r, i) => <tr key={i} className="border-b border-neutral-100">{r.map((c, j) => <td key={j} className={`py-2 pr-2 ${j ? 'tabular text-right' : 'font-medium'}`}>{c}</td>)}</tr>)}</tbody>
      </table>
    </div>
  )
}

export default function KitchenReportPage() {
  const t = today()
  const [from, setFrom] = useState(t)
  const [to, setTo] = useState(t)
  const { data, loading, error, reload } = useLoad(() => q<Report>(supabase().rpc('kitchen_report', { p_from: from, p_to: to })), [from, to])
  const preset = (k: string) => {
    if (k === 'today') { setFrom(t); setTo(t) }
    if (k === 'yesterday') { setFrom(addDays(t, -1)); setTo(addDays(t, -1)) }
    if (k === '7d') { setFrom(addDays(t, -6)); setTo(t) }
    if (k === 'month') { setFrom(monthStart(t)); setTo(t) }
    if (k === 'last') { const end = addDays(monthStart(t), -1); setFrom(monthStart(end)); setTo(end) }
  }
  const period = from === to ? dateOnly(from) : `${dateOnly(from)} to ${dateOnly(to)}`

  const body = data ? (() => {
    const tt = data.totals
    const pctOff = Number(tt.expected_cost) > 0 ? (Number(tt.difference_cost) / Number(tt.expected_cost)) * 100 : null
    return (
      <div className="space-y-4">
        <Card>
          <h2 className="font-bold">Raw materials against what was cooked</h2>
          <div className="mt-2 grid gap-3 sm:grid-cols-3">
            <div><p className="text-xs text-neutral-600">Issued from the store to the kitchen</p><p className="tabular text-xl font-bold">{naira(tt.issued_cost)}</p></div>
            <div><p className="text-xs text-neutral-600">What the recipes say the food cooked needed</p><p className="tabular text-xl font-bold">{naira(tt.expected_cost)}</p></div>
            <div><p className="text-xs text-neutral-600">Difference</p>
              <p className={`tabular text-xl font-bold ${Math.abs(Number(tt.difference_cost)) < 1 ? 'text-ring' : 'text-wrap'}`}>{naira(tt.difference_cost)}{pctOff != null ? ` (${pctOff.toFixed(0)}%)` : ''}</p></div>
          </div>
          <p className="mt-2 text-sm text-neutral-700">
            {Number(tt.difference_cost) > 0
              ? 'More was issued than the recipes needed for what the kitchen recorded. Check the ingredient lines below: food cooked but not entered, ingredients left over in the kitchen, waste, or recipe quantities that need updating.'
              : Number(tt.difference_cost) < 0
                ? 'The kitchen recorded more food than the issues would allow. Check that every issue was entered in the store, or the recipe quantities are too high.'
                : 'Issues and recipes match for this period.'}
          </p>
          <p className="mt-1 text-xs text-neutral-500">Ingredients issued on one day and cooked the next will show here as a difference for each day. Look at a week to smooth this out.</p>
        </Card>

        <div className="grid gap-3 sm:grid-cols-4">
          <Card><p className="text-xs text-neutral-600">Food sales</p><p className="tabular text-lg font-bold">{naira(tt.food_sales)}</p></Card>
          <Card><p className="text-xs text-neutral-600">Cost of food sold</p><p className="tabular text-lg font-bold">{naira(tt.sold_value)}</p></Card>
          <Card><p className="text-xs text-neutral-600">Food written off</p><p className="tabular text-lg font-bold text-wrap">{naira(tt.written_off_value)}</p></Card>
          <Card><p className="text-xs text-neutral-600">Issues not confirmed / short</p><p className="tabular text-lg font-bold">{tt.issues_pending} / {tt.issues_disputed}</p></Card>
        </div>

        <Card>
          <h2 className="mb-1 font-bold">At the till: brought forward, added, sold, left</h2>
          <p className="mb-2 text-xs text-neutral-600">Food the kitchen cooked and drinks it handed to the cashier, like the B/f, P/d, S/d and Re columns of the old notebook.</p>
          {data.food.length ? <Table head={['Item', 'Brought forward', 'Added', 'Sold', 'Written off', 'Count +/-', 'Left']}
            rows={data.food.map((f) => [`${f.name} (${f.unit})`, num(f.opening), num(f.produced), num(f.sold), num(f.written_off),
              <span key="c" className={Number(f.count_change) < 0 ? 'text-wrap' : ''}>{signed(f.count_change)}</span>, <b key="l">{num(f.closing)}</b>])} />
            : <Empty>The kitchen recorded nothing in this period.</Empty>}
        </Card>

        <Card>
          <h2 className="mb-1 font-bold">Drinks in the store</h2>
          {data.resale.length ? <Table head={['Item', 'Brought forward', 'Received', 'Issued to kitchen', 'Count +/-', 'Left in store']}
            rows={data.resale.map((r) => [`${r.name} (${r.unit})`, num(r.opening), num(r.received), num(r.issued + r.sold),
              <span key="c" className={Number(r.count_change) < 0 ? 'text-wrap' : ''}>{signed(r.count_change)}</span>, <b key="l">{num(r.closing)}</b>])} />
            : <Empty>No resale stock movement in this period.</Empty>}
        </Card>

        <Card>
          <h2 className="mb-1 font-bold">Ingredient check</h2>
          <p className="mb-2 text-xs text-neutral-600">Issued = what left the store. Needed = worked out from the food recorded (by recipe) and the drinks handed to the cashier. Biggest naira differences first.</p>
          {data.ingredients.length ? <Table head={['Ingredient or drink', 'Issued', 'Needed', 'Difference', 'Naira']}
            rows={data.ingredients.map((g) => [`${g.name} (${g.unit})`, num(g.issued), num(g.expected), signed(g.difference),
              <span key="n" className={Math.abs(Number(g.difference_cost)) >= 1 ? 'text-wrap' : ''}>{naira(g.difference_cost)}</span>])} />
            : <Empty>No issues and no cooking in this period.</Empty>}
        </Card>
      </div>
    )
  })() : null

  return (
    <>
      <KitchenTabs />
      <PageTitle title="Kitchen and Stock Report" hint="What was cooked, sold and left, and whether the raw materials match the food produced."
        action={<Button variant="dark" className="whitespace-nowrap" onClick={() => window.print()}>Print</Button>} />
      <div className="mb-3 flex flex-wrap gap-2">
        {[['today', 'Today'], ['yesterday', 'Yesterday'], ['7d', '7 days'], ['month', 'This month'], ['last', 'Last month']].map(([k, l]) => (
          <button key={k} type="button" onClick={() => preset(k)} className="min-h-10 rounded-full border border-neutral-300 bg-white px-3 text-sm font-semibold">{l}</button>
        ))}
      </div>
      <div className="mb-4 grid grid-cols-2 gap-3">
        <Field label="From"><Input type="date" value={from} max={to} onChange={(e) => e.target.value && setFrom(e.target.value)} /></Field>
        <Field label="To"><Input type="date" value={to} min={from} onChange={(e) => e.target.value && setTo(e.target.value)} /></Field>
      </div>
      <Loaded loading={loading} error={error} reload={reload}>{body}</Loaded>
      <PrintArea page="a4">
        <div style={{ fontFamily: 'Arial, sans-serif', color: '#000', fontSize: '11px' }}>
          <h1 style={{ fontSize: '18px', fontWeight: 800 }}>Kitchen and Stock Report</h1>
          <p style={{ marginBottom: '10px' }}>{period}</p>
          {body}
          <p style={{ fontSize: '10px', marginTop: '16px' }}>Printed {dateOnly(t)} from the Muster Wraps business app. {POWERED_BY}. {SUPPORT_LINE}.</p>
        </div>
      </PrintArea>
    </>
  )
}
