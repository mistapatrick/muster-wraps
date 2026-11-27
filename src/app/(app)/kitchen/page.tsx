'use client'

import { useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText, num } from '@/lib/format'
import { firstError, qtySchema } from '@/lib/schemas'
import { useRequestRef } from '@/lib/ref'
import type { Prepared } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, q, SearchBox, useLoad, useToast } from '@/components/ui'
import KitchenTabs from '@/components/KitchenTabs'

const REASONS = ['Spoiled', 'Staff meal', 'Dropped', 'Tasting', 'Given out free']

export default function KitchenPage() {
  const toast = useToast()
  const req = useRequestRef()
  const { data, loading, error, reload } = useLoad(async () => {
    const [items, settings] = await Promise.all([
      q<Prepared[]>(supabase().rpc('prepared_balances')),
      q<{ sell_only_prepared: boolean }>(supabase().from('settings').select('sell_only_prepared').eq('id', 1).single()),
    ])
    return { items, enforced: settings.sell_only_prepared }
  })
  const [search, setSearch] = useState('')
  const [showOther, setShowOther] = useState(false)
  const [mode, setMode] = useState<{ kind: 'cook' | 'waste'; item: Prepared } | null>(null)
  const [qty, setQty] = useState('')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)

  const items = data?.items ?? []
  const s = search.trim().toLowerCase()
  const match = (p: Prepared) => !s || p.name.toLowerCase().includes(s)
  const onMenu = useMemo(() => items.filter((p) => p.on_menu && match(p)), [items, s]) // eslint-disable-line react-hooks/exhaustive-deps
  const other = useMemo(() => items.filter((p) => !p.on_menu && match(p)), [items, s]) // eslint-disable-line react-hooks/exhaustive-deps
  const old = items.filter((p) => Number(p.old_qty) > 0)

  function start(kind: 'cook' | 'waste', item: Prepared) {
    setMode({ kind, item }); setQty(''); setNote(kind === 'waste' ? '' : '')
  }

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

  const card = (p: Prepared) => {
    const ready = Number(p.ready_qty)
    return (
      <Card key={p.id} className={ready <= 0 ? 'bg-neutral-50' : ''}>
        <div className="flex items-start justify-between gap-2">
          <div className="min-w-0">
            <p className="font-semibold leading-tight">{p.name}</p>
            <p className="text-xs text-neutral-600">Keeps {p.keeps_days} day{p.keeps_days === 1 ? '' : 's'}{p.last_cooked ? ` · last cooked ${dateTime(p.last_cooked)}` : ''}</p>
          </div>
          <div className="text-right">
            <p className={`tabular text-2xl font-bold ${ready <= 0 ? 'text-wrap' : ''}`}>{num(Math.max(ready, 0))}</p>
            <p className="text-xs text-neutral-600">{p.yield_unit} ready</p>
          </div>
        </div>
        <p className="tabular mt-2 text-sm text-neutral-700">Today: cooked {num(p.produced_today)} · sold {num(p.sold_today)}{Number(p.wasted_today) ? ` · written off ${num(p.wasted_today)}` : ''}</p>
        {Number(p.old_qty) > 0 ? <p className="mt-1"><Badge tone="warn">{num(p.old_qty)} older than {p.keeps_days} days: sell first or write off</Badge></p> : null}
        <div className="mt-3 flex gap-2">
          <Button variant="secondary" size="sm" onClick={() => start('waste', p)} disabled={ready <= 0}>Spoiled / given out</Button>
          <Button size="sm" className="flex-1" onClick={() => start('cook', p)}>+ Cooked</Button>
        </div>
      </Card>
    )
  }

  return (
    <>
      <KitchenTabs />
      <PageTitle title="Food Ready to Sell" hint="Each time you finish cooking, tap + Cooked and enter how many plates, pieces or servings. The till counts down as the cashier sells." />
      <Loaded loading={loading} error={error} reload={reload}>
        {data && !data.enforced ? (
          <p className="mb-3 rounded-xl bg-amber-50 p-3 text-sm text-amber-900">The till can still sell items you have not entered. The admin switches on the limit in Data Entry &gt; Business Info once the counts are right.</p>
        ) : null}
        {old.length ? (
          <Card className="mb-3 border-amber-300 bg-amber-50">
            <p className="font-semibold">Older food to use first</p>
            <ul className="mt-1 text-sm">{old.map((p) => <li key={p.id}>{p.name}: {num(p.old_qty)} {p.yield_unit} cooked more than {p.keeps_days} days ago</li>)}</ul>
          </Card>
        ) : null}
        <div className="mb-3"><SearchBox value={search} onChange={setSearch} placeholder="Search food" /></div>
        {onMenu.length ? <div className="grid gap-2 md:grid-cols-2">{onMenu.map(card)}</div> : <Empty>No food on the menu matches.</Empty>}
        {other.length ? (
          <div className="mt-5">
            <Button variant="ghost" onClick={() => setShowOther((v) => !v)}>{showOther ? '▾' : '▸'} Other recipes, not sold on their own ({other.length})</Button>
            {showOther ? <div className="mt-2 grid gap-2 md:grid-cols-2">{other.map(card)}</div> : null}
          </div>
        ) : null}
      </Loaded>

      <Modal open={!!mode} onClose={() => setMode(null)} title={mode ? (mode.kind === 'cook' ? `Cooked: ${mode.item.name}` : `Write off: ${mode.item.name}`) : ''}
        footer={<><Button variant="secondary" onClick={() => setMode(null)}>Cancel</Button>
          <Button className="flex-1" variant={mode?.kind === 'waste' ? 'danger' : 'primary'} busy={busy} onClick={save}>{mode?.kind === 'cook' ? 'Add to food ready' : 'Write off'}</Button></>}>
        {mode ? (
          <>
            <p className="text-sm">Ready now: <b className="tabular">{num(Math.max(Number(mode.item.ready_qty), 0))} {mode.item.yield_unit}</b></p>
            <Field label={mode.kind === 'cook' ? `How many ${mode.item.yield_unit} did you just cook?` : `How many ${mode.item.yield_unit}?`}
              hint={mode.kind === 'cook' ? 'Count what is ready to serve, for example 40 plates of rice or 60 meat pies.' : undefined}>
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
              <Input value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder={mode.kind === 'cook' ? 'Second pot' : 'Soup went sour'} />
            </Field>
          </>
        ) : null}
      </Modal>
    </>
  )
}
