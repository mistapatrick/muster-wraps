'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { useRequestRef } from '@/lib/ref'
import { dateOnly, errorText, monthLabel, monthStart, naira, today } from '@/lib/format'
import { amountSchema, firstError, qtySchema, staffSchema } from '@/lib/schemas'
import type { Account, PayItem, PayRun, PayRunLine, Staff } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, PrintArea, q, Segmented, Select, Toggle, useLoad, useToast } from '@/components/ui'

type Tab = 'runs' | 'staff' | 'advances' | 'deductions'
type StaffForm = { id?: string; name: string; job_title: string; phone: string; pay_type: Staff['pay_type']; rate: string; active: boolean }
interface Advance { id: string; staff_id: string; advance_date: string; amount: number; account: Account; recovered_run: string | null }
interface Deduction { id: string; staff_id: string; deduction_date: string; kind: 'infraction' | 'damage' | 'other'; reason: string; amount: number; recovered_run: string | null }
const KIND: Record<string, string> = { advance: 'Salary advance', infraction: 'Infraction', damage: 'Damage', other: 'Other deduction' }

export default function PayrollPage() {
  const toast = useToast()
  const [tab, setTab] = useState<Tab>('runs')
  const { data, loading, error, reload } = useLoad(async () => {
    const [staff, runs, advances, deductions, biz] = await Promise.all([
      q<Staff[]>(supabase().from('staff').select('*').order('name')),
      q<PayRun[]>(supabase().from('pay_runs').select('*').order('period_month', { ascending: false }).limit(24)),
      q<Advance[]>(supabase().from('salary_advances').select('*').order('advance_date', { ascending: false }).limit(60)),
      q<Deduction[]>(supabase().from('staff_deductions').select('*').order('deduction_date', { ascending: false }).order('created_at', { ascending: false }).limit(100)),
      q<{ business_name: string }>(supabase().from('settings').select('business_name').eq('id', 1).single()),
    ])
    return { staff, runs, advances, deductions, biz }
  })
  const [busy, setBusy] = useState(false)
  const advReq = useRequestRef()

  /* ----- staff ----- */
  const [sf, setSf] = useState<StaffForm | null>(null)
  async function saveStaff() {
    if (!sf) return
    const { data: v, error: invalid } = firstError(staffSchema, sf)
    if (!v) return toast(invalid!, 'error')
    setBusy(true)
    try {
      if (sf.id) await q(supabase().from('staff').update(v).eq('id', sf.id)); else await q(supabase().from('staff').insert(v))
      toast('Saved'); setSf(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  /* ----- advances ----- */
  const [adv, setAdv] = useState<{ staff_id: string; amount: string; account: Account } | null>(null)
  async function saveAdvance() {
    if (!adv) return
    const r = firstError(qtySchema, adv.amount)
    if (!adv.staff_id || r.error) return toast(r.error ?? 'Choose a staff member', 'error')
    setBusy(true)
    try {
      const row = { staff_id: adv.staff_id, amount: r.data, account: adv.account, advance_date: today() }
      await q(supabase().from('salary_advances').upsert({ ...row, client_ref: advReq.refFor(row) }, { onConflict: 'client_ref', ignoreDuplicates: true }))
      advReq.reset()
      toast('Advance recorded. It will be recovered in the next pay run.'); setAdv(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  /* ----- deductions ----- */
  const dedReq = useRequestRef()
  const [ded, setDed] = useState<{ staff_id: string; kind: Deduction['kind']; reason: string; amount: string } | null>(null)
  async function saveDeduction() {
    if (!ded) return
    const r = firstError(qtySchema, ded.amount)
    if (!ded.staff_id) return toast('Choose a staff member', 'error')
    if (r.error) return toast(r.error, 'error')
    if (ded.reason.trim().length < 3) return toast('Say what the deduction is for', 'error')
    if (/[<>]/.test(ded.reason)) return toast('The reason cannot contain < or >', 'error')
    setBusy(true)
    try {
      const row = { staff_id: ded.staff_id, kind: ded.kind, reason: ded.reason.trim(), amount: r.data, deduction_date: today() }
      await q(supabase().from('staff_deductions').upsert({ ...row, client_ref: dedReq.refFor(row) }, { onConflict: 'client_ref', ignoreDuplicates: true }))
      dedReq.reset()
      toast('Deduction recorded. It will be taken from the next pay run.'); setDed(null); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function deleteDeduction(d: Deduction) {
    if (!window.confirm(`Delete the ${KIND[d.kind].toLowerCase()} of ${naira(d.amount)} for ${staffName(d.staff_id)}?`)) return
    try { await q(supabase().from('staff_deductions').delete().eq('id', d.id)); toast('Deduction deleted'); reload() } catch (e) { toast(errorText(e), 'error') }
  }

  /* ----- pay runs ----- */
  const [month, setMonth] = useState(today().slice(0, 7))
  const [run, setRun] = useState<PayRun | null>(null)
  const [lines, setLines] = useState<PayRunLine[]>([])
  const [account, setAccount] = useState<Account>('bank')
  const [slip, setSlip] = useState<PayRunLine | null>(null)
  // The database works out each person's advances and deductions, what waits for next month, and the balance to pay
  const loadLines = async (id: string) => setLines(await q<PayRunLine[]>(supabase().rpc('pay_run_detail', { p_run: id })))
  async function createRun() {
    setBusy(true)
    try {
      const id = await q<string>(supabase().rpc('create_pay_run', { p_month: month + '-01' }))
      toast('Pay run created'); await reload()
      setRun({ id, period_month: month + '-01', status: 'draft', pay_date: null, account: null }); await loadLines(id)
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function openRun(r: PayRun) { setRun(r); setLines([]); try { await loadLines(r.id) } catch (e) { toast(errorText(e), 'error') } }
  async function editLine(l: PayRunLine, field: 'gross' | 'bonus', value: string) {
    const r = firstError(amountSchema, value)
    if (r.error) return toast(r.error, 'error')
    if (Number(r.data) === Number(l[field])) return
    try { await q(supabase().from('pay_run_lines').update({ [field]: r.data }).eq('id', l.id)); await loadLines(l.run_id) } catch (e) { toast(errorText(e), 'error') }
  }
  async function approve() {
    if (!run || !window.confirm('Approve this pay run? Salaries will be posted and the run can no longer be changed.')) return
    setBusy(true)
    try {
      await q(supabase().rpc('approve_pay_run', { p_run: run.id, p_account: account }))
      toast('Pay run approved'); setRun({ ...run, status: 'approved', pay_date: today(), account }); await loadLines(run.id); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function deleteRun() {
    if (!run || !window.confirm('Delete this draft pay run?')) return
    try { await q(supabase().from('pay_runs').delete().eq('id', run.id)); setRun(null); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  const totalNet = lines.reduce((s, l) => s + Number(l.net), 0)
  const staffName = (id: string) => data?.staff.find((s) => s.id === id)?.name ?? 'Staff'

  return (
    <>
      <PageTitle title="Payroll" hint="Staff, salary advances and monthly pay." />
      <Segmented value={tab} onChange={setTab} options={[{ value: 'runs', label: 'Pay runs' }, { value: 'staff', label: 'Staff' }, { value: 'advances', label: 'Advances' }, { value: 'deductions', label: 'Deductions' }]} />
      <div className="mt-4">
        <Loaded loading={loading} error={error} reload={reload}>
          {tab === 'staff' ? (
            <>
              <Button className="mb-3" onClick={() => setSf({ name: '', job_title: '', phone: '', pay_type: 'monthly', rate: '', active: true })}>+ Add staff</Button>
              {data?.staff.length ? <div className="grid gap-2 md:grid-cols-2">{data.staff.map((s) => (
                <Card key={s.id} className={s.active ? '' : 'opacity-60'} onClick={() => setSf({ id: s.id, name: s.name, job_title: s.job_title, phone: s.phone, pay_type: s.pay_type, rate: String(s.rate), active: s.active })}>
                  <div className="flex justify-between gap-2"><p className="font-semibold">{s.name}</p><p className="tabular font-bold">{naira(s.rate)}<span className="text-xs font-normal text-neutral-500"> /{s.pay_type === 'monthly' ? 'month' : 'day'}</span></p></div>
                  <p className="text-sm text-neutral-600">{s.job_title || 'No job title'}{!s.active ? ' · inactive' : ''}</p>
                </Card>))}</div> : <Empty>No staff yet. Add the people you pay.</Empty>}
            </>
          ) : tab === 'deductions' ? (
            <>
              <p className="mb-2 text-sm text-neutral-600">Money to take from a staff member&apos;s pay for lateness or other infractions, damage, or anything else. Each is taken from the next pay run, oldest first. If it is more than what is left of that month&apos;s pay, the rest waits for the following month.</p>
              <Button className="mb-3" onClick={() => setDed({ staff_id: '', kind: 'infraction', reason: '', amount: '' })} disabled={!data?.staff.length}>+ Record deduction</Button>
              {data?.deductions.length ? <div className="space-y-2">{data.deductions.map((d) => (
                <Card key={d.id} className="flex items-center justify-between gap-2">
                  <div className="min-w-0">
                    <p className="font-semibold">{staffName(d.staff_id)} · {KIND[d.kind]}</p>
                    <p className="text-sm text-neutral-600">{dateOnly(d.deduction_date)} · {d.reason}</p>
                    {!d.recovered_run ? <button type="button" className="text-xs font-semibold text-wrap underline" onClick={() => deleteDeduction(d)}>Delete</button> : null}
                  </div>
                  <div className="text-right"><p className="tabular font-bold">{naira(d.amount)}</p>{d.recovered_run ? <Badge tone="good">Taken from pay</Badge> : <Badge tone="warn">Pending</Badge>}</div>
                </Card>))}</div> : <Empty>No deductions recorded.</Empty>}
            </>
          ) : tab === 'advances' ? (
            <>
              <Button className="mb-3" onClick={() => setAdv({ staff_id: '', amount: '', account: 'cash' })} disabled={!data?.staff.length}>+ Record advance</Button>
              {data?.advances.length ? <div className="space-y-2">{data.advances.map((a) => (
                <Card key={a.id} className="flex items-center justify-between gap-2">
                  <div><p className="font-semibold">{staffName(a.staff_id)}</p><p className="text-sm text-neutral-600">{dateOnly(a.advance_date)} · {a.account === 'cash' ? 'Cash' : 'Bank'}</p></div>
                  <div className="text-right"><p className="tabular font-bold">{naira(a.amount)}</p>{a.recovered_run ? <Badge tone="good">Recovered</Badge> : <Badge tone="warn">Outstanding</Badge>}</div>
                </Card>))}</div> : <Empty>No salary advances recorded.</Empty>}
            </>
          ) : (
            <>
              <Card className="mb-3 flex flex-wrap items-end gap-3">
                <Field label="Month"><Input type="month" value={month} onChange={(e) => e.target.value && setMonth(e.target.value)} /></Field>
                <Button busy={busy} onClick={createRun} disabled={!data?.staff.some((s) => s.active)}>Start pay run</Button>
                {!data?.staff.some((s) => s.active) ? <p className="text-sm text-neutral-600">Add staff first.</p> : null}
              </Card>
              {data?.runs.length ? <div className="space-y-2">{data.runs.map((r) => (
                <Card key={r.id} onClick={() => openRun(r)} className="flex items-center justify-between">
                  <div><p className="font-semibold">{monthLabel(r.period_month)}</p>{r.pay_date ? <p className="text-sm text-neutral-600">Paid {dateOnly(r.pay_date)} from {r.account}</p> : null}</div>
                  {r.status === 'approved' ? <Badge tone="good">Approved</Badge> : <Badge tone="warn">Draft</Badge>}
                </Card>))}</div> : <Empty>No pay runs yet.</Empty>}
            </>
          )}
        </Loaded>
      </div>

      <Modal open={!!sf} onClose={() => setSf(null)} title={sf?.id ? 'Edit staff' : 'New staff'} footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveStaff}>Save</Button>}>
        {sf ? (<>
          <Field label="Full name"><Input value={sf.name} onChange={(e) => setSf({ ...sf, name: e.target.value })} maxLength={80} /></Field>
          <Field label="Job title"><Input value={sf.job_title} onChange={(e) => setSf({ ...sf, job_title: e.target.value })} maxLength={60} placeholder="Cook, Cashier, Cleaner" /></Field>
          <Field label="Phone"><Input value={sf.phone} onChange={(e) => setSf({ ...sf, phone: e.target.value })} maxLength={40} inputMode="tel" /></Field>
          <div className="grid grid-cols-2 gap-3">
            <Field label="Paid"><Select value={sf.pay_type} onChange={(e) => setSf({ ...sf, pay_type: e.target.value as Staff['pay_type'] })}><option value="monthly">Monthly</option><option value="daily">Daily</option></Select></Field>
            <Field label={sf.pay_type === 'monthly' ? 'Monthly pay (₦)' : 'Daily pay (₦)'}><NumberInput value={sf.rate} onChange={(e) => setSf({ ...sf, rate: e.target.value })} /></Field>
          </div>
          <Toggle label="Active (included in pay runs)" checked={sf.active} onChange={(v) => setSf({ ...sf, active: v })} />
        </>) : null}
      </Modal>

      <Modal open={!!adv} onClose={() => setAdv(null)} title="Salary advance" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveAdvance}>Record advance</Button>}>
        {adv ? (<>
          <Field label="Staff member"><Select value={adv.staff_id} onChange={(e) => setAdv({ ...adv, staff_id: e.target.value })}><option value="">Choose</option>{data?.staff.filter((s) => s.active).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</Select></Field>
          <Field label="Amount (₦)"><NumberInput value={adv.amount} onChange={(e) => setAdv({ ...adv, amount: e.target.value })} /></Field>
          <Field label="Paid from"><Select value={adv.account} onChange={(e) => setAdv({ ...adv, account: e.target.value as Account })}><option value="cash">Cash</option><option value="bank">Bank</option></Select></Field>
        </>) : null}
      </Modal>

      <Modal open={!!ded} onClose={() => setDed(null)} title="Deduction from pay" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveDeduction}>Record deduction</Button>}>
        {ded ? (<>
          <Field label="Staff member"><Select value={ded.staff_id} onChange={(e) => setDed({ ...ded, staff_id: e.target.value })}><option value="">Choose</option>{data?.staff.filter((s) => s.active).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</Select></Field>
          <Segmented value={ded.kind} onChange={(v) => setDed({ ...ded, kind: v })} options={[{ value: 'infraction', label: 'Infraction' }, { value: 'damage', label: 'Damage' }, { value: 'other', label: 'Other' }]} />
          <Field label="What for?"><Input value={ded.reason} onChange={(e) => setDed({ ...ded, reason: e.target.value })} maxLength={200}
            placeholder={ded.kind === 'infraction' ? 'Late three times this week' : ded.kind === 'damage' ? 'Broke two plates' : 'Shortage at closing, 22 Nov'} /></Field>
          <Field label="Amount to deduct (₦)"><NumberInput value={ded.amount} onChange={(e) => setDed({ ...ded, amount: e.target.value })} /></Field>
        </>) : null}
      </Modal>

      <Modal open={!!run} onClose={() => setRun(null)} title={run ? `Pay run: ${monthLabel(run.period_month)}` : ''}
        footer={run?.status === 'draft' ? (<>
          <Button variant="secondary" onClick={deleteRun}>Delete</Button>
          <Select className="w-28" value={account} onChange={(e) => setAccount(e.target.value as Account)} aria-label="Pay from"><option value="bank">Bank</option><option value="cash">Cash</option></Select>
          <Button className="flex-1" busy={busy} onClick={approve}>Approve · {naira(totalNet)}</Button>
        </>) : undefined}>
        {run?.status === 'draft' ? <p className="text-sm text-neutral-600">Adjust pay or bonus, then approve. Advances and deductions are taken automatically; anything that does not fit in this month&apos;s pay waits for next month. Daily staff default to 26 days; edit Pay for actual days worked.</p> : null}
        {lines.map((l) => (
          <Card key={l.id}>
            <div className="flex items-center justify-between"><p className="font-semibold">{l.staff_name}</p><div className="text-right"><p className="text-xs text-neutral-600">Balance to pay</p><p className="tabular text-lg font-bold">{naira(l.net)}</p></div></div>
            {run?.status === 'draft' ? (
              <div className="mt-2 grid grid-cols-2 gap-2">
                {(['gross', 'bonus'] as const).map((f) => (
                  <Field key={f} label={f === 'gross' ? 'Pay' : 'Bonus'}>
                    <NumberInput key={l.id + f + l[f]} defaultValue={Number(l[f])} onBlur={(e) => editLine(l, f, e.target.value)} />
                  </Field>
                ))}
              </div>
            ) : null}
            <PaySum line={l} />
            {run?.status === 'approved' ? <Button variant="secondary" size="sm" className="mt-2" onClick={() => { setSlip(l); setTimeout(() => window.print(), 100) }}>Print payslip</Button> : null}
          </Card>
        ))}
        {run && !lines.length ? <Empty>No staff on this pay run.</Empty> : null}
      </Modal>

      {slip && run ? (
        <PrintArea page="a4">
          <div style={{ fontFamily: 'Arial, sans-serif', color: '#000', maxWidth: '150mm' }}>
            <h1 style={{ fontSize: '20px', fontWeight: 800 }}>{data?.biz.business_name}</h1>
            <h2 style={{ fontSize: '16px', fontWeight: 700, marginBottom: '10px' }}>Payslip: {monthLabel(run.period_month)}</h2>
            <p>Staff: <b>{slip.staff_name}</b></p>
            <p style={{ marginBottom: '10px' }}>Date paid: {run.pay_date ? dateOnly(run.pay_date) : ''} ({run.account === 'cash' ? 'cash' : 'bank transfer'})</p>
            {([['Pay', slip.gross], ['Bonus', slip.bonus]] as [string, number][]).concat(
              (slip.items ?? []).filter((i) => i.included).map((i) => [`Less: ${KIND[i.item].toLowerCase()}${i.reason ? ` (${i.reason})` : ''}, ${dateOnly(i.date)}`, -i.amount] as [string, number]),
            ).map(([k, v], n) => (
              <div key={n} style={{ display: 'flex', justifyContent: 'space-between', borderBottom: '1px solid #ccc', padding: '6px 0' }}><span>{k}</span><span>{naira(Number(v), true)}</span></div>
            ))}
            <div style={{ display: 'flex', justifyContent: 'space-between', padding: '8px 0', fontWeight: 800, fontSize: '16px' }}><span>Balance paid</span><span>{naira(slip.net, true)}</span></div>
            <p style={{ marginTop: '30px' }}>Received by: ______________________ Date: ____________</p>
            <p style={{ marginTop: '24px', fontSize: '10px' }}>{POWERED_BY}. {SUPPORT_LINE}.</p>
          </div>
        </PrintArea>
      ) : null}
    </>
  )
}

/** Pay + bonus, each advance and deduction taken, the balance to pay, and anything waiting for next month */
function PaySum({ line }: { line: PayRunLine }) {
  const items: PayItem[] = line.items ?? []
  const taken = items.filter((i) => i.included)
  const waiting = items.filter((i) => !i.included)
  return (
    <div className="tabular mt-2 space-y-0.5 text-sm">
      <div className="flex justify-between"><span>Pay</span><span>{naira(line.gross)}</span></div>
      {Number(line.bonus) ? <div className="flex justify-between"><span>Bonus</span><span>{naira(line.bonus)}</span></div> : null}
      {taken.map((i) => (
        <div key={i.id} className="flex justify-between gap-2 text-wrap"><span className="min-w-0 truncate">Less {KIND[i.item].toLowerCase()}{i.reason ? `: ${i.reason}` : ''}</span><span className="whitespace-nowrap">−{naira(i.amount)}</span></div>
      ))}
      <div className="flex justify-between border-t border-neutral-200 pt-1 font-bold"><span>Balance to pay</span><span>{naira(line.net)}</span></div>
      {waiting.length ? <p className="text-xs text-amber-800">Waits for next month (more than this month&apos;s pay): {waiting.map((i) => `${KIND[i.item].toLowerCase()} ${naira(i.amount)}`).join(', ')}</p> : null}
    </div>
  )
}
