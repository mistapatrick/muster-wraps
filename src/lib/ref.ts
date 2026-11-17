'use client'

import { useRef } from 'react'

/**
 * Request references for safe retries.
 *
 * Every save that moves money or stock sends a unique reference. If the reply is lost and the user taps
 * again with exactly the same details, the same reference is sent and the database returns the first
 * result instead of recording it twice. If anything in the form changes, a new reference is made, so a
 * genuinely different save is never mistaken for a repeat. After a successful save the reference is cleared.
 */
export function newRef(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') return crypto.randomUUID()
  // Older browsers: build a version 4 UUID from secure random bytes.
  const b = crypto.getRandomValues(new Uint8Array(16))
  b[6] = (b[6] & 0x0f) | 0x40
  b[8] = (b[8] & 0x3f) | 0x80
  const h = Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('')
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
}

type Slot = { key: string; ref: string } | null

/**
 * refFor(details) returns the reference to send with a save of those details.
 * Pass storageKey to keep it on the phone across a page reload (the Sell screen does this).
 */
export function useRequestRef(storageKey?: string) {
  const mem = useRef<Slot>(null)
  const load = (): Slot => {
    if (!storageKey) return mem.current
    try {
      const v = JSON.parse(localStorage.getItem(storageKey) ?? 'null')
      return v && typeof v.key === 'string' && typeof v.ref === 'string' ? v : null
    } catch {
      return null
    }
  }
  const save = (v: Slot) => {
    if (!storageKey) { mem.current = v; return }
    try {
      if (v) localStorage.setItem(storageKey, JSON.stringify(v))
      else localStorage.removeItem(storageKey)
    } catch {
      mem.current = v
    }
  }
  return {
    refFor(details: unknown): string {
      const key = JSON.stringify(details)
      const cur = load()
      if (cur && cur.key === key) return cur.ref
      const next = { key, ref: newRef() }
      save(next)
      return next.ref
    },
    reset() {
      save(null)
    },
  }
}
