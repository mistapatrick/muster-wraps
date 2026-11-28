'use client'

import { useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { loginSchema, firstError } from '@/lib/schemas'
import { Button, Field, Input } from '@/components/ui'
import PoweredBy from '@/components/PoweredBy'

export default function LoginPage() {
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const configured = Boolean(process.env.NEXT_PUBLIC_SUPABASE_URL && process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY)

  useEffect(() => {
    if (new URLSearchParams(window.location.search).get('reason') === 'idle') {
      setNotice('You were signed out after 15 minutes without activity.')
    }
  }, [])

  async function submit(e: React.FormEvent) {
    e.preventDefault()
    setError(null)
    const { data, error: invalid } = firstError(loginSchema, { email, password })
    if (!data) return setError(invalid ?? 'Check your details')
    setBusy(true)
    try {
      const { error: authError } = await supabase().auth.signInWithPassword(data)
      if (authError) {
        // One message for every failure, so the form never reveals which emails exist.
        setError(/rate|too many/i.test(authError.message) ? 'Too many attempts. Wait a few minutes and try again.' : 'Wrong email or password.')
        return
      }
      localStorage.setItem('mw_last_active', String(Date.now()))
      // Recorded in the Activity Log; a failure here never blocks signing in
      try { await supabase().rpc('log_event', { p_action: 'sign_in' }) } catch { /* ignore */ }
      try { sessionStorage.setItem('mw_depth', '0') } catch { /* ignore */ }
      window.location.href = '/'
    } catch {
      setError('No network. Check your connection and try again.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className="flex min-h-dvh items-center justify-center bg-ink p-4">
      <div className="w-full max-w-sm">
        <div className="mb-6 flex flex-col items-center text-center">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/logo.png" alt="Muster Wraps" width={128} height={128} className="h-32 w-32 rounded-full ring-2 ring-ring" />
          <h1 className="mt-4 text-2xl font-bold text-brand">Muster Wraps</h1>
          <p className="text-sm text-neutral-300">Sign in to continue</p>
        </div>
        <form onSubmit={submit} className="space-y-4 rounded-3xl bg-white p-5" noValidate>
          {!configured ? (
            <p className="rounded-xl bg-amber-100 p-3 text-sm text-amber-900">
              The app is not connected to Supabase yet. Add the three Supabase keys in Vercel (Settings &gt; Environment Variables), then redeploy.
            </p>
          ) : null}
          {notice ? <p className="rounded-xl bg-orange-50 p-3 text-sm text-orange-900">{notice}</p> : null}
          <Field label="Email">
            <Input type="email" autoComplete="username" inputMode="email" value={email} onChange={(e) => setEmail(e.target.value)} maxLength={120} required />
          </Field>
          <Field label="Password">
            <Input type="password" autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} maxLength={72} required />
          </Field>
          {error ? <p role="alert" className="rounded-xl bg-red-50 p-3 text-sm font-medium text-red-900">{error}</p> : null}
          <Button type="submit" size="lg" className="w-full" busy={busy} disabled={!configured}>Sign in</Button>
        </form>
        <p className="mt-4 text-center text-xs text-neutral-400">Forgot your password? Ask the admin to reset it.</p>
        <div className="mt-6"><PoweredBy dark /></div>
      </div>
    </main>
  )
}
