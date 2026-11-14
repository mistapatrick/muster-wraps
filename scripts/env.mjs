// Shared helpers for the setup scripts.
import { readFileSync, existsSync } from 'node:fs'
import { createInterface } from 'node:readline'

export function loadEnv() {
  if (!existsSync('.env.local')) return
  for (const line of readFileSync('.env.local', 'utf8').split('\n')) {
    const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/)
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '')
  }
}

const rl = createInterface({ input: process.stdin })
const lines = rl[Symbol.asyncIterator]()
/** Shows a question and waits for one typed (or pasted) line. */
export async function ask(question, fallback = '') {
  process.stdout.write(fallback ? `${question} [${fallback}]: ` : `${question}: `)
  const { value, done: closed } = await lines.next()
  if (closed) { console.log('\nStopped: no more input.'); process.exit(1) }
  return String(value).trim() || fallback
}
export const done = () => rl.close()

export function mustBeInProjectFolder() {
  if (!existsSync('package.json') || !existsSync('supabase/01_schema.sql')) {
    console.error('\nRun this from inside the muster-wraps-app folder. Type:  cd ~/projects/muster-wraps-app\n')
    process.exit(1)
  }
}

/** Plain-language explanation of the usual connection problems. */
export function explain(message) {
  if (/fetch failed|ENOTFOUND|ECONNREFUSED|network/i.test(message)) return 'Could not reach Supabase. Check the internet connection and the Project URL.'
  if (/Invalid API key|JWT|401|Unauthorized|invalid.*key/i.test(message)) return 'Supabase rejected the key. Copy the keys again from Settings > API Keys.'
  if (/does not exist|schema cache|PGRST205|42P01/i.test(message)) return 'The database tables are missing. Run supabase/01_schema.sql and supabase/02_seed.sql in the Supabase SQL Editor first (Part C of the guide).'
  if (/already been registered|already exists/i.test(message)) return 'An account with this email already exists.'
  return message
}
