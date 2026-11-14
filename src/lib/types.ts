export type Role = 'super_admin' | 'admin' | 'cashier' | 'storekeeper' | 'data_entry'
export type PayMethod = 'cash' | 'transfer' | 'pos'
export type Account = 'cash' | 'bank'

export interface Profile { id: string; full_name: string; role: Role; active: boolean }

export interface Settings {
  business_name: string; address: string; phone: string; receipt_footer: string
  gas_price_per_kg: number; target_markup_pct: number
}

export interface MenuItem {
  id: string; name: string; category: string; price: number
  counts_as_meal: boolean; active: boolean; sort_order: number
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

export interface SaleLine { name: string; quantity: number; unit_price: number; line_total: number }
export interface SaleReceipt {
  id: string; receipt_no: number; total: number; payment_method: PayMethod
  amount_tendered: number; change_due: number; created_at: string; cashier?: string
  status?: 'completed' | 'void_requested' | 'void'; void_reason?: string
  lines: SaleLine[]
}

export interface Expense {
  id: string; expense_date: string; category: string; description: string
  amount: number; account: Account; covers_from: string | null; covers_to: string | null
}

export interface Staff {
  id: string; name: string; job_title: string; phone: string
  pay_type: 'monthly' | 'daily'; rate: number; active: boolean
}
export interface PayRun { id: string; period_month: string; status: 'draft' | 'approved'; pay_date: string | null; account: Account | null }
export interface PayRunLine {
  id: string; run_id: string; staff_id: string; staff_name: string; days_worked: number
  gross: number; bonus: number; advances: number; deductions: number; net: number
}
