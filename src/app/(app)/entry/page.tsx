'use client'

import Link from 'next/link'
import { PageTitle } from '@/components/ui'
import { useProfile } from '@/components/AppShell'
import { canOpen } from '@/lib/roles'

const LINKS = [
  { href: '/entry/menu', label: 'Menu and Prices', hint: 'What is sold, selling prices, cost and margin' },
  { href: '/entry/materials', label: 'Raw Material Prices', hint: 'Update prices when the market changes' },
  { href: '/entry/recipes', label: 'Recipes', hint: 'Ingredients, quantities and batch yield' },
  { href: '/entry/expenses', label: 'Expenses and Spending', hint: 'Food stuff, drinks for resale, production and running costs, and all spending' },
  { href: '/stock/receive', label: 'Stock', hint: 'Goods received, issues to kitchen, stock count' },
  { href: '/kitchen', label: 'Kitchen', hint: 'Food and drinks posted to the till' },
  { href: '/debtors', label: 'Debtors', hint: 'Approve customers for credit, set limits, record payments' },
  { href: '/kitchen/report', label: 'Kitchen and Stock Report', hint: 'Cooked, sold, left; ingredients against recipes' },
  { href: '/entry/business', label: 'Business Info', hint: 'Receipt details, gas price, fixed costs' },
]

export default function EntryHome() {
  const { role } = useProfile()
  return (
    <>
      <PageTitle title="Data Entry" hint="Keep the records current." />
      <div className="grid gap-2 md:grid-cols-2">
        {LINKS.filter((l) => canOpen(role, l.href)).map((l) => (
          <Link key={l.href} href={l.href} className="flex min-h-20 items-center justify-between rounded-2xl border border-neutral-200 bg-white p-4 hover:border-brand">
            <span><span className="block text-lg font-semibold">{l.label}</span><span className="block text-sm text-neutral-600">{l.hint}</span></span>
            <span aria-hidden="true" className="text-xl text-neutral-400">›</span>
          </Link>
        ))}
      </div>
    </>
  )
}
