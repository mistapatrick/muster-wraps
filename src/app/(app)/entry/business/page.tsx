'use client'

import { useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, naira } from '@/lib/format'
import { amountSchema, firstError, settingsSchema } from '@/lib/schemas'
import { Button, Card, Field, Input, Loaded, NumberInput, PageTitle, q, Toggle, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

interface Fixed { id: string; name: string; annual_amount: number }
type S = { business_name: string; address: string; phone: string; receipt_footer: string; gas_price_per_kg: string; target_markup_pct: string }

export default function BusinessPage() {
  const toast = useToast()
  const { role } = useProfile()
  const isAdmin = role === 'admin' || role === 'super_admin'
  const { data, loading, error, reload } = useLoad(async () => {
    const [settings, fixed] = await Promise.all([
      q<Record<string, string | number | boolean>>(supabase().from('settings').select('*').eq('id', 1).single()),
      q<Fixed[]>(supabase().from('fixed_costs').select('*').order('annual_amount', { ascending: false })),
    ])
    return { settings, fixed }
  })
  const [s, setS] = useState<S | null>(null)
  const [busy, setBusy] = useState(false)
  const [add, setAdd] = useState({ name: '', amount: '' })
  useEffect(() => {
    if (data) setS({ business_name: String(data.settings.business_name), address: String(data.settings.address), phone: String(data.settings.phone), receipt_footer: String(data.settings.receipt_footer), gas_price_per_kg: String(data.settings.gas_price_per_kg), target_markup_pct: String(data.settings.target_markup_pct) })
  }, [data])

  async function save() {
    const { data: v, error: invalid } = firstError(settingsSchema, s)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try { await q(supabase().from('settings').update(v).eq('id', 1)); toast('Saved'); reload() }
    catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function setFixed(id: string, value: string) {
    const r = firstError(amountSchema, value)
    if (r.error) return toast(r.error, 'error')
    try { await q(supabase().from('fixed_costs').update({ annual_amount: r.data }).eq('id', id)); toast('Updated'); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  async function addFixed() {
    const r = firstError(amountSchema, add.amount)
    const name = add.name.trim()
    if (!name || /[<>]/.test(name) || r.error) return toast(r.error ?? 'Enter a name', 'error')
    try { await q(supabase().from('fixed_costs').insert({ name: name.slice(0, 80), annual_amount: r.data })); setAdd({ name: '', amount: '' }); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  async function setRule(on: boolean) {
    const msg = on
      ? 'Switch ON: the cashier can only sell food the kitchen has recorded, and drinks that are in stock. Make sure the kitchen has entered today\'s food first. Continue?'
      : 'Switch OFF: the till will sell items even when the kitchen count shows none left. Continue?'
    if (!window.confirm(msg)) return
    try { await q(supabase().rpc('set_sell_only_prepared', { p_on: on })); toast(on ? 'The till now sells only what is available' : 'The till limit is off'); reload() }
    catch (e) { toast(errorText(e), 'error') }
  }
  const annual = (data?.fixed ?? []).reduce((t, f) => t + Number(f.annual_amount), 0)

  return (
    <>
      <PageTitle title="Business Info" />
      <Loaded loading={loading} error={error} reload={reload}>
        {s ? (
          <div className="grid gap-4 lg:grid-cols-2">
            <Card className="space-y-4">
              <h2 className="font-bold">Receipt details</h2>
              <Field label="Business name"><Input value={s.business_name} onChange={(e) => setS({ ...s, business_name: e.target.value })} maxLength={80} /></Field>
              <Field label="Address"><Input value={s.address} onChange={(e) => setS({ ...s, address: e.target.value })} maxLength={160} /></Field>
              <Field label="Phone"><Input value={s.phone} onChange={(e) => setS({ ...s, phone: e.target.value })} maxLength={40} inputMode="tel" /></Field>
              <Field label="Receipt footer"><Input value={s.receipt_footer} onChange={(e) => setS({ ...s, receipt_footer: e.target.value })} maxLength={160} /></Field>
              <h2 className="pt-2 font-bold">Costing</h2>
              <div className="grid grid-cols-2 gap-3">
                <Field label="Gas price per kg (₦)"><NumberInput value={s.gas_price_per_kg} onChange={(e) => setS({ ...s, gas_price_per_kg: e.target.value })} /></Field>
                <Field label="Target markup (%)" hint="Items below this are flagged"><NumberInput value={s.target_markup_pct} onChange={(e) => setS({ ...s, target_markup_pct: e.target.value })} /></Field>
              </div>
              <Button size="lg" className="w-full" busy={busy} onClick={save}>Save</Button>
            </Card>
            <Card className="space-y-2 lg:col-span-2">
              <h2 className="font-bold">Kitchen and till</h2>
              {isAdmin ? (
                <Toggle label="Cashier can only sell what the kitchen has prepared (and drinks in stock)" checked={!!data?.settings.sell_only_prepared} onChange={setRule} />
              ) : (
                <p className="text-sm">Cashier limited to what the kitchen has prepared: <b>{data?.settings.sell_only_prepared ? 'On' : 'Off'}</b>. Only the admin can change this.</p>
              )}
              <p className="text-xs text-neutral-600">When on, each menu item shows how many are left on the Sell screen and counts down with every sale. Items made to order are never limited.</p>
            </Card>
            <Card>
              <h2 className="font-bold">Fixed costs (budget)</h2>
              <p className="tabular mb-2 text-sm text-neutral-600">Used for break-even. {naira(annual)} a year is {naira(annual / 365)} a day.</p>
              {data?.fixed.map((f) => (
                <div key={f.id} className="flex items-center justify-between gap-2 border-b border-neutral-100 py-1.5">
                  <span className="text-sm">{f.name}</span>
                  <NumberInput className="w-36 text-right" defaultValue={Number(f.annual_amount)} aria-label={`${f.name} per year`}
                    onBlur={(e) => Number(e.target.value) !== Number(f.annual_amount) && setFixed(f.id, e.target.value)} />
                </div>
              ))}
              <div className="mt-3 flex gap-2">
                <Input value={add.name} onChange={(e) => setAdd({ ...add, name: e.target.value })} placeholder="New fixed cost" maxLength={80} aria-label="New fixed cost name" />
                <NumberInput className="w-32" value={add.amount} onChange={(e) => setAdd({ ...add, amount: e.target.value })} placeholder="₦ a year" aria-label="Amount per year" />
                <Button variant="dark" onClick={addFixed}>Add</Button>
              </div>
            </Card>
          </div>
        ) : null}
      </Loaded>
    </>
  )
}
