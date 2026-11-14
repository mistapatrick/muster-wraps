import type { Role } from './types'

export const ROLE_LABEL: Record<Role, string> = {
  super_admin: 'Super Admin', admin: 'Admin', cashier: 'Cashier', storekeeper: 'Storekeeper', data_entry: 'Data Entry',
}

const ADMIN: Role[] = ['super_admin', 'admin']
const OFFICE: Role[] = [...ADMIN, 'data_entry']
const STORE: Role[] = [...ADMIN, 'storekeeper', 'data_entry']
const TILL: Role[] = [...ADMIN, 'cashier']
const ALL: Role[] = [...ADMIN, 'cashier', 'storekeeper', 'data_entry']

/** Which roles may open each area. The database enforces the same rules; this only decides what to show. */
const ACCESS: [prefix: string, roles: Role[]][] = [
  ['/sell', TILL], ['/sales', TILL], ['/shift', TILL],
  ['/stock', STORE],
  ['/entry', OFFICE],
  ['/dashboard', ADMIN], ['/reports', ADMIN], ['/approvals', ADMIN], ['/payroll', ADMIN],
  ['/analytics', ADMIN], ['/users', ADMIN], ['/audit', ADMIN], ['/setup', ADMIN],
  ['/more', ALL],
]

export function canOpen(role: Role, path: string) {
  const rule = ACCESS.find(([p]) => path === p || path.startsWith(p + '/'))
  return rule ? rule[1].includes(role) : true
}

export const HOME: Record<Role, string> = {
  super_admin: '/dashboard', admin: '/dashboard', cashier: '/sell', storekeeper: '/stock/levels', data_entry: '/entry',
}

export interface NavItem { href: string; label: string; icon: string }

export const NAV: Record<Role, NavItem[]> = {
  cashier: [
    { href: '/sell', label: 'Sell', icon: 'cart' },
    { href: '/sales', label: "Today's Sales", icon: 'list' },
    { href: '/shift', label: 'Close Shift', icon: 'lock' },
  ],
  storekeeper: [
    { href: '/stock/levels', label: 'Stock', icon: 'box' },
    { href: '/stock/receive', label: 'Receive', icon: 'in' },
    { href: '/stock/issue', label: 'Issue', icon: 'out' },
    { href: '/stock/count', label: 'Count', icon: 'check' },
  ],
  data_entry: [
    { href: '/entry', label: 'Entry', icon: 'edit' },
    { href: '/stock/levels', label: 'Stock', icon: 'box' },
    { href: '/entry/expenses', label: 'Expenses', icon: 'money' },
    { href: '/more', label: 'More', icon: 'more' },
  ],
  admin: [
    { href: '/dashboard', label: 'Dashboard', icon: 'home' },
    { href: '/reports', label: 'Reports', icon: 'chart' },
    { href: '/approvals', label: 'Approvals', icon: 'check' },
    { href: '/more', label: 'More', icon: 'more' },
  ],
  super_admin: [
    { href: '/dashboard', label: 'Dashboard', icon: 'home' },
    { href: '/reports', label: 'Reports', icon: 'chart' },
    { href: '/approvals', label: 'Approvals', icon: 'check' },
    { href: '/more', label: 'More', icon: 'more' },
  ],
}

/** Everything reachable from the More screen, filtered by role. */
export const MORE_LINKS: { href: string; label: string; hint: string }[] = [
  { href: '/sell', label: 'Sell', hint: 'Record a sale and print a receipt' },
  { href: '/sales', label: "Today's Sales", hint: 'Receipts, reprints and void requests' },
  { href: '/shift', label: 'Close Shift', hint: 'Count the cash and close the till' },
  { href: '/stock/levels', label: 'Stock', hint: 'Levels, goods received, issues, counts' },
  { href: '/entry', label: 'Data Entry', hint: 'Menu, prices, recipes, expenses' },
  { href: '/analytics', label: 'Analytics', hint: 'Sales trend and menu performance' },
  { href: '/payroll', label: 'Payroll', hint: 'Staff, advances and monthly pay' },
  { href: '/setup', label: 'Opening Balances and Capital', hint: 'Cash, bank, equipment, opening stock' },
  { href: '/users', label: 'User Accounts', hint: 'Roles, access and passwords' },
  { href: '/audit', label: 'Audit Log', hint: 'Who changed what, and when' },
]

/** Minutes of inactivity before automatic logout. The cashier is exempt while the till is open. */
export const IDLE_MINUTES = 15
export const idleApplies = (role: Role) => role !== 'cashier'
