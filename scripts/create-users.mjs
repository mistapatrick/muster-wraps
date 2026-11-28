// Creates the Muster Wraps logins. Asks for a name and email for each, then prints a one-time password.
// Run with:  npm run create-users
import { randomBytes } from 'node:crypto'
import { createClient } from '@supabase/supabase-js'
import { ask, done, explain, loadEnv, mustBeInProjectFolder } from './env.mjs'

mustBeInProjectFolder()
loadEnv()
const url = process.env.NEXT_PUBLIC_SUPABASE_URL
const key = process.env.SUPABASE_SERVICE_ROLE_KEY
if (!url || !key) {
  console.error('\nThe app is not connected yet. Run  npm run setup  first.\n')
  process.exit(1)
}
const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })

const ROLES = [
  ['super_admin', 'Super Admin (the developer)', 'Developer'],
  ['admin', 'Admin (Mrs Jessica Yahaya)', 'Jessica Yahaya'],
  ['cashier', 'Cashier', 'Cashier'],
  ['storekeeper', 'Storekeeper', 'Storekeeper'],
  ['data_entry', 'Data Entry', 'Data Entry'],
  // Optional: one person doing both the store and data entry. Leave it out if you have a storekeeper and a data entry clerk.
  ['store_data', 'Store + Data Entry', 'Store and Data Entry'],
  ['kitchen', 'Kitchen (cook)', 'Cook'],
]
console.log('\nMuster Wraps: create the six logins\n')
console.log('For each account type a name and an email address. The email is only a username for signing in;')
console.log('no message is sent to it. Press Enter on the email to skip an account.\n')

const made = []
for (const [role, label, defaultName] of ROLES) {
  console.log(`--- ${label}`)
  const full_name = (await ask('   Name', defaultName)).slice(0, 80)
  let email = ''
  for (;;) {
    email = (await ask('   Email')).toLowerCase()
    if (!email || /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) break
    console.log('   That is not a valid email address. Try again, or press Enter to skip.')
  }
  if (!email) { console.log('   Skipped.\n'); continue }
  const password = randomBytes(9).toString('base64url')
  const { data, error } = await supabase.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name } })
  if (error) { console.log(`   NOT CREATED: ${explain(error.message)}\n`); continue }
  const { error: e2 } = await supabase.from('profiles').upsert({ id: data.user.id, full_name, role, active: true })
  if (e2) { console.log(`   Login created, but the role was not saved: ${explain(e2.message)}\n`); continue }
  made.push({ label, email, password })
  console.log('   Created.\n')
}
done()

if (made.length) {
  console.log('\nWRITE THESE DOWN NOW. The passwords are not stored anywhere and are not shown again.\n')
  for (const m of made) console.log(`   ${m.label}\n      Email:    ${m.email}\n      Password: ${m.password}\n`)
  console.log('The admin can change any password later in the app: More > User Accounts.')
  console.log('Next: npm run dev\n')
} else {
  console.log('\nNo accounts were created.\n')
}
