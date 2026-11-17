'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateOnly, errorText, naira, today } from '@/lib/format'
import { expenseSchema, firstError } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Account, Expense } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, Select, Toggle, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

const EXTRA = ['Fuel', 'Repairs', 'Transport', 'Cleaning', 'Bank charges', 'Miscellaneous']
const blank = () => ({ expense_date: today(), category: '', description: '', amount: '', account: 'cash' as Account, period: false, covers_from: today(), covers_to: today() })

export default function ExpensesPage() {
  const toast = useToast()
  const profile = useProfile()
  const isAdmin = profile.role === 'admin' || profile.role === 'super_admin'
  const { data, loading, error, reload } = useLoad(async () => {
    const [expenses, fixed] = await Promise.all([
      q<Expense[]>(supabase().from('expenses').select('*').order('expense_date', { ascending: false }).order('created_at', { ascending: false }).limit(100)),
      q<{ name: string }[]>(supabase().from('fixed_costs').select('name').order('name')),
    ])
    return { expenses, categories: [...new Set([...fixed.map((f) => f.name), ...EXTRA])] }
  })
  const [form, setForm] = useState<ReturnType<typeof blank> | null>(null)
  const [busy, setBusy] = useState(false)
  const req = useRequestRef()
  const set = (patch: Partial<ReturnType<typeof blank>>) => setForm((f) => (f ? { ...f, ...patch } : f))

  async function save() {
    if (!form) return
    const { data: v, error: invalid } = firstError(expenseSchema, {
      expense_date: form.expense_date, category: form.category, description: form.description, amount: form.amount, account: form.account,
      covers_from: form.period ? form.covers_from : null, covers_to: form.period ? form.covers_to : null,
    })
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      // A repeat of the same expense with the same reference is ignored by the database.
      await q(supabase().from('expenses').upsert({ ...v, client_ref: req.refFor(v) }, { onConflict: 'client_ref', ignoreDuplicates: true }))
      req.reset()
      toast('Expense recorded'); setForm(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function remove(id: string) {
    if (!window.confirm('Delete this expense? The deletion is recorded in the audit log.')) return
    try { await q(supabase().from('expenses').delete().eq('id', id)); toast('Deleted'); reload() } catch (e) { toast(errorText(e), 'error') }
  }

  return (
    <>
      <PageTitle title="Expenses" hint="Money out, other than stock purchases and salaries." action={<Button onClick={() => setForm(blank())}>+ Add</Button>} />
      <Loaded loading={loading} error={error} reload={reload}>
        {data?.expenses.length ? (
          <div className="space-y-2">
            {data.expenses.map((x) => (
              <Card key={x.id} className="flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-semibold">{x.category}</p>
                  <p className="truncate text-sm text-neutral-600">{dateOnly(x.expense_date)}{x.description ? ` · ${x.description}` : ''}</p>
                  <div className="mt-1 flex gap-1"><Badge>{x.account === 'cash' ? 'Cash' : 'Bank'}</Badge>{x.covers_from ? <Badge tone="brand">Covers {dateOnly(x.covers_from)} to {dateOnly(x.covers_to!)}</Badge> : null}</div>
                </div>
                <div className="text-right">
                  <p className="tabular text-lg font-bold text-wrap">{naira(x.amount)}</p>
                  {isAdmin ? <button type="button" className="min-h-10 text-sm text-neutral-500 underline" onClick={() => remove(x.id)}>Delete</button> : null}
                </div>
              </Card>
            ))}
          </div>
        ) : <Empty>No expenses recorded yet.</Empty>}
      </Loaded>

      <Modal open={!!form} onClose={() => setForm(null)} title="New expense" footer={<Button className="flex-1" size="lg" busy={busy} onClick={save}>Save expense</Button>}>
        {form ? (
          <>
            <Field label="Category">
              <Select value={form.category} onChange={(e) => set({ category: e.target.value })}><option value="">Choose a category</option>{data?.categories.map((c) => <option key={c}>{c}</option>)}</Select>
            </Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Amount (₦)"><NumberInput value={form.amount} onChange={(e) => set({ amount: e.target.value })} placeholder="0" /></Field>
              <Field label="Date paid"><Input type="date" value={form.expense_date} max={today()} onChange={(e) => set({ expense_date: e.target.value })} /></Field>
            </div>
            <Field label="Paid from"><Select value={form.account} onChange={(e) => set({ account: e.target.value as Account })}><option value="cash">Cash</option><option value="bank">Bank</option></Select></Field>
            <Field label="Description (optional)"><Input value={form.description} onChange={(e) => set({ description: e.target.value })} maxLength={200} /></Field>
            <Toggle label="This payment covers a period (rent, annual permit)" checked={form.period} onChange={(v) => set({ period: v })} />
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
