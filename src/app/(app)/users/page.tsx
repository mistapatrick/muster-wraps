'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { dateTime, errorText } from '@/lib/format'
import { firstError, newUserSchema } from '@/lib/schemas'
import { ROLE_LABEL } from '@/lib/roles'
import type { Role } from '@/lib/types'
import { Badge, Button, Card, Field, Input, Loaded, Modal, PageTitle, q, Select, Toggle, useLoad, useToast } from '@/components/ui'
import { useProfile } from '@/components/AppShell'

interface User { id: string; email: string; full_name: string; role: Role; active: boolean; last_sign_in_at: string | null }

async function api(method: 'GET' | 'POST', body?: unknown) {
  const res = await fetch('/api/admin/users', { method, headers: body ? { 'Content-Type': 'application/json' } : undefined, body: body ? JSON.stringify(body) : undefined, cache: 'no-store' })
  const json = await res.json().catch(() => ({}))
  if (!res.ok) throw new Error(json.error ?? 'Request failed')
  return json
}

export default function UsersPage() {
  const toast = useToast()
  const me = useProfile()
  const { data, loading, error, reload } = useLoad(async () => (await api('GET')).users as User[])
  const [edit, setEdit] = useState<User | null>(null)
  const [password, setPassword] = useState('')
  const [create, setCreate] = useState<{ email: string; password: string; full_name: string; role: Role } | null>(null)
  const [busy, setBusy] = useState(false)
  const roles = (Object.keys(ROLE_LABEL) as Role[]).filter((r) => r !== 'super_admin' || me.role === 'super_admin')
  const locked = (u: User) => u.role === 'super_admin' && me.role !== 'super_admin'

  async function saveEdit() {
    if (!edit) return
    setBusy(true)
    try {
      await q(supabase().rpc('admin_set_profile', { p_user: edit.id, p_full_name: edit.full_name, p_role: edit.role, p_active: edit.active }))
      if (password) await api('POST', { action: 'password', user_id: edit.id, password })
      toast(password ? 'Saved and password reset' : 'Saved'); setEdit(null); setPassword(''); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function saveNew() {
    const { data: v, error: invalid } = firstError(newUserSchema, create)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try { await api('POST', { action: 'create', ...v }); toast('Account created'); setCreate(null); reload() }
    catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  return (
    <>
      <PageTitle title="User Accounts" hint="One login per person. Switch an account off when someone leaves." action={<Button onClick={() => setCreate({ email: '', password: '', full_name: '', role: 'cashier' })}>+ Add</Button>} />
      <Loaded loading={loading} error={error} reload={reload}>
        <div className="grid gap-2 md:grid-cols-2">
          {data?.map((u) => (
            <Card key={u.id} onClick={locked(u) ? undefined : () => { setEdit(u); setPassword('') }} className={u.active ? '' : 'opacity-60'}>
              <div className="flex items-start justify-between gap-2">
                <div className="min-w-0"><p className="truncate font-semibold">{u.full_name || u.email}</p><p className="truncate text-sm text-neutral-600">{u.email}</p></div>
                <Badge tone={u.active ? 'brand' : 'neutral'}>{ROLE_LABEL[u.role]}</Badge>
              </div>
              <p className="mt-1 text-xs text-neutral-500">{u.active ? '' : 'Switched off · '}{u.last_sign_in_at ? `Last sign in ${dateTime(u.last_sign_in_at)}` : 'Never signed in'}</p>
            </Card>
          ))}
        </div>
      </Loaded>

      <Modal open={!!edit} onClose={() => setEdit(null)} title="Edit account" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveEdit}>Save</Button>}>
        {edit ? (<>
          <p className="text-sm text-neutral-600">{edit.email}</p>
          <Field label="Full name"><Input value={edit.full_name} onChange={(e) => setEdit({ ...edit, full_name: e.target.value })} maxLength={80} /></Field>
          {edit.id !== me.id ? (<>
            <Field label="Role" hint="Change it to move someone up or down. It takes effect on their phone within a minute; no need to sign them out."><Select value={edit.role} onChange={(e) => setEdit({ ...edit, role: e.target.value as Role })}>{roles.map((r) => <option key={r} value={r}>{ROLE_LABEL[r]}</option>)}</Select></Field>
            <Toggle label="Account is switched on" checked={edit.active} onChange={(v) => setEdit({ ...edit, active: v })} />
          </>) : <p className="text-sm text-neutral-600">You cannot change your own role or switch yourself off.</p>}
          <Field label="New password (leave empty to keep the current one)" hint="At least 10 characters."><Input type="text" autoComplete="off" value={password} onChange={(e) => setPassword(e.target.value)} maxLength={72} /></Field>
        </>) : null}
      </Modal>

      <Modal open={!!create} onClose={() => setCreate(null)} title="New account" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveNew}>Create account</Button>}>
        {create ? (<>
          <Field label="Full name"><Input value={create.full_name} onChange={(e) => setCreate({ ...create, full_name: e.target.value })} maxLength={80} /></Field>
          <Field label="Email (used to sign in)"><Input type="email" inputMode="email" autoComplete="off" value={create.email} onChange={(e) => setCreate({ ...create, email: e.target.value })} maxLength={120} /></Field>
          <Field label="Password" hint="At least 10 characters. Give it to the person privately."><Input type="text" autoComplete="off" value={create.password} onChange={(e) => setCreate({ ...create, password: e.target.value })} maxLength={72} /></Field>
          <Field label="Role"><Select value={create.role} onChange={(e) => setCreate({ ...create, role: e.target.value as Role })}>{roles.map((r) => <option key={r} value={r}>{ROLE_LABEL[r]}</option>)}</Select></Field>
        </>) : null}
      </Modal>
    </>
  )
}
