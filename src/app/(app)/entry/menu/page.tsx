'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, naira, pct } from '@/lib/format'
import { firstError, menuItemSchema, qtySchema } from '@/lib/schemas'
import type { MenuCost } from '@/lib/types'
import { Badge, Button, Card, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, Select, Toggle, useLoad, useToast } from '@/components/ui'

const CATS = ['Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks'] as const
type Form = { id?: string; name: string; category: (typeof CATS)[number]; price: string; counts_as_meal: boolean; active: boolean }
interface Comp { id: string; recipe_id: string | null; material_id: string | null; quantity: number }
interface Opt { id: string; name: string }

export default function MenuPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [items, recipes, materials, settings] = await Promise.all([
      q<MenuCost[]>(supabase().rpc('menu_costs')),
      q<Opt[]>(supabase().from('recipes').select('id, name').order('name')),
      q<Opt[]>(supabase().from('materials').select('id, name').eq('kind', 'resale').order('name')),
      q<{ target_markup_pct: number }>(supabase().from('settings').select('target_markup_pct').eq('id', 1).single()),
    ])
    return { items, recipes, materials, target: Number(settings.target_markup_pct) }
  })
  const [form, setForm] = useState<Form | null>(null)
  const [comps, setComps] = useState<Comp[]>([])
  const [add, setAdd] = useState({ ref: '', qty: '1' })
  const [busy, setBusy] = useState(false)
  const set = (patch: Partial<Form>) => setForm((f) => (f ? { ...f, ...patch } : f))
  const current = form?.id ? data?.items.find((i) => i.id === form.id) : undefined

  async function open(item?: MenuCost) {
    setAdd({ ref: '', qty: '1' })
    if (!item) { setComps([]); return setForm({ name: '', category: 'Meals', price: '', counts_as_meal: true, active: true }) }
    setForm({ id: item.id, name: item.name, category: item.category as Form['category'], price: String(item.price), counts_as_meal: item.counts_as_meal, active: item.active })
    try { setComps(await q<Comp[]>(supabase().from('menu_item_components').select('id, recipe_id, material_id, quantity').eq('menu_item_id', item.id))) }
    catch (e) { toast(errorText(e), 'error') }
  }

  async function save() {
    if (!form) return
    const { data: v, error: invalid } = firstError(menuItemSchema, form)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      if (form.id) { await q(supabase().from('menu_items').update(v).eq('id', form.id)); toast('Saved'); setForm(null) }
      else {
        const row = await q<{ id: string }>(supabase().from('menu_items').insert({ ...v, sort_order: 1000 }).select('id').single())
        toast('Created. Now add what it is made from.')
        setForm({ ...form, id: row.id })
      }
      reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  async function addComp() {
    if (!form?.id || !add.ref) return
    const r = firstError(qtySchema, add.qty)
    if (r.error) return toast(r.error, 'error')
    const [kind, id] = add.ref.split(':')
    try {
      await q(supabase().from('menu_item_components').insert({ menu_item_id: form.id, quantity: r.data, recipe_id: kind === 'r' ? id : null, material_id: kind === 'm' ? id : null }))
      setComps(await q<Comp[]>(supabase().from('menu_item_components').select('id, recipe_id, material_id, quantity').eq('menu_item_id', form.id)))
      setAdd({ ref: '', qty: '1' }); reload()
    } catch (e) { toast(errorText(e), 'error') }
  }
  async function removeComp(id: string) {
    try { await q(supabase().from('menu_item_components').delete().eq('id', id)); setComps((c) => c.filter((x) => x.id !== id)); reload() }
    catch (e) { toast(errorText(e), 'error') }
  }
  const compName = (c: Comp) => (c.recipe_id ? data?.recipes.find((r) => r.id === c.recipe_id)?.name : data?.materials.find((m) => m.id === c.material_id)?.name) ?? 'Unknown'

  return (
    <>
      <PageTitle title="Menu and Prices" hint="Cost comes from recipes. Margin is profit as a share of the price." action={<Button onClick={() => open()}>+ Add</Button>} />
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-2 md:grid-cols-2">
          {data?.items.map((i) => {
            const low = i.markup_pct != null && Number(i.markup_pct) < data.target
            return (
              <Card key={i.id} onClick={() => open(i)} className={i.active ? '' : 'opacity-60'}>
                <div className="flex items-start justify-between gap-2">
                  <div><p className="font-semibold">{i.name}</p><p className="text-xs text-neutral-500">{i.category}</p></div>
                  <p className="tabular text-lg font-bold">{naira(i.price)}</p>
                </div>
                <div className="tabular mt-2 flex flex-wrap items-center gap-x-4 gap-y-1 text-sm">
                  <span>Cost {naira(i.unit_cost)}</span>
                  <span className={Number(i.profit) < 0 ? 'text-wrap' : 'text-ring'}>{Number(i.profit) < 0 ? '▼' : '▲'} Profit {naira(i.profit)}</span>
                  <span>Margin {pct(i.margin_pct)}</span>
                  {low ? <Badge tone="bad">Below target</Badge> : null}
                  {!i.active ? <Badge>Off menu</Badge> : null}
                </div>
              </Card>
            )
          })}
        </div>
      </Loaded>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.id ? 'Edit menu item' : 'New menu item'}
        footer={<Button className="flex-1" size="lg" busy={busy} onClick={save}>{form?.id ? 'Save' : 'Create'}</Button>}>
        {form ? (
          <>
            <Field label="Name"><Input value={form.name} onChange={(e) => set({ name: e.target.value })} maxLength={80} /></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Category"><Select value={form.category} onChange={(e) => set({ category: e.target.value as Form['category'], counts_as_meal: e.target.value !== 'Drinks' })}>{CATS.map((c) => <option key={c}>{c}</option>)}</Select></Field>
              <Field label="Selling price (₦)"><NumberInput value={form.price} onChange={(e) => set({ price: e.target.value })} /></Field>
            </div>
            {current && Number(current.unit_cost) > 0 ? (
              <div className="rounded-xl bg-orange-50 p-3 text-sm">
                <p className="tabular">Unit cost <b>{naira(current.unit_cost, true)}</b> · markup on cost {pct(current.markup_pct)} · margin on price {pct(current.margin_pct)}</p>
                <p className="mt-2 font-semibold">Suggested prices</p>
                <div className="mt-1 flex flex-wrap gap-2">
                  {[35, 45, 60].map((m) => {
                    const p = Math.ceil((Number(current.unit_cost) * (1 + m / 100)) / 50) * 50
                    return <button key={m} type="button" onClick={() => set({ price: String(p) })} className="tabular min-h-11 rounded-full border border-brand bg-white px-3 text-sm font-semibold">{m}% markup: {naira(p)}</button>
                  })}
                </div>
              </div>
            ) : null}
            <Toggle label="Counts as a meal on the dashboard" checked={form.counts_as_meal} onChange={(v) => set({ counts_as_meal: v })} />
            <Toggle label="On the menu (cashier can sell it)" checked={form.active} onChange={(v) => set({ active: v })} />
            {form.id ? (
              <div>
                <p className="mb-1 text-sm font-semibold">Made from</p>
                {comps.length ? comps.map((c) => (
                  <div key={c.id} className="flex items-center justify-between border-b border-neutral-100 py-2 text-sm">
                    <span>{Number(c.quantity)} × {compName(c)}</span>
                    <Button variant="ghost" size="sm" onClick={() => removeComp(c.id)} aria-label="Remove">✕</Button>
                  </div>
                )) : <p className="text-sm text-neutral-500">Nothing yet. Add a recipe portion, or a resale item for drinks.</p>}
                <div className="mt-2 flex gap-2">
                  <Select value={add.ref} onChange={(e) => setAdd({ ...add, ref: e.target.value })} aria-label="Recipe or resale item">
                    <option value="">Add recipe or resale item</option>
                    <optgroup label="Recipes (one portion)">{data?.recipes.map((r) => <option key={r.id} value={`r:${r.id}`}>{r.name}</option>)}</optgroup>
                    <optgroup label="Resale items">{data?.materials.map((m) => <option key={m.id} value={`m:${m.id}`}>{m.name}</option>)}</optgroup>
                  </Select>
                  <NumberInput className="w-20" value={add.qty} onChange={(e) => setAdd({ ...add, qty: e.target.value })} aria-label="Quantity" />
                  <Button variant="dark" onClick={addComp} disabled={!add.ref}>Add</Button>
                </div>
              </div>
            ) : null}
          </>
        ) : null}
      </Modal>
    </>
  )
}
