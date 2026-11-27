'use client'

import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, naira, num } from '@/lib/format'
import { firstError, materialSchema } from '@/lib/schemas'
import type { Material } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, SearchBox, Select, Toggle, useLoad, useToast } from '@/components/ui'
import DeleteButton from '@/components/DeleteButton'

type Form = { id?: string; name: string; kind: Material['kind']; purchase_unit: string; purchase_price: string; units_per_purchase: string; base_unit: Material['base_unit']; reorder_level: string; price_estimated: boolean; active: boolean }
const blank: Form = { name: '', kind: 'ingredient', purchase_unit: '', purchase_price: '', units_per_purchase: '', base_unit: 'g', reorder_level: '0', price_estimated: false, active: true }

export default function MaterialsPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(() => q<Material[]>(supabase().from('materials').select('*').order('name')))
  const [search, setSearch] = useState('')
  const [form, setForm] = useState<Form | null>(null)
  const [busy, setBusy] = useState(false)
  const list = useMemo(() => (data ?? []).filter((m) => m.name.toLowerCase().includes(search.trim().toLowerCase())), [data, search])
  const estimates = (data ?? []).filter((m) => m.price_estimated && m.active).length
  const set = (patch: Partial<Form>) => setForm((f) => (f ? { ...f, ...patch } : f))

  async function save() {
    if (!form) return
    const { data: v, error: invalid } = firstError(materialSchema, form)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      if (form.id) await q(supabase().from('materials').update(v).eq('id', form.id))
      else await q(supabase().from('materials').insert(v))
      toast('Saved. Meal costs are updated.')
      setForm(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  const perUnit = form && Number(form.units_per_purchase) > 0 ? Number(form.purchase_price) / Number(form.units_per_purchase) : null

  return (
    <>
      <PageTitle title="Raw Material Prices" hint={estimates ? `${estimates} prices are estimates. Confirm them at the market.` : 'Every meal cost follows these prices.'}
        action={<Button onClick={() => setForm(blank)}>+ Add</Button>} />
      <div className="mb-3"><SearchBox value={search} onChange={setSearch} placeholder="Search materials" /></div>
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-2 md:grid-cols-2">
          {list.map((m) => (
            <Card key={m.id} className={m.active ? '' : 'opacity-60'} onClick={() => setForm({ id: m.id, name: m.name, kind: m.kind, purchase_unit: m.purchase_unit, purchase_price: String(m.purchase_price), units_per_purchase: String(m.units_per_purchase), base_unit: m.base_unit, reorder_level: String(m.reorder_level), price_estimated: m.price_estimated, active: m.active })}>
              <div className="flex items-start justify-between gap-2">
                <p className="font-semibold">{m.name}</p>
                <p className="tabular font-bold">{naira(m.purchase_price)}</p>
              </div>
              <p className="tabular text-sm text-neutral-600">per {m.purchase_unit} · {naira(Number(m.purchase_price) / Number(m.units_per_purchase), true)} per {m.base_unit}</p>
              <div className="mt-1 flex gap-1">{m.price_estimated ? <Badge tone="warn">Estimate</Badge> : null}{!m.active ? <Badge>Inactive</Badge> : null}</div>
            </Card>
          ))}
        </div>
        {!list.length ? <Empty>No materials match.</Empty> : null}
      </Loaded>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.id ? 'Edit material' : 'New material'}
        footer={<>{form?.id ? <DeleteButton kind="material" id={form.id} name={form.name} onDone={() => { setForm(null); reload() }} /> : null}<Button className="flex-1" size="lg" busy={busy} onClick={save}>Save</Button></>}>
        {form ? (
          <>
            <Field label="Name"><Input value={form.name} onChange={(e) => set({ name: e.target.value })} maxLength={80} /></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Type"><Select value={form.kind} onChange={(e) => set({ kind: e.target.value as Form['kind'] })}><option value="ingredient">Ingredient</option><option value="consumable">Consumable</option><option value="resale">Resale (drinks)</option></Select></Field>
              <Field label="Measured in"><Select value={form.base_unit} onChange={(e) => set({ base_unit: e.target.value as Form['base_unit'] })}><option value="g">Grams (g)</option><option value="ml">Millilitres (ml)</option><option value="piece">Pieces</option></Select></Field>
            </div>
            <Field label="Purchase unit" hint="How it is bought: 50kg Bag, Crate of 30, Mudu"><Input value={form.purchase_unit} onChange={(e) => set({ purchase_unit: e.target.value })} maxLength={40} /></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Purchase price (₦)"><NumberInput value={form.purchase_price} onChange={(e) => set({ purchase_price: e.target.value, price_estimated: false })} /></Field>
              <Field label={`${form.base_unit} per purchase unit`}><NumberInput value={form.units_per_purchase} onChange={(e) => set({ units_per_purchase: e.target.value })} /></Field>
            </div>
            {perUnit != null ? <p className="tabular rounded-xl bg-orange-50 p-3 text-sm">Cost per {form.base_unit}: <b>{naira(perUnit, true)}</b></p> : null}
            <Field label={`Reorder level (${form.base_unit})`} hint="The stock list warns at or below this level. 0 switches the warning off."><NumberInput value={form.reorder_level} onChange={(e) => set({ reorder_level: e.target.value })} /></Field>
            <Toggle label="This price is an estimate" checked={form.price_estimated} onChange={(v) => set({ price_estimated: v })} />
            <Toggle label="Active" checked={form.active} onChange={(v) => set({ active: v })} />
            {form.id ? <p className="text-xs text-neutral-500">Stock on hand: {num(data?.find((m) => m.id === form.id)?.stock_qty)} {form.base_unit}. Change stock through Goods Received or Stock Count.</p> : null}
          </>
        ) : null}
      </Modal>
    </>
  )
}
