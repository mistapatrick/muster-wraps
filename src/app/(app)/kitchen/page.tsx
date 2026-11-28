'use client'

import Link from 'next/link'
import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, num } from '@/lib/format'
import { firstError, qtySchema } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Availability, Prepared } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, SearchBox, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'
import DeleteButton from '@/components/DeleteButton'
import KitchenTabs from '@/components/KitchenTabs'

const REASONS = ['Staff meal', 'Waste', 'Charity', 'Spoiled', 'Broken']
interface Entry { id: number; quantity: number; note: string; at: string; by: string | null }

export default function KitchenPage() {
  const toast = useToast()
  const req = useRequestRef()
  const { role } = useProfile()
  const office = ['super_admin', 'admin', 'data_entry', 'store_data'].includes(role)
  // Only the owner resets, corrects or writes off what is at the till
  const owner = role === 'super_admin' || role === 'admin'
  const { data, loading, error, reload } = useLoad(async () => {
    const [items, avail, menu] = await Promise.all([
      q<Prepared[]>(supabase().rpc('prepared_balances')),
      q<Availability>(supabase().rpc('menu_availability')),
      q<{ id: string; name: string }[]>(supabase().from('menu_items').select('id, name').eq('active', true)),
    ])
    const unlinked = menu.filter((m) => (avail.unlinked ?? []).includes(m.id)).map((m) => m.name)
    return { items, unlinked }
  })
  const [search, setSearch] = useState('')
  const [showOther, setShowOther] = useState(false)
  const [mode, setMode] = useState<{ kind: 'cook' | 'waste'; item: Prepared } | null>(null)
  const [qty, setQty] = useState('')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [entries, setEntries] = useState<{ item: Prepared; list: Entry[] } | null>(null)

  const items = data?.items ?? []
  const s = search.trim().toLowerCase()
  const match = (p: Prepared) => !s || p.name.toLowerCase().includes(s)
  const food = useMemo(() => items.filter((p) => p.kind === 'food' && p.on_menu && match(p)), [items, s]) // eslint-disable-line react-hooks/exhaustive-deps
  const drinks = useMemo(() => items.filter((p) => p.kind === 'resale' && match(p)), [items, s]) // eslint-disable-line react-hooks/exhaustive-deps
  const other = useMemo(() => items.filter((p) => p.kind === 'food' && !p.on_menu && match(p)), [items, s]) // eslint-disable-line react-hooks/exhaustive-deps
  const old = items.filter((p) => p.kind === 'food' && Number(p.old_qty) > 0)

  async function save() {
    if (!mode) return
    const r = firstError(qtySchema, qty)
    if (r.error) return toast(r.error, 'error')
    if (/[<>]/.test(note)) return toast('The note cannot contain < or >', 'error')
    if (mode.kind === 'waste' && note.trim().length < 3) return toast('Choose or type a reason', 'error')
    setBusy(true)
    try {
      const details = mode.kind === 'cook'
        ? { fn: 'record_production', p_recipe: mode.item.id, p_qty: r.data, p_note: note.trim() }
        : { fn: 'write_off_prepared', p_recipe: mode.item.id, p_qty: r.data, p_reason: note.trim() }
      const { fn, ...args } = details
      const ready = await q<number>(supabase().rpc(fn, { ...args, p_ref: req.refFor(details) }))
      req.reset()
      toast(`${mode.item.name}: ${num(ready)} ${mode.item.yield_unit} ready now`)
      setMode(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  async function reset(p: Prepared) {
    if (!window.confirm(`Reset ${p.name} to 0?\n\nThe till will not sell any ${p.name} until the kitchen records more. The change is recorded as a count.`)) return
    try {
      await q(supabase().rpc('count_prepared', { p_recipe: p.id, p_counted: 0, p_note: 'Reset to zero by ' + role.replace('_', ' ') }))
      toast(`${p.name} reset to 0`); reload()
    } catch (e) { toast(errorText(e), 'error') }
  }
  async function openEntries(p: Prepared) {
    try { setEntries({ item: p, list: await q<Entry[]>(supabase().rpc('recent_production', { p_id: p.id })) }) }
    catch (e) { toast(errorText(e), 'error') }
  }
  async function removeEntry(e: Entry) {
    if (!entries || !window.confirm(`Remove the entry of ${num(e.quantity)} ${entries.item.yield_unit} (${dateTime(e.at)})?`)) return
    try {
      await q(supabase().rpc('undo_production', { p_movement: e.id }))
      toast('Entry removed')
      setEntries({ item: entries.item, list: entries.list.filter((x) => x.id !== e.id) }); reload()
    } catch (err) { toast(errorText(err), 'error') }
  }

  const card = (p: Prepared) => {
    const ready = Number(p.ready_qty)
    return (
      <Card key={p.id} className={ready <= 0 ? 'bg-neutral-50' : ''}>
        <div className="flex items-start justify-between gap-2">
          <div className="min-w-0">
            <p className="font-semibold leading-tight">{p.name}</p>
            <p className="text-xs text-neutral-600">{p.kind === 'food' ? `Keeps ${p.keeps_days} day${p.keeps_days === 1 ? '' : 's'}` : 'For resale'}{p.last_cooked ? ` · last added ${dateTime(p.last_cooked)}` : ''}</p>
          </div>
          <div className="text-right">
            <p className={`tabular text-2xl font-bold ${ready <= 0 ? 'text-wrap' : ''}`}>{num(ready)}</p>
            <p className="text-xs text-neutral-600">{p.yield_unit} at the till</p>
          </div>
        </div>
        <p className="tabular mt-2 text-sm text-neutral-700">Today: {p.kind === 'resale' ? 'handed over' : 'cooked'} {num(p.produced_today)} · sold {num(p.sold_today)}{Number(p.wasted_today) ? ` · written off ${num(p.wasted_today)}` : ''}</p>
        {p.kind === 'food' && Number(p.old_qty) > 0 ? <p className="mt-1"><Badge tone="warn">{num(p.old_qty)} older than {p.keeps_days} days: sell first or write off</Badge></p> : null}
        <div className="mt-3 flex gap-2">
          {owner ? <Button variant="secondary" size="sm" onClick={() => { setMode({ kind: 'waste', item: p }); setQty(''); setNote('') }} disabled={ready <= 0}>Staff / waste / charity</Button> : null}
          <Button size="sm" className="flex-1" onClick={() => { setMode({ kind: 'cook', item: p }); setQty(''); setNote('') }}>+ Post to till</Button>
        </div>
        {office ? (
          <div className="mt-2 flex flex-wrap gap-2 border-t border-neutral-100 pt-2">
            {owner ? <Button variant="ghost" size="sm" onClick={() => openEntries(p)}>Entries</Button> : null}
            {owner ? <Button variant="ghost" size="sm" onClick={() => reset(p)} disabled={ready === 0}>Reset to 0</Button> : null}
            <span className="flex-1" />
            <DeleteButton size="sm" kind={p.kind === 'resale' ? 'material' : 'recipe'} id={p.id} name={p.name} onDone={reload} />
          </div>
        ) : null}
      </Card>
    )
  }

  return (
    <>
      <KitchenTabs />
      <PageTitle title="Post to the Till" hint="The cashier can only sell what is posted here. Each time meals or pastries are ready, or drinks are handed to the cashier, tap + Post to till and enter how many." />
      {!owner ? <p className="mb-3 text-sm text-neutral-600">Made a mistake, or something spoiled, was eaten by staff or given to charity? Tell the owner. Only she can correct or write off what is at the till.</p> : null}
      <Loaded loading={loading} error={error} reload={reload}>
        {office && data?.unlinked.length ? (
          <Card className="mb-3 border-red-200 bg-red-50">
            <p className="font-semibold">Menu items the till cannot sell</p>
            <p className="text-sm">These are not linked to any food or drink counted here: <b>{data.unlinked.join(', ')}</b>. Open each one in <Link href="/entry/menu" className="font-semibold underline">Menu and Prices</Link> and add what it is made from, or delete it.</p>
          </Card>
        ) : null}
        {old.length ? (
          <Card className="mb-3 border-amber-300 bg-amber-50">
            <p className="font-semibold">Older food to use first</p>
            <ul className="mt-1 text-sm">{old.map((p) => <li key={p.id}>{p.name}: {num(p.old_qty)} {p.yield_unit} cooked more than {p.keeps_days} days ago</li>)}</ul>
          </Card>
        ) : null}
        <div className="mb-3"><SearchBox value={search} onChange={setSearch} placeholder="Search food or drinks" /></div>
        <h2 className="mb-2 font-bold">Food</h2>
        {food.length ? <div className="grid gap-2 md:grid-cols-2">{food.map(card)}</div> : <Empty>No food on the menu matches.</Empty>}
        <h2 className="mb-2 mt-5 font-bold">Drinks and items for resale</h2>
        {drinks.length ? <div className="grid gap-2 md:grid-cols-2">{drinks.map(card)}</div> : <Empty>No drinks match. Drinks are added under Raw Materials with the type Resale.</Empty>}
        {other.length ? (
          <div className="mt-5">
            <Button variant="ghost" onClick={() => setShowOther((v) => !v)}>{showOther ? '▾' : '▸'} Other recipes, not sold on their own ({other.length})</Button>
            {showOther ? <div className="mt-2 grid gap-2 md:grid-cols-2">{other.map(card)}</div> : null}
          </div>
        ) : null}
      </Loaded>

      <Modal open={!!mode} onClose={() => setMode(null)}
        title={mode ? (mode.kind === 'cook' ? `Post to till: ${mode.item.name}` : `Staff, waste or charity: ${mode.item.name}`) : ''}
        footer={<><Button variant="secondary" onClick={() => setMode(null)}>Cancel</Button>
          <Button className="flex-1" variant={mode?.kind === 'waste' ? 'danger' : 'primary'} busy={busy} onClick={save}>{mode?.kind === 'cook' ? 'Post to till' : 'Take off the till'}</Button></>}>
        {mode ? (
          <>
            <p className="text-sm">At the till now: <b className="tabular">{num(Number(mode.item.ready_qty))} {mode.item.yield_unit}</b></p>
            <Field label={mode.kind === 'cook' ? (mode.item.kind === 'resale' ? `How many ${mode.item.yield_unit} are you handing to the cashier?` : `How many ${mode.item.yield_unit} are ready for sale?`) : `How many ${mode.item.yield_unit}?`}
              hint={mode.kind === 'cook' ? (mode.item.kind === 'resale' ? 'Count the bottles or sachets as you hand them over, for example 24.' : 'Count what is ready to serve, for example 12 plates of jollof or 17 moi moi.') : undefined}>
              <NumberInput value={qty} onChange={(e) => setQty(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" autoFocus />
            </Field>
            {mode.kind === 'waste' ? (
              <div className="flex flex-wrap gap-2">
                {REASONS.map((r) => (
                  <button key={r} type="button" onClick={() => setNote(r)} className={`min-h-11 rounded-full px-4 text-sm font-semibold ${note === r ? 'bg-ink text-white' : 'border border-neutral-300'}`}>{r}</button>
                ))}
              </div>
            ) : null}
            <Field label={mode.kind === 'cook' ? 'Note (optional)' : 'Reason'}>
              <Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder={mode.kind === 'cook' ? 'Second pot' : 'Two plates for the cleaners'} />
            </Field>
          </>
        ) : null}
      </Modal>

      <Modal open={!!entries} onClose={() => setEntries(null)} title={entries ? `Entries: ${entries.item.name}` : ''}>
        {entries ? (
          <>
            <p className="text-sm text-neutral-700">Amounts added today and yesterday. Remove one that was typed by mistake. If some of it has already been sold, use Reset to 0 or the Count screen instead.</p>
            {entries.list.length ? (
              <ul className="divide-y divide-neutral-100">
                {entries.list.map((e) => (
                  <li key={e.id} className="flex items-center justify-between gap-2 py-2">
                    <div>
                      <p className="tabular font-semibold">+{num(e.quantity)} {entries.item.yield_unit}</p>
                      <p className="text-xs text-neutral-600">{dateTime(e.at)}{e.by ? ` · ${e.by}` : ''}{e.note ? ` · ${e.note}` : ''}</p>
                    </div>
                    <Button variant="danger" size="sm" onClick={() => removeEntry(e)}>Remove</Button>
                  </li>
                ))}
              </ul>
            ) : <Empty>No entries today or yesterday.</Empty>}
          </>
        ) : null}
      </Modal>
    </>
  )
}
