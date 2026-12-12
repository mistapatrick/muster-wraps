'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, lineTotal, naira, offerText, pct } from '@/lib/format'
import { firstError, menuItemSchema, qtySchema } from '@/lib/schemas'
import type { MenuCost } from '@/lib/types'
import { Badge, Button, Card, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, Select, Toggle, useLoad, useToast } from '@/components/ui'
import DeleteButton from '@/components/DeleteButton'
import { useRequestRef } from '@/lib/ref'

const CATS = ['Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks'] as const
type Form = { id?: string; name: string; category: (typeof CATS)[number]; price: string; counts_as_meal: boolean; active: boolean; deal_qty: string; deal_price: string
  half_price: string; staff_price: string; soup: 'none' | 'swallow' | 'soup'; companion_id: string; companion_price: string; companion_max: string }
interface Extra { id: string; deal_qty: number | null; deal_price: number | null; half_price: number | null; staff_price: number | null
  with_soup: boolean; is_soup: boolean; companion_id: string | null; companion_price: number | null; companion_max: number | null }
type Quick = { name: string; category: (typeof CATS)[number]; kind: 'resale' | 'cooked'; price: string; half_price: string; unit: string; pack: string; pack_qty: string; pack_price: string }
const BLANK = { half_price: '', staff_price: '', soup: 'none' as const, companion_id: '', companion_price: '', companion_max: '' }
const str = (v: number | null | undefined) => (v == null ? '' : String(v))
interface Comp { id: string; recipe_id: string | null; material_id: string | null; quantity: number }
interface Opt { id: string; name: string }

export default function MenuPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [items, recipes, materials, settings, deals] = await Promise.all([
      q<MenuCost[]>(supabase().rpc('menu_costs')),
      q<Opt[]>(supabase().from('recipes').select('id, name').eq('active', true).order('name')),
      q<Opt[]>(supabase().from('materials').select('id, name').eq('kind', 'resale').eq('active', true).order('name')),
      q<{ target_markup_pct: number }>(supabase().from('settings').select('target_markup_pct').eq('id', 1).single()),
      q<Extra[]>(supabase().from('menu_items').select('id, deal_qty, deal_price, half_price, staff_price, with_soup, is_soup, companion_id, companion_price, companion_max')),
    ])
    const extra = Object.fromEntries(deals.map((d) => [d.id, d]))
    return { items: items.map((i) => ({ ...i, ...extra[i.id] })) as (MenuCost & Partial<Extra>)[], recipes, materials, target: Number(settings.target_markup_pct) }
  })
  const [form, setForm] = useState<Form | null>(null)
  const [comps, setComps] = useState<Comp[]>([])
  const [add, setAdd] = useState({ ref: '', qty: '1' })
  const [busy, setBusy] = useState(false)
  const [quick, setQuick] = useState<Quick | null>(null)
  const quickRef = useRequestRef('mw_quick_item_ref')
  const set = (patch: Partial<Form>) => setForm((f) => (f ? { ...f, ...patch } : f))
  const current = form?.id ? data?.items.find((i) => i.id === form.id) : undefined

  async function open(item?: MenuCost & Partial<Extra>) {
    setAdd({ ref: '', qty: '1' })
    if (!item) { setComps([]); return setForm({ name: '', category: 'Meals', price: '', counts_as_meal: true, active: true, deal_qty: '', deal_price: '', ...BLANK }) }
    setForm({ id: item.id, name: item.name, category: item.category as Form['category'], price: String(item.price), counts_as_meal: item.counts_as_meal, active: item.active,
      deal_qty: str(item.deal_qty), deal_price: str(item.deal_price), half_price: str(item.half_price), staff_price: str(item.staff_price),
      soup: item.with_soup ? 'swallow' : item.is_soup ? 'soup' : 'none', companion_id: item.companion_id ?? '', companion_price: str(item.companion_price), companion_max: str(item.companion_max) })
    try { setComps(await q<Comp[]>(supabase().from('menu_item_components').select('id, recipe_id, material_id, quantity').eq('menu_item_id', item.id))) }
    catch (e) { toast(errorText(e), 'error') }
  }

  async function save() {
    if (!form) return
    const n = (x: string) => (x.trim() === '' ? null : x)
    const { soup, ...rest } = form
    const { data: v, error: invalid } = firstError(menuItemSchema, { ...rest, deal_qty: n(form.deal_qty), deal_price: n(form.deal_price),
      half_price: n(form.half_price), staff_price: n(form.staff_price), with_soup: soup === 'swallow', is_soup: soup === 'soup',
      companion_id: n(form.companion_id), companion_price: n(form.companion_price), companion_max: n(form.companion_max) })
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

  async function createQuick() {
    if (!quick) return
    if (quick.name.trim().length < 2) return toast('Type the item name', 'error')
    if (quick.price === '' || isNaN(Number(quick.price))) return toast('Enter the selling price', 'error')
    if (quick.kind === 'resale' && !(Number(quick.pack_qty) > 0)) return toast('Enter how many come in one pack (for example 12 in a crate)', 'error')
    setBusy(true)
    const details = {
      p_name: quick.name.trim(), p_category: quick.category, p_price: Number(quick.price), p_kind: quick.kind,
      p_unit: quick.unit || 'Plate', p_pack: quick.pack || 'Unit', p_pack_price: Number(quick.pack_price || 0), p_pack_qty: Number(quick.pack_qty || 1),
      p_half_price: quick.half_price === '' ? null : Number(quick.half_price),
    }
    try {
      await q(supabase().rpc('create_sale_item', { ...details, p_ref: quickRef.refFor(details) }))
      quickRef.reset()
      toast(`${details.p_name} added. Post it to the till from Post to Till.`)
      setQuick(null); reload()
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
      <PageTitle title="Menu and Prices" hint="Cost comes from recipes. Margin is profit as a share of the price."
        action={<div className="flex gap-2"><Button variant="secondary" onClick={() => open()}>+ Add</Button><Button onClick={() => { quickRef.reset(); setQuick({ name: '', category: 'Drinks', kind: 'resale', price: '', half_price: '', unit: 'Plate', pack: 'Crate', pack_qty: '', pack_price: '' }) }}>+ Quick add</Button></div>} />
      <p className="mb-3 rounded-xl bg-orange-50 p-3 text-sm">
        <b>To sell something new:</b> tap <b>Quick add</b>. It puts the item on the menu and links it, so the kitchen (or Data Entry) can post it in <b>Post to Till</b> and the cashier can sell it.
        Drinks and water are <i>bought for resale</i>; meals, salads and pastries are <i>made in the kitchen</i>. Add the ingredients to the recipe later for exact costing.
      </p>
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-2 md:grid-cols-2">
          {data?.items.map((i) => {
            const low = i.markup_pct != null && Number(i.markup_pct) < data.target
            return (
              <Card key={i.id} onClick={() => open(i)} className={i.active ? '' : 'opacity-60'}>
                <div className="flex items-start justify-between gap-2">
                  <div><p className="font-semibold">{i.name}</p><p className="text-xs text-neutral-500">{i.category}</p></div>
                  <p className="tabular text-lg font-bold">{naira(i.price)}</p>
                  {i.deal_qty ? <p className="text-xs font-semibold text-ring">{offerText(i.deal_qty, i.deal_price)}</p> : null}
                  {i.with_soup ? <Badge tone="brand">Swallow + soup</Badge> : i.is_soup ? <Badge tone="brand">Soup</Badge> : null}
                  {i.half_price != null ? <Badge>Half {naira(i.half_price)}</Badge> : null}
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

      <Modal open={!!quick} onClose={() => setQuick(null)} title="Quick add an item to sell"
        footer={<Button className="flex-1" size="lg" busy={busy} onClick={createQuick}>Add to menu</Button>}>
        {quick ? (
          <>
            <Field label="What is it?">
              <Select value={quick.kind} onChange={(e) => { const k = e.target.value as Quick['kind']; setQuick({ ...quick, kind: k, category: k === 'resale' ? 'Drinks' : 'Meals' }) }}>
                <option value="resale">Bought and resold as it is (drinks, water)</option>
                <option value="cooked">Made in the kitchen (meals, salads, pastries)</option>
              </Select>
            </Field>
            <Field label="Name"><Input value={quick.name} onChange={(e) => setQuick({ ...quick, name: e.target.value })} maxLength={80} placeholder={quick.kind === 'resale' ? 'e.g. Bottle Fanta' : 'e.g. Fruit Salad'} /></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Category"><Select value={quick.category} onChange={(e) => setQuick({ ...quick, category: e.target.value as Quick['category'] })}>{CATS.map((c) => <option key={c}>{c}</option>)}</Select></Field>
              <Field label="Selling price (₦)"><NumberInput value={quick.price} onChange={(e) => setQuick({ ...quick, price: e.target.value.replace(/[^\d.]/g, '') })} /></Field>
            </div>
            {quick.kind === 'resale' ? (
              <div className="grid grid-cols-3 gap-3">
                <Field label="Bought by the"><Input value={quick.pack} onChange={(e) => setQuick({ ...quick, pack: e.target.value })} maxLength={40} placeholder="Crate" /></Field>
                <Field label="How many in it"><NumberInput value={quick.pack_qty} onChange={(e) => setQuick({ ...quick, pack_qty: e.target.value.replace(/[^\d.]/g, '') })} placeholder="12" /></Field>
                <Field label="Pack price (₦)"><NumberInput value={quick.pack_price} onChange={(e) => setQuick({ ...quick, pack_price: e.target.value.replace(/[^\d.]/g, '') })} placeholder="4800" /></Field>
              </div>
            ) : (
              <div className="grid grid-cols-2 gap-3">
                <Field label="Sold by the"><Input value={quick.unit} onChange={(e) => setQuick({ ...quick, unit: e.target.value })} maxLength={30} placeholder="Plate" /></Field>
                <Field label="Half plate price (₦)" hint="Optional"><NumberInput value={quick.half_price} onChange={(e) => setQuick({ ...quick, half_price: e.target.value.replace(/[^\d.]/g, '') })} /></Field>
              </div>
            )}
            <p className="text-xs text-neutral-600">{quick.kind === 'resale'
              ? 'The storekeeper receives it into stock and issues it; then the kitchen or Data Entry posts it to the till.'
              : 'A recipe is made with the same name. Add its ingredients in Recipes when you can, so the cost is right.'}</p>
          </>
        ) : null}
      </Modal>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.id ? 'Edit menu item' : 'New menu item'}
        footer={<>{form?.id ? <DeleteButton kind="menu" id={form.id} name={form.name} onDone={() => { setForm(null); reload() }} /> : null}<Button className="flex-1" size="lg" busy={busy} onClick={save}>{form?.id ? 'Save' : 'Create'}</Button></>}>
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
            <div className="rounded-xl border border-neutral-200 p-3">
              <p className="text-sm font-semibold">Offer (optional)</p>
              <p className="mb-2 text-xs text-neutral-600">For example beef at ₦300 each, or 2 for ₦500. Leave both empty for no offer.</p>
              <div className="grid grid-cols-2 gap-3">
                <Field label="Buy how many"><NumberInput inputMode="numeric" value={form.deal_qty} onChange={(e) => set({ deal_qty: e.target.value.replace(/\D/g, '') })} placeholder="2" /></Field>
                <Field label="For (₦)"><NumberInput value={form.deal_price} onChange={(e) => set({ deal_price: e.target.value.replace(/[^\d.]/g, '') })} placeholder="500" /></Field>
              </div>
              {form.deal_qty && form.deal_price && form.price ? (
                <p className="tabular mt-2 text-xs text-neutral-700">Till charges: 1 = {naira(Number(form.price))} · {Number(form.deal_qty)} = {naira(Number(form.deal_price))} · {Number(form.deal_qty) + 1} = {naira(lineTotal(Number(form.deal_qty) + 1, Number(form.price), Number(form.deal_qty), Number(form.deal_price)))}</p>
              ) : null}
            </div>
            <div className="rounded-xl border border-neutral-200 p-3 space-y-3">
              <p className="text-sm font-semibold">Till options (optional)</p>
              <div className="grid grid-cols-2 gap-3">
                <Field label="Half plate price (₦)" hint="Empty = no half plate"><NumberInput value={form.half_price} onChange={(e) => set({ half_price: e.target.value.replace(/[^\d.]/g, '') })} /></Field>
                <Field label="Staff price (₦)" hint="Empty = staff pay the normal price"><NumberInput value={form.staff_price} onChange={(e) => set({ staff_price: e.target.value.replace(/[^\d.]/g, '') })} /></Field>
              </div>
              <Field label="Soup and swallow" hint={form.soup === 'soup' ? 'Free with a swallow. The price above is charged only when sold alone (set 0 if never sold alone).' : form.soup === 'swallow' ? 'The cashier picks one soup, or two to mix half and half, at no charge.' : undefined}>
                <Select value={form.soup} onChange={(e) => { const v = e.target.value as Form['soup']; set({ soup: v, ...(v === 'soup' ? { counts_as_meal: false } : {}) }) }}>
                  <option value="none">Neither</option>
                  <option value="swallow">This is a swallow (served with soup)</option>
                  <option value="soup">This is a soup</option>
                </Select>
              </Field>
              <div>
                <p className="text-sm font-semibold">Cheaper with another item</p>
                <p className="mb-2 text-xs text-neutral-600">For example Egg at ₦300 (up to 2) with each Noodles, and the normal price on its own.</p>
                <Select value={form.companion_id} onChange={(e) => set({ companion_id: e.target.value, ...(e.target.value && !form.companion_max ? { companion_max: '2' } : {}) })} aria-label="Cheaper with">
                  <option value="">Not cheaper with anything</option>
                  {data?.items.filter((i) => i.id !== form.id && i.active).map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}
                </Select>
                {form.companion_id ? (
                  <div className="mt-2 grid grid-cols-2 gap-3">
                    <Field label="Price each (₦)"><NumberInput value={form.companion_price} onChange={(e) => set({ companion_price: e.target.value.replace(/[^\d.]/g, '') })} placeholder="300" /></Field>
                    <Field label="Up to how many each"><NumberInput inputMode="numeric" value={form.companion_max} onChange={(e) => set({ companion_max: e.target.value.replace(/\D/g, '') })} placeholder="2" /></Field>
                  </div>
                ) : null}
              </div>
            </div>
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
