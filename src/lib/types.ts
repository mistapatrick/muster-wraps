export type Role = 'super_admin' | 'admin' | 'cashier' | 'storekeeper' | 'data_entry' | 'kitchen' | 'store_data'
export type PayMethod = 'cash' | 'transfer' | 'pos' | 'credit'
export type Account = 'cash' | 'bank'

export interface Profile { id: string; full_name: string; role: Role; active: boolean }

export interface Settings {
  business_name: string; address: string; phone: string; receipt_footer: string
  gas_price_per_kg: number; target_markup_pct: number; sell_only_prepared: boolean
  cashier_discount_max: number
}

export interface MenuItem {
  id: string; name: string; category: string; price: number
  counts_as_meal: boolean; active: boolean; sort_order: number
  deal_qty: number | null; deal_price: number | null
  half_price?: number | null; staff_price?: number | null
  with_soup?: boolean; is_soup?: boolean
  companion_id?: string | null; companion_price?: number | null; companion_max?: number | null
}
export interface MenuCost extends MenuItem {
  unit_cost: number; profit: number; markup_pct: number | null; margin_pct: number | null
}

export interface Material {
  id: string; name: string; kind: 'ingredient' | 'consumable' | 'resale'
  purchase_unit: string; purchase_price: number; units_per_purchase: number
  base_unit: 'g' | 'ml' | 'piece'; reorder_level: number; price_estimated: boolean
  active: boolean; stock_qty: number; avg_cost: number
}
export type StockLevel = Pick<Material, 'id' | 'name' | 'kind' | 'purchase_unit' | 'units_per_purchase' | 'base_unit' | 'reorder_level' | 'stock_qty' | 'active'>

export interface RecipeCost {
  id: string; name: string; yield_qty: number; yield_unit: string
  quantities_estimated: boolean; batch_cost: number; unit_cost: number
}
export interface RecipeLineCost {
  id: string; kind: 'material' | 'recipe' | 'gas' | 'fixed'; label: string
  quantity: number; unit: string; line_cost: number
}

export interface SaleLine { name: string; quantity: number; unit_price: number; line_total: number; discount?: number; portion?: number }
export interface SaleReceipt {
  id: string; receipt_no: number; total: number; payment_method: PayMethod
  amount_tendered: number; change_due: number; created_at: string; cashier?: string
  status?: 'completed' | 'void_requested' | 'void'; void_reason?: string
  debtor?: string | null; debtor_balance?: number | null
  discount?: number; discount_reason?: string; staff?: string | null; staff_meal?: boolean
  lines: SaleLine[]
}

/** Food portions the kitchen has ready, from prepared_balances() */
export interface Prepared {
  id: string; name: string; kind: 'food' | 'resale'; yield_unit: string; keeps_days: number; ready_qty: number
  produced_today: number; sold_today: number; wasted_today: number; old_qty: number; on_menu: boolean
  last_cooked: string | null
}
export interface IssueBatch {
  id: string; issued_at: string; issued_by: string | null; note: string
  status: 'pending' | 'confirmed' | 'disputed'; decided_by: string | null; decided_at: string | null
  kitchen_note: string; mine: boolean
  lines: { name: string; quantity: number; base_unit: string }[]
}
export interface Availability { enforced: boolean; items: Record<string, number>; unlinked?: string[] }

export interface Debtor {
  id: string; name: string; phone: string; credit_limit: number; note: string; active: boolean
  balance: number; available: number; oldest_unpaid: string | null; days_running: number; last_paid: string | null
}
export interface DebtorSale {
  sale_id: string; receipt_no: number; sold_at: string; total: number; outstanding: number
  cleared_at: string | null; days_running: number | null; days_to_clear: number | null
}
export interface Repayment {
  id: string; amount: number; method: PayMethod; paid_at: string; note: string; received_by: string | null; shift_open: boolean
}
export interface DebtorLedger {
  debtor: Debtor; sales: DebtorSale[]; repayments: Repayment[]
  stats: { total_credit: number; total_paid: number; cleared_count: number; avg_days_to_clear: number | null
    longest_days_to_clear: number | null; open_count: number; longest_running: number | null }
}

export interface Expense {
  id: string; expense_date: string; category: string; description: string
  amount: number; account: Account; covers_from: string | null; covers_to: string | null
  cost_type: 'production' | 'operating'
}

export interface Staff {
  id: string; name: string; job_title: string; phone: string
  pay_type: 'monthly' | 'daily'; rate: number; active: boolean
  transport_daily: number; meal_limit: number
}
export type StatKind = 'paye' | 'pension' | 'nhf' | 'nhis' | 'other'
export interface Statutory { id: string; staff_id: string; kind: StatKind; label: string; amount: number | null; percent: number | null; active: boolean }
export interface SalaryPayment {
  id: string; run_id: string; staff_id: string; method: 'cash' | 'transfer' | 'cheque'; amount: number; paid_on: string
  reference: string; cheque_no: string; bank: string; cheque_date: string | null
  status: 'paid' | 'issued' | 'cleared' | 'bounced' | 'cancelled'; status_on: string | null; note: string
}
export interface PayRun { id: string; period_month: string; status: 'draft' | 'approved'; pay_date: string | null; account: Account | null }
export interface PayRunLine {
  id: string; run_id: string; staff_id: string; staff_name: string; days_worked: number
  gross: number; bonus: number; advances: number; deductions: number; net: number
  statutory: number; statutory_detail: { kind: StatKind; label: string; amount: number; percent: number | null }[]
  /** For information only: transport already paid daily from the till, and free staff meals at menu prices */
  transport: number; meals: number; days_present: number
  /** From pay_run_detail: each advance and deduction, whether this run takes it, and what waits for next month */
  items?: PayItem[]; carried?: number
  paid?: number; owed?: number; payments?: SalaryPayment[]
}
export interface PayItem { id: string; item: 'advance' | 'infraction' | 'damage' | 'lateness' | 'punishment' | 'other'; date: string; amount: number; reason: string; included: boolean }
