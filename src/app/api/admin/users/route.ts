import { NextResponse, type NextRequest } from 'next/server'
import { serverClient, serviceClient } from '@/lib/supabase/server'
import { newUserSchema, passwordSchema } from '@/lib/schemas'
import type { Role } from '@/lib/types'

/** Confirms the caller is an active admin, using their own session (not the service key). */
async function requireAdmin(request: NextRequest): Promise<{ role: Role; id: string } | NextResponse> {
  const origin = request.headers.get('origin')
  if (request.method !== 'GET' && (!origin || new URL(origin).host !== request.headers.get('host'))) {
    return NextResponse.json({ error: 'Bad origin' }, { status: 403 })
  }
  const supabase = await serverClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return NextResponse.json({ error: 'Signed out' }, { status: 401 })
  const { data } = await supabase.from('profiles').select('role, active').eq('id', user.id).maybeSingle()
  if (!data?.active || !['super_admin', 'admin'].includes(data.role)) {
    return NextResponse.json({ error: 'Not allowed' }, { status: 403 })
  }
  return { role: data.role as Role, id: user.id }
}

/** List accounts with their email addresses (emails live in Supabase Auth, not in the profiles table). */
export async function GET(request: NextRequest) {
  const me = await requireAdmin(request)
  if (me instanceof NextResponse) return me
  const admin = serviceClient()
  const [{ data: list, error }, { data: profiles }] = await Promise.all([
    admin.auth.admin.listUsers({ perPage: 200 }),
    admin.from('profiles').select('id, full_name, role, active'),
  ])
  if (error) return NextResponse.json({ error: error.message }, { status: 500 })
  const users = list.users.map((u) => {
    const p = profiles?.find((x) => x.id === u.id)
    return { id: u.id, email: u.email, last_sign_in_at: u.last_sign_in_at, full_name: p?.full_name ?? '', role: p?.role ?? 'cashier', active: p?.active ?? false }
  })
  return NextResponse.json({ users }, { headers: { 'Cache-Control': 'no-store' } })
}

export async function POST(request: NextRequest) {
  const me = await requireAdmin(request)
  if (me instanceof NextResponse) return me
  const body = await request.json().catch(() => null)
  const admin = serviceClient()

  if (body?.action === 'create') {
    const parsed = newUserSchema.safeParse(body)
    if (!parsed.success) return NextResponse.json({ error: parsed.error.issues[0].message }, { status: 400 })
    const { email, password, full_name, role } = parsed.data
    if (role === 'super_admin' && me.role !== 'super_admin') {
      return NextResponse.json({ error: 'Only the Super Admin can create a Super Admin' }, { status: 403 })
    }
    const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name } })
    if (error) return NextResponse.json({ error: error.message }, { status: 400 })
    const { error: e2 } = await admin.from('profiles').upsert({ id: data.user.id, full_name, role, active: true })
    if (e2) return NextResponse.json({ error: e2.message }, { status: 500 })
    return NextResponse.json({ ok: true })
  }

  if (body?.action === 'password') {
    const parsed = passwordSchema.safeParse(body)
    if (!parsed.success) return NextResponse.json({ error: parsed.error.issues[0].message }, { status: 400 })
    const { data: target } = await admin.from('profiles').select('role').eq('id', parsed.data.user_id).maybeSingle()
    if (!target) return NextResponse.json({ error: 'User not found' }, { status: 404 })
    if (target.role === 'super_admin' && me.role !== 'super_admin') {
      return NextResponse.json({ error: 'Only the Super Admin can reset that password' }, { status: 403 })
    }
    const { error } = await admin.auth.admin.updateUserById(parsed.data.user_id, { password: parsed.data.password })
    if (error) return NextResponse.json({ error: error.message }, { status: 400 })
    return NextResponse.json({ ok: true })
  }

  return NextResponse.json({ error: 'Unknown action' }, { status: 400 })
}
