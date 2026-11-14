import { NextResponse, type NextRequest } from 'next/server'
import { serverClient } from '@/lib/supabase/server'

export async function POST(request: NextRequest) {
  const origin = request.headers.get('origin')
  if (origin && new URL(origin).host !== request.headers.get('host')) {
    return NextResponse.json({ error: 'Bad origin' }, { status: 403 })
  }
  const supabase = await serverClient()
  await supabase.auth.signOut()
  const res = NextResponse.json({ ok: true })
  res.cookies.delete('mw_seen')
  res.cookies.delete('mw_role')
  return res
}
