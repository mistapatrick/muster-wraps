'use client'

import Link from 'next/link'
import { canOpen, MORE_LINKS } from '@/lib/roles'
import { PageTitle } from '@/components/ui'
import { useProfile } from '@/components/AppShell'
import PoweredBy from '@/components/PoweredBy'

export default function MorePage() {
  const profile = useProfile()
  return (
    <>
      <PageTitle title="More" />
      <div className="grid gap-2 md:grid-cols-2">
        {MORE_LINKS.filter((l) => canOpen(profile.role, l.href)).map((l) => (
          <Link key={l.href} href={l.href} className="flex min-h-16 items-center justify-between rounded-2xl border border-neutral-200 bg-white p-4 hover:border-brand">
            <span><span className="block font-semibold">{l.label}</span><span className="block text-sm text-neutral-600">{l.hint}</span></span>
            <span aria-hidden="true" className="text-xl text-neutral-400">›</span>
          </Link>
        ))}
      </div>
      <div className="mt-8 rounded-2xl border border-neutral-200 bg-white p-4"><PoweredBy /></div>
    </>
  )
}
