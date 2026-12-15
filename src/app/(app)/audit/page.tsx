'use client'

import { useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { addDays, dateTime, naira, num, receiptNo, today } from '@/lib/format'
import { ROLE_LABEL } from '@/lib/roles'
import type { Role } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, PageTitle, q, Select, useLoad, useToast } from '@/components/ui'

interface Entry { id: number; at: string; user_id: string | null; actor_role: string | null; action: string; entity: string; entity_id: string | null; details: Record<string, unknown> | null }
interface Person { user_id: string | null; name: string; role: string | null; actions: number; last_at: string; last_sign_in: string | null }
type Names = { people: Map<string, string>; things: Map<string, string> }

const PAGE = 100
const AREAS: Record<string, { label: string; entities: string[] }> = {
  signins: { label: 'Sign-ins and sign-outs', entities: ['session'] },
  till: { label: 'Till: sales, shifts, debtors', entities: ['sales', 'shifts', 'debtors', 'debt_repayments'] },
  kitchen: { label: 'Kitchen: posted to till, store issues', entities: ['prepared_movements', 'issue_batches'] },
  store: { label: 'Store: received, issued, counted', entities: ['stock_movements'] },
  money: { label: 'Expenses and capital', entities: ['expenses', 'capital_entries'] },
  payroll: { label: 'Payroll', entities: ['staff', 'salary_advances', 'staff_deductions', 'pay_runs', 'pay_run_lines', 'staff_attendance', 'salary_payments', 'staff_statutory', 'statutory_remittances'] },
  setup: { label: 'Menu, prices, recipes, settings', entities: ['materials', 'recipes', 'recipe_lines', 'menu_items', 'menu_item_components', 'settings', 'fixed_costs', 'gas_settings'] },
  accounts: { label: 'User accounts', entities: ['profiles'] },
}
const ENTITY: Record<string, string> = {
  sales: 'sale', shifts: 'shift', stock_movements: 'stock movement', materials: 'raw material', menu_items: 'menu item',
  menu_item_components: 'menu item make-up', recipes: 'recipe', recipe_lines: 'recipe line', expenses: 'expense',
  capital_entries: 'capital entry', staff: 'staff record', salary_advances: 'salary advance', staff_deductions: 'pay deduction',
  pay_runs: 'pay run', pay_run_lines: 'pay run line', settings: 'business info', fixed_costs: 'fixed cost', gas_settings: 'gas setting',
  profiles: 'user account', issue_batches: 'store issue', debtors: 'debtor', debt_repayments: 'debt payment', prepared_movements: 'till entry',
  staff_attendance: 'attendance', salary_payments: 'salary payment', staff_statutory: 'statutory deduction setting', statutory_remittances: 'payment to government',
}
const VERB: Record<string, string> = { insert: 'added', update: 'changed', delete: 'deleted' }
const METHOD: Record<string, string> = { cash: 'cash', transfer: 'transfer', pos: 'POS', credit: 'credit' }
const roleLabel = (r: string | null) => (r && r in ROLE_LABEL ? ROLE_LABEL[r as Role] : r ?? '')

/** A plain sentence for each entry: what the person did. */
function describe(e: Entry, n: Names): { text: string; more?: string } {
  const d = (e.details ?? {}) as Record<string, unknown>
  const v = (k: string) => d[k] as string | number | null | undefined
  const thing = n.things.get(String(v('recipe_id') ?? v('material_id') ?? '')) ?? 'an item'
  const changes = () => Object.entries(d).map(([k, c]) => { const x = c as { from: unknown; to: unknown }; return `${k.replace(/_/g, ' ')}: ${String(x?.from ?? '')} → ${String(x?.to ?? '')}` }).join(' · ')
  if (e.entity === 'session') {
    return { text: e.action === 'sign_in' ? 'signed in' : e.action === 'idle_sign_out' ? 'was signed out after being idle' : 'signed out' }
  }
  if (e.action === 'update') {
    if (e.entity === 'sales' && d.status) {
      const to = (d.status as { to: string }).to
      return { text: to === 'void_requested' ? 'asked to void a sale' : to === 'void' ? 'voided a sale' : 'kept a sale (void rejected)', more: d.void_reason ? `Reason: ${(d.void_reason as { to: string }).to}` : undefined }
    }
    if (e.entity === 'shifts' && d.closed_at) return { text: 'closed a shift', more: changes() }
    if (e.entity === 'issue_batches' && d.status) {
      const to = (d.status as { to: string }).to
      return { text: to === 'confirmed' ? 'confirmed a store issue' : 'reported a shortfall on a store issue', more: d.kitchen_note ? String((d.kitchen_note as { to: string }).to) : undefined }
    }
    return { text: `changed a ${ENTITY[e.entity] ?? e.entity}`, more: changes() }
  }
  if (e.action === 'insert') {
    switch (e.entity) {
      case 'sales': return { text: `recorded sale ${receiptNo(Number(v('receipt_no')))}, ${naira(Number(v('total')))} by ${METHOD[String(v('payment_method'))] ?? v('payment_method')}` }
      case 'shifts': return { text: `opened the till with ${naira(Number(v('opening_float') ?? 0))}` }
      case 'prepared_movements': {
        const qty = Number(v('quantity'))
        const note = v('note') ? ` (${v('note')})` : ''
        if (v('type') === 'produce') return { text: `posted ${num(qty)} ${thing} to the till${note}` }
        if (v('type') === 'write_off') return { text: `took ${num(-qty)} ${thing} off the till${note}` }
        return { text: `corrected ${thing} at the till by ${qty > 0 ? '+' : ''}${num(qty)}${note}` }
      }
      case 'stock_movements': {
        const qty = Number(v('quantity'))
        const t = v('type')
        if (t === 'receive') return { text: `received ${num(qty)} of ${thing}`, more: `${naira(Number(v('total_cost') ?? 0))}${v('supplier') ? ` from ${v('supplier')}` : ''}` }
        if (t === 'issue') return { text: `issued ${num(-qty)} of ${thing} to the kitchen` }
        if (t === 'adjust') return { text: `counted ${thing}: ${qty > 0 ? '+' : ''}${num(qty)} against the records`, more: v('note') ? String(v('note')) : undefined }
        if (t === 'opening') return { text: `entered opening stock of ${num(qty)} ${thing}` }
        return { text: `${t ?? 'moved'} ${num(qty)} of ${thing}` }
      }
      case 'debtors': return { text: `added debtor ${v('name')} with a limit of ${naira(Number(v('credit_limit') ?? 0))}` }
      case 'debt_repayments': return { text: `recorded a debt payment of ${naira(Number(v('amount')))} by ${METHOD[String(v('method'))] ?? v('method')}` }
      case 'expenses': return { text: `recorded an expense: ${v('category')} ${naira(Number(v('amount')))}`, more: v('description') ? String(v('description')) : undefined }
      case 'staff_deductions': return { text: `recorded a ${v('kind')} deduction of ${naira(Number(v('amount')))}`, more: String(v('reason') ?? '') }
      case 'salary_advances': return { text: `recorded a salary advance of ${naira(Number(v('amount')))}` }
      case 'issue_batches': return { text: 'issued items from the store to the kitchen', more: v('note') ? String(v('note')) : undefined }
    }
  }
  if (e.action === 'delete' && e.entity === 'prepared_movements') {
    return { text: `removed a till entry of ${num(Number(v('quantity')))} ${thing}`, more: v('note') ? String(v('note')) : undefined }
  }
  const brief = ['name', 'staff_name', 'category', 'type', 'quantity', 'total', 'amount'].filter((k) => d[k] != null && d[k] !== '').map((k) => `${k.replace(/_/g, ' ')}: ${String(d[k])}`).join(' · ')
  return { text: `${VERB[e.action] ?? e.action} a ${ENTITY[e.entity] ?? e.entity}${d.name ? `: ${d.name}` : ''}`, more: brief }
}

export default function ActivityLogPage() {
  const toast = useToast()
  const t = today()
  const [from, setFrom] = useState(t)
  const [to, setTo] = useState(t)
  const [person, setPerson] = useState('')
  const [role, setRole] = useState('')
  const [area, setArea] = useState('')
  const [rows, setRows] = useState<Entry[]>([])
  const [more, setMore] = useState(false)
  const [busy, setBusy] = useState(false)

  const { data: base } = useLoad(async () => {
    const [people, materials, recipes] = await Promise.all([
      q<{ id: string; full_name: string; role: string }[]>(supabase().from('profiles').select('id, full_name, role').order('full_name')),
      q<{ id: string; name: string }[]>(supabase().from('materials').select('id, name')),
      q<{ id: string; name: string }[]>(supabase().from('recipes').select('id, name')),
    ])
    return {
      people,
      names: { people: new Map(people.map((p) => [p.id, p.full_name])), things: new Map([...materials, ...recipes].map((x) => [x.id, x.name])) } as Names,
    }
  })
  const { data: summary, loading, error, reload } = useLoad(() => q<Person[]>(supabase().rpc('audit_summary', { p_from: from, p_to: to })), [from, to])

  async function fetchPage(offset: number) {
    let query = supabase().from('audit_log').select('id, at, user_id, actor_role, action, entity, entity_id, details')
      .gte('at', `${from}T00:00:00+01:00`).lt('at', `${addDays(to, 1)}T00:00:00+01:00`)
      .order('at', { ascending: false }).order('id', { ascending: false }).range(offset, offset + PAGE - 1)
    if (person) query = query.eq('user_id', person)
    if (role) query = query.eq('actor_role', role)
    if (area) query = query.in('entity', AREAS[area].entities)
    return q<Entry[]>(query)
  }
  useEffect(() => {
    let live = true
    setBusy(true)
    fetchPage(0).then((r) => { if (live) { setRows(r); setMore(r.length === PAGE) } })
      .catch((e) => toast(String(e?.message ?? e), 'error')).finally(() => live && setBusy(false))
    return () => { live = false }
  }, [from, to, person, role, area]) // eslint-disable-line react-hooks/exhaustive-deps
  async function loadMore() {
    setBusy(true)
    try { const r = await fetchPage(rows.length); setRows([...rows, ...r]); setMore(r.length === PAGE) }
    catch (e) { toast(String((e as Error)?.message ?? e), 'error') } finally { setBusy(false) }
  }

  const who = (e: Entry) => (e.user_id && base?.names.people.get(e.user_id)) || 'Database (no login)'
  function download() {
    if (!base) return
    const cell = (x: string) => `"${x.replace(/"/g, '""')}"`
    const lines = [['Time', 'Person', 'Role', 'Activity', 'Details'].join(',')].concat(rows.map((e) => {
      const d = describe(e, base.names)
      return [dateTime(e.at), who(e), roleLabel(e.actor_role), d.text, d.more ?? ''].map(cell).join(',')
    }))
    const url = URL.createObjectURL(new Blob(['﻿' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' }))
    const a = document.createElement('a'); a.href = url; a.download = `muster-wraps-activity-${from}-to-${to}.csv`; a.click(); URL.revokeObjectURL(url)
  }
  const preset = (k: string) => {
    if (k === 'today') { setFrom(t); setTo(t) }
    if (k === 'yesterday') { setFrom(addDays(t, -1)); setTo(addDays(t, -1)) }
    if (k === '7d') { setFrom(addDays(t, -6)); setTo(t) }
    if (k === '30d') { setFrom(addDays(t, -29)); setTo(t) }
  }

  return (
    <>
      <PageTitle title="Activity Log" hint="Everything staff do in the app, newest first. Only you and the Super Admin can see this. Entries cannot be changed or deleted."
        action={<Button variant="dark" className="whitespace-nowrap" onClick={download} disabled={!rows.length}>Download</Button>} />
      <div className="mb-3 flex flex-wrap gap-2">
        {[['today', 'Today'], ['yesterday', 'Yesterday'], ['7d', '7 days'], ['30d', '30 days']].map(([k, l]) => (
          <button key={k} type="button" onClick={() => preset(k)} className="min-h-10 rounded-full border border-neutral-300 bg-white px-3 text-sm font-semibold">{l}</button>
        ))}
      </div>
      <div className="mb-3 grid grid-cols-2 gap-3 md:grid-cols-5">
        <Field label="From"><Input type="date" value={from} max={to} onChange={(e) => e.target.value && setFrom(e.target.value)} /></Field>
        <Field label="To"><Input type="date" value={to} min={from} onChange={(e) => e.target.value && setTo(e.target.value)} /></Field>
        <Field label="Person"><Select value={person} onChange={(e) => setPerson(e.target.value)}><option value="">Everyone</option>{base?.people.map((p) => <option key={p.id} value={p.id}>{p.full_name || 'No name'}</option>)}</Select></Field>
        <Field label="Role"><Select value={role} onChange={(e) => setRole(e.target.value)}><option value="">All roles</option>{(Object.keys(ROLE_LABEL) as Role[]).map((r) => <option key={r} value={r}>{ROLE_LABEL[r]}</option>)}</Select></Field>
        <Field label="Area"><Select value={area} onChange={(e) => setArea(e.target.value)}><option value="">Everything</option>{Object.entries(AREAS).map(([k, a]) => <option key={k} value={k}>{a.label}</option>)}</Select></Field>
      </div>

      <Loaded loading={loading} error={error} reload={reload}>
        {summary?.length ? (
          <div className="mb-4">
            <h2 className="mb-2 font-bold">Who did what in this period</h2>
            <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
              {summary.map((p) => (
                <Card key={p.user_id ?? 'system'} onClick={p.user_id ? () => setPerson(person === p.user_id ? '' : p.user_id!) : undefined}
                  className={person && person === p.user_id ? 'border-brand' : ''}>
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0"><p className="truncate font-semibold">{p.name}</p>{p.role ? <Badge>{roleLabel(p.role)}</Badge> : null}</div>
                    <div className="text-right"><p className="tabular text-xl font-bold">{num(p.actions)}</p><p className="text-xs text-neutral-600">actions</p></div>
                  </div>
                  <p className="mt-1 text-xs text-neutral-600">Last active {dateTime(p.last_at)}{p.last_sign_in ? ` · signed in ${dateTime(p.last_sign_in)}` : ''}</p>
                </Card>
              ))}
            </div>
            <p className="mt-1 text-xs text-neutral-500">Tap a person to see only their activity.</p>
          </div>
        ) : null}
      </Loaded>

      {rows.length && base ? (
        <div className="space-y-2">
          {rows.map((e) => {
            const d = describe(e, base.names)
            return (
              <Card key={e.id}>
                <div className="flex flex-wrap items-center gap-x-2 gap-y-1">
                  <b className="text-sm">{who(e)}</b>
                  {e.actor_role ? <Badge tone="brand">{roleLabel(e.actor_role)}</Badge> : null}
                  <span className="ml-auto text-xs text-neutral-500">{dateTime(e.at)}</span>
                </div>
                <p className="mt-1 text-sm">{d.text}</p>
                {d.more ? <p className="break-words text-xs text-neutral-600">{d.more}</p> : null}
              </Card>
            )
          })}
          {more ? <Button variant="secondary" className="w-full" busy={busy} onClick={loadMore}>Show older</Button> : null}
        </div>
      ) : busy ? null : <Empty>No activity in this period{person || role || area ? ' for these choices' : ''}.</Empty>}
    </>
  )
}
