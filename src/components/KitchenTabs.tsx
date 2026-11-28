'use client'

import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { canOpen } from '@/lib/roles'
import { useProfile } from './AppShell'

const TABS = [
  { href: '/kitchen', label: 'Post to Till' },
  { href: '/kitchen/issues', label: 'From Store' },
  { href: '/kitchen/count', label: 'Correct Counts' },
  { href: '/kitchen/report', label: 'Report' },
]

/** Tabs across the kitchen screens, so the admin and data entry can move between them too. */
export default function KitchenTabs() {
  const path = usePathname()
  const { role } = useProfile()
  return (
    <div className="no-print -mx-3 mb-4 flex gap-1 overflow-x-auto px-3 md:mx-0 md:px-0">
      {TABS.filter((t) => canOpen(role, t.href)).map((t) => (
        <Link key={t.href} href={t.href}
          className={`min-h-11 whitespace-nowrap rounded-full px-4 py-2.5 text-sm font-semibold ${path === t.href ? 'bg-ink text-white' : 'border border-neutral-300 bg-white'}`}>
          {t.label}
        </Link>
      ))}
    </div>
  )
}
