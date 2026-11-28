'use client'

import Link from 'next/link'
import { usePathname, useRouter } from 'next/navigation'
import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import { supabase } from '@/lib/supabase/client'
import { canOpen, HOME, IDLE_MINUTES, idleApplies, NAV, ROLE_LABEL } from '@/lib/roles'
import type { Profile } from '@/lib/types'
import { Button, Spinner, ToastProvider } from './ui'

const ProfileCtx = createContext<Profile | null>(null)
export function useProfile() {
  const p = useContext(ProfileCtx)
  if (!p) throw new Error('useProfile used outside the app shell')
  return p
}

/** Ends the session on this device and on the server, then returns to the login screen. */
export async function signOut(reason?: string) {
  // Recorded in the Activity Log before the session ends
  try { await supabase().rpc('log_event', { p_action: reason === 'idle' ? 'idle_sign_out' : 'sign_out' }) } catch { /* offline */ }
  try {
    await supabase().auth.signOut()
  } catch { /* still clear the server cookies below */ }
  try {
    await fetch('/auth/signout', { method: 'POST' })
  } catch { /* offline: the local session is already gone */ }
  localStorage.removeItem('mw_last_active')
  localStorage.removeItem('mw_cart')
  window.location.href = '/login' + (reason ? `?reason=${reason}` : '')
}

const ICONS: Record<string, string> = {
  cart: 'M3 4h2l2.5 11h10L20 7H7M9 20a1 1 0 1 0 0-2 1 1 0 0 0 0 2Zm8 0a1 1 0 1 0 0-2 1 1 0 0 0 0 2Z',
  list: 'M8 6h12M8 12h12M8 18h12M4 6h.01M4 12h.01M4 18h.01',
  lock: 'M7 11V8a5 5 0 0 1 10 0v3M6 11h12v9H6z',
  box: 'M4 8l8-4 8 4v8l-8 4-8-4V8Zm0 0l8 4 8-4M12 12v8',
  in: 'M12 4v11m0 0l-4-4m4 4l4-4M5 20h14',
  out: 'M12 15V4m0 0L8 8m4-4l4 4M5 20h14',
  check: 'M5 12l5 5L20 7',
  edit: 'M4 20h4L19 9l-4-4L4 16v4Zm10-14l4 4',
  money: 'M3 7h18v10H3zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z',
  more: 'M5 12h.01M12 12h.01M19 12h.01',
  home: 'M4 11l8-7 8 7v9h-5v-6H9v6H4v-9Z',
  chart: 'M5 20V10m7 10V4m7 16v-7',
  book: 'M5 4h11a3 3 0 0 1 3 3v13H8a3 3 0 0 1-3-3V4Zm0 13a3 3 0 0 1 3-3h11M9 8h6',
  pot: 'M4 10h16v5a5 5 0 0 1-5 5H9a5 5 0 0 1-5-5v-5Zm-2 0h20M9 6c0-1 1-1 1-2m4 2c0-1 1-1 1-2',
}
function Icon({ name }: { name: string }) {
  return (
    <svg viewBox="0 0 24 24" className="h-6 w-6" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={ICONS[name] ?? ICONS.more} />
    </svg>
  )
}

export default function AppShell({ children }: { children: ReactNode }) {
  const [profile, setProfile] = useState<Profile | null>(null)
  const [state, setState] = useState<'loading' | 'ready' | 'inactive' | 'error'>('loading')
  const pathname = usePathname()
  const router = useRouter()

  useEffect(() => {
    let cancelled = false
    ;(async () => {
      try {
        const { data: { user } } = await supabase().auth.getUser()
        if (!user) return void (window.location.href = '/login')
        const { data, error } = await supabase().from('profiles').select('id, full_name, role, active').eq('id', user.id).maybeSingle()
        if (cancelled) return
        if (error) return setState('error')
        if (!data || !data.active) return setState('inactive')
        setProfile(data as Profile)
        setState('ready')
      } catch {
        if (!cancelled) setState('error')
      }
    })()
    return () => { cancelled = true }
  }, [])

  // Keep each role inside its own screens. The database enforces the same limits.
  useEffect(() => {
    if (!profile) return
    if (pathname === '/' || !canOpen(profile.role, pathname)) router.replace(HOME[profile.role])
  }, [profile, pathname, router])

  // Automatic logout after 15 minutes without activity (every role except the cashier).
  const lastPing = useRef(0)
  const touch = useCallback(() => {
    const now = Date.now()
    localStorage.setItem('mw_last_active', String(now))
    if (now - lastPing.current > 60_000) {
      lastPing.current = now
      fetch('/api/ping', { cache: 'no-store' }).catch(() => {})
    }
  }, [])
  useEffect(() => {
    if (!profile || !idleApplies(profile.role)) return
    const limit = IDLE_MINUTES * 60_000
    const check = () => {
      const last = Number(localStorage.getItem('mw_last_active') ?? 0)
      if (last && Date.now() - last > limit) signOut('idle')
    }
    check()
    touch()
    const events = ['pointerdown', 'keydown', 'scroll', 'touchstart'] as const
    events.forEach((e) => window.addEventListener(e, touch, { passive: true }))
    const onVisible = () => document.visibilityState === 'visible' && check()
    document.addEventListener('visibilitychange', onVisible)
    const timer = setInterval(check, 15_000)
    return () => {
      events.forEach((e) => window.removeEventListener(e, touch))
      document.removeEventListener('visibilitychange', onVisible)
      clearInterval(timer)
    }
  }, [profile, touch])

  if (state === 'loading') return <div className="flex min-h-dvh items-center justify-center text-brand"><Spinner /></div>
  if (state !== 'ready' || !profile) {
    return (
      <div className="mx-auto flex min-h-dvh max-w-sm flex-col items-center justify-center gap-4 p-6 text-center">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src="/logo.png" alt="Muster Wraps" className="h-24 w-24 rounded-full" />
        <p className="font-semibold">{state === 'inactive' ? 'Your account is not active yet.' : 'Could not load your account.'}</p>
        <p className="text-sm text-neutral-600">{state === 'inactive' ? 'Ask the admin to switch it on, then sign in again.' : 'Check your network and try again.'}</p>
        <Button variant="dark" onClick={() => (state === 'inactive' ? signOut() : window.location.reload())}>{state === 'inactive' ? 'Sign out' : 'Try again'}</Button>
      </div>
    )
  }

  const nav = NAV[profile.role]
  const home = HOME[profile.role]
  const isActive = (href: string) => pathname === href || (href !== '/entry' && href !== '/kitchen' && pathname.startsWith(href + '/')) || (href === '/stock/levels' && pathname.startsWith('/stock/') && !nav.some((n) => n.href === pathname))
  const allowed = pathname !== '/' && canOpen(profile.role, pathname)

  return (
    <ProfileCtx.Provider value={profile}>
      <ToastProvider>
        <header className="no-print sticky top-0 z-40 flex h-14 items-center gap-3 bg-ink px-3 text-white md:px-5">
          <BackButton home={home} />
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/logo.png" alt="" className="h-10 w-10 rounded-full ring-1 ring-ring" />
          <div className="min-w-0 flex-1">
            <p className="truncate text-base font-bold leading-tight text-brand">Muster Wraps</p>
            <p className="truncate text-xs text-neutral-300">{profile.full_name || 'Signed in'} · {ROLE_LABEL[profile.role]}</p>
          </div>
          <button type="button" onClick={() => signOut()} className="min-h-11 rounded-lg px-3 text-sm font-semibold text-white hover:bg-white/10">Sign out</button>
        </header>

        <div className="md:flex">
          <nav className="no-print pb-safe fixed inset-x-0 bottom-0 z-40 flex border-t border-neutral-200 bg-white md:sticky md:top-14 md:h-[calc(100dvh-3.5rem)] md:w-52 md:flex-col md:gap-1 md:border-r md:border-t-0 md:p-3" aria-label="Main">
            {nav.map((n) => (
              <Link key={n.href} href={n.href} aria-current={isActive(n.href) ? 'page' : undefined}
                className={`flex min-h-16 flex-1 flex-col items-center justify-center gap-0.5 text-xs font-semibold md:min-h-12 md:flex-none md:flex-row md:justify-start md:gap-3 md:rounded-xl md:px-3 md:text-sm ${isActive(n.href) ? 'text-brand-dark md:bg-orange-50' : 'text-neutral-600 hover:text-ink'}`}>
                <Icon name={n.icon} />
                <span>{n.label}</span>
              </Link>
            ))}
          </nav>
          <main className="mx-auto w-full max-w-5xl flex-1 px-3 pb-28 pt-4 md:px-6 md:pb-10">{allowed ? children : null}</main>
        </div>
      </ToastProvider>
    </ProfileCtx.Provider>
  )
}

/**
 * Back to the previous screen in the app. With nothing earlier in this tab it goes to the role's home screen,
 * so it never leaves the app or lands on the sign-in page.
 */
function BackButton({ home }: { home: string }) {
  const pathname = usePathname()
  const router = useRouter()
  const [depth, setDepth] = useState(0)
  useEffect(() => {
    if (pathname === '/') return   // the start page only forwards to the home screen
    let n = 0
    try { n = Number(sessionStorage.getItem('mw_depth') ?? '0') + 1; sessionStorage.setItem('mw_depth', String(n)) } catch { /* private mode */ }
    setDepth(n)
  }, [pathname])
  if (pathname === home && depth <= 1) return null
  function back() {
    try { sessionStorage.setItem('mw_depth', String(Math.max(depth - 2, 0))) } catch { /* ignore */ }
    if (depth > 1 && window.history.length > 1) router.back()
    else router.push(home)
  }
  return (
    <button type="button" onClick={back} aria-label="Back to the previous page"
      className="flex min-h-11 items-center gap-1 rounded-lg pl-1 pr-2 text-sm font-semibold text-white hover:bg-white/10">
      <svg viewBox="0 0 24 24" className="h-6 w-6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M15 18l-6-6 6-6" /></svg>
      <span className="hidden sm:inline">Back</span>
    </button>
  )
}
