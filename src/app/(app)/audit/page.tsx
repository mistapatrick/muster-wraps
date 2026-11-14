'use client'

import { supabase } from '@/lib/supabase/client'
import { dateTime } from '@/lib/format'
import { Card, Empty, Loaded, PageTitle, q, useLoad } from '@/components/ui'

interface Entry { id: number; at: string; user_id: string | null; action: string; entity: string; details: Record<string, unknown> | null }
const ENTITY: Record<string, string> = { sales: 'Sale', shifts: 'Shift', stock_movements: 'Stock movement', materials: 'Raw material', menu_items: 'Menu item', menu_item_components: 'Menu item make-up', recipes: 'Recipe', recipe_lines: 'Recipe line', expenses: 'Expense', capital_entries: 'Capital entry', staff: 'Staff', salary_advances: 'Salary advance', pay_runs: 'Pay run', pay_run_lines: 'Pay run line', settings: 'Business info', fixed_costs: 'Fixed cost', gas_settings: 'Gas setting', profiles: 'User account' }
const VERB: Record<string, string> = { insert: 'added', update: 'changed', delete: 'deleted' }

function summary(e: Entry) {
  const d = e.details ?? {}
  if (e.action === 'update') return Object.entries(d).map(([k, v]) => { const c = v as { from: unknown; to: unknown }; return `${k}: ${String(c.from)} → ${String(c.to)}` }).join(' · ')
  return ['name', 'staff_name', 'category', 'type', 'quantity', 'total', 'amount', 'total_cost'].filter((k) => d[k] != null && d[k] !== '').map((k) => `${k}: ${String(d[k])}`).join(' · ')
}

export default function AuditPage() {
  const { data, loading, error, reload } = useLoad(async () => {
    const [log, people] = await Promise.all([
      q<Entry[]>(supabase().from('audit_log').select('id, at, user_id, action, entity, details').order('at', { ascending: false }).limit(200)),
      q<{ id: string; full_name: string }[]>(supabase().from('profiles').select('id, full_name')),
    ])
    return { log, names: new Map(people.map((p) => [p.id, p.full_name])) }
  })
  return (
    <>
      <PageTitle title="Audit Log" hint="The latest 200 changes. Entries cannot be edited or deleted." />
      <Loaded loading={loading} error={error} reload={reload}>
        {data?.log.length ? (
          <div className="space-y-2">
            {data.log.map((e) => (
              <Card key={e.id}>
                <p className="text-sm"><b>{(e.user_id && data.names.get(e.user_id)) || 'System'}</b> {VERB[e.action] ?? e.action} a <b>{(ENTITY[e.entity] ?? e.entity).toLowerCase()}</b></p>
                <p className="break-words text-sm text-neutral-600">{summary(e)}</p>
                <p className="text-xs text-neutral-500">{dateTime(e.at)}</p>
              </Card>
            ))}
          </div>
        ) : <Empty>Nothing recorded yet.</Empty>}
      </Loaded>
    </>
  )
}
