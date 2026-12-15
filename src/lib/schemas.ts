import { z } from 'zod'

/**
 * One definition of valid input, used by every form before anything is sent.
 * The database repeats these limits with its own constraints, so a hand-crafted request cannot bypass them.
 */
const text = (max: number, label = 'This field') =>
  z.string().trim().max(max, `${label} is too long`).regex(/^[^<>]*$/, `${label} cannot contain < or >`)
const required = (max: number, label: string) => text(max, label).min(1, `${label} is required`)
const money = (label = 'Amount') =>
  z.coerce.number({ message: `${label} must be a number` }).min(0, `${label} cannot be negative`).max(1_000_000_000, `${label} is too large`)
export const positive = (label = 'Amount') => money(label).gt(0, `${label} must be above zero`)
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Choose a date')

export const loginSchema = z.object({
  email: z.string().trim().toLowerCase().email('Enter a valid email address').max(120),
  password: z.string().min(8, 'Password must be at least 8 characters').max(72),
})

export const materialSchema = z.object({
  name: required(80, 'Name'),
  kind: z.enum(['ingredient', 'consumable', 'resale']),
  purchase_unit: required(40, 'Purchase unit'),
  purchase_price: money('Purchase price'),
  units_per_purchase: positive('Content per purchase unit'),
  base_unit: z.enum(['g', 'ml', 'piece']),
  reorder_level: money('Reorder level'),
  price_estimated: z.boolean(),
  active: z.boolean(),
})

export const menuItemSchema = z.object({
  name: required(80, 'Name'),
  category: z.enum(['Meals', 'Soup & Swallow', 'Proteins', 'Pastries', 'Drinks']),
  price: money('Price'),
  counts_as_meal: z.boolean(),
  active: z.boolean(),
  deal_qty: z.coerce.number().int('Offer quantity must be a whole number').min(2, 'An offer is for 2 or more').max(100).nullable(),
  deal_price: money('Offer price').nullable(),
  half_price: money('Half plate price').nullable(),
  staff_price: money('Staff price').nullable(),
  with_soup: z.boolean(),
  is_soup: z.boolean(),
  companion_id: z.string().uuid().nullable(),
  companion_price: money('Price with the other item').nullable(),
  companion_max: z.coerce.number().int('Enter a whole number').min(1, 'At least 1').max(10, 'At most 10').nullable(),
}).refine((v) => (v.deal_qty == null) === (v.deal_price == null), 'Give both the offer quantity and the offer price, or neither')
  .refine((v) => v.half_price == null || (v.half_price > 0 && v.half_price <= v.price), 'The half plate price must be above zero and not more than the full price')
  .refine((v) => !(v.with_soup && v.is_soup), 'An item cannot be both a swallow and a soup')
  .refine((v) => (v.companion_id == null) === (v.companion_price == null) && (v.companion_id == null) === (v.companion_max == null),
    'For a cheaper price with another item, choose the item, the price and how many')
  .refine((v) => v.deal_qty == null || v.deal_price == null || v.deal_price < v.deal_qty * v.price,
    'The offer price should be less than buying them one by one')

export const recipeSchema = z.object({
  name: required(80, 'Name'),
  yield_qty: positive('Batch yield'),
  yield_unit: required(30, 'Yield unit'),
  quantities_estimated: z.boolean(),
  keeps_days: z.coerce.number().int('Whole days only').min(1, 'At least 1 day').max(30, 'At most 30 days'),
  made_to_order: z.boolean(),
})

export const expenseSchema = z
  .object({
    expense_date: date,
    category: required(60, 'Category'),
    description: text(200, 'Description'),
    amount: positive('Amount'),
    account: z.enum(['cash', 'bank']),
    covers_from: date.nullable(),
    covers_to: date.nullable(),
    cost_type: z.enum(['production', 'operating']),
  })
  .refine((v) => (v.covers_from == null) === (v.covers_to == null), 'Give both the start and the end of the period covered')
  .refine((v) => !v.covers_from || !v.covers_to || v.covers_to >= v.covers_from, 'The period covered ends before it starts')

export const settingsSchema = z.object({
  business_name: required(80, 'Business name'),
  address: text(160, 'Address'),
  phone: text(40, 'Phone'),
  receipt_footer: text(160, 'Receipt footer'),
  gas_price_per_kg: money('Gas price'),
  target_markup_pct: z.coerce.number().min(0).max(1000),
})

export const staffSchema = z.object({
  name: required(80, 'Name'),
  job_title: text(60, 'Job title'),
  phone: text(40, 'Phone'),
  pay_type: z.enum(['monthly', 'daily']),
  rate: money('Pay rate'),
  active: z.boolean(),
  transport_daily: money('Transport per day'),
  meal_limit: money('Free meal per day'),
})

export const capitalSchema = z.object({
  entry_date: date,
  type: z.enum(['opening_balance', 'owner_in', 'owner_out', 'equipment', 'equipment_opening']),
  account: z.enum(['cash', 'bank']).nullable(),
  amount: positive('Amount'),
  description: text(200, 'Description'),
})

export const newUserSchema = z.object({
  email: z.string().trim().toLowerCase().email('Enter a valid email address').max(120),
  password: z.string().min(10, 'Password must be at least 10 characters').max(72),
  full_name: required(80, 'Full name'),
  role: z.enum(['super_admin', 'admin', 'cashier', 'storekeeper', 'data_entry', 'kitchen', 'store_data']),
})
export const passwordSchema = z.object({
  user_id: z.string().uuid(),
  password: z.string().min(10, 'Password must be at least 10 characters').max(72),
})

export const debtorSchema = z.object({
  name: required(80, 'Name').min(2, 'Name is too short'),
  phone: text(40, 'Phone'),
  credit_limit: money('Credit limit').max(100_000_000, 'Credit limit is too large'),
  note: text(200, 'Note'),
  active: z.boolean(),
})

export const qtySchema = positive('Quantity')
export const amountSchema = money('Amount')

/** First validation message, or null when the value is valid. */
export function firstError<T>(schema: z.ZodType<T>, value: unknown): { data?: T; error?: string } {
  const r = schema.safeParse(value)
  return r.success ? { data: r.data } : { error: r.error.issues[0]?.message ?? 'Check the form and try again' }
}
