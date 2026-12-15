'use client'

import Link from 'next/link'
import { useCallback, useEffect, useMemo, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { cartKey, errorText, naira, offerText, portions, priceLine, type CartLine } from '@/lib/format'
import type { Availability, Debtor, MenuItem, PayMethod, SaleReceipt, Settings } from '@/lib/types'
import { Badge, Button, Field, Input, Loaded, Modal, NumberInput, PrintArea, q, SearchBox, Segmented, Select, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'
import Receipt, { receiptText } from '@/components/Receipt'
import OpenShift, { type ShiftSummary } from '@/components/OpenShift'
import { useRequestRef } from '@/lib/ref'

const CATEGORIES = ['All', 'Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks']
const NO_AVAILABILITY: Availability = { enforced: false, items: {}, unlinked: [] }

export default function SellPage() {
  const toast = useToast()
  const { data, loading, error, reload } = useLoad(async () => {
    const [menu, settings, shift] = await Promise.all([
      q<MenuItem[]>(supabase().from('menu_items').select('id, name, category, price, sort_order, deal_qty, deal_price, half_price, staff_price, with_soup, is_soup, companion_id, companion_price, companion_max').eq('active', true).order('sort_order').order('name')),
      q<Settings>(supabase().from('settings').select('business_name, address, phone, receipt_footer, cashier_discount_max').eq('id', 1).single()),
      q<ShiftSummary>(supabase().rpc('shift_summary')),
    ])
    return { menu, settings, shift }
  })
  const [avail, setAvail] = useState<Availability>(NO_AVAILABILITY)
  const [category, setCategory] = useState('All')
  const [cart, setCart] = useState<CartLine[]>([])
  const { role } = useProfile()
  const isOwner = role === 'admin' || role === 'super_admin'
  // Choosing a size and soup for a swallow or an item sold as a half plate
  const [pick, setPick] = useState<{ item: MenuItem; half: boolean; soups: string[]; qty: number } | null>(null)
  // Staff sale and money off
  const [buyer, setBuyer] = useState<'customer' | 'staff' | 'meal'>('customer')
  const [staffList, setStaffList] = useState<{ id: string; name: string; meal_limit?: number; meals_today?: number }[] | null>(null)
  const [staffId, setStaffId] = useState('')
  const [discount, setDiscount] = useState('')
  const [reason, setReason] = useState('')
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
      const saved = JSON.parse(localStorage.getItem('mw_cart2') ?? '[]')
      if (Array.isArray(saved)) setCart(saved.filter((l) => l && typeof l.id === 'string' && l.qty > 0).map((l) => ({ id: l.id, qty: l.qty, half: !!l.half, soups: Array.isArray(l.soups) ? l.soups : [] })))
    } catch { /* ignore a damaged cart */ }
  }, [])
  useEffect(() => localStorage.setItem('mw_cart2', JSON.stringify(cart)), [cart])

  const menu = useMemo(() => data?.menu ?? [], [data])
  const byId = useMemo(() => new Map(menu.map((m) => [m.id, m])), [menu])
  const soups = useMemo(() => menu.filter((m) => m.is_soup), [menu])
  // Once counts are loaded, an item missing from them has nothing recorded, so 0 can be sold.
  const left = (id: string): number | null => (id in avail.items ? Number(avail.items[id]) : avail.enforced ? 0 : null)
  const unlinked = (id: string) => (avail.unlinked ?? []).includes(id)
  // Portions of each item already in the cart, soups included (two soups = half of each).
  const used = useMemo(() => {
    const u: Record<string, number> = {}
    for (const l of cart) {
      const size = l.half ? 0.5 : 1
      u[l.id] = (u[l.id] ?? 0) + l.qty * size
      for (const sid of l.soups) u[sid] = (u[sid] ?? 0) + (l.qty * size) / l.soups.length
    }
    return u
  }, [cart])
  const free = (id: string) => { const l = left(id); return l == null ? Infinity : l - (used[id] ?? 0) }
  const staff = buyer === 'staff' && !!staffId
  // A free staff meal: menu prices, nothing to pay, up to the person's daily limit
  const meal = buyer === 'meal'
  const mealPerson = meal ? staffList?.find((x) => x.id === staffId) : undefined
  const mealLeft = mealPerson ? Math.max(Number(mealPerson.meal_limit ?? 0) - Number(mealPerson.meals_today ?? 0), 0) : 0
  const lines = useMemo(() => cart.filter((l) => byId.has(l.id)).map((l) => {
    const m = byId.get(l.id)!
    const { unit, total } = priceLine(l, m, cart, staff)
    const list = l.qty * (l.half ? Number(m.half_price ?? 0) : Number(m.price))
    const soupNames = l.soups.map((sid) => byId.get(sid)?.name ?? 'Soup')
    return { ...l, key: cartKey(l), item: m, unit, total, saved: Math.max(list - total, 0), soupNames }
  }), [cart, byId, staff])
  const subtotal = lines.reduce((s, l) => s + l.total, 0)
  const off = Math.min(Number(discount || 0), subtotal)
  const total = meal ? 0 : subtotal - off
  const count = lines.reduce((s, l) => s + l.qty, 0)
  const cash = Number(tendered || 0)
  const change = cash - total
  // Soups with no price of their own are only chosen with a swallow, so they have no tile.
  const shown = (category === 'All' ? menu : menu.filter((m) => m.category === category)).filter((m) => !(m.is_soup && Number(m.price) === 0))
  const debtor = debtors?.find((d) => d.id === debtorId) ?? null
  const overLimit = method === 'credit' && !!debtor && total > Number(debtor.available)
  const cap = Number(data?.settings.cashier_discount_max ?? 0)
  const discountProblem = meal ? (!staffId ? 'Choose who the staff meal is for'
      : subtotal > mealLeft ? `${mealPerson?.name} has only ${naira(mealLeft)} of free meal left today. Take something off, or sell it as a normal staff sale.` : '')
    : off > 0 && reason.trim().length < 3 ? 'Give a reason for the discount'
    : !isOwner && off > cap ? `A cashier can take off up to ${naira(cap)}. Ask the owner for more.`
    : buyer === 'staff' && !staffId ? 'Choose the member of staff' : ''

  // Add to the cart (or take away), never past what the kitchen has left.
  function add(line: Omit<CartLine, 'qty'>, by: number) {
    const key = cartKey(line)
    setCart((c) => {
      const i = c.findIndex((x) => cartKey(x) === key)
      const next = [...c]
      if (i < 0) { if (by > 0) next.push({ ...line, qty: Math.min(by, 999) }) }
      else {
        const qty = Math.min(next[i].qty + by, 999)
        if (qty <= 0) next.splice(i, 1)
        else next[i] = { ...next[i], qty }
      }
      return next
    })
  }
  function fits(line: Omit<CartLine, 'qty'>, qty: number) {
    const size = line.half ? 0.5 : 1
    const m = byId.get(line.id)!
    if (free(line.id) < qty * size - 1e-9) {
      const f = Math.max(free(line.id), 0)
      toast(f <= 0 ? `${m.name} is finished. Ask the kitchen.` : `Only ${portions(f)} ${m.name} left`, 'error')
      return false
    }
    for (const sid of line.soups) {
      if (free(sid) < (qty * size) / line.soups.length - 1e-9) {
        toast(`Not enough ${byId.get(sid)?.name ?? 'soup'} left. Choose another soup.`, 'error')
        return false
      }
    }
    return true
  }
  function tap(m: MenuItem) {
    if (unlinked(m.id)) return toast(`${m.name} is not set up for counting yet. Ask the admin.`, 'error')
    if (free(m.id) < (m.half_price != null ? 0.5 : 1)) return toast(`${m.name} is finished. Ask the kitchen.`, 'error')
    if (m.with_soup || m.half_price != null) return setPick({ item: m, half: free(m.id) < 1, soups: [], qty: 1 })
    const line = { id: m.id, half: false, soups: [] }
    if (fits(line, 1)) add(line, 1)
  }
  function more(l: CartLine) {
    const line = { id: l.id, half: l.half, soups: l.soups }
    if (fits(line, 1)) add(line, 1)
  }
  function addPicked() {
    if (!pick) return
    const line = { id: pick.item.id, half: pick.half, soups: pick.soups }
    if (fits(line, pick.qty)) { add(line, pick.qty); setPick(null) }
  }
  // Only soups the kitchen or Data Entry has posted to the till (and any already chosen) are offered.
  const postedSoups = soups.filter((sp) => pick?.soups.includes(sp.id) || free(sp.id) > 0)
  function toggleSoup(id: string) {
    setPick((p) => p && ({ ...p, soups: p.soups.includes(id) ? p.soups.filter((x) => x !== id) : p.soups.length >= 5 ? p.soups : [...p.soups, id] }))
  }

  async function chooseBuyer(b: 'customer' | 'staff' | 'meal') {
    setBuyer(b)
    if (b === 'customer') { setStaffId(''); return }
    if (b === 'meal') setDiscount('')
    // Fresh each time, so the meal already taken today is up to date
    try { setStaffList((await q<{ staff: { id: string; name: string; meal_limit: number; meals_today: number }[] }>(supabase().rpc('attendance_today'))).staff) }
    catch (e) { toast(errorText(e), 'error') }
  }
  function resetExtras() { setBuyer('customer'); setStaffId(''); setDiscount(''); setReason('') }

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
    if (discountProblem) return toast(discountProblem, 'error')
    if (!meal && method === 'cash' && cash < total) return toast('Cash received is less than the total', 'error')
    if (method === 'credit' && !debtor) return toast('Choose the debtor', 'error')
    if (overLimit) return toast(`${debtor!.name} can only take ${naira(debtor!.available)} more on credit`, 'error')
    setBusy(true)
    const details = {
      p_items: lines.map((l) => ({ menu_item_id: l.id, quantity: l.qty, half: l.half, soups: l.soups })),
      p_method: meal ? 'cash' : method,
      p_tendered: !meal && method === 'cash' ? cash : 0,
      p_debtor: !meal && method === 'credit' ? debtorId : null,
      p_discount: meal ? 0 : off,
      p_discount_reason: !meal && off > 0 ? reason.trim() : '',
      p_staff: staff || (meal && staffId) ? staffId : null,
      p_staff_meal: meal,
    }
    try {
      // Same cart and payment as a failed attempt = same reference, so a retry never records the sale twice.
      const sale = await q<SaleReceipt>(supabase().rpc('create_sale', { ...details, p_ref: saleRef.refFor(details) }))
      saleRef.reset()
      setReceipt(sale)
      setCart([])
      setTendered('')
      resetExtras()
      setOpen(false)
      if (!meal && method === 'credit') { setDebtors(null); setDebtorId(null); setMethod('cash') }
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
          const qty = cart.filter((l) => l.id === m.id).reduce((s, l) => s + l.qty, 0)
          const l = left(m.id)
          const remaining = l == null ? null : Math.max(l - (used[m.id] ?? 0), 0)
          const finished = unlinked(m.id) || (l != null && (remaining ?? 0) < (m.half_price != null ? 0.5 : 1))
          return (
            <button key={m.id} type="button" onClick={() => tap(m)} aria-disabled={finished}
              className={`relative flex min-h-24 flex-col justify-between rounded-2xl border-2 p-3 text-left transition active:scale-[0.98] ${finished ? 'border-neutral-200 bg-neutral-100 opacity-60' : qty ? 'border-brand bg-white' : 'border-neutral-200 bg-white'}`}>
              <span className="pr-8 text-base font-semibold leading-tight">{m.name}</span>
              {m.with_soup ? <span className="text-xs font-semibold text-neutral-600">With soup of choice</span> : null}
              {m.half_price != null ? <span className="text-xs font-semibold text-neutral-600">Half {naira(m.half_price)}</span> : null}
              {m.deal_qty ? <span className="text-xs font-semibold text-ring">Offer: {offerText(m.deal_qty, m.deal_price)}</span> : null}
              {m.companion_id && byId.get(m.companion_id) ? <span className="text-xs font-semibold text-ring">{naira(m.companion_price)} with {byId.get(m.companion_id)!.name}</span> : null}
              <span className="flex items-end justify-between gap-1">
                <span className="tabular text-lg font-bold text-wrap">{naira(m.price)}</span>
                {unlinked(m.id) ? <Badge tone="bad">Not set up</Badge> : finished ? <Badge tone="bad">Finished</Badge>
                  : remaining != null ? <span className={`tabular text-xs font-semibold ${remaining <= 3 ? 'text-wrap' : 'text-neutral-500'}`}>{portions(remaining)} left</span> : null}
              </span>
              {qty ? <span className="absolute right-2 top-2 flex h-8 min-w-8 items-center justify-center rounded-full bg-brand px-2 text-sm font-bold">{qty}</span> : null}
            </button>
          )
        })}
      </div>
      {soups.length && (category === 'All' || category === 'Soup & Swallow') ? (
        <p className="no-print mt-2 text-xs text-neutral-600">
          Soup left: {soups.map((sp) => `${sp.name} ${left(sp.id) == null ? '' : portions(Math.max(free(sp.id), 0))}`).join(' · ')}. Tap a swallow to choose its soup.
        </p>
      ) : null}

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
          <Button variant="secondary" onClick={() => { setCart([]); resetExtras(); saleRef.reset(); setOpen(false) }}>Clear</Button>
          <Button className="flex-1" size="lg" busy={busy} onClick={complete}
            disabled={!lines.length || !!discountProblem || (!meal && method === 'cash' && cash < total) || (!meal && method === 'credit' && (!debtor || overLimit))}>
            {meal ? `Record free staff meal · ${naira(subtotal)}` : <>{method === 'credit' ? 'Sell on Credit' : 'Complete Sale'} · {naira(total)}</>}
          </Button>
        </>}>
        <ul className="divide-y divide-neutral-100">
          {lines.map((l) => (
            <li key={l.key} className="flex items-center gap-2 py-2">
              <div className="min-w-0 flex-1">
                <p className="truncate font-semibold">{l.item.name}{l.half ? ' (Half)' : ''}</p>
                {l.soupNames.length ? <p className="text-xs text-neutral-700">with {l.soupNames.join(' + ')}{l.soupNames.length === 2 ? ' (half each)' : l.soupNames.length > 2 ? ` (1/${l.soupNames.length} each)` : ''}</p> : null}
                <p className="tabular text-sm text-neutral-600">{naira(l.unit)} each · {naira(l.total)}</p>
                {l.saved > 0 ? <p className="text-xs font-semibold text-ring">{staff && l.item.staff_price != null ? 'Staff price' : l.item.companion_id ? 'With ' + (byId.get(l.item.companion_id)?.name ?? 'companion') : 'Offer ' + offerText(l.item.deal_qty, l.item.deal_price)}: saves {naira(l.saved)}</p> : null}
              </div>
              <button type="button" aria-label={`One less ${l.item.name}`} onClick={() => add(l, -1)} className="h-11 w-11 rounded-full border border-neutral-300 text-xl font-bold">−</button>
              <span className="tabular w-8 text-center text-lg font-bold">{l.qty}</span>
              <button type="button" aria-label={`One more ${l.item.name}`} onClick={() => more(l)} className="h-11 w-11 rounded-full bg-brand text-xl font-bold">+</button>
            </li>
          ))}
        </ul>
        <div className="space-y-2 rounded-xl border border-neutral-200 p-3">
          <p className="text-sm font-semibold">Who is buying?</p>
          <Segmented value={buyer} onChange={chooseBuyer} options={[{ value: 'customer', label: 'Customer' }, { value: 'staff', label: 'Staff (staff prices)' }, { value: 'meal', label: 'Staff meal (free)' }]} />
          {buyer !== 'customer' ? (
            <Select value={staffId} onChange={(e) => setStaffId(e.target.value)} aria-label="Member of staff">
              <option value="">{staffList ? 'Choose the member of staff' : 'Loading staff…'}</option>
              {(staffList ?? []).map((st) => <option key={st.id} value={st.id}>{st.name}{meal ? ` · ${naira(Math.max(Number(st.meal_limit ?? 0) - Number(st.meals_today ?? 0), 0))} left today` : ''}</option>)}
            </Select>
          ) : null}
          {meal && mealPerson ? <p className="tabular text-sm">This meal: <b>{naira(subtotal)}</b> at menu prices · {mealPerson.name} has {naira(mealLeft)} of {naira(mealPerson.meal_limit)} left today. Nothing to pay.</p> : null}
          {!meal ? <div className="grid grid-cols-2 gap-2">
            <Field label="Money off (₦)" hint={isOwner ? 'Owner: no limit' : `Up to ${naira(cap)}`}>
              <NumberInput value={discount} onChange={(e) => setDiscount(e.target.value.replace(/[^\d.]/g, ''))} placeholder="0" />
            </Field>
            <Field label="Reason">
              <Input value={reason} onChange={(e) => setReason(e.target.value)} maxLength={120} placeholder="e.g. Regular customer" />
            </Field>
          </div> : null}
          {!meal && off > 0 ? <p className="tabular text-sm">Before discount {naira(subtotal)} · less {naira(off)} · <b>to pay {naira(total)}</b></p> : null}
          {discountProblem ? <p className="text-sm font-semibold text-wrap">{discountProblem}</p> : null}
        </div>
        {meal ? null : <>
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
        </>}
      </Modal>

      <Modal open={!!pick} onClose={() => setPick(null)} title={pick?.item.name ?? ''}
        footer={<>
          <Button variant="secondary" onClick={() => setPick(null)}>Cancel</Button>
          <Button className="flex-1" size="lg" onClick={addPicked}>
            Add {pick?.qty ?? 1} · {pick ? naira(priceLine({ id: pick.item.id, qty: pick.qty, half: pick.half, soups: pick.soups }, pick.item, cart, staff).total) : ''}
          </Button>
        </>}>
        {pick ? (
          <>
            {pick.item.half_price != null ? (
              <div>
                <p className="mb-1 text-sm font-semibold">Size</p>
                <Segmented value={pick.half ? 'half' : 'full'} onChange={(v) => setPick({ ...pick, half: v === 'half' })} options={[
                  { value: 'full', label: `Full plate ${naira(pick.item.price)}` }, { value: 'half', label: `Half plate ${naira(pick.item.half_price)}` }]} />
              </div>
            ) : null}
            {pick.item.with_soup ? (
              <div>
                <p className="mb-1 text-sm font-semibold">Soup (free). Tap one soup, or tap more to mix them.</p>
                <div className="flex flex-wrap gap-2">
                  {postedSoups.map((sp) => {
                    const on = pick.soups.includes(sp.id)
                    const f = free(sp.id)
                    return (
                      <button key={sp.id} type="button" onClick={() => toggleSoup(sp.id)}
                        className={`min-h-11 rounded-full px-4 text-sm font-semibold ${on ? 'bg-ink text-white' : 'border border-neutral-300 bg-white'}`}>
                        {on ? '✓ ' : ''}{sp.name}{f === Infinity ? '' : ` · ${portions(Math.max(f, 0))} left`}
                      </button>
                    )
                  })}
                  {!postedSoups.length ? <p className="text-sm text-neutral-600">No soup has been posted to the till. Ask the kitchen to post soup, or sell the swallow on its own.</p> : null}
                </div>
                {pick.soups.length > 1 ? (
                  <p className="mt-1 text-xs text-neutral-600">
                    Mixed: {pick.soups.length === 2 ? 'half' : `1/${pick.soups.length}`} of a portion of each soup per plate is taken from the kitchen count.
                  </p>
                ) : null}
                {!pick.soups.length && postedSoups.length ? <p className="mt-1 text-xs text-neutral-600">No soup chosen: the swallow is sold on its own.</p> : null}
              </div>
            ) : null}
            <div className="flex items-center gap-3">
              <p className="flex-1 text-sm font-semibold">How many?</p>
              <button type="button" aria-label="One less" onClick={() => setPick({ ...pick, qty: Math.max(1, pick.qty - 1) })} className="h-11 w-11 rounded-full border border-neutral-300 text-xl font-bold">−</button>
              <span className="tabular w-8 text-center text-lg font-bold">{pick.qty}</span>
              <button type="button" aria-label="One more" onClick={() => setPick({ ...pick, qty: Math.min(99, pick.qty + 1) })} className="h-11 w-11 rounded-full bg-brand text-xl font-bold">+</button>
            </div>
          </>
        ) : null}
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
