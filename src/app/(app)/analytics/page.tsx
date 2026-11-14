'use client'

import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { addDays, dateOnly, monthStart, naira, num, pct, today } from '@/lib/format'
import type { MenuCost } from '@/lib/types'
import { Card, Empty, Loaded, PageTitle, q, Segmented, useLoad } from '@/components/ui'

interface Perf { id: string; name: string; category: string; units: number; revenue: number; profit: number }
interface Day { day: string; sales: number; meals: number; orders: number }
type Range = '7d' | '30d' | 'month'
type Sort = 'units' | 'revenue' | 'profit' | 'margin'

export default function AnalyticsPage() {
  const t = today()
  const [range, setRange] = useState<Range>('7d')
  const [sort, setSort] = useState<Sort>('profit')
  const from = range === '7d' ? addDays(t, -6) : range === '30d' ? addDays(t, -29) : monthStart(t)
  const { data, loading, error, reload } = useLoad(async () => {
    const [perf, days, costs] = await Promise.all([
      q<Perf[]>(supabase().rpc('item_performance', { p_from: from, p_to: t })),
      q<Day[]>(supabase().rpc('daily_sales', { p_from: from, p_to: t })),
      q<MenuCost[]>(supabase().rpc('menu_costs')),
    ])
    return { perf, days, costs }
  }, [range])

  const rows = useMemo(() => {
    const cost = new Map((data?.costs ?? []).map((c) => [c.id, c]))
    return (data?.perf ?? []).map((p) => ({ ...p, margin: cost.get(p.id)?.margin_pct ?? null, unit_cost: cost.get(p.id)?.unit_cost ?? 0, price: cost.get(p.id)?.price ?? 0 }))
      .sort((a, b) => (sort === 'margin' ? Number(b.margin ?? -999) - Number(a.margin ?? -999) : Number(b[sort]) - Number(a[sort])))
  }, [data, sort])
  const max = Math.max(1, ...(data?.days ?? []).map((d) => Number(d.sales)))
  const totals = (data?.days ?? []).reduce((a, d) => ({ sales: a.sales + Number(d.sales), meals: a.meals + Number(d.meals) }), { sales: 0, meals: 0 })

  return (
    <>
      <PageTitle title="Analytics" hint={`${dateOnly(from)} to ${dateOnly(t)}`} />
      <Segmented value={range} onChange={setRange} options={[{ value: '7d', label: '7 days' }, { value: '30d', label: '30 days' }, { value: 'month', label: 'This month' }]} />
      <Loaded loading={loading} error={error} reload={reload}>
        <Card className="mt-3">
          <h2 className="font-bold">Sales by day</h2>
          <p className="tabular mb-3 text-sm text-neutral-600">{naira(totals.sales)} from {num(totals.meals)} meals</p>
          {totals.sales > 0 ? (
            <div className="flex h-40 items-end gap-1" role="img" aria-label="Bar chart of sales by day">
              {data?.days.map((d) => (
                <div key={d.day} className="flex h-full flex-1 flex-col justify-end" title={`${dateOnly(d.day)}: ${naira(d.sales)}, ${d.meals} meals`}>
                  <div className="rounded-t bg-brand" style={{ height: `${(Number(d.sales) / max) * 100}%`, minHeight: Number(d.sales) > 0 ? 3 : 0 }} />
                  {(data.days.length <= 10) ? <span className="mt-1 text-center text-[10px] text-neutral-500">{d.day.slice(8)}</span> : null}
                </div>
              ))}
            </div>
          ) : <Empty>No sales in this period.</Empty>}
        </Card>

        <h2 className="mb-2 mt-5 font-bold">Menu performance</h2>
        <Segmented value={sort} onChange={setSort} options={[{ value: 'profit', label: 'Profit' }, { value: 'units', label: 'Units' }, { value: 'revenue', label: 'Sales' }, { value: 'margin', label: 'Margin' }]} />
        <div className="mt-3 overflow-x-auto rounded-2xl border border-neutral-200 bg-white">
          <table className="tabular w-full min-w-[34rem] text-sm">
            <thead><tr className="border-b border-neutral-200 text-left text-xs uppercase text-neutral-500">
              <th className="p-3">Item</th><th className="p-3 text-right">Units</th><th className="p-3 text-right">Sales</th><th className="p-3 text-right">Profit</th><th className="p-3 text-right">Margin</th><th className="p-3 text-right">Price at 45% markup</th>
            </tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id} className="border-b border-neutral-100 last:border-0">
                  <td className="p-3 font-semibold">{r.name}<span className="block text-xs font-normal text-neutral-500">{r.category}</span></td>
                  <td className="p-3 text-right">{num(r.units)}</td>
                  <td className="p-3 text-right">{naira(r.revenue)}</td>
                  <td className={`p-3 text-right font-semibold ${Number(r.profit) < 0 ? 'text-wrap' : ''}`}>{naira(r.profit)}</td>
                  <td className="p-3 text-right">{pct(r.margin)}</td>
                  <td className="p-3 text-right">{Number(r.unit_cost) > 0 ? naira(Math.ceil((Number(r.unit_cost) * 1.45) / 50) * 50) : 'n/a'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Loaded>
    </>
  )
}
