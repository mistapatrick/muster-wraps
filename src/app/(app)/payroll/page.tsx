'use client'

import { useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { useRequestRef } from '@/lib/ref'
import { dateOnly, errorText, monthLabel, naira, today } from '@/lib/format'
import { amountSchema, firstError, qtySchema, staffSchema } from '@/lib/schemas'
import type { Account, PayItem, PayRun, PayRunLine, SalaryPayment, Staff, StatKind, Statutory } from '@/lib/types'
import { Badge, Button, Card, Empty, Field, Input, Loaded, Modal, NumberInput, PageTitle, PrintArea, q, Segmented, Select, Toggle, useLoad, useToast } from '@/components/ui'

type Tab = 'runs' | 'attendance' | 'staff' | 'advances' | 'deductions' | 'payments'
type DedKind = 'infraction' | 'damage' | 'lateness' | 'punishment' | 'other'
type StaffForm = { id?: string; name: string; job_title: string; phone: string; pay_type: Staff['pay_type']; rate: string; active: boolean; transport_daily: string; meal_limit: string }
interface Advance { id: string; staff_id: string; advance_date: string; amount: number; account: Account; recovered_run: string | null }
interface Deduction { id: string; staff_id: string; deduction_date: string; kind: DedKind; reason: string; amount: number; recovered_run: string | null }
interface Cheque { id: string; staff: string; period: string; amount: number; cheque_no: string; bank: string; paid_on: string; cheque_date: string; post_dated: boolean; status: SalaryPayment['status']; status_on: string | null; note: string }
interface StatOwed { kind: StatKind; withheld: number; remitted: number; owed: number }
interface MonthStaff { id: string; name: string; transport_daily: number; present: number; absent: number; transport: number; meals: number; days: Record<string, { present: boolean; transport: number; note: string }> }
interface Month { month: string; days_open: number; staff: MonthStaff[] }

const KIND: Record<string, string> = { advance: 'Salary advance', infraction: 'Infraction', damage: 'Damage to equipment or property', lateness: 'Late coming', punishment: 'Other punishment', other: 'Other deduction' }
const STAT: Record<StatKind, string> = { paye: 'PAYE (income tax)', pension: 'Pension', nhf: 'NHF (housing fund)', nhis: 'NHIS (health insurance)', other: 'Other' }
const METHOD: Record<SalaryPayment['method'], string> = { cash: 'Cash', transfer: 'Transfer', cheque: 'Cheque' }
const CHEQUE: Record<SalaryPayment['status'], string> = { paid: 'Paid', issued: 'Waiting to clear', cleared: 'Cleared', bounced: 'Bounced', cancelled: 'Cancelled' }
const num = (v: string) => v.replace(/[^\d.]/g, '')

export default function PayrollPage() {
  const toast = useToast()
  const [tab, setTab] = useState<Tab>('runs')
  const { data, loading, error, reload } = useLoad(async () => {
    const [staff, runs, advances, deductions, statutory, biz] = await Promise.all([
      q<Staff[]>(supabase().from('staff').select('*').order('name')),
      q<PayRun[]>(supabase().from('pay_runs').select('*').order('period_month', { ascending: false }).limit(24)),
      q<Advance[]>(supabase().from('salary_advances').select('*').order('advance_date', { ascending: false }).limit(60)),
      q<Deduction[]>(supabase().from('staff_deductions').select('*').order('deduction_date', { ascending: false }).order('created_at', { ascending: false }).limit(100)),
      q<Statutory[]>(supabase().from('staff_statutory').select('*').order('kind')),
      q<{ business_name: string }>(supabase().from('settings').select('business_name').eq('id', 1).single()),
    ])
    return { staff, runs, advances, deductions, statutory, biz }
  })
  const [busy, setBusy] = useState(false)
  const advReq = useRequestRef()
  const staffName = (id: string) => data?.staff.find((s) => s.id === id)?.name ?? 'Staff'

  /* ----- staff and their statutory deductions ----- */
  const [sf, setSf] = useState<StaffForm | null>(null)
  const [stat, setStat] = useState<{ kind: StatKind; label: string; basis: 'amount' | 'percent'; value: string }>({ kind: 'paye', label: '', basis: 'amount', value: '' })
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
  async function addStatutory() {
    if (!sf?.id) return
    const r = firstError(qtySchema, stat.value)
    if (r.error) return toast(r.error, 'error')
    if (stat.basis === 'percent' && Number(r.data) > 100) return toast('A percentage cannot be more than 100', 'error')
    if (/[<>]/.test(stat.label)) return toast('The label cannot contain < or >', 'error')
    try {
      await q(supabase().from('staff_statutory').insert({ staff_id: sf.id, kind: stat.kind, label: stat.label.trim(),
        amount: stat.basis === 'amount' ? r.data : null, percent: stat.basis === 'percent' ? r.data : null }))
      setStat({ ...stat, label: '', value: '' }); toast('Added. It is taken from the next pay run.'); reload()
    } catch (e) { toast(errorText(e), 'error') }
  }
  async function toggleStatutory(t: Statutory) {
    try { await q(supabase().from('staff_statutory').update({ active: !t.active }).eq('id', t.id)); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  async function deleteStatutory(t: Statutory) {
    if (!window.confirm(`Remove ${STAT[t.kind]}${t.label ? ' (' + t.label + ')' : ''}? Pay runs already approved keep what they took.`)) return
    try { await q(supabase().from('staff_statutory').delete().eq('id', t.id)); reload() } catch (e) { toast(errorText(e), 'error') }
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
  const [ded, setDed] = useState<{ staff_id: string; kind: DedKind; reason: string; amount: string } | null>(null)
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
    if (!window.confirm(`Delete the ${KIND[d.kind].toLowerCase()} deduction of ${naira(d.amount)} for ${staffName(d.staff_id)}?`)) return
    try { await q(supabase().from('staff_deductions').delete().eq('id', d.id)); toast('Deduction deleted'); reload() } catch (e) { toast(errorText(e), 'error') }
  }

  /* ----- attendance ----- */
  const [attMonth, setAttMonth] = useState(today().slice(0, 7))
  const att = useLoad(() => q<Month>(supabase().rpc('attendance_month', { p_month: attMonth + '-01' })), [attMonth])
  const [fix, setFix] = useState<{ staff_id: string; day: string; present: boolean; pay: boolean; note: string } | null>(null)
  const [person, setPerson] = useState<MonthStaff | null>(null)
  async function saveFix() {
    if (!fix) return
    if (!fix.staff_id || !fix.day) return toast('Choose the staff member and the day', 'error')
    if (/[<>]/.test(fix.note)) return toast('The note cannot contain < or >', 'error')
    setBusy(true)
    try {
      await q(supabase().rpc('correct_attendance', { p_staff: fix.staff_id, p_day: fix.day, p_present: fix.present, p_pay_transport: fix.pay, p_note: fix.note.trim() }))
      toast('Attendance updated'); setFix(null); setPerson(null); att.reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }

  /* ----- pay runs ----- */
  const [month, setMonth] = useState(today().slice(0, 7))
  const [run, setRun] = useState<PayRun | null>(null)
  const [lines, setLines] = useState<PayRunLine[]>([])
  const [slip, setSlip] = useState<PayRunLine | null>(null)
  // The database works out each person's advances, deductions and statutory deductions, what waits, and what is owed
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
    if (!run || !window.confirm('Approve this pay run? The amounts are fixed and you can then record each payment (cash, transfer or cheque).')) return
    setBusy(true)
    try {
      await q(supabase().rpc('approve_pay_run', { p_run: run.id, p_account: 'bank' }))
      toast('Pay run approved. Now record what you pay each person.'); setRun({ ...run, status: 'approved', pay_date: today() }); await loadLines(run.id); reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function deleteRun() {
    if (!run || !window.confirm('Delete this draft pay run?')) return
    try { await q(supabase().from('pay_runs').delete().eq('id', run.id)); setRun(null); reload() } catch (e) { toast(errorText(e), 'error') }
  }
  const totalNet = lines.reduce((s, l) => s + Number(l.net), 0)
  const totalOwed = lines.reduce((s, l) => s + Number(l.owed ?? 0), 0)

  /* ----- salary payments and cheques ----- */
  const payReq = useRequestRef()
  const [pay, setPay] = useState<{ line: PayRunLine; method: SalaryPayment['method']; amount: string; date: string; reference: string; cheque_no: string; bank: string; cheque_date: string } | null>(null)
  async function savePayment() {
    if (!pay || !run) return
    const r = firstError(qtySchema, pay.amount)
    if (r.error) return toast(r.error, 'error')
    if (pay.method === 'cheque' && (!pay.cheque_no.trim() || !pay.cheque_date)) return toast('Enter the cheque number and the date written on it', 'error')
    if (/[<>]/.test(pay.reference + pay.cheque_no + pay.bank)) return toast('The details cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_run: run.id, p_staff: pay.line.staff_id, p_method: pay.method, p_amount: r.data, p_paid_on: pay.date,
        p_reference: pay.reference.trim(), p_cheque_no: pay.cheque_no.trim(), p_bank: pay.bank.trim(), p_cheque_date: pay.method === 'cheque' ? pay.cheque_date : null }
      await q(supabase().rpc('record_salary_payment', { ...details, p_ref: payReq.refFor(details) }))
      payReq.reset()
      toast(pay.method === 'cheque' ? 'Cheque recorded. Mark it cleared under Payments when the bank pays it.' : 'Payment recorded')
      setPay(null); await loadLines(run.id)
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function payEveryone(method: 'cash' | 'transfer') {
    if (!run || !window.confirm(`Record ${naira(totalOwed)} paid to everyone still owed, by ${method}, today?`)) return
    setBusy(true)
    try {
      const n = await q<number>(supabase().rpc('pay_all_salaries', { p_run: run.id, p_method: method }))
      toast(`${n} payment${n === 1 ? '' : 's'} recorded`); await loadLines(run.id)
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  async function removePayment(y: SalaryPayment) {
    if (!run || !window.confirm(`Remove this ${METHOD[y.method].toLowerCase()} payment of ${naira(y.amount)}? Only do this if it was typed by mistake.`)) return
    try { await q(supabase().from('salary_payments').delete().eq('id', y.id)); toast('Payment removed'); await loadLines(run.id) } catch (e) { toast(errorText(e), 'error') }
  }
  const pays = useLoad(async () => {
    const [cheques, statutory] = await Promise.all([q<Cheque[]>(supabase().rpc('salary_cheques')), q<StatOwed[]>(supabase().rpc('statutory_owed'))])
    return { cheques, statutory }
  })
  const [chq, setChq] = useState<{ c: Cheque; status: 'cleared' | 'bounced' | 'cancelled'; date: string } | null>(null)
  async function saveCheque() {
    if (!chq) return
    setBusy(true)
    try {
      await q(supabase().rpc('set_cheque_status', { p_payment: chq.c.id, p_status: chq.status, p_on: chq.date }))
      toast(chq.status === 'cleared' ? 'Marked cleared' : `Marked ${chq.status}. ${chq.c.staff} is owed this amount again.`); setChq(null); pays.reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  const remReq = useRequestRef()
  const [rem, setRem] = useState<{ kind: StatKind; amount: string; date: string; account: Account; reference: string } | null>(null)
  async function saveRemittance() {
    if (!rem) return
    const r = firstError(qtySchema, rem.amount)
    if (r.error) return toast(r.error, 'error')
    if (/[<>]/.test(rem.reference)) return toast('The reference cannot contain < or >', 'error')
    setBusy(true)
    try {
      const details = { p_kind: rem.kind, p_amount: r.data, p_paid_on: rem.date, p_account: rem.account, p_reference: rem.reference.trim() }
      await q(supabase().rpc('record_remittance', { ...details, p_ref: remReq.refFor(details) }))
      remReq.reset(); toast('Remittance recorded'); setRem(null); pays.reload()
    } catch (e) { toast(errorText(e), 'error') } finally { setBusy(false) }
  }
  const waitingCheques = (pays.data?.cheques ?? []).filter((c) => c.status === 'issued')

  return (
    <>
      <PageTitle title="Payroll" hint="Staff, attendance and transport, advances, deductions, monthly pay and how it was paid." />
      <Segmented value={tab} onChange={setTab} options={[{ value: 'runs', label: 'Pay runs' }, { value: 'attendance', label: 'Attendance' }, { value: 'staff', label: 'Staff' },
        { value: 'advances', label: 'Advances' }, { value: 'deductions', label: 'Deductions' }, { value: 'payments', label: `Payments${waitingCheques.length ? ' (' + waitingCheques.length + ')' : ''}` }]} />
      <div className="mt-4">
        <Loaded loading={loading} error={error} reload={reload}>
          {tab === 'staff' ? (
            <>
              <Button className="mb-3" onClick={() => setSf({ name: '', job_title: '', phone: '', pay_type: 'monthly', rate: '', active: true, transport_daily: '0', meal_limit: '1300' })}>+ Add staff</Button>
              {data?.staff.length ? <div className="grid gap-2 md:grid-cols-2">{data.staff.map((s) => {
                const st = data.statutory.filter((t) => t.staff_id === s.id && t.active)
                return (
                  <Card key={s.id} className={s.active ? '' : 'opacity-60'} onClick={() => setSf({ id: s.id, name: s.name, job_title: s.job_title, phone: s.phone, pay_type: s.pay_type, rate: String(s.rate), active: s.active, transport_daily: String(s.transport_daily ?? 0), meal_limit: String(s.meal_limit ?? 1300) })}>
                    <div className="flex justify-between gap-2"><p className="font-semibold">{s.name}</p><p className="tabular font-bold">{naira(s.rate)}<span className="text-xs font-normal text-neutral-500"> /{s.pay_type === 'monthly' ? 'month' : 'day'}</span></p></div>
                    <p className="text-sm text-neutral-600">{s.job_title || 'No job title'}{!s.active ? ' · inactive' : ''}</p>
                    <p className="tabular text-xs text-neutral-600">Transport {naira(s.transport_daily)} a day present · free meal up to {naira(s.meal_limit)} a day{st.length ? ' · ' + st.map((t) => t.kind.toUpperCase()).join(', ') : ''}</p>
                  </Card>)
              })}</div> : <Empty>No staff yet. Add the people you pay.</Empty>}
            </>
          ) : tab === 'attendance' ? (
            <Loaded loading={att.loading} error={att.error} reload={att.reload}>
              <Card className="mb-3 flex flex-wrap items-end gap-3">
                <Field label="Month"><Input type="month" value={attMonth} onChange={(e) => e.target.value && setAttMonth(e.target.value)} /></Field>
                <Button variant="secondary" onClick={() => setFix({ staff_id: '', day: today(), present: true, pay: false, note: '' })}>Correct a day</Button>
              </Card>
              <p className="mb-2 text-sm text-neutral-600">The cashier marks who came and completed the shift at Close Shift, and pays their transport from the till. {att.data ? <>The shop opened on <b>{att.data.days_open}</b> day{att.data.days_open === 1 ? '' : 's'} this month.</> : null} Base salaries are paid in full; transport and meals are already given daily.</p>
              {att.data?.staff.length ? (
                <div className="space-y-2">{att.data.staff.map((m) => (
                  <Card key={m.id} onClick={() => setPerson(m)} className="flex items-center justify-between gap-2">
                    <div className="min-w-0"><p className="font-semibold">{m.name}</p>
                      <p className="text-sm text-neutral-600">{m.present} present · {m.absent} absent</p></div>
                    <div className="tabular text-right text-sm"><p>Transport {naira(m.transport)}</p><p className="text-neutral-600">Meals {naira(m.meals)}</p></div>
                  </Card>))}</div>
              ) : <Empty>No attendance recorded this month.</Empty>}
            </Loaded>
          ) : tab === 'deductions' ? (
            <>
              <p className="mb-2 text-sm text-neutral-600">Money to take from a staff member&apos;s pay: infractions, damage to equipment or property, late coming, other punishments or anything else. Each is taken from the next pay run, oldest first. If it is more than what is left of that month&apos;s pay, the rest waits for the following month.</p>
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
          ) : tab === 'payments' ? (
            <Loaded loading={pays.loading} error={pays.error} reload={pays.reload}>
              <h2 className="mb-2 font-bold">Salary cheques</h2>
              <p className="mb-2 text-sm text-neutral-600">A cheque counts as paid to the staff member when you give it, but the money leaves the bank only when you mark it cleared. A post-dated cheque cannot be marked cleared before its date. If it bounces or is cancelled, the person is owed that amount again on the pay run.</p>
              {pays.data?.cheques.length ? <div className="space-y-2">{pays.data.cheques.map((c) => (
                <Card key={c.id}>
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <p className="font-semibold">{c.staff} · {monthLabel(c.period)}</p>
                      <p className="text-sm text-neutral-600">Cheque {c.cheque_no}{c.bank ? ' · ' + c.bank : ''} · given {dateOnly(c.paid_on)}</p>
                      <p className={`text-sm ${c.post_dated && c.status === 'issued' ? 'font-semibold text-amber-800' : 'text-neutral-600'}`}>Dated {dateOnly(c.cheque_date)}{c.post_dated ? ' (post-dated)' : ''}{c.status_on ? ` · ${CHEQUE[c.status].toLowerCase()} ${dateOnly(c.status_on)}` : ''}</p>
                    </div>
                    <div className="text-right"><p className="tabular font-bold">{naira(c.amount)}</p>
                      <Badge tone={c.status === 'cleared' ? 'good' : c.status === 'issued' ? 'warn' : 'bad'}>{CHEQUE[c.status]}</Badge></div>
                  </div>
                  {c.status === 'issued' ? (
                    <div className="mt-2 flex flex-wrap gap-2">
                      <Button size="sm" onClick={() => setChq({ c, status: 'cleared', date: today() < c.cheque_date ? c.cheque_date : today() })} disabled={today() < c.cheque_date}>Cleared</Button>
                      <Button size="sm" variant="secondary" onClick={() => setChq({ c, status: 'bounced', date: today() })}>Bounced</Button>
                      <Button size="sm" variant="secondary" onClick={() => setChq({ c, status: 'cancelled', date: today() })}>Cancelled</Button>
                    </div>
                  ) : null}
                </Card>))}</div> : <Empty>No salary cheques.</Empty>}
              <h2 className="mb-2 mt-6 font-bold">PAYE, pension and other statutory deductions</h2>
              <p className="mb-2 text-sm text-neutral-600">Taken from salaries only for staff who have one set (under Staff). What you hold is owed to the government until you record paying it.</p>
              {pays.data?.statutory.length ? <div className="space-y-2">{pays.data.statutory.map((t) => (
                <Card key={t.kind} className="tabular flex items-center justify-between gap-2">
                  <div><p className="font-semibold">{STAT[t.kind]}</p><p className="text-sm text-neutral-600">Taken from salaries {naira(t.withheld)} · paid {naira(t.remitted)}</p></div>
                  <p className={`font-bold ${Number(t.owed) > 0 ? 'text-wrap' : ''}`}>{naira(t.owed)} owed</p>
                </Card>))}</div> : <Empty>None yet. Nothing is taken until you set a statutory deduction for a staff member.</Empty>}
              <Button className="mt-3" variant="secondary" onClick={() => setRem({ kind: 'paye', amount: '', date: today(), account: 'bank', reference: '' })}>+ Record payment to government</Button>
            </Loaded>
          ) : (
            <>
              <Card className="mb-3 flex flex-wrap items-end gap-3">
                <Field label="Month"><Input type="month" value={month} onChange={(e) => e.target.value && setMonth(e.target.value)} /></Field>
                <Button busy={busy} onClick={createRun} disabled={!data?.staff.some((s) => s.active)}>Start pay run</Button>
                {!data?.staff.some((s) => s.active) ? <p className="text-sm text-neutral-600">Add staff first.</p> : null}
              </Card>
              {data?.runs.length ? <div className="space-y-2">{data.runs.map((r) => (
                <Card key={r.id} onClick={() => openRun(r)} className="flex items-center justify-between">
                  <div><p className="font-semibold">{monthLabel(r.period_month)}</p>{r.pay_date ? <p className="text-sm text-neutral-600">Approved {dateOnly(r.pay_date)}</p> : null}</div>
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
            <Field label={sf.pay_type === 'monthly' ? 'Base salary per month (₦)' : 'Pay per day (₦)'}><NumberInput value={sf.rate} onChange={(e) => setSf({ ...sf, rate: num(e.target.value) })} /></Field>
            <Field label="Transport per day present (₦)" hint="Paid from the till at Close Shift"><NumberInput value={sf.transport_daily} onChange={(e) => setSf({ ...sf, transport_daily: num(e.target.value) })} /></Field>
            <Field label="Free meal per day, up to (₦)" hint="At menu prices"><NumberInput value={sf.meal_limit} onChange={(e) => setSf({ ...sf, meal_limit: num(e.target.value) })} /></Field>
          </div>
          <Toggle label="Active (included in pay runs and attendance)" checked={sf.active} onChange={(v) => setSf({ ...sf, active: v })} />
          {sf.id ? (
            <div className="space-y-2 rounded-xl border border-neutral-200 p-3">
              <p className="text-sm font-semibold">Statutory deductions (PAYE, pension, NHF, NHIS)</p>
              <p className="text-xs text-neutral-600">Leave empty until you start paying them. Each one entered is taken from every pay run after this.</p>
              {data?.statutory.filter((t) => t.staff_id === sf.id).map((t) => (
                <div key={t.id} className="flex items-center justify-between gap-2 text-sm">
                  <span className={t.active ? '' : 'text-neutral-400 line-through'}>{STAT[t.kind]}{t.label ? ` (${t.label})` : ''}: <b className="tabular">{t.amount != null ? naira(t.amount) + ' a month' : t.percent + '% of pay'}</b></span>
                  <span className="flex gap-2"><button type="button" className="text-xs font-semibold underline" onClick={() => toggleStatutory(t)}>{t.active ? 'Pause' : 'Resume'}</button>
                    <button type="button" className="text-xs font-semibold text-wrap underline" onClick={() => deleteStatutory(t)}>Remove</button></span>
                </div>
              ))}
              <div className="grid grid-cols-2 gap-2">
                <Select value={stat.kind} onChange={(e) => setStat({ ...stat, kind: e.target.value as StatKind })} aria-label="Kind">{(Object.keys(STAT) as StatKind[]).map((k) => <option key={k} value={k}>{STAT[k]}</option>)}</Select>
                <Input value={stat.label} onChange={(e) => setStat({ ...stat, label: e.target.value })} maxLength={60} placeholder="Label (optional)" aria-label="Label" />
                <Select value={stat.basis} onChange={(e) => setStat({ ...stat, basis: e.target.value as 'amount' | 'percent' })} aria-label="Basis"><option value="amount">₦ per month</option><option value="percent">% of pay</option></Select>
                <NumberInput value={stat.value} onChange={(e) => setStat({ ...stat, value: num(e.target.value) })} placeholder={stat.basis === 'amount' ? '2000' : '8'} aria-label="Value" />
              </div>
              <Button size="sm" variant="secondary" onClick={addStatutory}>Add</Button>
            </div>
          ) : <p className="text-xs text-neutral-600">Save the staff member first to add PAYE, pension or other statutory deductions.</p>}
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
          <Field label="What kind"><Select value={ded.kind} onChange={(e) => setDed({ ...ded, kind: e.target.value as DedKind })}>
            {(['infraction', 'damage', 'lateness', 'punishment', 'other'] as DedKind[]).map((k) => <option key={k} value={k}>{KIND[k]}</option>)}</Select></Field>
          <Field label="What for?"><Input value={ded.reason} onChange={(e) => setDed({ ...ded, reason: e.target.value })} maxLength={200}
            placeholder={ded.kind === 'lateness' ? 'Late four days this month' : ded.kind === 'damage' ? 'Broke two plates' : ded.kind === 'infraction' ? 'Left the kitchen unattended' : ded.kind === 'punishment' ? 'Rude to a customer' : 'Shortage at closing, 22 Nov'} /></Field>
          <Field label="Amount to deduct (₦)"><NumberInput value={ded.amount} onChange={(e) => setDed({ ...ded, amount: e.target.value })} /></Field>
        </>) : null}
      </Modal>

      <Modal open={!!person} onClose={() => setPerson(null)} title={person ? `${person.name}: ${monthLabel(attMonth + '-01')}` : ''}>
        {person ? (<>
          <p className="tabular text-sm">{person.present} present · {person.absent} absent · transport {naira(person.transport)} · meals {naira(person.meals)}</p>
          {Object.keys(person.days).length ? <ul className="divide-y divide-neutral-100 text-sm">{Object.entries(person.days).sort(([a], [b]) => b.localeCompare(a)).map(([d, v]) => (
            <li key={d} className="flex items-center justify-between gap-2 py-2">
              <span>{dateOnly(d)}{v.note ? <span className="block text-xs text-neutral-600">{v.note}</span> : null}</span>
              <span className="flex items-center gap-2">{v.present ? <Badge tone="good">Present{Number(v.transport) ? ' · ' + naira(v.transport) : ''}</Badge> : <Badge tone="warn">Absent</Badge>}
                <button type="button" className="text-xs font-semibold underline" onClick={() => setFix({ staff_id: person.id, day: d, present: !v.present, pay: false, note: '' })}>Change</button></span>
            </li>))}</ul> : <Empty>No days recorded.</Empty>}
        </>) : null}
      </Modal>

      <Modal open={!!fix} onClose={() => setFix(null)} title="Correct attendance" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveFix}>Save</Button>}>
        {fix ? (<>
          <Field label="Staff member"><Select value={fix.staff_id} onChange={(e) => setFix({ ...fix, staff_id: e.target.value })}><option value="">Choose</option>{data?.staff.filter((s) => s.active).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</Select></Field>
          <Field label="Day"><Input type="date" value={fix.day} max={today()} onChange={(e) => setFix({ ...fix, day: e.target.value })} /></Field>
          <Segmented value={fix.present ? 'yes' : 'no'} onChange={(v) => setFix({ ...fix, present: v === 'yes' })} options={[{ value: 'yes', label: 'Present, completed the shift' }, { value: 'no', label: 'Absent' }]} />
          {fix.present ? <Toggle label="I paid their transport myself (it was not paid from the till)" checked={fix.pay} onChange={(v) => setFix({ ...fix, pay: v })} /> : null}
          <p className="text-xs text-neutral-600">Transport already paid from the till stays recorded, because that money has left the till. To recover it, record a deduction.</p>
          <Field label="Note"><Input value={fix.note} onChange={(e) => setFix({ ...fix, note: e.target.value })} maxLength={200} placeholder="Forgot to mark at closing" /></Field>
        </>) : null}
      </Modal>

      <Modal open={!!run} onClose={() => setRun(null)} title={run ? `Pay run: ${monthLabel(run.period_month)}` : ''}
        footer={run?.status === 'draft' ? (<>
          <Button variant="secondary" onClick={deleteRun}>Delete</Button>
          <Button className="flex-1" busy={busy} onClick={approve}>Approve · {naira(totalNet)}</Button>
        </>) : run?.status === 'approved' && totalOwed > 0 ? (<>
          <Button variant="secondary" busy={busy} onClick={() => payEveryone('transfer')}>Pay all by transfer</Button>
          <Button className="flex-1" busy={busy} onClick={() => payEveryone('cash')}>Pay all {naira(totalOwed)} in cash</Button>
        </>) : undefined}>
        {run?.status === 'draft' ? <p className="text-sm text-neutral-600">Adjust pay or bonus, then approve. Advances, deductions and statutory deductions are taken automatically; anything that does not fit in this month&apos;s pay waits for next month. Daily-paid staff are counted on the days marked present.</p>
          : <p className="text-sm text-neutral-600">Record each payment as you make it: cash, transfer or cheque, all at once or in parts.</p>}
        {lines.map((l) => (
          <Card key={l.id}>
            <div className="flex items-center justify-between"><p className="font-semibold">{l.staff_name}</p><div className="text-right"><p className="text-xs text-neutral-600">{run?.status === 'approved' ? 'Still owed' : 'Balance to pay'}</p><p className="tabular text-lg font-bold">{naira(run?.status === 'approved' ? Number(l.owed ?? 0) : l.net)}</p></div></div>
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
            {run?.status === 'approved' ? (<>
              {l.payments?.length ? <ul className="mt-2 space-y-1 text-sm">{l.payments.map((y) => (
                <li key={y.id} className="flex items-center justify-between gap-2">
                  <span>{dateOnly(y.paid_on)} · {METHOD[y.method]}{y.method === 'cheque' ? ` ${y.cheque_no}${y.cheque_date && y.cheque_date > y.paid_on ? ', dated ' + dateOnly(y.cheque_date) : ''}` : y.reference ? ` (${y.reference})` : ''}
                    {y.method === 'cheque' ? <> <Badge tone={y.status === 'cleared' ? 'good' : y.status === 'issued' ? 'warn' : 'bad'}>{CHEQUE[y.status]}</Badge></> : null}
                    {['paid', 'issued'].includes(y.status) ? <button type="button" className="ml-2 text-xs font-semibold text-wrap underline" onClick={() => removePayment(y)}>Remove</button> : null}</span>
                  <span className={`tabular ${['bounced', 'cancelled'].includes(y.status) ? 'line-through' : ''}`}>{naira(y.amount)}</span>
                </li>))}</ul> : null}
              <div className="mt-2 flex flex-wrap gap-2">
                {Number(l.owed ?? 0) > 0 ? <Button size="sm" onClick={() => setPay({ line: l, method: 'cash', amount: String(l.owed), date: today(), reference: '', cheque_no: '', bank: '', cheque_date: today() })}>Record payment</Button> : <Badge tone="good">Paid in full</Badge>}
                <Button variant="secondary" size="sm" onClick={() => { setSlip(l); setTimeout(() => window.print(), 100) }}>Print payslip</Button>
              </div>
            </>) : null}
          </Card>
        ))}
        {run && !lines.length ? <Empty>No staff on this pay run.</Empty> : null}
      </Modal>

      <Modal open={!!pay} onClose={() => setPay(null)} title={pay ? `Pay ${pay.line.staff_name}` : ''} footer={<Button className="flex-1" size="lg" busy={busy} onClick={savePayment}>Record {pay ? naira(Number(pay.amount || 0)) : ''}</Button>}>
        {pay ? (<>
          <p className="tabular text-sm">Still owed: <b>{naira(pay.line.owed)}</b></p>
          <Segmented value={pay.method} onChange={(v) => setPay({ ...pay, method: v })} options={[{ value: 'cash', label: 'Cash' }, { value: 'transfer', label: 'Transfer' }, { value: 'cheque', label: 'Cheque' }]} />
          <div className="grid grid-cols-2 gap-3">
            <Field label="Amount (₦)" hint="Less than owed = part payment"><NumberInput value={pay.amount} onChange={(e) => setPay({ ...pay, amount: num(e.target.value) })} /></Field>
            <Field label={pay.method === 'cheque' ? 'Date given' : 'Date paid'}><Input type="date" value={pay.date} max={today()} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></Field>
          </div>
          {pay.method === 'transfer' ? <Field label="Transfer reference (optional)"><Input value={pay.reference} onChange={(e) => setPay({ ...pay, reference: e.target.value })} maxLength={80} /></Field> : null}
          {pay.method === 'cheque' ? (<>
            <div className="grid grid-cols-2 gap-3">
              <Field label="Cheque number"><Input value={pay.cheque_no} onChange={(e) => setPay({ ...pay, cheque_no: e.target.value })} maxLength={30} /></Field>
              <Field label="Bank"><Input value={pay.bank} onChange={(e) => setPay({ ...pay, bank: e.target.value })} maxLength={60} placeholder="e.g. GTBank" /></Field>
            </div>
            <Field label="Date written on the cheque" hint={pay.cheque_date > pay.date ? 'Post-dated: it can only be cashed from this date' : 'Can be cashed now'}><Input type="date" value={pay.cheque_date} onChange={(e) => setPay({ ...pay, cheque_date: e.target.value })} /></Field>
          </>) : null}
        </>) : null}
      </Modal>

      <Modal open={!!chq} onClose={() => setChq(null)} title={chq ? `Cheque ${chq.c.cheque_no}: ${chq.status}` : ''} footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveCheque}>Mark {chq?.status}</Button>}>
        {chq ? (<>
          <p className="text-sm">{chq.c.staff} · <b className="tabular">{naira(chq.c.amount)}</b> · dated {dateOnly(chq.c.cheque_date)}</p>
          <Field label={chq.status === 'cleared' ? 'Date the bank paid it' : 'Date'}><Input type="date" value={chq.date} min={chq.status === 'cleared' ? chq.c.cheque_date : chq.c.paid_on} max={today()} onChange={(e) => setChq({ ...chq, date: e.target.value })} /></Field>
          {chq.status !== 'cleared' ? <p className="text-sm text-neutral-600">{chq.c.staff} will be owed {naira(chq.c.amount)} again on the pay run, to pay another way.</p> : null}
        </>) : null}
      </Modal>

      <Modal open={!!rem} onClose={() => setRem(null)} title="Payment to government" footer={<Button className="flex-1" size="lg" busy={busy} onClick={saveRemittance}>Record payment</Button>}>
        {rem ? (<>
          <Field label="For"><Select value={rem.kind} onChange={(e) => setRem({ ...rem, kind: e.target.value as StatKind })}>{(Object.keys(STAT) as StatKind[]).map((k) => <option key={k} value={k}>{STAT[k]}</option>)}</Select></Field>
          <div className="grid grid-cols-2 gap-3">
            <Field label="Amount (₦)"><NumberInput value={rem.amount} onChange={(e) => setRem({ ...rem, amount: num(e.target.value) })} /></Field>
            <Field label="Date paid"><Input type="date" value={rem.date} max={today()} onChange={(e) => setRem({ ...rem, date: e.target.value })} /></Field>
          </div>
          <Field label="Paid from"><Select value={rem.account} onChange={(e) => setRem({ ...rem, account: e.target.value as Account })}><option value="bank">Bank</option><option value="cash">Cash</option></Select></Field>
          <Field label="Receipt or reference (optional)"><Input value={rem.reference} onChange={(e) => setRem({ ...rem, reference: e.target.value })} maxLength={80} /></Field>
        </>) : null}
      </Modal>

      {slip && run ? (
        <PrintArea page="a4">
          <div style={{ fontFamily: 'Arial, sans-serif', color: '#000', maxWidth: '150mm' }}>
            <h1 style={{ fontSize: '20px', fontWeight: 800 }}>{data?.biz.business_name}</h1>
            <h2 style={{ fontSize: '16px', fontWeight: 700, marginBottom: '10px' }}>Payslip: {monthLabel(run.period_month)}</h2>
            <p>Staff: <b>{slip.staff_name}</b></p>
            <p style={{ marginBottom: '10px' }}>Days present: {slip.days_present}</p>
            {([['Pay', slip.gross], ['Bonus', slip.bonus]] as [string, number][]).filter(([k, v]) => k === 'Pay' || Number(v) > 0).concat(
              (slip.statutory_detail ?? []).map((t) => [`Less: ${STAT[t.kind]}${t.label ? ` (${t.label})` : ''}${t.percent ? `, ${t.percent}%` : ''}`, -t.amount] as [string, number]),
              (slip.items ?? []).filter((i) => i.included).map((i) => [`Less: ${KIND[i.item].toLowerCase()}${i.reason ? ` (${i.reason})` : ''}, ${dateOnly(i.date)}`, -i.amount] as [string, number]),
            ).map(([k, v], n) => (
              <div key={n} style={{ display: 'flex', justifyContent: 'space-between', borderBottom: '1px solid #ccc', padding: '6px 0' }}><span>{k}</span><span>{naira(Number(v), true)}</span></div>
            ))}
            <div style={{ display: 'flex', justifyContent: 'space-between', padding: '8px 0', fontWeight: 800, fontSize: '16px' }}><span>Net salary</span><span>{naira(slip.net, true)}</span></div>
            {(slip.payments ?? []).filter((y) => ['paid', 'issued', 'cleared'].includes(y.status)).map((y) => (
              <div key={y.id} style={{ display: 'flex', justifyContent: 'space-between', padding: '3px 0' }}><span>Paid {dateOnly(y.paid_on)} by {METHOD[y.method].toLowerCase()}{y.method === 'cheque' ? ` no. ${y.cheque_no}, dated ${y.cheque_date ? dateOnly(y.cheque_date) : ''}` : ''}</span><span>{naira(y.amount, true)}</span></div>
            ))}
            {Number(slip.owed ?? 0) > 0 ? <div style={{ display: 'flex', justifyContent: 'space-between', padding: '3px 0', fontWeight: 700 }}><span>Still to be paid</span><span>{naira(slip.owed, true)}</span></div> : null}
            <p style={{ marginTop: '10px', fontSize: '12px' }}>Also given during the month (not part of the salary above): transport {naira(slip.transport, true)}, free meals {naira(slip.meals, true)}.</p>
            <p style={{ marginTop: '30px' }}>Received by: ______________________ Date: ____________</p>
            <p style={{ marginTop: '24px', fontSize: '10px' }}>{POWERED_BY}. {SUPPORT_LINE}.</p>
          </div>
        </PrintArea>
      ) : null}
    </>
  )
}

/** Pay + bonus, statutory deductions, each advance and deduction taken, the balance, what waits, and what was given daily */
function PaySum({ line }: { line: PayRunLine }) {
  const items: PayItem[] = line.items ?? []
  const taken = items.filter((i) => i.included)
  const waiting = items.filter((i) => !i.included)
  return (
    <div className="tabular mt-2 space-y-0.5 text-sm">
      <div className="flex justify-between"><span>Pay</span><span>{naira(line.gross)}</span></div>
      {Number(line.bonus) ? <div className="flex justify-between"><span>Bonus</span><span>{naira(line.bonus)}</span></div> : null}
      {(line.statutory_detail ?? []).map((t, n) => (
        <div key={'s' + n} className="flex justify-between gap-2 text-wrap"><span className="min-w-0 truncate">Less {STAT[t.kind]}{t.percent ? ` (${t.percent}%)` : ''}</span><span className="whitespace-nowrap">−{naira(t.amount)}</span></div>
      ))}
      {taken.map((i) => (
        <div key={i.id} className="flex justify-between gap-2 text-wrap"><span className="min-w-0 truncate">Less {KIND[i.item].toLowerCase()}{i.reason ? `: ${i.reason}` : ''}</span><span className="whitespace-nowrap">−{naira(i.amount)}</span></div>
      ))}
      <div className="flex justify-between border-t border-neutral-200 pt-1 font-bold"><span>Net salary</span><span>{naira(line.net)}</span></div>
      {waiting.length ? <p className="text-xs text-amber-800">Waits for next month (more than this month&apos;s pay): {waiting.map((i) => `${KIND[i.item].toLowerCase()} ${naira(i.amount)}`).join(', ')}</p> : null}
      <p className="text-xs text-neutral-600">{line.days_present} day{line.days_present === 1 ? '' : 's'} present · transport paid daily {naira(line.transport)} · free meals {naira(line.meals)} (already given, not in the net salary)</p>
    </div>
  )
}
