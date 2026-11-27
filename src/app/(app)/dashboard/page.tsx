'use client'

import Link from 'next/link'
import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, naira, num, pct } from '@/lib/format'
import { Button, Card, Loaded, q, Segmented, useLoad } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

type Period = 'today' | '7d' | 'month' | 'last_month'
interface Perf { name: string; units: number; profit: number }
interface Marg { name: string; margin_pct: number; profit: number }
interface Dash {
  meals_24h: number; meals_prev_24h: number; meals_today: number; meals_this_month: number; meals_last_month: number
  sales_today: { total: number; cash: number; transfer: number; pos: number; credit?: number; orders: number }; sales_yesterday: number
  sell_only_prepared?: boolean
  kitchen?: { name: string; unit: string; produced: number; sold: number; wasted: number; left: number; old: number }[]
  debtors?: { owed: number; count: number; overdue_count: number; overdue_amount: number }
  break_even: { daily_fixed: number; contribution: number; meals_needed: number | null }
  performance: { has_sales: boolean; best_selling: Perf | null; best_performing: Perf | null; worst_performing: Perf | null }
  margins: { best_margin: Marg | null; least_margin: Marg | null; below_target: { name: string; markup_pct: number }[] }
  month: { sales: number; gross_profit: number; net_profit: number }
  cash: number; bank: number
  attention: {
    low_stock: { name: string; stock_qty: number; base_unit: string }[]; pending_voids: number
    shift_differences: { cashier: string; difference: number }[]; price_changes: { name: string; old_price: number; new_price: number; by: string | null }[]
    stock_adjustments: { name: string; quantity: number; base_unit: string; cost: number }[]
    handover_differences?: { cashier: string; from: string | null; difference: number }[]
    open_too_long?: { cashier: string; opened_at: string }[]
    issues_pending?: number
    issues_disputed?: { at: string; by: string | null; note: string }[]
    old_food?: { name: string; old: number; unit: string; keeps_days: number }[]
    overdue_debts?: { name: string; balance: number; days: number }[]
  }
}

function Trend({ now, before, label, money }: { now: number; before: number; label: string; money?: boolean }) {
  if (!before && !now) return <span className="text-xs text-neutral-500">No sales {label} either</span>
  const up = now >= before
  return <span className={`text-xs font-semibold ${up ? 'text-ring' : 'text-wrap'}`}>{up ? '▲' : '▼'} {money ? naira(Math.abs(now - before)) : num(Math.abs(now - before))} vs {label}</span>
}
function Stat({ label, value, sub, tone, children }: { label: string; value: string; sub?: React.ReactNode; tone?: 'good' | 'bad'; children?: React.ReactNode }) {
  return (
    <Card>
      <p className="text-sm font-medium text-neutral-600">{label}</p>
      <p className={`tabular mt-1 text-3xl font-extrabold leading-tight ${tone === 'good' ? 'text-ring' : tone === 'bad' ? 'text-wrap' : ''}`}>{value}</p>
      {sub ? <div className="mt-1 text-sm text-neutral-600">{sub}</div> : null}
      {children}
    </Card>
  )
}

export default function DashboardPage() {
  const profile = useProfile()
  const [period, setPeriod] = useState<Period>('month')
  const [quiz, setQuiz] = useState(false)
  const { data: d, loading, error, reload } = useLoad(() => q<Dash>(supabase().rpc('dashboard', { p_period: period })), [period])
  const first = profile.full_name.split(' ')[0] || 'there'

  const need = d?.break_even.meals_needed ?? null
  const progress = d && need ? Math.min(100, (Number(d.meals_today) / need) * 100) : 0
  const att = d?.attention
  const attentionCount = att ? att.low_stock.length + Number(att.pending_voids) + att.shift_differences.length + att.price_changes.length + att.stock_adjustments.length + (att.handover_differences?.length ?? 0) + (att.open_too_long?.length ?? 0) + (d?.margins.below_target.length ?? 0)
    + (Number(att.issues_pending ?? 0) > 0 ? 1 : 0) + (att.issues_disputed?.length ?? 0) + (att.old_food?.length ?? 0) + (att.overdue_debts?.length ?? 0) : 0
  const hide = (v: string) => (quiz ? '? ? ?' : v)

  return (
    <>
      <div className="mb-4 flex items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-bold md:text-2xl">Good day, {first}</h1>
          <p className="text-sm text-neutral-600">Your business at a glance.</p>
        </div>
        <Button variant={quiz ? 'dark' : 'secondary'} size="sm" onClick={() => setQuiz(!quiz)}>{quiz ? 'Show numbers' : 'Quiz me'}</Button>
      </div>
      {quiz ? <p className="mb-3 rounded-xl bg-orange-50 p-3 text-sm">Say each number from memory, then tap <b>Show numbers</b> to check yourself.</p> : null}
      <Loaded loading={loading && !d} error={error} reload={reload}>
        {d ? (
          <div className="space-y-3">
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
              <Stat label="Meals sold, last 24 hours" value={hide(num(d.meals_24h))} sub={<Trend now={Number(d.meals_24h)} before={Number(d.meals_prev_24h)} label="the 24 hours before" />} />
              <Stat label="Sales today" value={hide(naira(d.sales_today.total))}
                sub={<span className="tabular">Cash {naira(d.sales_today.cash)} · Transfer {naira(d.sales_today.transfer)} · POS {naira(d.sales_today.pos)}{Number(d.sales_today.credit ?? 0) > 0 ? ` · Credit ${naira(d.sales_today.credit)}` : ''}</span>}>
                <div className="mt-1"><Trend now={Number(d.sales_today.total)} before={Number(d.sales_yesterday)} label="yesterday" money /></div>
              </Stat>
              <Stat label="Break-even today" value={need ? hide(`${num(d.meals_today)} of ${num(need)} meals`) : 'Not set'}
                sub={need ? (Number(d.meals_today) >= need ? <span className="font-semibold text-ring">✓ Costs covered. Every meal now adds about {naira(d.break_even.contribution)} profit.</span> : <span>{num(need - Number(d.meals_today))} more to cover {naira(Math.round(Number(d.break_even.daily_fixed)))} of daily fixed costs</span>) : 'Add fixed costs under Business Info'}>
                <div className="mt-2 h-3 overflow-hidden rounded-full bg-neutral-200" role="progressbar" aria-valuenow={Math.round(progress)} aria-valuemin={0} aria-valuemax={100}>
                  <div className={`h-full rounded-full ${progress >= 100 ? 'bg-ring' : 'bg-brand'}`} style={{ width: `${progress}%` }} />
                </div>
              </Stat>
              <Stat label="Meals sold last month" value={hide(num(d.meals_last_month))} sub={<span>This month so far: <b className="tabular">{num(d.meals_this_month)}</b></span>} />
              <Stat label="Net profit this month" value={hide(naira(d.month.net_profit))} tone={Number(d.month.net_profit) >= 0 ? 'good' : 'bad'}
                sub={<span className="tabular">{Number(d.month.net_profit) >= 0 ? '▲ Profit' : '▼ Loss'} · Sales {naira(d.month.sales)} · Gross profit {naira(d.month.gross_profit)}</span>} />
              <Stat label="Cash and bank" value={hide(naira(Number(d.cash) + Number(d.bank)))} sub={<span className="tabular">Cash at hand {naira(d.cash)} · Bank {naira(d.bank)}</span>} />
              {d.debtors ? (
                <Stat label="Owed by debtors" value={hide(naira(d.debtors.owed))} tone={Number(d.debtors.overdue_count) > 0 ? 'bad' : undefined}
                  sub={<Link href="/debtors" className="underline">{num(d.debtors.count)} customer{Number(d.debtors.count) === 1 ? '' : 's'} owing{Number(d.debtors.overdue_count) > 0 ? ` · ${num(d.debtors.overdue_count)} over 30 days (${naira(d.debtors.overdue_amount)})` : ''}</Link>} />
              ) : null}
            </div>

            {d.kitchen ? (
              <Card>
                <div className="mb-1 flex flex-wrap items-center justify-between gap-2">
                  <h2 className="text-lg font-bold">Kitchen today</h2>
                  <Link href="/kitchen/report" className="text-sm font-semibold underline">Full kitchen and stock report</Link>
                </div>
                <p className="mb-2 text-xs text-neutral-600">Till limited to what the kitchen prepared: <b>{d.sell_only_prepared ? 'On' : 'Off'}</b> (change in Data Entry &gt; Business Info)</p>
                {d.kitchen.some((k) => Number(k.produced) || Number(k.sold) || Number(k.left)) ? (
                  <div className="-mx-4 overflow-x-auto px-4">
                    <table className="w-full text-sm">
                      <thead><tr className="border-b border-neutral-300 text-left text-xs text-neutral-600"><th className="py-1.5">Food</th><th className="text-right">Cooked</th><th className="text-right">Sold</th><th className="text-right">Left</th></tr></thead>
                      <tbody>
                        {d.kitchen.filter((k) => Number(k.produced) || Number(k.sold) || Number(k.left) || Number(k.wasted)).map((k) => (
                          <tr key={k.name} className="tabular border-b border-neutral-100">
                            <td className="py-1.5 font-medium">{k.name}{Number(k.wasted) ? <span className="block text-xs font-normal text-wrap">{num(k.wasted)} written off</span> : null}</td>
                            <td className="text-right">{hide(num(k.produced))}</td><td className="text-right">{hide(num(k.sold))}</td>
                            <td className={`text-right font-bold ${Number(k.left) <= 0 ? 'text-wrap' : ''}`}>{hide(num(Math.max(Number(k.left), 0)))}{Number(k.old) > 0 ? ' *' : ''}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                    {d.kitchen.some((k) => Number(k.old) > 0) ? <p className="mt-1 text-xs text-neutral-600">* includes food older than it keeps</p> : null}
                  </div>
                ) : <p className="text-sm text-neutral-600">The kitchen has not recorded any food today.</p>}
              </Card>
            ) : null}

            <div className="pt-2">
              <h2 className="mb-2 text-lg font-bold">Your menu</h2>
              <Segmented value={period} onChange={setPeriod} options={[{ value: 'today', label: 'Today' }, { value: '7d', label: '7 days' }, { value: 'month', label: 'This month' }, { value: 'last_month', label: 'Last month' }]} />
            </div>
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
              {d.performance.has_sales ? (
                <>
                  <Stat label="Best selling meal" value={hide(d.performance.best_selling?.name ?? 'n/a')} sub={<span className="tabular">{num(d.performance.best_selling?.units)} sold</span>} />
                  <Stat label="Best performing meal" value={hide(d.performance.best_performing?.name ?? 'n/a')} tone="good" sub={<span className="tabular">▲ Earned {naira(d.performance.best_performing?.profit)} profit</span>} />
                  <Stat label="Worst performing meal" value={hide(d.performance.worst_performing?.name ?? 'n/a')} tone="bad"
                    sub={<span className="tabular">▼ {Number(d.performance.worst_performing?.units) === 0 ? 'Not sold in this period' : `Earned only ${naira(d.performance.worst_performing?.profit)}`}</span>} />
                </>
              ) : (
                <Card className="sm:col-span-2 lg:col-span-3"><p className="text-sm text-neutral-600">No meals sold in this period yet. Best selling, best performing and worst performing meals appear after the first sales.</p></Card>
              )}
              <Stat label="Meal with the best margin" value={hide(d.margins.best_margin?.name ?? 'n/a')} tone="good" sub={<span className="tabular">▲ {pct(d.margins.best_margin?.margin_pct)} of the price is profit ({naira(d.margins.best_margin?.profit)} each)</span>} />
              <Stat label="Meal with the least margin" value={hide(d.margins.least_margin?.name ?? 'n/a')} tone="bad" sub={<span className="tabular">▼ {pct(d.margins.least_margin?.margin_pct)} of the price is profit ({naira(d.margins.least_margin?.profit)} each)</span>} />
            </div>

            <Card>
              <div className="mb-1 flex items-center justify-between">
                <h2 className="text-lg font-bold">Needs attention</h2>
                {attentionCount ? <span className="rounded-full bg-wrap px-2.5 py-0.5 text-sm font-bold text-white">{attentionCount}</span> : null}
              </div>
              {attentionCount && att ? (
                <ul className="divide-y divide-neutral-100 text-sm">
                  {(att.issues_disputed ?? []).map((x, i) => <li key={'d' + i} className="py-2"><Link href="/kitchen/issues" className="font-semibold text-wrap underline">Kitchen reported a shortfall on a store issue ({dateTime(x.at)}): &quot;{x.note}&quot;{x.by ? ` (${x.by})` : ''}</Link></li>)}
                  {Number(att.issues_pending ?? 0) > 0 ? <li className="py-2"><Link href="/kitchen/issues" className="underline">{att.issues_pending} store issue{Number(att.issues_pending) === 1 ? '' : 's'} not confirmed by the kitchen after 6 hours</Link></li> : null}
                  {(att.old_food ?? []).map((f) => <li key={'f' + f.name} className="tabular py-2">Older food: <b>{f.name}</b>, {num(f.old)} {f.unit} cooked more than {f.keeps_days} days ago</li>)}
                  {(att.overdue_debts ?? []).map((x) => <li key={'od' + x.name} className="tabular py-2"><Link href="/debtors" className="underline"><b>{x.name}</b> owes {naira(x.balance)}, running {x.days} days</Link></li>)}
                  {Number(att.pending_voids) > 0 ? <li className="py-2"><Link href="/approvals" className="font-semibold text-wrap underline">{att.pending_voids} void request{Number(att.pending_voids) === 1 ? '' : 's'} waiting for your decision</Link></li> : null}
                  {(att.open_too_long ?? []).map((s, i) => <li key={'o' + i} className="py-2"><Link href="/approvals" className="font-semibold text-wrap underline">{s.cashier}&apos;s shift has been open since {dateTime(s.opened_at)}. Close it from Approvals</Link></li>)}
                  {(att.handover_differences ?? []).map((s, i) => <li key={'h' + i} className="tabular py-2">Handover {Number(s.difference) < 0 ? 'short' : 'over'} by <b>{naira(Math.abs(Number(s.difference)))}</b> when {s.cashier} took the till{s.from ? ` from ${s.from}` : ''}</li>)}
                  {att.shift_differences.map((s, i) => <li key={'s' + i} className="tabular py-2">Till {Number(s.difference) < 0 ? 'short' : 'over'} by <b>{naira(Math.abs(Number(s.difference)))}</b> ({s.cashier})</li>)}
                  {att.low_stock.map((s) => <li key={'l' + s.name} className="tabular py-2">Low stock: <b>{s.name}</b>, {num(s.stock_qty)} {s.base_unit} left</li>)}
                  {att.stock_adjustments.map((s, i) => <li key={'a' + i} className="tabular py-2">Stock count: <b>{s.name}</b> {Number(s.quantity) < 0 ? 'short' : 'over'} by {num(Math.abs(Number(s.quantity)))} {s.base_unit} ({naira(Math.abs(Number(s.cost)))})</li>)}
                  {att.price_changes.map((p, i) => <li key={'p' + i} className="tabular py-2">Price change: <b>{p.name}</b> {naira(p.old_price)} to {naira(p.new_price)}{p.by ? ` by ${p.by}` : ''}</li>)}
                  {d.margins.below_target.length ? <li className="py-2">Priced below target markup: <b>{d.margins.below_target.map((b) => `${b.name} (${pct(b.markup_pct)})`).join(', ')}</b></li> : null}
                </ul>
              ) : <p className="text-sm text-ring">✓ Nothing needs your attention.</p>}
            </Card>
          </div>
        ) : null}
      </Loaded>
    </>
  )
}
