const TZ = 'Africa/Lagos'
const nf0 = new Intl.NumberFormat('en-NG', { maximumFractionDigits: 0 })
const nf2 = new Intl.NumberFormat('en-NG', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const nfq = new Intl.NumberFormat('en-NG', { maximumFractionDigits: 3 })

/** ₦1,250 for whole amounts, ₦1,250.50 otherwise. */
export function naira(v: number | string | null | undefined, forceKobo = false) {
  const n = Number(v ?? 0)
  const s = forceKobo || Math.round(n * 100) % 100 !== 0 ? nf2.format(Math.abs(n)) : nf0.format(Math.abs(n))
  return (n < 0 ? '-' : '') + '₦' + s
}
export const num = (v: number | string | null | undefined) => nfq.format(Number(v ?? 0))
export const pct = (v: number | null | undefined) => (v == null ? 'n/a' : `${Number(v).toFixed(1)}%`)
export const receiptNo = (n: number) => 'MW-' + String(n).padStart(6, '0')

/** Line total with a multi-buy offer, the same sum the database does: 3 at N300 or 2 for N500 = N800. */
export function lineTotal(qty: number, price: number, dealQty?: number | null, dealPrice?: number | null) {
  if (!dealQty || dealPrice == null || dealQty < 2) return qty * price
  return Math.floor(qty / dealQty) * Number(dealPrice) + (qty % dealQty) * price
}
export const offerText = (dealQty?: number | null, dealPrice?: number | null) =>
  dealQty && dealPrice != null ? `${dealQty} for ${naira(dealPrice)}` : ''
/** Portions left, with a half shown as ½: 3.5 -> "3½". */
export function portions(n: number) {
  const whole = Math.floor(n + 1e-9)
  const half = n - whole >= 0.5 - 1e-9
  return whole === 0 && half ? '½' : `${whole}${half ? '½' : ''}`
}

/** One line in the till cart. A swallow can carry one soup, or two mixed half and half. */
export interface CartLine { id: string; qty: number; half: boolean; soups: string[] }
export const cartKey = (l: Pick<CartLine, 'id' | 'half' | 'soups'>) => `${l.id}|${l.half ? 'h' : 'f'}|${[...l.soups].sort().join(',')}`

interface PriceItem {
  id: string; price: number; deal_qty: number | null; deal_price: number | null
  half_price?: number | null; staff_price?: number | null
  companion_id?: string | null; companion_price?: number | null; companion_max?: number | null
}
/** The same prices the database works out: staff price, half price, companion price (Egg with Noodles), then offers. */
export function priceLine(l: CartLine, m: PriceItem, cart: CartLine[], staff: boolean) {
  const price = Number(m.price)
  if (staff && m.staff_price != null) {
    const unit = l.half ? Math.min(Number(m.half_price ?? Infinity), Math.round(Number(m.staff_price) * 50) / 100) : Number(m.staff_price)
    return { unit, total: l.qty * unit }
  }
  if (l.half) return { unit: Number(m.half_price ?? 0), total: l.qty * Number(m.half_price ?? 0) }
  if (m.companion_id && m.companion_price != null && m.companion_max) {
    const partners = cart.filter((o) => o.id === m.companion_id).reduce((s, o) => s + o.qty, 0)
    const cheap = Math.min(l.qty, m.companion_max * partners)
    return { unit: price, total: cheap * Number(m.companion_price) + lineTotal(l.qty - cheap, price, m.deal_qty, m.deal_price) }
  }
  return { unit: price, total: lineTotal(l.qty, price, m.deal_qty, m.deal_price) }
}

/** Whole days between an ISO time and now, in Kaduna. */
export function daysAgo(iso: string) {
  const a = new Date(today() + 'T12:00:00Z').getTime()
  const b = new Date(new Intl.DateTimeFormat('en-CA', { timeZone: TZ }).format(new Date(iso)) + 'T12:00:00Z').getTime()
  return Math.round((a - b) / 86_400_000)
}

export const dateTime = (iso: string) =>
  new Date(iso).toLocaleString('en-NG', { timeZone: TZ, day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' })
export const timeOnly = (iso: string) => new Date(iso).toLocaleTimeString('en-NG', { timeZone: TZ, hour: '2-digit', minute: '2-digit' })
export const dateOnly = (iso: string) =>
  new Date(iso.length === 10 ? iso + 'T12:00:00' : iso).toLocaleDateString('en-NG', { timeZone: TZ, day: '2-digit', month: 'short', year: 'numeric' })

/** Today's date in Kaduna as YYYY-MM-DD. */
export function today() {
  return new Intl.DateTimeFormat('en-CA', { timeZone: TZ }).format(new Date())
}
export function addDays(ymd: string, days: number) {
  const d = new Date(ymd + 'T12:00:00Z')
  d.setUTCDate(d.getUTCDate() + days)
  return d.toISOString().slice(0, 10)
}
export const monthStart = (ymd: string) => ymd.slice(0, 8) + '01'
export function monthLabel(ymd: string) {
  return new Date(ymd.slice(0, 7) + '-15T12:00:00Z').toLocaleDateString('en-NG', { month: 'long', year: 'numeric' })
}

/** A readable message from a Supabase or network error. Never shows raw SQL to staff. */
export function errorText(e: unknown): string {
  const m = (e as { message?: string })?.message ?? String(e)
  if (/failed to fetch|networkerror|load failed/i.test(m)) return 'No network. Check your connection and try again.'
  if (/row-level security|permission denied|not allowed/i.test(m)) return 'You do not have permission to do that.'
  if (/duplicate key/i.test(m)) return 'That name already exists.'
  if (/foreign key/i.test(m)) return 'This record is in use elsewhere and cannot be removed.'
  if (/violates check constraint/i.test(m)) return 'One of the values is out of range. Check the form and try again.'
  return m
}
