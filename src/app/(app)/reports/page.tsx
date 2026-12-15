'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { addDays, dateOnly, monthStart, naira, today } from '@/lib/format'
import { Button, Card, Field, Input, Loaded, PageTitle, PrintArea, q, Row, Segmented, useLoad } from '@/components/ui'

type Tab = 'income' | 'cash' | 'position'
interface Income { sales: number; ingredients_used?: number; production_costs?: { category: string; amount: number }[]; production_total?: number; cost_of_sales: number; gross_profit: number; expenses: { category: string; amount: number }[]; expenses_total: number; salaries: number; staff_transport?: number; wastage: number; total_operating: number; net_profit: number }
interface Cash { opening: number; lines: Record<string, number>; net_change: number; closing: number; closing_cash: number; closing_bank: number }
interface Position { cash: number; bank: number; inventory: number; debtors: number; customer_credit: number; prepaid: number; staff_advances: number; equipment: number; total_assets: number; accrued_expenses: number; salaries_owed?: number; cheques_not_cleared?: number; statutory_owed?: number; total_liabilities: number; owner_capital: number; retained_profit: number; total_equity: number; difference: number }

const CASH_LABEL: Record<string, string> = { sales_cash: 'Cash sales', sales_transfer: 'Transfer sales', sales_pos: 'POS sales', debt_repayments: 'Debtors paying what they owe', owner_in: 'Money put in by owner', stock_purchases: 'Food stuff and drinks bought', expenses: 'Running costs paid', production_costs: 'Production costs paid (gas, firewood and so on)', salaries: 'Salaries, advances, staff transport and PAYE/pension paid', equipment: 'Equipment bought', owner_out: 'Money taken out by owner' }
const CASH_ORDER = Object.keys(CASH_LABEL)

export default function ReportsPage() {
  const t = today()
  const [tab, setTab] = useState<Tab>('income')
  const [from, setFrom] = useState(monthStart(t))
  const [to, setTo] = useState(t)
  const { data, loading, error, reload } = useLoad(async () => {
    if (tab === 'income') return { income: await q<Income>(supabase().rpc('income_statement', { p_from: from, p_to: to })) }
    if (tab === 'cash') return { cash: await q<Cash>(supabase().rpc('cash_flow', { p_from: from, p_to: to })) }
    return { position: await q<Position>(supabase().rpc('financial_position', { p_as_of: to })) }
  }, [tab, from, to])
  const { data: biz } = useLoad(() => q<{ business_name: string }>(supabase().from('settings').select('business_name').eq('id', 1).single()))

  const preset = (k: string) => {
    if (k === 'today') { setFrom(t); setTo(t) }
    if (k === '7d') { setFrom(addDays(t, -6)); setTo(t) }
    if (k === 'month') { setFrom(monthStart(t)); setTo(t) }
    if (k === 'last') { const end = addDays(monthStart(t), -1); setFrom(monthStart(end)); setTo(end) }
    if (k === 'year') { setFrom(t.slice(0, 4) + '-01-01'); setTo(t) }
  }
  const title = tab === 'income' ? 'Income Statement' : tab === 'cash' ? 'Cash Flow Statement' : 'Statement of Financial Position'
  const period = tab === 'position' ? `As at ${dateOnly(to)}` : `${dateOnly(from)} to ${dateOnly(to)}`

  const body = (
    <>
      {data?.income && tab === 'income' ? (() => { const i = data.income; return (
        <>
          <Row label="Sales (including credit sales)" value={naira(i.sales, true)} bold />
          <Row label="Less: cost of sales" value={naira(-i.cost_of_sales, true)} />
          {i.ingredients_used != null ? <Row label="Food stuff, ingredients and drinks used" value={naira(i.ingredients_used, true)} indent /> : null}
          {(i.production_costs ?? []).map((e) => <Row key={'p' + e.category} label={e.category} value={naira(e.amount, true)} indent />)}
          <Row label="Gross profit" value={naira(i.gross_profit, true)} bold tone={i.gross_profit >= 0 ? 'good' : 'bad'} />
          <p className="pt-3 text-sm font-bold">Running costs</p>
          {i.expenses.map((e) => <Row key={e.category} label={e.category} value={naira(e.amount, true)} indent />)}
          <Row label="Salaries and wages" value={naira(i.salaries - Number(i.staff_transport ?? 0), true)} indent />
          {Number(i.staff_transport) ? <Row label="Staff transport (paid daily)" value={naira(i.staff_transport ?? 0, true)} indent /> : null}
          <Row label="Wastage and stock shortage" value={naira(i.wastage, true)} indent />
          <Row label="Total running costs" value={naira(i.total_operating, true)} bold />
          <Row label={i.net_profit >= 0 ? 'Net profit' : 'Net loss'} value={naira(i.net_profit, true)} bold tone={i.net_profit >= 0 ? 'good' : 'bad'} />
        </>) })() : null}
      {data?.cash && tab === 'cash' ? (() => { const c = data.cash; return (
        <>
          <Row label="Opening cash and bank" value={naira(c.opening, true)} bold />
          <p className="pt-3 text-sm font-bold">Money in</p>
          {CASH_ORDER.filter((k) => (c.lines[k] ?? 0) > 0).map((k) => <Row key={k} label={CASH_LABEL[k]} value={naira(c.lines[k], true)} indent />)}
          <p className="pt-3 text-sm font-bold">Money out</p>
          {CASH_ORDER.filter((k) => (c.lines[k] ?? 0) < 0).map((k) => <Row key={k} label={CASH_LABEL[k]} value={naira(c.lines[k], true)} indent />)}
          <Row label="Net change" value={naira(c.net_change, true)} bold tone={c.net_change >= 0 ? 'good' : 'bad'} />
          <Row label="Closing cash and bank" value={naira(c.closing, true)} bold />
          <Row label="Cash at hand" value={naira(c.closing_cash, true)} indent />
          <Row label="Bank" value={naira(c.closing_bank, true)} indent />
        </>) })() : null}
      {data?.position && tab === 'position' ? (() => { const p = data.position; return (
        <>
          <p className="text-sm font-bold">Assets</p>
          <Row label="Cash at hand" value={naira(p.cash, true)} indent />
          <Row label="Bank" value={naira(p.bank, true)} indent />
          <Row label="Stock (inventory)" value={naira(p.inventory, true)} indent />
          <Row label="Debtors (customers owe us)" value={naira(p.debtors, true)} indent />
          <Row label="Prepaid expenses" value={naira(p.prepaid, true)} indent />
          <Row label="Staff advances" value={naira(p.staff_advances, true)} indent />
          <Row label="Equipment (at cost)" value={naira(p.equipment, true)} indent />
          <Row label="Total assets" value={naira(p.total_assets, true)} bold />
          <p className="pt-3 text-sm font-bold">Liabilities</p>
          <Row label="Expenses owed" value={naira(p.accrued_expenses, true)} indent />
          {Number(p.customer_credit) ? <Row label="Customers paid in advance" value={naira(p.customer_credit, true)} indent /> : null}
          {Number(p.salaries_owed) ? <Row label="Salaries approved, not yet paid" value={naira(p.salaries_owed ?? 0, true)} indent /> : null}
          {Number(p.cheques_not_cleared) ? <Row label="Salary cheques given, not yet cleared" value={naira(p.cheques_not_cleared ?? 0, true)} indent /> : null}
          {Number(p.statutory_owed) ? <Row label="PAYE, pension and other deductions to pay the government" value={naira(p.statutory_owed ?? 0, true)} indent /> : null}
          <Row label="Total liabilities" value={naira(p.total_liabilities, true)} bold />
          <p className="pt-3 text-sm font-bold">Owner&apos;s equity</p>
          <Row label="Owner's capital" value={naira(p.owner_capital, true)} indent />
          <Row label="Retained profit" value={naira(p.retained_profit, true)} indent tone={p.retained_profit >= 0 ? 'good' : 'bad'} />
          <Row label="Total equity" value={naira(p.total_equity, true)} bold />
          <Row label="Total liabilities and equity" value={naira(p.total_liabilities + p.total_equity, true)} bold />
          {Number(p.difference) !== 0 ? <p className="mt-2 text-sm text-wrap">Out of balance by {naira(p.difference, true)}. Tell the developer.</p> : null}
        </>) })() : null}
    </>
  )

  return (
    <>
      <PageTitle title="Reports" hint="Choose a statement and a period." action={<Button variant="dark" onClick={() => window.print()}>Print / PDF</Button>} />
      <Segmented value={tab} onChange={setTab} options={[{ value: 'income', label: 'Income' }, { value: 'cash', label: 'Cash flow' }, { value: 'position', label: 'Position' }]} />
      <div className="my-3 flex flex-wrap gap-2">
        {[['today', 'Today'], ['7d', '7 days'], ['month', 'This month'], ['last', 'Last month'], ['year', 'This year']].map(([k, l]) => (
          <button key={k} type="button" onClick={() => preset(k)} className="min-h-10 rounded-full border border-neutral-300 bg-white px-3 text-sm font-semibold">{l}</button>
        ))}
      </div>
      <div className="mb-4 grid grid-cols-2 gap-3">
        {tab !== 'position' ? <Field label="From"><Input type="date" value={from} max={to} onChange={(e) => e.target.value && setFrom(e.target.value)} /></Field> : null}
        <Field label={tab === 'position' ? 'As at' : 'To'}><Input type="date" value={to} min={tab === 'position' ? undefined : from} onChange={(e) => e.target.value && setTo(e.target.value)} /></Field>
      </div>
      <Loaded loading={loading} error={error} reload={reload}>
        <Card>
          <h2 className="text-lg font-bold">{title}</h2>
          <p className="mb-2 text-sm text-neutral-600">{period}</p>
          {body}
        </Card>
        {tab === 'position' ? <p className="mt-2 text-xs text-neutral-500">Equipment is shown at cost, without depreciation. Stock is valued at weighted average cost. Debtors are credit sales not yet paid.</p> : null}
      </Loaded>
      <PrintArea page="a4">
        <div style={{ fontFamily: 'Arial, sans-serif', color: '#000' }}>
          <h1 style={{ fontSize: '20px', fontWeight: 800 }}>{biz?.business_name ?? 'Muster Wraps Limited'}</h1>
          <h2 style={{ fontSize: '16px', fontWeight: 700 }}>{title}</h2>
          <p style={{ fontSize: '12px', marginBottom: '12px' }}>{period}</p>
          {body}
          <p style={{ fontSize: '10px', marginTop: '16px' }}>Printed {dateOnly(t)} from the Muster Wraps business app. Unaudited management figures.</p>
          <p style={{ fontSize: '10px' }}>{POWERED_BY}. {SUPPORT_LINE}.</p>
        </div>
      </PrintArea>
    </>
  )
}
