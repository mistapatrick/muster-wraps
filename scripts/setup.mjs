// Step-by-step connection setup. Asks for the three Supabase values, saves them in .env.local, and tests them.
// Run with:  npm run setup
import { writeFileSync } from 'node:fs'
import { createClient } from '@supabase/supabase-js'
import { ask, done, explain, mustBeInProjectFolder } from './env.mjs'

mustBeInProjectFolder()
console.log('\nMuster Wraps setup: connect the app to Supabase\n')
console.log('Have the Supabase dashboard open at Settings > API Keys. Paste each value and press Enter.\n')

let url = ''
while (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url)) {
  url = (await ask('1 of 3  Project URL (looks like https://abcdefgh.supabase.co)')).replace(/\/+$/, '')
  if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url)) console.log('   That does not look like a Supabase Project URL. Try again.\n')
}
let publicKey = ''
while (publicKey.length < 20 || /\s/.test(publicKey) || publicKey.startsWith('sb_secret_')) {
  publicKey = await ask('2 of 3  Publishable key (starts with sb_publishable_, or the legacy "anon" key)')
  if (publicKey.startsWith('sb_secret_')) console.log('   That is the SECRET key. Paste the publishable key here.\n')
  else if (publicKey.length < 20 || /\s/.test(publicKey)) console.log('   That looks too short or has spaces. Copy the whole key and try again.\n')
}
let secretKey = ''
while (secretKey.length < 20 || /\s/.test(secretKey) || secretKey.startsWith('sb_publishable_') || secretKey === publicKey) {
  secretKey = await ask('3 of 3  Secret key (starts with sb_secret_, or the legacy "service_role" key)')
  if (secretKey.startsWith('sb_publishable_') || secretKey === publicKey) console.log('   That is the publishable key. Paste the SECRET key here.\n')
  else if (secretKey.length < 20 || /\s/.test(secretKey)) console.log('   That looks too short or has spaces. Copy the whole key and try again.\n')
}
done()

writeFileSync('.env.local', `NEXT_PUBLIC_SUPABASE_URL=${url}\nNEXT_PUBLIC_SUPABASE_ANON_KEY=${publicKey}\nSUPABASE_SERVICE_ROLE_KEY=${secretKey}\n`, { mode: 0o600 })
console.log('\nSaved to .env.local (this file stays on your laptop and is never uploaded to GitHub).')

console.log('Testing the connection...')
try {
  const supabase = createClient(url, secretKey, { auth: { persistSession: false, autoRefreshToken: false } })
  const { count, error } = await supabase.from('menu_items').select('*', { count: 'exact', head: true })
  if (error) throw new Error(error.message || error.code || 'Unknown error')
  if (!count) console.log('\nConnected, but the menu is empty. Run supabase/02_seed.sql in the Supabase SQL Editor (Part C, step 3).\n')
  else console.log(`\nSUCCESS: connected. The database has ${count} menu items.\nNext: npm run create-users\n`)
} catch (e) {
  console.log(`\nNOT WORKING YET: ${explain(e.message)}\nFix that, then run  npm run setup  again.\n`)
  process.exit(1)
}
