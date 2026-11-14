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
const positive = (label = 'Amount') => money(label).gt(0, `${label} must be above zero`)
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
})

export const recipeSchema = z.object({
  name: required(80, 'Name'),
  yield_qty: positive('Batch yield'),
  yield_unit: required(30, 'Yield unit'),
  quantities_estimated: z.boolean(),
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
  role: z.enum(['super_admin', 'admin', 'cashier', 'storekeeper', 'data_entry']),
})
export const passwordSchema = z.object({
  user_id: z.string().uuid(),
  password: z.string().min(10, 'Password must be at least 10 characters').max(72),
})

export const qtySchema = positive('Quantity')
export const amountSchema = money('Amount')

/** First validation message, or null when the value is valid. */
export function firstError<T>(schema: z.ZodType<T>, value: unknown): { data?: T; error?: string } {
  const r = schema.safeParse(value)
  return r.success ? { data: r.data } : { error: r.error.issues[0]?.message ?? 'Check the form and try again' }
}
