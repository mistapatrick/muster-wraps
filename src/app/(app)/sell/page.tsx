'use client'

import { useEffect, useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, naira } from '@/lib/format'
import type { MenuItem, PayMethod, SaleReceipt, Settings } from '@/lib/types'
import { Button, Loaded, Modal, NumberInput, PrintArea, q, Segmented, useLoad, useToast } from '@/components/ui'
import Receipt, { receiptText } from '@/components/Receipt'
import OpenShift, { type ShiftSummary } from '@/components/OpenShift'
import { useRequestRef } from '@/lib/ref'

const CATEGORIES = ['All', 'Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks']
type Cart = Record<string, number>

export default function SellPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [menu, settings, shift] = await Promise.all([
      q<MenuItem[]>(supabase().from('menu_items').select('id, name, category, price, sort_order').eq('active', true).order('sort_order').order('name')),
      q<Settings>(supabase().from('settings').select('business_name, address, phone, receipt_footer').eq('id', 1).single()),
      q<ShiftSummary>(supabase().rpc('shift_summary')),
    ])
    return { menu, settings, shift }
  })
  const [category, setCategory] = useState('All')
  const [cart, setCart] = useState<Cart>({})
  const [open, setOpen] = useState(false)
  const [method, setMethod] = useState<PayMethod>('cash')
  const [tendered, setTendered] = useState('')
  const [busy, setBusy] = useState(false)
  const saleRef = useRequestRef('mw_sale_ref')
  const [receipt, setReceipt] = useState<SaleReceipt | null>(null)

  // The cart is kept on the phone, so a dropped connection or a refresh never loses it.
  useEffect(() => {
    try {
      const saved = JSON.parse(localStorage.getItem('mw_cart') ?? '{}')
      if (saved && typeof saved === 'object') setCart(saved)
    } catch { /* ignore a damaged cart */ }
  }, [])
  useEffect(() => localStorage.setItem('mw_cart', JSON.stringify(cart)), [cart])

  const menu = data?.menu ?? []
  const lines = useMemo(() => menu.filter((m) => cart[m.id] > 0).map((m) => ({ ...m, qty: cart[m.id], total: cart[m.id] * Number(m.price) })), [menu, cart])
  const total = lines.reduce((s, l) => s + l.total, 0)
  const count = lines.reduce((s, l) => s + l.qty, 0)
  const cash = Number(tendered || 0)
  const change = cash - total
  const shown = category === 'All' ? menu : menu.filter((m) => m.category === category)

  // Functional updates, so two quick taps always count as two.
  const bump = (id: string, by: number) =>
    setCart((c) => {
      const next = { ...c }
      const qty = Math.min((next[id] ?? 0) + by, 999)
      if (qty <= 0) delete next[id]
      else next[id] = qty
      return next
    })

  async function complete() {
    if (!lines.length) return
    if (method === 'cash' && cash < total) return toast('Cash received is less than the total', 'error')
    setBusy(true)
    const details = {
      p_items: lines.map((l) => ({ menu_item_id: l.id, quantity: l.qty })),
      p_method: method,
      p_tendered: method === 'cash' ? cash : 0,
    }
    try {
      // Same cart and payment as a failed attempt = same reference, so a retry never records the sale twice.
      const sale = await q<SaleReceipt>(supabase().rpc('create_sale', { ...details, p_ref: saleRef.refFor(details) }))
      saleRef.reset()
      setReceipt(sale)
      setCart({})
      setTendered('')
      setOpen(false)
    } catch (e) {
      toast(errorText(e) + ' The cart is saved. Tap Complete Sale again without changing anything; it will not be recorded twice.', 'error')
    } finally {
      setBusy(false)
    }
  }

  async function share() {
    if (!receipt || !data) return
    const text = receiptText(receipt, data.settings)
    try {
      if (navigator.share) await navigator.share({ text })
      else {
        await navigator.clipboard.writeText(text)
        toast('Receipt copied. Paste it into WhatsApp.')
      }
    } catch { /* the user closed the share sheet */ }
  }

  // No selling until the shift is opened and the till counted.
  if (data && !data.shift.open && !receipt) {
    return <OpenShift summary={data.shift} onOpened={reload} />
  }

  return (
    <Loaded loading={loading} error={error} reload={reload}>
      <div className="no-print -mx-3 mb-3 flex gap-2 overflow-x-auto px-3 pb-1 md:mx-0 md:px-0">
        {CATEGORIES.map((c) => (
          <button key={c} type="button" onClick={() => setCategory(c)}
            className={`min-h-11 whitespace-nowrap rounded-full px-4 text-sm font-semibold ${category === c ? 'bg-ink text-white' : 'border border-neutral-300 bg-white'}`}>
            {c}
          </button>
        ))}
      </div>

      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-4">
        {shown.map((m) => {
          const qty = cart[m.id] ?? 0
          return (
            <button key={m.id} type="button" onClick={() => bump(m.id, 1)}
              className={`relative flex min-h-24 flex-col justify-between rounded-2xl border-2 bg-white p-3 text-left transition active:scale-[0.98] ${qty ? 'border-brand' : 'border-neutral-200'}`}>
              <span className="pr-8 text-base font-semibold leading-tight">{m.name}</span>
              <span className="tabular text-lg font-bold text-wrap">{naira(m.price)}</span>
              {qty ? <span className="absolute right-2 top-2 flex h-8 min-w-8 items-center justify-center rounded-full bg-brand px-2 text-sm font-bold">{qty}</span> : null}
            </button>
          )
        })}
      </div>

      {count > 0 ? (
        <div className="no-print fixed inset-x-0 bottom-16 z-30 px-3 pb-2 md:bottom-4 md:left-52">
          <button type="button" onClick={() => setOpen(true)}
            className="mx-auto flex min-h-14 w-full max-w-3xl items-center justify-between rounded-2xl bg-ink px-5 text-white shadow-xl">
            <span className="font-semibold">{count} item{count === 1 ? '' : 's'} · Review</span>
            <span className="tabular text-xl font-bold text-brand">{naira(total)}</span>
          </button>
        </div>
      ) : null}

      <Modal open={open} onClose={() => setOpen(false)} title="Complete sale"
        footer={<>
          <Button variant="secondary" onClick={() => { setCart({}); saleRef.reset(); setOpen(false) }}>Clear</Button>
          <Button className="flex-1" size="lg" busy={busy} onClick={complete} disabled={!lines.length || (method === 'cash' && cash < total)}>Complete Sale · {naira(total)}</Button>
        </>}>
        <ul className="divide-y divide-neutral-100">
          {lines.map((l) => (
            <li key={l.id} className="flex items-center gap-2 py-2">
              <div className="min-w-0 flex-1">
                <p className="truncate font-semibold">{l.name}</p>
                <p className="tabular text-sm text-neutral-600">{naira(l.price)} each · {naira(l.total)}</p>
              </div>
              <button type="button" aria-label={`One less ${l.name}`} onClick={() => bump(l.id, -1)} className="h-11 w-11 rounded-full border border-neutral-300 text-xl font-bold">−</button>
              <span className="tabular w-8 text-center text-lg font-bold">{l.qty}</span>
              <button type="button" aria-label={`One more ${l.name}`} onClick={() => bump(l.id, 1)} className="h-11 w-11 rounded-full bg-brand text-xl font-bold">+</button>
            </li>
          ))}
        </ul>
        <div>
          <p className="mb-1 text-sm font-semibold">Payment</p>
          <Segmented value={method} onChange={setMethod} options={[{ value: 'cash', label: 'Cash' }, { value: 'transfer', label: 'Transfer' }, { value: 'pos', label: 'POS' }]} />
        </div>
        {method === 'cash' ? (
          <div className="space-y-2">
            <NumberInput value={tendered} onChange={(e) => setTendered(e.target.value.replace(/[^\d.]/g, ''))} placeholder="Cash received" aria-label="Cash received" />
            <div className="flex flex-wrap gap-2">
              {[total, ...[500, 1000, 2000, 5000].map((n) => Math.ceil(total / n) * n)].filter((v, i, a) => v > 0 && a.indexOf(v) === i).slice(0, 4).map((v) => (
                <button key={v} type="button" onClick={() => setTendered(String(v))} className="tabular min-h-11 rounded-full border border-neutral-300 px-4 text-sm font-semibold">{naira(v)}</button>
              ))}
            </div>
            <div className={`flex justify-between rounded-xl p-3 text-lg font-bold ${change >= 0 ? 'bg-green-50 text-ring' : 'bg-red-50 text-wrap'}`}>
              <span>{change >= 0 ? 'Change' : 'Short by'}</span><span className="tabular">{naira(Math.abs(change))}</span>
            </div>
          </div>
        ) : (
          <p className="rounded-xl bg-orange-50 p-3 text-sm">Confirm the {method === 'pos' ? 'POS slip' : 'bank alert'} for <b className="tabular">{naira(total)}</b> before completing the sale.</p>
        )}
      </Modal>

      <Modal open={!!receipt} onClose={() => setReceipt(null)} title="Sale complete"
        footer={<>
          <Button variant="secondary" onClick={share}>Share</Button>
          <Button variant="dark" onClick={() => window.print()}>Print</Button>
          <Button className="flex-1" onClick={() => setReceipt(null)}>New sale</Button>
        </>}>
        {receipt && data ? <div className="rounded-xl border border-neutral-200 bg-white py-2"><Receipt sale={receipt} settings={data.settings} /></div> : null}
      </Modal>
      {receipt && data ? <PrintArea page="receipt"><Receipt sale={receipt} settings={data.settings} /></PrintArea> : null}
    </Loaded>
  )
}
