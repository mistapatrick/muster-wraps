'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, naira, num } from '@/lib/format'
import { amountSchema, firstError, qtySchema, recipeSchema } from '@/lib/schemas'
import type { RecipeCost, RecipeLineCost } from '@/lib/types'
import { Badge, Button, Card, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, SearchBox, Select, Toggle, useLoad, useToast } from '@/components/ui'
import DeleteButton from '@/components/DeleteButton'

type Form = { id?: string; name: string; yield_qty: string; yield_unit: string; quantities_estimated: boolean; keeps_days: string; made_to_order: boolean }
interface Opt { id: string; name: string; base_unit?: string; yield_unit?: string }
type Kind = RecipeLineCost['kind']

export default function RecipesPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [costs, materials, gas, keep] = await Promise.all([
      q<RecipeCost[]>(supabase().rpc('recipe_costs')),
      q<Opt[]>(supabase().from('materials').select('id, name, base_unit').eq('active', true).order('name')),
      q<Opt[]>(supabase().from('gas_settings').select('id, name').order('burn_rate_kg_per_min')),
      q<{ id: string; keeps_days: number; made_to_order: boolean; active: boolean }[]>(supabase().from('recipes').select('id, keeps_days, made_to_order, active')),
    ])
    const k = Object.fromEntries(keep.map((r) => [r.id, r]))
    const all = costs.map((r) => ({ ...r, keeps_days: k[r.id]?.keeps_days ?? 2, made_to_order: k[r.id]?.made_to_order ?? false, active: k[r.id]?.active ?? true }))
    return { recipes: all.filter((r) => r.active), hidden: all.filter((r) => !r.active), materials, gas }
  })
  const [search, setSearch] = useState('')
  const [form, setForm] = useState<Form | null>(null)
  const [lines, setLines] = useState<RecipeLineCost[]>([])
  const [line, setLine] = useState<{ kind: Kind; ref: string; qty: string; cost: string; label: string }>({ kind: 'material', ref: '', qty: '', cost: '', label: '' })
  const [busy, setBusy] = useState(false)
  const set = (patch: Partial<Form>) => setForm((f) => (f ? { ...f, ...patch } : f))
  const current = form?.id ? data?.recipes.find((r) => r.id === form.id) : undefined

  const loadLines = async (id: string) => setLines(await q<RecipeLineCost[]>(supabase().rpc('recipe_line_costs', { p_recipe: id })))
  async function open(r?: RecipeCost & { keeps_days: number; made_to_order: boolean }) {
    setLines([]); setLine({ kind: 'material', ref: '', qty: '', cost: '', label: '' })
    if (!r) return setForm({ name: '', yield_qty: '', yield_unit: 'Plate', quantities_estimated: false, keeps_days: '2', made_to_order: false })
    setForm({ id: r.id, name: r.name, yield_qty: String(Number(r.yield_qty)), yield_unit: r.yield_unit, quantities_estimated: r.quantities_estimated, keeps_days: String(r.keeps_days), made_to_order: r.made_to_order })
    try { await loadLines(r.id) } catch (e) { toast(errorText(e), 'error') }
  }
  async function save() {
    if (!form) return
    const { data: v, error: invalid } = firstError(recipeSchema, form)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      if (form.id) { await q(supabase().from('recipes').update(v).eq('id', form.id)); toast('Saved') }
      else {
        const row = await q<{ id: string }>(supabase().from('recipes').insert(v).select('id').single())
        setForm({ ...form, id: row.id }); toast('Created. Now add the ingredients.')
      }
      reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function addLine() {
    if (!form?.id) return
    const row: Record<string, unknown> = { recipe_id: form.id, kind: line.kind }
    if (line.kind === 'fixed') {
      const c = firstError(amountSchema, line.cost)
      if (c.error || !line.label.trim()) return toast(c.error ?? 'Describe the cost, for example Grinding', 'error')
      Object.assign(row, { fixed_cost: c.data, label: line.label.trim().slice(0, 80) })
    } else {
      const n = firstError(qtySchema, line.qty)
      if (n.error || !line.ref) return toast(n.error ?? 'Choose an item', 'error')
      if (line.kind === 'recipe' && line.ref === form.id) return toast('A recipe cannot use itself', 'error')
      Object.assign(row, { quantity: n.data, [line.kind === 'material' ? 'material_id' : line.kind === 'recipe' ? 'sub_recipe_id' : 'gas_setting_id']: line.ref })
    }
    try {
      await q(supabase().from('recipe_lines').insert(row))
      await loadLines(form.id)
      setLine({ ...line, ref: '', qty: '', cost: '', label: '' }); reload()
    } catch (e) { toast(errorText(e), 'error') }
  }
  async function removeLine(id: string) {
    if (!form?.id) return
    try { await q(supabase().from('recipe_lines').delete().eq('id', id)); await loadLines(form.id); reload() }
    catch (e) { toast(errorText(e), 'error') }
  }

  const list = (data?.recipes ?? []).filter((r) => r.name.toLowerCase().includes(search.trim().toLowerCase()))
  const unitFor = line.kind === 'material' ? data?.materials.find((m) => m.id === line.ref)?.base_unit ?? 'g / ml / pieces' : line.kind === 'recipe' ? 'portions' : 'minutes'
  const total = lines.reduce((s, l) => s + Number(l.line_cost), 0)

  return (
    <>
      <PageTitle title="Recipes" hint="Unit cost = ingredients + gas + labour, divided by the batch yield." action={<Button onClick={() => open()}>+ Add</Button>} />
      <div className="mb-3"><SearchBox value={search} onChange={setSearch} placeholder="Search recipes" /></div>
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-2 md:grid-cols-2">
          {list.map((r) => (
            <Card key={r.id} onClick={() => open(r)}>
              <div className="flex items-start justify-between gap-2">
                <p className="font-semibold">{r.name}</p>
                <p className="tabular font-bold">{naira(r.unit_cost, true)}</p>
              </div>
              <p className="tabular text-sm text-neutral-600">Batch of {num(r.yield_qty)} {r.yield_unit} costs {naira(r.batch_cost)}</p>
              {r.quantities_estimated ? <div className="mt-1"><Badge tone="warn">Quantities estimated</Badge></div> : null}
            </Card>
          ))}
        </div>
        {data?.hidden.length ? (
          <div className="mt-6">
            <h2 className="mb-2 font-bold text-neutral-600">Deleted recipes kept for their records ({data.hidden.length})</h2>
            <div className="grid gap-2 md:grid-cols-2">
              {data.hidden.map((r) => (
                <Card key={r.id} className="flex items-center justify-between gap-2 opacity-70">
                  <p className="font-semibold">{r.name}</p>
                  <Button size="sm" variant="secondary" onClick={async () => {
                    try { await q(supabase().rpc('restore_recipe', { p_id: r.id })); toast(`${r.name} restored`); reload() } catch (e) { toast(errorText(e), 'error') }
                  }}>Restore</Button>
                </Card>
              ))}
            </div>
          </div>
        ) : null}
      </Loaded>

      <Modal open={!!form} onClose={() => setForm(null)} title={form?.id ? form.name || 'Recipe' : 'New recipe'}
        footer={<>{form?.id ? <DeleteButton kind="recipe" id={form.id} name={form.name} onDone={() => { setForm(null); reload() }} /> : null}<Button className="flex-1" size="lg" busy={busy} onClick={save}>{form?.id ? 'Save details' : 'Create'}</Button></>}>
        {form ? (
          <>
            <Field label="Recipe name"><Input value={form.name} onChange={(e) => set({ name: e.target.value })} maxLength={80} /></Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Batch yield" hint="How many units one batch makes"><NumberInput value={form.yield_qty} onChange={(e) => set({ yield_qty: e.target.value })} /></Field>
              <Field label="Unit"><Input value={form.yield_unit} onChange={(e) => set({ yield_unit: e.target.value })} maxLength={30} placeholder="Plate, Piece, Serving" /></Field>
            </div>
            <Toggle label="Quantities are estimates (not yet measured)" checked={form.quantities_estimated} onChange={(v) => set({ quantities_estimated: v })} />
            <Field label="Keeps for (days)" hint="How long cooked food stays good to sell. 1 = today only, 2 = today and tomorrow. Egusi soup: 4. The kitchen is warned about older portions.">
              <NumberInput inputMode="numeric" value={form.keeps_days} onChange={(e) => set({ keeps_days: e.target.value.replace(/\D/g, '') })} />
            </Field>
            <Toggle label="Made to order (the kitchen does not count it, the till never runs out)" checked={form.made_to_order} onChange={(v) => set({ made_to_order: v })} />
            {form.id ? (
              <>
                <div>
                  <p className="mb-1 text-sm font-semibold">Ingredients and costs for one batch</p>
                  {lines.map((l) => (
                    <div key={l.id} className="flex items-center justify-between gap-2 border-b border-neutral-100 py-2 text-sm">
                      <span className="min-w-0 flex-1 truncate">{l.label}{l.kind !== 'fixed' ? <span className="tabular text-neutral-500"> · {num(l.quantity)} {l.unit}</span> : null}</span>
                      <span className="tabular font-semibold">{naira(l.line_cost, true)}</span>
                      <Button variant="ghost" size="sm" onClick={() => removeLine(l.id)} aria-label={`Remove ${l.label}`}>✕</Button>
                    </div>
                  ))}
                  <div className="tabular flex justify-between py-2 font-bold"><span>Batch cost</span><span>{naira(total, true)}</span></div>
                  {current ? <div className="tabular flex justify-between rounded-xl bg-orange-50 p-3 font-bold"><span>Cost per {current.yield_unit}</span><span>{naira(current.unit_cost, true)}</span></div> : null}
                </div>
                <div className="space-y-2 rounded-xl border border-neutral-200 p-3">
                  <p className="text-sm font-semibold">Add a line</p>
                  <Select value={line.kind} onChange={(e) => setLine({ kind: e.target.value as Kind, ref: '', qty: '', cost: '', label: '' })} aria-label="Line type">
                    <option value="material">Ingredient or consumable</option><option value="recipe">Another recipe (for example Meat Stock)</option>
                    <option value="gas">Cooking gas</option><option value="fixed">Fixed cost (labour, grinding)</option>
                  </Select>
                  {line.kind === 'fixed' ? (
                    <div className="grid grid-cols-2 gap-2">
                      <Input value={line.label} onChange={(e) => setLine({ ...line, label: e.target.value })} placeholder="Labour" maxLength={80} aria-label="Description" />
                      <NumberInput value={line.cost} onChange={(e) => setLine({ ...line, cost: e.target.value })} placeholder="₦ per batch" aria-label="Cost per batch" />
                    </div>
                  ) : (
                    <div className="grid grid-cols-[1fr_7rem] gap-2">
                      <Select value={line.ref} onChange={(e) => setLine({ ...line, ref: e.target.value })} aria-label="Item">
                        <option value="">Choose</option>
                        {(line.kind === 'material' ? data?.materials : line.kind === 'recipe' ? data?.recipes.filter((r) => r.id !== form.id) : data?.gas)?.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}
                      </Select>
                      <NumberInput value={line.qty} onChange={(e) => setLine({ ...line, qty: e.target.value })} placeholder={unitFor} aria-label={`Quantity in ${unitFor}`} />
                    </div>
                  )}
                  <Button variant="dark" className="w-full" onClick={addLine}>Add line</Button>
                </div>
              </>
            ) : null}
          </>
        ) : null}
      </Modal>
    </>
  )
}
