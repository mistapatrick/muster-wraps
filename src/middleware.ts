import { createServerClient } from '@supabase/ssr'
import { NextResponse, type NextRequest } from 'next/server'

const IDLE_MS = 15 * 60 * 1000
const SEEN = 'mw_seen'
const ROLE = 'mw_role'
const cookieOpts = { httpOnly: true, sameSite: 'lax' as const, secure: process.env.NODE_ENV === 'production', path: '/' }

function csp(nonce: string) {
  const dev = process.env.NODE_ENV !== 'production'
  let api = ''
  try {
    const u = new URL(process.env.NEXT_PUBLIC_SUPABASE_URL ?? '')
    api = `${u.origin} ${u.origin.replace(/^http/, 'ws')}`
  } catch {
    /* not configured yet */
  }
  return [
    `default-src 'self'`,
    `script-src 'self' 'nonce-${nonce}' 'strict-dynamic'${dev ? " 'unsafe-eval'" : ''}`,
    `style-src 'self' 'unsafe-inline'`,
    `img-src 'self' blob: data:`,
    `font-src 'self'`,
    `connect-src 'self' ${api}`,
    `object-src 'none'`,
    `base-uri 'self'`,
    `form-action 'self'`,
    `frame-ancestors 'none'`,
    `manifest-src 'self'`,
  ].join('; ')
}

export async function middleware(request: NextRequest) {
  const nonce = btoa(crypto.randomUUID())
  const policy = csp(nonce)
  const requestHeaders = new Headers(request.headers)
  requestHeaders.set('x-nonce', nonce)
  requestHeaders.set('Content-Security-Policy', policy)

  let response = NextResponse.next({ request: { headers: requestHeaders } })
  const finish = (res: NextResponse) => {
    res.headers.set('Content-Security-Policy', policy)
    return res
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !key) return finish(response) // the login page explains what is missing

  const supabase = createServerClient(url, key, {
    cookies: {
      getAll: () => request.cookies.getAll(),
      setAll: (list) => {
        list.forEach(({ name, value }) => request.cookies.set(name, value))
        response = NextResponse.next({ request: { headers: requestHeaders } })
        list.forEach(({ name, value, options }) => response.cookies.set(name, value, options))
      },
    },
  })

  // Validates the session with Supabase and refreshes it when needed.
  const { data: { user } } = await supabase.auth.getUser()

  const path = request.nextUrl.pathname
  const isApi = path.startsWith('/api/')
  const isPublic = path === '/login' || path.startsWith('/auth/')

  const redirect = (to: string, clearSession = false) => {
    const target = request.nextUrl.clone()
    const [p, q] = to.split('?')
    target.pathname = p
    target.search = q ? '?' + q : ''
    const res = isApi ? NextResponse.json({ error: 'Signed out' }, { status: 401 }) : NextResponse.redirect(target)
    response.cookies.getAll().forEach((c) => res.cookies.set(c))
    if (clearSession) {
      res.cookies.delete(SEEN)
      res.cookies.delete(ROLE)
    }
    return finish(res)
  }

  if (!user) {
    if (isPublic) {
      response.cookies.delete(SEEN)
      response.cookies.delete(ROLE)
      return finish(response)
    }
    return redirect('/login', true)
  }

  // Role is cached in an HttpOnly cookie for a minute, so a role the owner changes (or an account switched off)
  // takes effect within a minute without the person signing out.
  const [cached, at] = (request.cookies.get(ROLE)?.value ?? '').split('|')
  let role = cached
  if (!role || !(Date.now() - Number(at) < 60_000)) {
    const { data } = await supabase.from('profiles').select('role, active').eq('id', user.id).maybeSingle()
    role = data?.active ? (data.role as string) : 'none'
    response.cookies.set(ROLE, `${role}|${Date.now()}`, cookieOpts)
  }

  // Server-side idle timeout for every role except the cashier.
  if (role !== 'cashier') {
    const last = Number(request.cookies.get(SEEN)?.value ?? 0)
    if (last && Date.now() - last > IDLE_MS) {
      await supabase.auth.signOut()
      return redirect('/login?reason=idle', true)
    }
  }
  response.cookies.set(SEEN, String(Date.now()), cookieOpts)

  if (path === '/login') return redirect('/')
  return finish(response)
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico|icon.png|apple-icon.png|icon-192.png|icon-512.png|logo.png|manifest.webmanifest).*)'],
}
