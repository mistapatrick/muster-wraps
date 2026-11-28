'use client'

import Link from 'next/link'
import { useCallback, useEffect, useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText, lineTotal, naira, offerText } from '@/lib/format'
import type { Availability, Debtor, MenuItem, PayMethod, SaleReceipt, Settings } from '@/lib/types'
import { Badge, Button, Loaded, Modal, NumberInput, PrintArea, q, SearchBox, Segmented, useLoad, useToast } from '@/components/ui'
import Receipt, { receiptText } from '@/components/Receipt'
import OpenShift, { type ShiftSummary } from '@/components/OpenShift'
import { useRequestRef } from '@/lib/ref'

const CATEGORIES = ['All', 'Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks']
type Cart = Record<string, number>
const NO_AVAILABILITY: Availability = { enforced: false, items: {}, unlinked: [] }

export default function SellPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [menu, settings, shift] = await Promise.all([
      q<MenuItem[]>(supabase().from('menu_items').select('id, name, category, price, sort_order, deal_qty, deal_price').eq('active', true).order('sort_order').order('name')),
      q<Settings>(supabase().from('settings').select('business_name, address, phone, receipt_footer').eq('id', 1).single()),
      q<ShiftSummary>(supabase().rpc('shift_summary')),
    ])
    return { menu, settings, shift }
  })
  const [avail, setAvail] = useState<Availability>(NO_AVAILABILITY)
  const [category, setCategory] = useState('All')
  const [cart, setCart] = useState<Cart>({})
  const [open, setOpen] = useState(false)
  const [method, setMethod] = useState<PayMethod>('cash')
  const [tendered, setTendered] = useState('')
  const [debtors, setDebtors] = useState<Debtor[] | null>(null)
  const [debtorId, setDebtorId] = useState<string | null>(null)
  const [debtorSearch, setDebtorSearch] = useState('')
  const [busy, setBusy] = useState(false)
  const saleRef = useRequestRef('mw_sale_ref')
  const [receipt, setReceipt] = useState<SaleReceipt | null>(null)

  // How many of each item the kitchen still has. Refreshed after every sale, every minute, and when the phone wakes.
  const loadAvailability = useCallback(async () => {
    try {
      setAvail(await q<Availability>(supabase().rpc('menu_availability')))
    } catch { /* keep the last counts; the database still checks every sale */ }
  }, [])
  useEffect(() => {
    loadAvailability()
    const t = setInterval(loadAvailability, 60_000)
    const onVisible = () => document.visibilityState === 'visible' && loadAvailability()
    document.addEventListener('visibilitychange', onVisible)
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', onVisible) }
  }, [loadAvailability])

  // The cart is kept on the phone, so a dropped connection or a refresh never loses it.
  useEffect(() => {
    try {
      const saved = JSON.parse(localStorage.getItem('mw_cart') ?? '{}')
      if (saved && typeof saved === 'object') setCart(saved)
    } catch { /* ignore a damaged cart */ }
  }, [])
  useEffect(() => localStorage.setItem('mw_cart', JSON.stringify(cart)), [cart])

  const menu = data?.menu ?? []
  // Once counts are loaded, an item missing from them has nothing recorded, so 0 can be sold.
  const left = (id: string): number | null => (id in avail.items ? avail.items[id] : avail.enforced ? 0 : null)
  const unlinked = (id: string) => (avail.unlinked ?? []).includes(id)
  const lines = useMemo(() => menu.filter((m) => cart[m.id] > 0).map((m) => {
    const qty = cart[m.id]
    const full = qty * Number(m.price)
    const total = lineTotal(qty, Number(m.price), m.deal_qty, m.deal_price)
    return { ...m, qty, total, saved: full - total }
  }), [menu, cart])
  const total = lines.reduce((s, l) => s + l.total, 0)
  const count = lines.reduce((s, l) => s + l.qty, 0)
  const cash = Number(tendered || 0)
  const change = cash - total
  const shown = category === 'All' ? menu : menu.filter((m) => m.category === category)
  const debtor = debtors?.find((d) => d.id === debtorId) ?? null
  const overLimit = method === 'credit' && !!debtor && total > Number(debtor.available)

  // Functional updates, so two quick taps always count as two. When the kitchen rule is on, never past what is left.
  const bump = (id: string, by: number) =>
    setCart((c) => {
      const next = { ...c }
      const cap = avail.enforced ? (avail.items[id] ?? 0) : 999
      const qty = Math.min((next[id] ?? 0) + by, 999, by > 0 ? cap : Infinity)
      if (qty <= 0) delete next[id]
      else next[id] = qty
      return next
    })
  function tap(m: MenuItem) {
    const l = left(m.id)
    if (unlinked(m.id)) return toast(`${m.name} is not set up for counting yet. Ask the admin.`, 'error')
    if (l != null && (cart[m.id] ?? 0) >= l) {
      return toast(l === 0 ? `${m.name} is finished. Ask the kitchen.` : `Only ${l} ${m.name} left`, 'error')
    }
    bump(m.id, 1)
  }

  async function chooseMethod(m: PayMethod) {
    setMethod(m)
    if (m === 'credit' && !debtors) {
      try {
        setDebtors((await q<Debtor[]>(supabase().rpc('debtors_summary'))).filter((d) => d.active))
      } catch (e) {
        toast(errorText(e), 'error')
      }
    }
  }

  async function complete() {
    if (!lines.length) return
    if (method === 'cash' && cash < total) return toast('Cash received is less than the total', 'error')
    if (method === 'credit' && !debtor) return toast('Choose the debtor', 'error')
    if (overLimit) return toast(`${debtor!.name} can only take ${naira(debtor!.available)} more on credit`, 'error')
    setBusy(true)
    const details = {
      p_items: lines.map((l) => ({ menu_item_id: l.id, quantity: l.qty })),
      p_method: method,
      p_tendered: method === 'cash' ? cash : 0,
      p_debtor: method === 'credit' ? debtorId : null,
    }
    try {
      // Same cart and payment as a failed attempt = same reference, so a retry never records the sale twice.
      const sale = await q<SaleReceipt>(supabase().rpc('create_sale', { ...details, p_ref: saleRef.refFor(details) }))
      saleRef.reset()
      setReceipt(sale)
      setCart({})
      setTendered('')
      setOpen(false)
      if (method === 'credit') { setDebtors(null); setDebtorId(null); setMethod('cash') }
    } catch (e) {
      const msg = errorText(e)
      const network = /network|connection|still being processed/i.test(msg)
      toast(network ? msg + ' The cart is saved. Tap Complete Sale again without changing anything; it will not be recorded twice.' : msg, 'error')
    } finally {
      setBusy(false)
      loadAvailability()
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

  const shownDebtors = (debtors ?? []).filter((d) => !debtorSearch || d.name.toLowerCase().includes(debtorSearch.toLowerCase()) || d.phone.includes(debtorSearch))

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

      <div className="no-print mb-2 flex items-center justify-between gap-2">
        <p className="text-xs text-neutral-600">You can only sell what the kitchen has posted. The number on each item is how many are left.</p>
        <Link href="/shift" className="flex min-h-10 shrink-0 items-center rounded-xl border border-neutral-300 bg-white px-3 text-sm font-semibold">Close shift</Link>
      </div>

      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-4">
        {shown.map((m) => {
          const qty = cart[m.id] ?? 0
          const l = left(m.id)
          const remaining = l == null ? null : l - qty
          const finished = unlinked(m.id) || (l != null && l <= 0)
          return (
            <button key={m.id} type="button" onClick={() => tap(m)} aria-disabled={finished}
              className={`relative flex min-h-24 flex-col justify-between rounded-2xl border-2 p-3 text-left transition active:scale-[0.98] ${finished ? 'border-neutral-200 bg-neutral-100 opacity-60' : qty ? 'border-brand bg-white' : 'border-neutral-200 bg-white'}`}>
              <span className="pr-8 text-base font-semibold leading-tight">{m.name}</span>
              {m.deal_qty ? <span className="text-xs font-semibold text-ring">Offer: {offerText(m.deal_qty, m.deal_price)}</span> : null}
              <span className="flex items-end justify-between gap-1">
                <span className="tabular text-lg font-bold text-wrap">{naira(m.price)}</span>
                {unlinked(m.id) ? <Badge tone="bad">Not set up</Badge> : finished ? <Badge tone="bad">Finished</Badge>
                  : remaining != null ? <span className={`tabular text-xs font-semibold ${remaining <= 3 ? 'text-wrap' : 'text-neutral-500'}`}>{remaining} left</span> : null}
              </span>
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
          <Button className="flex-1" size="lg" busy={busy} onClick={complete}
            disabled={!lines.length || (method === 'cash' && cash < total) || (method === 'credit' && (!debtor || overLimit))}>
            {method === 'credit' ? 'Sell on Credit' : 'Complete Sale'} · {naira(total)}
          </Button>
        </>}>
        <ul className="divide-y divide-neutral-100">
          {lines.map((l) => (
            <li key={l.id} className="flex items-center gap-2 py-2">
              <div className="min-w-0 flex-1">
                <p className="truncate font-semibold">{l.name}</p>
                <p className="tabular text-sm text-neutral-600">{naira(l.price)} each · {naira(l.total)}</p>
                {l.saved > 0 ? <p className="text-xs font-semibold text-ring">Offer {offerText(l.deal_qty, l.deal_price)}: saves {naira(l.saved)}</p> : null}
              </div>
              <button type="button" aria-label={`One less ${l.name}`} onClick={() => bump(l.id, -1)} className="h-11 w-11 rounded-full border border-neutral-300 text-xl font-bold">−</button>
              <span className="tabular w-8 text-center text-lg font-bold">{l.qty}</span>
              <button type="button" aria-label={`One more ${l.name}`} onClick={() => tap(l)} className="h-11 w-11 rounded-full bg-brand text-xl font-bold">+</button>
            </li>
          ))}
        </ul>
        <div>
          <p className="mb-1 text-sm font-semibold">Payment</p>
          <Segmented value={method} onChange={chooseMethod} options={[
            { value: 'cash', label: 'Cash' }, { value: 'transfer', label: 'Transfer' }, { value: 'pos', label: 'POS' }, { value: 'credit', label: 'Credit' }]} />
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
        ) : method === 'credit' ? (
          <div className="space-y-2">
            <p className="text-sm text-neutral-700">Only customers the admin has approved appear here. Each has a limit.</p>
            {debtor ? (
              <div className={`flex items-center justify-between gap-2 rounded-xl p-3 ${overLimit ? 'bg-red-50' : 'bg-orange-50'}`}>
                <div className="min-w-0">
                  <p className="truncate font-bold">{debtor.name}</p>
                  <p className="tabular text-sm">Owes {naira(debtor.balance)} · can take {naira(debtor.available)} more</p>
                  {overLimit ? <p className="text-sm font-semibold text-wrap">This sale is over the limit. Take another payment method.</p> : null}
                </div>
                <Button size="sm" variant="secondary" onClick={() => setDebtorId(null)}>Change</Button>
              </div>
            ) : debtors == null ? <p className="text-sm text-neutral-500">Loading debtors…</p> : (
              <>
                <SearchBox value={debtorSearch} onChange={setDebtorSearch} placeholder="Search name or phone" />
                <ul className="max-h-60 divide-y divide-neutral-100 overflow-y-auto rounded-xl border border-neutral-200">
                  {shownDebtors.length ? shownDebtors.map((d) => {
                    const fits = total <= Number(d.available)
                    return (
                      <li key={d.id}>
                        <button type="button" onClick={() => setDebtorId(d.id)} className="flex min-h-14 w-full items-center justify-between gap-2 px-3 text-left hover:bg-neutral-50">
                          <span className="min-w-0">
                            <span className="block truncate font-semibold">{d.name}</span>
                            <span className="tabular block text-xs text-neutral-600">Owes {naira(d.balance)} of {naira(d.credit_limit)}</span>
                          </span>
                          {fits ? <Badge tone="good">{naira(d.available)} free</Badge> : <Badge tone="bad">Over limit</Badge>}
                        </button>
                      </li>
                    )
                  }) : <li className="p-4 text-center text-sm text-neutral-600">No approved debtor found. Ask the admin or data entry to add the customer first.</li>}
                </ul>
              </>
            )}
          </div>
        ) : (
          <p className="rounded-xl bg-orange-50 p-3 text-sm">Confirm the {method === 'pos' ? 'POS slip' : 'bank alert'} for <b className="tabular">{naira(total)}</b> before completing the sale.</p>
        )}
      </Modal>

      <Modal open={!!receipt} onClose={() => setReceipt(null)} title={receipt?.payment_method === 'credit' ? 'Credit sale recorded' : 'Sale complete'}
        footer={<>
          <Button variant="secondary" onClick={share}>Share</Button>
          <Button variant="dark" onClick={() => window.print()}>Print</Button>
          <Button className="flex-1" onClick={() => setReceipt(null)}>New sale</Button>
        </>}>
        {receipt?.payment_method === 'credit' ? <p className="rounded-xl bg-orange-50 p-3 text-sm">Print two copies. The customer signs one and you keep it in the debtors file.</p> : null}
        {receipt && data ? <div className="rounded-xl border border-neutral-200 bg-white py-2"><Receipt sale={receipt} settings={data.settings} /></div> : null}
      </Modal>
      {receipt && data ? <PrintArea page="receipt"><Receipt sale={receipt} settings={data.settings} /></PrintArea> : null}
    </Loaded>
  )
}
