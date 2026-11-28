'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { errorText } from '@/lib/format'
import { Button, q, useToast } from './ui'

type Kind = 'menu' | 'recipe' | 'material'
const WHAT: Record<Kind, string> = { menu: 'menu item', recipe: 'recipe', material: 'raw material' }

/**
 * Deletes a menu item, recipe or raw material. If it has history (sales, stock or kitchen records),
 * the database hides it instead so past receipts and reports stay correct, and says so.
 */
export default function DeleteButton({ kind, id, name, onDone, size = 'lg' }: { kind: Kind; id: string; name: string; onDone: () => void; size?: 'sm' | 'lg' }) {
  const toast = useToast()
  const [busy, setBusy] = useState(false)
  async function go() {
    if (!window.confirm(`Delete the ${WHAT[kind]} "${name}"?\n\nIf it has been used before, it is hidden instead so past records stay correct.`)) return
    setBusy(true)
    try {
      const r = await q<{ result: string; message?: string }>(supabase().rpc('delete_item', { p_kind: kind, p_id: id }))
      toast(r.message ?? `${name} deleted`)
      onDone()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  return <Button variant="danger" size={size} busy={busy} onClick={go}>Delete</Button>
}
