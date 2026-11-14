'use client'

import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { errorText } from '@/lib/format'

/* ---------- Loading data ---------- */

/** Unwraps a Supabase result, throwing on error so callers can use try/catch. */
export async function q<T>(p: PromiseLike<{ data: unknown; error: unknown }>): Promise<T> {
  const { data, error } = await p
  if (error) throw error
  return data as T
}

export function useLoad<T>(fn: () => Promise<T>, deps: unknown[] = []) {
  const [data, setData] = useState<T | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const ref = useRef(fn)
  ref.current = fn
  const reload = useCallback(async () => {
    setLoading(true)
    try {
      setData(await ref.current())
      setError(null)
    } catch (e) {
      setError(errorText(e))
    } finally {
      setLoading(false)
    }
  }, [])
  useEffect(() => {
    reload()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps)
  return { data, error, loading, reload }
}

/* ---------- Toasts ---------- */

type Toast = { id: number; text: string; kind: 'ok' | 'error' }
const ToastCtx = createContext<(text: string, kind?: 'ok' | 'error') => void>(() => {})
export const useToast = () => useContext(ToastCtx)

export function ToastProvider({ children }: { children: ReactNode }) {
  const [list, setList] = useState<Toast[]>([])
  const push = useCallback((text: string, kind: 'ok' | 'error' = 'ok') => {
    const id = Date.now() + Math.random()
    setList((l) => [...l, { id, text, kind }])
    setTimeout(() => setList((l) => l.filter((t) => t.id !== id)), kind === 'error' ? 6000 : 3000)
  }, [])
  return (
    <ToastCtx.Provider value={push}>
      {children}
      <div className="no-print pointer-events-none fixed inset-x-0 top-16 z-[60] flex flex-col items-center gap-2 px-4" aria-live="polite">
        {list.map((t) => (
          <div key={t.id} role="status"
            className={`pointer-events-auto max-w-md rounded-xl px-4 py-3 text-sm font-medium text-white shadow-lg ${t.kind === 'error' ? 'bg-wrap' : 'bg-ring'}`}>
            {t.kind === 'error' ? '✕ ' : '✓ '}{t.text}
          </div>
        ))}
      </div>
    </ToastCtx.Provider>
  )
}

/* ---------- Building blocks ---------- */

const cx = (...a: (string | false | null | undefined)[]) => a.filter(Boolean).join(' ')

type BtnProps = React.ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: 'primary' | 'secondary' | 'danger' | 'ghost' | 'dark'
  size?: 'md' | 'lg' | 'sm'
  busy?: boolean
}
export function Button({ variant = 'primary', size = 'md', busy, className, children, disabled, ...rest }: BtnProps) {
  const v = {
    primary: 'bg-brand text-ink hover:bg-brand-dark',
    dark: 'bg-ink text-white hover:bg-neutral-800',
    secondary: 'bg-white text-ink border border-neutral-300 hover:bg-neutral-50',
    danger: 'bg-wrap text-white hover:opacity-90',
    ghost: 'text-ink hover:bg-neutral-100',
  }[variant]
  const s = { sm: 'min-h-10 px-3 text-sm', md: 'min-h-12 px-4 text-base', lg: 'min-h-14 px-5 text-lg' }[size]
  return (
    <button type="button" {...rest} disabled={disabled || busy}
      className={cx('inline-flex items-center justify-center gap-2 rounded-xl font-semibold transition disabled:opacity-50', v, s, className)}>
      {busy ? <Spinner small /> : null}
      {children}
    </button>
  )
}

export function Spinner({ small }: { small?: boolean }) {
  return <span className={cx('inline-block animate-spin rounded-full border-2 border-current border-t-transparent', small ? 'h-4 w-4' : 'h-7 w-7')} aria-label="Loading" />
}

export function Card({ children, className, onClick }: { children: ReactNode; className?: string; onClick?: () => void }) {
  const base = cx('rounded-2xl border border-neutral-200 bg-white p-4 shadow-sm', className)
  return onClick ? (
    <button type="button" onClick={onClick} className={cx(base, 'block w-full text-left transition hover:border-brand')}>{children}</button>
  ) : (
    <div className={base}>{children}</div>
  )
}

export function PageTitle({ title, hint, action }: { title: string; hint?: string; action?: ReactNode }) {
  return (
    <div className="mb-4 flex items-start justify-between gap-3">
      <div>
        <h1 className="text-xl font-bold md:text-2xl">{title}</h1>
        {hint ? <p className="mt-0.5 text-sm text-neutral-600">{hint}</p> : null}
      </div>
      {action}
    </div>
  )
}

export function Field({ label, hint, children }: { label: string; hint?: string; children: ReactNode }) {
  return (
    <label className="block">
      <span className="mb-1 block text-sm font-semibold">{label}</span>
      {children}
      {hint ? <span className="mt-1 block text-xs text-neutral-500">{hint}</span> : null}
    </label>
  )
}

const inputCls = 'block w-full min-h-12 rounded-xl border border-neutral-300 bg-white px-3 text-base placeholder:text-neutral-400 focus:border-brand'
export function Input(props: React.InputHTMLAttributes<HTMLInputElement>) {
  return <input {...props} className={cx(inputCls, props.className)} />
}
/** Number entry that opens the numeric keypad on phones. */
export function NumberInput(props: React.InputHTMLAttributes<HTMLInputElement>) {
  return <input inputMode="decimal" autoComplete="off" {...props} className={cx(inputCls, 'tabular', props.className)} />
}
export function Select(props: React.SelectHTMLAttributes<HTMLSelectElement>) {
  return <select {...props} className={cx(inputCls, props.className)} />
}
export function Toggle({ label, checked, onChange }: { label: string; checked: boolean; onChange: (v: boolean) => void }) {
  return (
    <label className="flex min-h-12 items-center gap-3">
      <input type="checkbox" className="h-6 w-6 accent-[var(--color-brand)]" checked={checked} onChange={(e) => onChange(e.target.checked)} />
      <span className="text-sm font-medium">{label}</span>
    </label>
  )
}

export function Segmented<T extends string>({ value, onChange, options }: { value: T; onChange: (v: T) => void; options: { value: T; label: string }[] }) {
  return (
    <div className="flex gap-1 overflow-x-auto rounded-xl bg-neutral-200 p-1" role="tablist">
      {options.map((o) => (
        <button key={o.value} type="button" role="tab" aria-selected={value === o.value} onClick={() => onChange(o.value)}
          className={cx('min-h-10 flex-1 whitespace-nowrap rounded-lg px-3 text-sm font-semibold', value === o.value ? 'bg-ink text-white' : 'text-neutral-700')}>
          {o.label}
        </button>
      ))}
    </div>
  )
}

export function Badge({ children, tone = 'neutral' }: { children: ReactNode; tone?: 'neutral' | 'good' | 'warn' | 'bad' | 'brand' }) {
  const t = { neutral: 'bg-neutral-200 text-neutral-800', good: 'bg-green-100 text-green-900', warn: 'bg-amber-100 text-amber-900', bad: 'bg-red-100 text-red-900', brand: 'bg-orange-100 text-orange-900' }[tone]
  return <span className={cx('inline-block rounded-full px-2 py-0.5 text-xs font-semibold', t)}>{children}</span>
}

export function Empty({ children }: { children: ReactNode }) {
  return <div className="rounded-2xl border border-dashed border-neutral-300 p-8 text-center text-sm text-neutral-600">{children}</div>
}

/** Standard wrapper for a loaded section: spinner, error with retry, or the content. */
export function Loaded({ loading, error, reload, children }: { loading: boolean; error: string | null; reload: () => void; children: ReactNode }) {
  if (error) {
    return (
      <div className="rounded-2xl border border-red-200 bg-red-50 p-4 text-sm text-red-900">
        <p className="font-semibold">Could not load this screen</p>
        <p className="mt-1">{error}</p>
        <Button variant="secondary" size="sm" className="mt-3" onClick={reload}>Try again</Button>
      </div>
    )
  }
  if (loading) return <div className="flex justify-center p-10 text-brand"><Spinner /></div>
  return <>{children}</>
}

/** Bottom sheet on phones, centred dialog on larger screens. */
export function Modal({ open, onClose, title, children, footer }: { open: boolean; onClose: () => void; title: string; children: ReactNode; footer?: ReactNode }) {
  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && onClose()
    document.addEventListener('keydown', onKey)
    document.body.style.overflow = 'hidden'
    return () => {
      document.removeEventListener('keydown', onKey)
      document.body.style.overflow = ''
    }
  }, [open, onClose])
  if (!open) return null
  return (
    <div className="no-print fixed inset-0 z-50 flex items-end justify-center bg-black/50 md:items-center md:p-6" onClick={onClose}>
      <div role="dialog" aria-modal="true" aria-label={title} onClick={(e) => e.stopPropagation()}
        className="flex max-h-[92dvh] w-full flex-col rounded-t-3xl bg-white md:max-w-lg md:rounded-3xl">
        <div className="flex items-center justify-between border-b border-neutral-200 px-4 py-3">
          <h2 className="text-lg font-bold">{title}</h2>
          <button type="button" onClick={onClose} aria-label="Close" className="flex h-11 w-11 items-center justify-center rounded-full text-2xl hover:bg-neutral-100">×</button>
        </div>
        <div className="flex-1 space-y-4 overflow-y-auto p-4">{children}</div>
        {footer ? <div className="pb-safe flex gap-2 border-t border-neutral-200 p-4">{footer}</div> : null}
      </div>
    </div>
  )
}

/** Renders its children as the only thing on the printed page. `page` sets the paper size. */
export function PrintArea({ children, page }: { children: ReactNode; page: 'receipt' | 'a4' }) {
  const [mounted, setMounted] = useState(false)
  useEffect(() => setMounted(true), [])
  if (!mounted) return null
  return createPortal(
    <div className="print-area">
      <style>{page === 'receipt' ? '@page { size: 80mm auto; margin: 0 }' : '@page { size: A4; margin: 14mm }'}</style>
      {children}
    </div>,
    document.body,
  )
}

/** Simple statement row: label on the left, amount on the right. */
export function Row({ label, value, bold, indent, tone }: { label: string; value: string; bold?: boolean; indent?: boolean; tone?: 'good' | 'bad' }) {
  return (
    <div className={cx('flex items-baseline justify-between gap-4 border-b border-neutral-100 py-2', bold && 'font-bold', indent && 'pl-4 text-sm')}>
      <span>{label}</span>
      <span className={cx('tabular whitespace-nowrap', tone === 'good' && 'text-ring', tone === 'bad' && 'text-wrap')}>{value}</span>
    </div>
  )
}

export function SearchBox({ value, onChange, placeholder = 'Search' }: { value: string; onChange: (v: string) => void; placeholder?: string }) {
  return <Input type="search" value={value} onChange={(e) => onChange(e.target.value)} placeholder={placeholder} aria-label={placeholder} maxLength={60} />
}
