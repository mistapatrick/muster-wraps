-- =====================================================================
-- Update 12 (14 Dec 2026): payroll for daily attendance, transport, staff meals, statutory deductions,
-- and salary payments by cash, transfer or cheque.
-- Run 12, 13 and 14 first. Run this once in the Supabase SQL Editor; running it again does no harm.
--
--  * Attendance: at Close Shift the cashier ticks who came and completed the shift. Each one is paid the day's
--    transport from the till, and the till's expected cash allows for it. The owner can correct any day.
--  * Staff meal: a free meal at the till, up to each person's daily limit (N1,300 to start) at menu prices.
--  * Statutory deductions (PAYE, pension, NHF, NHIS, other) per staff member: nothing is taken until one is entered.
--  * Deductions can now also be for late coming or another punishment.
--  * Salaries are paid after approval, in parts if needed, by cash, transfer or cheque (post-dated cheques too).
--    A cheque leaves the bank only when marked cleared; a bounced or cancelled cheque is owed again.
--  * Pay runs approved before today are recorded as paid in full on their pay date, exactly as the books showed them.
-- =====================================================================
begin;

-- ---------- new columns ----------
alter table public.staff add column if not exists transport_daily numeric(12,2) not null default 0 check (transport_daily >= 0);
alter table public.staff add column if not exists meal_limit numeric(12,2) not null default 1300 check (meal_limit >= 0);
alter table public.sales add column if not exists staff_meal boolean not null default false;
alter table public.pay_run_lines add column if not exists statutory numeric(12,2) not null default 0 check (statutory >= 0);
alter table public.pay_run_lines add column if not exists statutory_detail jsonb not null default '[]'::jsonb;
alter table public.pay_run_lines add column if not exists transport numeric(12,2) not null default 0;
alter table public.pay_run_lines add column if not exists meals numeric(12,2) not null default 0;
alter table public.pay_run_lines add column if not exists days_present int not null default 0;
-- net now also takes off statutory deductions (zero until any are set, so every existing figure stays the same)
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'pay_run_lines'
                  and column_name = 'net' and generation_expression like '%statutory%') then
    drop view if exists private.cash_events;   -- uses net; made again further down
    alter table public.pay_run_lines drop column net;
    alter table public.pay_run_lines add column net numeric(12,2) generated always as (gross + bonus - advances - deductions - statutory) stored;
  end if;
end $$;
-- deductions: add late coming and other punishments
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.staff_deductions'::regclass and contype = 'c'
            and pg_get_constraintdef(oid) like '%infraction%' loop
    execute format('alter table public.staff_deductions drop constraint %I', c);
  end loop;
  alter table public.staff_deductions add constraint staff_deductions_kind_check
    check (kind in ('infraction','damage','lateness','punishment','other'));
end $$;

-- ---------- new tables ----------
create table if not exists public.staff_statutory (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete cascade,
  kind text not null check (kind in ('paye','pension','nhf','nhis','other')),
  label text not null default '' check (char_length(label) <= 60),
  amount numeric(12,2) check (amount > 0),
  percent numeric(5,2) check (percent > 0 and percent <= 100),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint staff_statutory_basis check ((amount is null) <> (percent is null)),
  unique (staff_id, kind, label)
);

create table if not exists public.staff_attendance (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  day date not null,
  present boolean not null,
  transport_paid numeric(12,2) not null default 0 check (transport_paid >= 0),
  shift_id uuid references public.shifts(id),     -- the till shift that paid the transport (empty = paid by the owner)
  note text not null default '' check (char_length(note) <= 200),
  marked_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (staff_id, day)
);

create table if not exists public.salary_payments (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.pay_runs(id) on delete restrict,
  staff_id uuid not null references public.staff(id) on delete restrict,
  method text not null check (method in ('cash','transfer','cheque')),
  amount numeric(12,2) not null check (amount > 0),
  paid_on date not null,
  reference text not null default '' check (char_length(reference) <= 80),
  cheque_no text not null default '' check (char_length(cheque_no) <= 30),
  bank text not null default '' check (char_length(bank) <= 60),
  cheque_date date,                                   -- the date written on the cheque; later than paid_on = post-dated
  status text not null check (status in ('paid','issued','cleared','bounced','cancelled')),
  status_on date,                                     -- when the cheque cleared, bounced or was cancelled
  note text not null default '' check (char_length(note) <= 200),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  constraint salary_payments_cheque check (
    (method = 'cheque' and status <> 'paid' and cheque_no <> '' and cheque_date is not null)
    or (method <> 'cheque' and status = 'paid' and cheque_date is null)),
  constraint salary_payments_status_date check ((status in ('paid','issued')) = (status_on is null))
);

create table if not exists public.statutory_remittances (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('paye','pension','nhf','nhis','other')),
  amount numeric(12,2) not null check (amount > 0),
  paid_on date not null,
  account public.money_account not null default 'bank',
  reference text not null default '' check (char_length(reference) <= 80),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create index if not exists staff_attendance_day on public.staff_attendance (day);
create index if not exists salary_payments_run on public.salary_payments (run_id, staff_id);

-- ---------- pay runs approved before today: recorded as paid in full on their pay date, as before ----------
insert into public.salary_payments (run_id, staff_id, method, amount, paid_on, status, note)
select r.id, l.staff_id, case when r.account = 'bank' then 'transfer' else 'cash' end, l.net, r.pay_date, 'paid',
       'Recorded as paid in full when the pay run was approved (before payment tracking)'
  from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
 where r.status = 'approved' and l.net > 0
   and not exists (select 1 from public.salary_payments y where y.run_id = r.id);

-- ---------- functions ----------
drop function if exists public.create_sale(jsonb, public.pay_method, numeric, uuid, uuid, numeric, text, uuid);
create or replace function private.pay_items(p_run uuid, p_upto date)
returns table (staff_id uuid, item_id uuid, item text, item_date date, amount numeric, reason text, included boolean)
language sql stable security definer set search_path = public as $$
  with r as (select * from public.pay_runs where id = p_run),
  lines as (select l.staff_id, l.gross + l.bonus - l.statutory as pay from public.pay_run_lines l where l.run_id = p_run),
  items as (
    select a.staff_id, a.id, 'advance'::text as item, a.advance_date as d, a.amount, ''::text as reason, a.recovered_run, 0 as ord, a.created_at as at
      from public.salary_advances a
    union all
    select x.staff_id, x.id, x.kind, x.deduction_date, x.amount, x.reason, x.recovered_run, 1, x.created_at
      from public.staff_deductions x),
  cand as (
    select i.*, l.pay, r.status
      from items i join lines l on l.staff_id = i.staff_id cross join r
     where (r.status = 'approved' and i.recovered_run = r.id)
        or (r.status = 'draft' and i.recovered_run is null and i.d <= p_upto))
  select c.staff_id, c.id, c.item, c.d, c.amount, c.reason,
         c.status = 'approved' or sum(c.amount) over (partition by c.staff_id order by c.ord, c.d, c.at, c.id) <= c.pay
    from cand c
$$;

create or replace function private.refresh_pay_run(p_run uuid, p_upto date)
returns void language plpgsql security definer set search_path = public as $$
declare r public.pay_runs; v_end date;
begin
  select * into r from public.pay_runs where id = p_run;
  if not found or r.status <> 'draft' then return; end if;
  v_end := (r.period_month + interval '1 month - 1 day')::date;
  update public.pay_run_lines l set
      transport = coalesce((select sum(a.transport_paid) from public.staff_attendance a
                             where a.staff_id = l.staff_id and a.day between r.period_month and v_end), 0),
      days_present = (select count(*) from public.staff_attendance a
                       where a.staff_id = l.staff_id and a.present and a.day between r.period_month and v_end),
      meals = coalesce((select sum(x.discount) from public.sales x where x.staff_id = l.staff_id and x.staff_meal
                         and x.status <> 'void' and private.local_date(x.created_at) between r.period_month and v_end), 0),
      statutory_detail = coalesce((select jsonb_agg(jsonb_build_object('kind', t.kind, 'label', t.label,
                           'amount', coalesce(t.amount, round((l.gross + l.bonus) * t.percent / 100, 2)), 'percent', t.percent)
                           order by t.kind, t.label)
                         from public.staff_statutory t where t.staff_id = l.staff_id and t.active), '[]'::jsonb)
   where l.run_id = p_run;
  update public.pay_run_lines l
     set statutory = coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(l.statutory_detail) x), 0)
   where l.run_id = p_run;
  update public.pay_run_lines l
     set advances = coalesce((select sum(p.amount) from private.pay_items(p_run, p_upto) p
                               where p.staff_id = l.staff_id and p.included and p.item = 'advance'), 0),
         deductions = coalesce((select sum(p.amount) from private.pay_items(p_run, p_upto) p
                                 where p.staff_id = l.staff_id and p.included and p.item <> 'advance'), 0)
   where l.run_id = p_run;
end $$;

create or replace function public.create_pay_run(p_month date)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_run uuid; v_month date := date_trunc('month', p_month)::date;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if exists (select 1 from public.pay_runs where period_month = v_month) then
    raise exception 'A pay run for that month already exists';
  end if;
  insert into public.pay_runs (period_month) values (v_month) returning id into v_run;
  -- Days worked: the days marked present that month (26 if attendance was not kept). Monthly staff get the full salary.
  insert into public.pay_run_lines (run_id, staff_id, staff_name, days_worked, gross)
  select v_run, s.id, s.name, d.days, case s.pay_type when 'monthly' then s.rate else s.rate * d.days end
  from public.staff s
  cross join lateral (select case when count(*) = 0 then 26 else least(count(*) filter (where a.present), 31) end as days
                        from public.staff_attendance a
                       where a.staff_id = s.id and a.day between v_month and (v_month + interval '1 month - 1 day')::date) d
  where s.active;
  perform private.refresh_pay_run(v_run, private.today());
  return v_run;
end $$;

create or replace function private.salary_paid(p_run uuid, p_staff uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) from public.salary_payments
   where run_id = p_run and staff_id = p_staff and status in ('paid','issued','cleared')
$$;

create or replace function public.pay_run_detail(p_run uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  perform private.refresh_pay_run(p_run, private.today());
  return coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object(
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', p.item_id, 'item', p.item, 'date', p.item_date, 'amount', p.amount,
                  'reason', p.reason, 'included', p.included) order by p.included desc, p.item_date)
                  from private.pay_items(p_run, private.today()) p where p.staff_id = l.staff_id), '[]'::jsonb),
      'carried', coalesce((select sum(p.amount) from private.pay_items(p_run, private.today()) p
                            where p.staff_id = l.staff_id and not p.included), 0),
      'paid', private.salary_paid(p_run, l.staff_id),
      'owed', greatest(l.net - private.salary_paid(p_run, l.staff_id), 0),
      'payments', coalesce((select jsonb_agg(to_jsonb(y) order by y.paid_on, y.created_at)
                              from public.salary_payments y where y.run_id = p_run and y.staff_id = l.staff_id), '[]'::jsonb))
      order by l.staff_name)
    from public.pay_run_lines l where l.run_id = p_run), '[]'::jsonb);
end $$;

create or replace function public.record_salary_payment(p_run uuid, p_staff uuid, p_method text, p_amount numeric,
  p_paid_on date default null, p_reference text default '', p_cheque_no text default '', p_bank text default '',
  p_cheque_date date default null, p_note text default '', p_ref uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare r public.pay_runs; l public.pay_run_lines; v_owed numeric; v_id uuid; v_on date := coalesce(p_paid_on, private.today());
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select id into v_id from public.salary_payments where client_ref = p_ref and p_ref is not null;
  if v_id is not null then return v_id; end if;   -- the same tap sent twice
  select * into r from public.pay_runs where id = p_run for update;
  if not found then raise exception 'Pay run not found'; end if;
  if r.status <> 'approved' then raise exception 'Approve the pay run before paying salaries'; end if;
  select * into l from public.pay_run_lines where run_id = p_run and staff_id = p_staff;
  if not found then raise exception 'This staff member is not on the pay run'; end if;
  if p_method not in ('cash','transfer','cheque') then raise exception 'Choose cash, transfer or cheque'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Enter the amount paid'; end if;
  v_owed := l.net - private.salary_paid(p_run, p_staff);
  if round(p_amount, 2) > v_owed then raise exception '% is owed only %', l.staff_name, private.naira(greatest(v_owed, 0)); end if;
  if v_on < r.pay_date then raise exception 'The payment date cannot be before the pay run date (%)', to_char(r.pay_date, 'DD Mon YYYY'); end if;
  if v_on > private.today() then raise exception 'The payment date cannot be in the future'; end if;
  if p_method = 'cheque' then
    if char_length(trim(coalesce(p_cheque_no, ''))) < 1 then raise exception 'Enter the cheque number'; end if;
    if p_cheque_date is null then raise exception 'Enter the date written on the cheque'; end if;
  end if;
  insert into public.salary_payments (client_ref, run_id, staff_id, method, amount, paid_on, reference, cheque_no, bank,
                                      cheque_date, status, note)
  values (p_ref, p_run, p_staff, p_method, round(p_amount, 2), v_on, left(trim(coalesce(p_reference, '')), 80),
          case when p_method = 'cheque' then left(trim(p_cheque_no), 30) else '' end,
          left(trim(coalesce(p_bank, '')), 60),
          case when p_method = 'cheque' then p_cheque_date end,
          case when p_method = 'cheque' then 'issued' else 'paid' end, left(trim(coalesce(p_note, '')), 200))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.pay_all_salaries(p_run uuid, p_method text, p_paid_on date default null)
returns int language plpgsql security definer set search_path = public as $$
declare l record; n int := 0;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_method not in ('cash','transfer') then raise exception 'Pay everyone by cash or transfer; record cheques one by one'; end if;
  for l in select staff_id, net - private.salary_paid(p_run, staff_id) as owed from public.pay_run_lines
            where run_id = p_run order by staff_name loop
    if l.owed > 0 then
      perform public.record_salary_payment(p_run, l.staff_id, p_method, l.owed, p_paid_on);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

create or replace function public.set_cheque_status(p_payment uuid, p_status text, p_on date default null)
returns void language plpgsql security definer set search_path = public as $$
declare c public.salary_payments; v_on date := coalesce(p_on, private.today());
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into c from public.salary_payments where id = p_payment for update;
  if not found or c.method <> 'cheque' then raise exception 'Cheque not found'; end if;
  if c.status = p_status then return; end if;
  if c.status <> 'issued' then raise exception 'This cheque is already marked %', c.status; end if;
  if p_status not in ('cleared','bounced','cancelled') then raise exception 'Choose cleared, bounced or cancelled'; end if;
  if v_on < c.paid_on or v_on > private.today() then raise exception 'Choose a date between the day the cheque was issued and today'; end if;
  if p_status = 'cleared' and v_on < c.cheque_date then
    raise exception 'This cheque is dated %. It cannot clear before that date.', to_char(c.cheque_date, 'DD Mon YYYY');
  end if;
  update public.salary_payments set status = p_status, status_on = v_on where id = p_payment;
end $$;

create or replace function public.salary_cheques() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'staff', s.name, 'period', r.period_month,
      'amount', c.amount, 'cheque_no', c.cheque_no, 'bank', c.bank, 'paid_on', c.paid_on, 'cheque_date', c.cheque_date,
      'post_dated', c.cheque_date > c.paid_on, 'status', c.status, 'status_on', c.status_on, 'note', c.note)
      order by (c.status = 'issued') desc, c.cheque_date desc, c.created_at desc)
    from public.salary_payments c join public.staff s on s.id = c.staff_id join public.pay_runs r on r.id = c.run_id
   where c.method = 'cheque'), '[]'::jsonb);
end $$;

create or replace function public.statutory_owed() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('kind', k.kind, 'withheld', k.withheld, 'remitted', k.remitted,
                                                       'owed', k.withheld - k.remitted) order by k.kind)
    from (select kind, sum(withheld) as withheld, sum(remitted) as remitted from (
            select x->>'kind' as kind, (x->>'amount')::numeric as withheld, 0::numeric as remitted
              from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
              cross join lateral jsonb_array_elements(l.statutory_detail) x where r.status = 'approved'
            union all
            select kind, 0, amount from public.statutory_remittances) u group by kind) k), '[]'::jsonb);
end $$;

create or replace function public.record_remittance(p_kind text, p_amount numeric, p_paid_on date default null,
  p_account public.money_account default 'bank', p_reference text default '', p_ref uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_on date := coalesce(p_paid_on, private.today());
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select id into v_id from public.statutory_remittances where client_ref = p_ref and p_ref is not null;
  if v_id is not null then return v_id; end if;
  if p_kind not in ('paye','pension','nhf','nhis','other') then raise exception 'Choose what the payment is for'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Enter the amount paid'; end if;
  if v_on > private.today() then raise exception 'The payment date cannot be in the future'; end if;
  insert into public.statutory_remittances (client_ref, kind, amount, paid_on, account, reference)
  values (p_ref, p_kind, round(p_amount, 2), v_on, coalesce(p_account, 'bank'), left(trim(coalesce(p_reference, '')), 80))
  returning id into v_id;
  return v_id;
end $$;

create or replace function private.meals_today(p_staff uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(discount), 0) from public.sales
   where staff_id = p_staff and staff_meal and status <> 'void' and private.local_date(created_at) = private.today()
$$;

create or replace function public.attendance_today() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_day date := private.today();
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  return jsonb_build_object('day', v_day, 'staff', coalesce((select jsonb_agg(jsonb_build_object(
      'id', s.id, 'name', s.name, 'job_title', s.job_title, 'transport_daily', s.transport_daily, 'meal_limit', s.meal_limit,
      'meals_today', private.meals_today(s.id),
      'marked', a.id is not null, 'present', a.present, 'transport_paid', a.transport_paid) order by s.name)
    from public.staff s left join public.staff_attendance a on a.staff_id = s.id and a.day = v_day
   where s.active), '[]'::jsonb));
end $$;

create or replace function public.record_attendance(p_items jsonb, p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_shift uuid; v_day date := private.today(); x record; v_paid numeric := 0; v_n int := 0; v_skip int := 0;
        v_result jsonb;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'record_attendance');
  if v_prev is not null then return v_prev; end if;
  select id into v_shift from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_shift is null then raise exception 'Open your shift first: transport is paid from the till.'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Tick who was present'; end if;
  for x in select s.id, s.transport_daily, coalesce(e.present, false) as present
             from jsonb_to_recordset(p_items) as e(staff_id uuid, present boolean)
             join public.staff s on s.id = e.staff_id and s.active loop
    if exists (select 1 from public.staff_attendance where staff_id = x.id and day = v_day) then
      v_skip := v_skip + 1; continue;
    end if;
    insert into public.staff_attendance (staff_id, day, present, transport_paid, shift_id)
    values (x.id, v_day, x.present, case when x.present then x.transport_daily else 0 end, case when x.present then v_shift end);
    v_n := v_n + 1;
    if x.present then v_paid := v_paid + x.transport_daily; end if;
  end loop;
  v_result := jsonb_build_object('marked', v_n, 'already_marked', v_skip, 'transport_paid', v_paid);
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.correct_attendance(p_staff uuid, p_day date, p_present boolean, p_pay_transport boolean default false,
  p_note text default '')
returns void language plpgsql security definer set search_path = public as $$
declare a public.staff_attendance; v_rate numeric;
begin
  if not public.is_admin() then raise exception 'Only the owner can change attendance'; end if;
  if p_day is null or p_day > private.today() then raise exception 'Choose a day up to today'; end if;
  select transport_daily into v_rate from public.staff where id = p_staff;
  if not found then raise exception 'Staff member not found'; end if;
  select * into a from public.staff_attendance where staff_id = p_staff and day = p_day for update;
  if not found then
    insert into public.staff_attendance (staff_id, day, present, transport_paid, note)
    values (p_staff, p_day, coalesce(p_present, false),
            case when p_present and p_pay_transport then v_rate else 0 end, left(trim(coalesce(p_note, '')), 200));
  else
    update public.staff_attendance
       set present = coalesce(p_present, false),
           transport_paid = case when a.transport_paid = 0 and p_present and p_pay_transport then v_rate else a.transport_paid end,
           note = left(trim(coalesce(nullif(p_note, ''), a.note)), 200)
     where id = a.id;
  end if;
end $$;

create or replace function public.attendance_month(p_month date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_from date := date_trunc('month', p_month)::date; v_to date;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  v_to := (v_from + interval '1 month - 1 day')::date;
  return jsonb_build_object('month', v_from,
    'days_open', (select count(distinct private.local_date(opened_at)) from public.shifts
                   where private.local_date(opened_at) between v_from and v_to),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'transport_daily', s.transport_daily,
        'present', (select count(*) from public.staff_attendance a where a.staff_id = s.id and a.present and a.day between v_from and v_to),
        'absent', (select count(*) from public.staff_attendance a where a.staff_id = s.id and not a.present and a.day between v_from and v_to),
        'transport', (select coalesce(sum(transport_paid), 0) from public.staff_attendance a where a.staff_id = s.id and a.day between v_from and v_to),
        'meals', (select coalesce(sum(x.discount), 0) from public.sales x where x.staff_id = s.id and x.staff_meal and x.status <> 'void'
                   and private.local_date(x.created_at) between v_from and v_to),
        'days', (select coalesce(jsonb_object_agg(a.day::text, jsonb_build_object('present', a.present, 'transport', a.transport_paid, 'note', a.note)), '{}'::jsonb)
                   from public.staff_attendance a where a.staff_id = s.id and a.day between v_from and v_to))
        order by s.name)
      from public.staff s where s.active or exists (select 1 from public.staff_attendance a where a.staff_id = s.id and a.day between v_from and v_to)), '[]'::jsonb));
end $$;

create or replace function private.income(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_sales numeric; v_cogs numeric; v_waste numeric; v_sal numeric; v_trans numeric; v_exp jsonb; v_exp_total numeric; v_prod numeric; v_prod_list jsonb;
begin
  select coalesce(sum(total), 0) into v_sales from public.sales
   where status <> 'void' and private.local_date(created_at) between p_from and p_to;
  select coalesce(-sum(total_cost) filter (where type in ('issue','sale','void_return')), 0),
         coalesce(-sum(total_cost) filter (where type = 'adjust'), 0)
    into v_cogs, v_waste from public.stock_movements
   where private.local_date(created_at) between p_from and p_to;
  select coalesce(sum(l.gross + l.bonus - l.deductions), 0) into v_sal
    from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
   where r.status = 'approved' and r.pay_date between p_from and p_to;
  -- daily transport paid to staff is a staff cost on the day it is paid
  select coalesce(sum(transport_paid), 0) into v_trans from public.staff_attendance where day between p_from and p_to;
  v_sal := v_sal + v_trans;
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'amount', round(amt, 2)) order by amt desc), '[]'::jsonb),
         coalesce(sum(amt), 0)
    into v_exp, v_exp_total
    from (select category, sum(private.expense_share(e, p_from, p_to)) as amt
            from public.expenses e where e.cost_type = 'operating' group by category) x where amt <> 0;
  -- Production costs not kept in stock (gas refills, firewood, grinding) belong with the cost of what was sold
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'amount', round(amt, 2)) order by amt desc), '[]'::jsonb),
         coalesce(sum(amt), 0)
    into v_prod_list, v_prod
    from (select category, sum(private.expense_share(e, p_from, p_to)) as amt
            from public.expenses e where e.cost_type = 'production' group by category) x where amt <> 0;
  return jsonb_build_object('from', p_from, 'to', p_to,
    'sales', round(v_sales, 2), 'ingredients_used', round(v_cogs, 2), 'production_costs', v_prod_list,
    'production_total', round(v_prod, 2), 'cost_of_sales', round(v_cogs + v_prod, 2), 'gross_profit', round(v_sales - v_cogs - v_prod, 2),
    'expenses', v_exp, 'expenses_total', round(v_exp_total, 2), 'salaries', round(v_sal, 2), 'staff_transport', round(v_trans, 2), 'wastage', round(v_waste, 2),
    'total_operating', round(v_exp_total + v_sal + v_waste, 2),
    'net_profit', round(v_sales - v_cogs - v_prod - v_exp_total - v_sal - v_waste, 2));
end $$;

create or replace function private.position(p_as_of date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_cash numeric; v_bank numeric; v_inv numeric; v_prepaid numeric; v_accrued numeric; v_adv numeric;
        v_equip numeric; v_capital numeric; v_retained numeric; v_assets numeric; v_debt numeric; v_ccredit numeric;
        v_owed numeric; v_cheques numeric; v_stat numeric; v_liab numeric;
begin
  select coalesce(sum(amount) filter (where account = 'cash'), 0), coalesce(sum(amount) filter (where account = 'bank'), 0)
    into v_cash, v_bank from private.cash_events where d <= p_as_of;
  select coalesce(sum(total_cost), 0) into v_inv from public.stock_movements where private.local_date(created_at) <= p_as_of;
  select coalesce(sum(greatest(x, 0)), 0), coalesce(sum(greatest(-x, 0)), 0) into v_prepaid, v_accrued
    from (select (case when e.expense_date <= p_as_of then e.amount else 0 end)
                 - private.expense_share(e, date '1900-01-01', p_as_of) as x from public.expenses e) t;
  select coalesce(sum(a.amount), 0) into v_adv from public.salary_advances a
    left join public.pay_runs r on r.id = a.recovered_run
   where a.advance_date <= p_as_of and (a.recovered_run is null or r.pay_date > p_as_of);
  select coalesce(sum(amount), 0) into v_equip from public.capital_entries
   where type in ('equipment','equipment_opening') and entry_date <= p_as_of;
  select coalesce(sum(case when type in ('opening_balance','owner_in','equipment_opening') then amount
                           when type = 'owner_out' then -amount else 0 end), 0)
    into v_capital from public.capital_entries where entry_date <= p_as_of;
  v_capital := v_capital + (select coalesce(sum(total_cost), 0) from public.stock_movements
                             where type = 'opening' and private.local_date(created_at) <= p_as_of);
  -- Money customers owe for credit sales (a customer who overpaid is shown as customer credit)
  select coalesce(sum(greatest(b, 0)), 0), coalesce(sum(greatest(-b, 0)), 0) into v_debt, v_ccredit
    from (select coalesce((select sum(total) from public.sales s where s.debtor_id = d.id and s.status <> 'void'
                             and private.local_date(s.created_at) <= p_as_of), 0)
               - coalesce((select sum(amount) from public.debt_repayments r where r.debtor_id = d.id
                             and private.local_date(r.paid_at) <= p_as_of), 0) as b
            from public.debtors d) t;
  v_retained := (private.income(date '1900-01-01', p_as_of)->>'net_profit')::numeric;
  -- Salaries: approved pay owed to staff, less what was paid (a cheque counts once handed over, unless it later
  -- bounced or was cancelled); cheques handed over but not yet cleared; deductions withheld for the government.
  select coalesce(sum(l.net), 0) into v_owed from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
   where r.status = 'approved' and r.pay_date <= p_as_of;
  v_owed := v_owed - (select coalesce(sum(amount), 0) from public.salary_payments
                       where paid_on <= p_as_of and (status in ('paid','issued','cleared') or status_on > p_as_of));
  select coalesce(sum(amount), 0) into v_cheques from public.salary_payments
   where method = 'cheque' and paid_on <= p_as_of and (status = 'issued' or status_on > p_as_of);
  select coalesce(sum((x->>'amount')::numeric), 0) into v_stat
    from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id cross join lateral jsonb_array_elements(l.statutory_detail) x
   where r.status = 'approved' and r.pay_date <= p_as_of;
  v_stat := v_stat - (select coalesce(sum(amount), 0) from public.statutory_remittances where paid_on <= p_as_of);
  v_liab := v_accrued + v_ccredit + v_owed + v_cheques + v_stat;
  v_assets := v_cash + v_bank + v_inv + v_debt + v_prepaid + v_adv + v_equip;
  return jsonb_build_object('as_of', p_as_of,
    'cash', round(v_cash, 2), 'bank', round(v_bank, 2), 'inventory', round(v_inv, 2), 'debtors', round(v_debt, 2),
    'prepaid', round(v_prepaid, 2),
    'staff_advances', round(v_adv, 2), 'equipment', round(v_equip, 2), 'total_assets', round(v_assets, 2),
    'accrued_expenses', round(v_accrued, 2), 'customer_credit', round(v_ccredit, 2),
    'salaries_owed', round(v_owed, 2), 'cheques_not_cleared', round(v_cheques, 2), 'statutory_owed', round(v_stat, 2),
    'total_liabilities', round(v_liab, 2),
    'owner_capital', round(v_capital, 2), 'retained_profit', round(v_retained, 2),
    'total_equity', round(v_capital + v_retained, 2),
    'difference', round(v_assets - v_liab - v_capital - v_retained, 2));
end $$;

create or replace function public.spending_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_rows jsonb;
begin
  if not (public.is_office() or public.is_admin()) then raise exception 'Not allowed'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;
  with x as (
    select private.local_date(s.created_at) as d,
           case m.kind when 'resale' then 'resale' when 'consumable' then 'packaging' else 'ingredients' end as grp,
           m.name as category,
           trim(both ' ' from private.qty_text(s.quantity) || ' ' || m.base_unit || case when s.supplier <> '' then ' from ' || s.supplier else '' end) as description,
           s.total_cost as amount, s.account::text as account, p.full_name as by, s.created_at as at
      from public.stock_movements s join public.materials m on m.id = s.material_id
      left join public.profiles p on p.id = s.created_by
     where s.type = 'receive' and private.local_date(s.created_at) between p_from and p_to
    union all
    select e.expense_date, case when e.cost_type = 'production' then 'production' else 'running' end, e.category,
           e.description || case when e.covers_from is not null then ' (covers ' || to_char(e.covers_from, 'DD Mon YYYY') || ' to ' || to_char(e.covers_to, 'DD Mon YYYY') || ')' else '' end,
           e.amount, e.account::text, p.full_name, e.created_at
      from public.expenses e left join public.profiles p on p.id = e.created_by
     where e.expense_date between p_from and p_to
    union all
    select case when y.method = 'cheque' then y.status_on else y.paid_on end, 'salaries', 'Salaries and wages',
           to_char(r.period_month, 'Mon YYYY') || ' salary: ' || st.name
             || case y.method when 'cheque' then ' (cheque ' || y.cheque_no || ')' when 'transfer' then ' (transfer)' else ' (cash)' end,
           y.amount, case when y.method = 'cash' then 'cash' else 'bank' end, p.full_name, y.created_at
      from public.salary_payments y join public.pay_runs r on r.id = y.run_id join public.staff st on st.id = y.staff_id
      left join public.profiles p on p.id = y.created_by
     where public.is_admin() and y.status in ('paid','cleared')
       and (case when y.method = 'cheque' then y.status_on else y.paid_on end) between p_from and p_to
    union all
    select a.day, 'salaries', 'Staff transport', count(*) || ' staff present', sum(a.transport_paid), 'cash', null, max(a.created_at)
      from public.staff_attendance a
     where public.is_admin() and a.transport_paid > 0 and a.day between p_from and p_to group by a.day
    union all
    select t.paid_on, 'salaries', 'PAYE, pension and other remittances', upper(t.kind) || case when t.reference <> '' then ' ' || t.reference else '' end,
           t.amount, t.account::text, p.full_name, t.created_at
      from public.statutory_remittances t left join public.profiles p on p.id = t.created_by
     where public.is_admin() and t.paid_on between p_from and p_to
    union all
    select a.advance_date, 'salaries', 'Salary advances', '', a.amount, a.account::text, null, a.created_at
      from public.salary_advances a
     where public.is_admin() and a.advance_date between p_from and p_to)
  select jsonb_build_object(
      'total', coalesce((select sum(amount) from x), 0),
      'groups', coalesce((select jsonb_agg(jsonb_build_object('group', grp, 'amount', amt) order by amt desc)
                            from (select grp, sum(amount) as amt from x group by grp) g), '[]'::jsonb),
      'categories', coalesce((select jsonb_agg(jsonb_build_object('group', grp, 'category', category, 'amount', amt, 'count', n) order by grp, amt desc)
                                from (select grp, category, sum(amount) as amt, count(*) as n from x group by grp, category) c), '[]'::jsonb),
      'entries', coalesce((select jsonb_agg(to_jsonb(e) order by e.d desc, e.at desc)
                             from (select * from x order by d desc, at desc limit 500) e), '[]'::jsonb))
    into v_rows;
  return v_rows;
end $$;

create or replace function private.do_close_shift(p_shift uuid, p_counted numeric, p_left numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.shifts; v_expected numeric; v_repaid numeric; v_transport numeric;
begin
  if p_counted is null or p_counted < 0 or p_counted > 1000000000 then raise exception 'Enter the cash you counted'; end if;
  p_left := coalesce(p_left, 0);
  if p_left < 0 or p_left > p_counted then
    raise exception 'Cash left in the till must be between 0 and the cash counted';
  end if;
  select * into s from public.shifts where id = p_shift and closed_at is null for update;
  if not found then raise exception 'This shift is not open'; end if;
  select s.opening_float + coalesce(sum(total), 0) into v_expected from public.sales
   where shift_id = s.id and status <> 'void' and payment_method = 'cash';
  select coalesce(sum(amount), 0) into v_repaid from public.debt_repayments where shift_id = s.id and method = 'cash';
  -- staff transport paid out of this till
  select coalesce(sum(transport_paid), 0) into v_transport from public.staff_attendance where shift_id = s.id;
  v_expected := v_expected + v_repaid - v_transport;
  update public.shifts set closed_at = now(), closed_by = auth.uid(), expected_cash = v_expected,
         counted_cash = p_counted, difference = p_counted - v_expected,
         cash_left = round(p_left, 2), cash_removed = round(p_counted - p_left, 2),
         closing_note = left(trim(coalesce(p_note, '')), 200)
   where id = s.id;
  return jsonb_build_object('opening_float', s.opening_float, 'repayments_cash', v_repaid, 'transport_paid', v_transport,
    'expected_cash', v_expected, 'counted_cash', p_counted,
    'difference', p_counted - v_expected, 'cash_left', round(p_left, 2), 'cash_removed', round(p_counted - p_left, 2));
end $$;

create or replace function public.shift_summary()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.shifts; v_from text;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  select * into s from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if not found then
    return jsonb_build_object('open', false,
      'last_close', (select jsonb_build_object('cashier', p.full_name, 'closed_at', x.closed_at, 'cash_left', x.cash_left)
                       from public.shifts x join public.profiles p on p.id = x.cashier_id
                      where x.closed_at is not null and not x.handed_over and x.cash_left is not null
                      order by x.closed_at desc limit 1),
      'others_open', (select coalesce(jsonb_agg(jsonb_build_object('cashier', p.full_name, 'opened_at', x.opened_at) order by x.opened_at), '[]'::jsonb)
                        from public.shifts x join public.profiles p on p.id = x.cashier_id
                       where x.closed_at is null));
  end if;
  select p.full_name into v_from from public.shifts x join public.profiles p on p.id = x.cashier_id where x.id = s.handover_from;
  return (select jsonb_build_object('open', true, 'opened_at', s.opened_at,
      'opening_float', s.opening_float, 'expected_float', s.expected_float,
      'handover_difference', s.handover_difference, 'handover_from', v_from,
      'sales_count', count(*) filter (where status <> 'void'),
      'total', coalesce(sum(total) filter (where status <> 'void'), 0),
      'cash', coalesce(sum(total) filter (where status <> 'void' and payment_method = 'cash'), 0),
      'transfer', coalesce(sum(total) filter (where status <> 'void' and payment_method = 'transfer'), 0),
      'pos', coalesce(sum(total) filter (where status <> 'void' and payment_method = 'pos'), 0),
      'credit', coalesce(sum(total) filter (where status <> 'void' and payment_method::text = 'credit'), 0),
      'repayments_cash', (select coalesce(sum(amount), 0) from public.debt_repayments where shift_id = s.id and method = 'cash'),
      'repayments_other', (select coalesce(sum(amount), 0) from public.debt_repayments where shift_id = s.id and method <> 'cash'),
      'transport_paid', (select coalesce(sum(transport_paid), 0) from public.staff_attendance where shift_id = s.id),
      'attendance_done', exists (select 1 from public.staff_attendance where day = private.today()))
    from public.sales where shift_id = s.id);
end $$;

create or replace function private.delete_test_data(p_confirm text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_confirm is distinct from 'DELETE ALL TEST DATA' then
    raise exception 'Nothing deleted. Type the words DELETE ALL TEST DATA exactly, in capitals, between the quotes.';
  end if;
  truncate table public.prepared_movements, public.stock_movements, public.issue_batches, public.sale_lines,
    public.debt_repayments, public.sales, public.shifts, public.debtors, public.expenses, public.salary_advances, public.staff_deductions,
    public.salary_payments, public.staff_attendance, public.statutory_remittances,
    public.pay_run_lines, public.pay_runs, public.capital_entries, public.request_log restart identity;
  update public.materials set stock_qty = 0, avg_cost = 0, ready_qty = 0 where stock_qty <> 0 or avg_cost <> 0 or ready_qty <> 0;
  update public.recipes set ready_qty = 0 where ready_qty <> 0;
  alter sequence public.receipt_seq restart with 1;
  truncate table public.audit_log restart identity;
  return 'Test data deleted. The next receipt will be MW-000001.';
end $$;

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
  p_ref uuid default null, p_debtor uuid default null, p_discount numeric default 0, p_discount_reason text default '',
  p_staff uuid default null, p_staff_meal boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_sub numeric; v_disc numeric := 0; v_n int; v_found int; c record;
  v_prev jsonb; v_result jsonb; v_unlinked text; v_debtor public.debtors; v_owed numeric := 0; v_reason text;
  v_staff_id uuid; v_staff_name text; v_staff_prices boolean := false; v_meal_limit numeric; v_meal_used numeric; v_cap numeric; v_big int; v_bad text;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  -- A repeat of a sale that was already saved returns the original receipt.
  v_prev := private.claim_request(p_ref, 'create_sale');
  if v_prev is not null then return v_prev; end if;
  if p_method is null then raise exception 'Choose how the customer is paying'; end if;
  if jsonb_typeof(p_items) <> 'array' then raise exception 'The cart is empty'; end if;
  v_n := jsonb_array_length(p_items);
  if v_n = 0 or v_n > 100 then raise exception 'The cart is empty'; end if;

  if p_staff is not null then
    select id, name into v_staff_id, v_staff_name from public.staff where id = p_staff and active;
    if v_staff_id is null then raise exception 'Choose a member of staff from the list'; end if;
  end if;
  -- A staff meal is free up to the person's daily limit, valued at menu prices. Otherwise a staff sale uses staff prices.
  if coalesce(p_staff_meal, false) then
    if v_staff_id is null then raise exception 'Choose who the staff meal is for'; end if;
    if coalesce(p_discount, 0) > 0 then raise exception 'A staff meal is already free: leave Money off empty'; end if;
    p_method := 'cash'; p_tendered := 0; p_debtor := null;
  else
    v_staff_prices := v_staff_id is not null;
  end if;

  create temp table _cart on commit drop as
    select e.ord::int as ln, m.id as menu_item_id, m.name, x.quantity, coalesce(x.half, false) as half,
           m.price, m.half_price, m.staff_price, m.deal_qty, m.deal_price, m.with_soup, m.is_soup,
           m.companion_id, m.companion_price, m.companion_max,
           coalesce(x.soups, '[]'::jsonb) as soups,
           case when coalesce(x.half, false) then 0.5 else 1 end::numeric as portion,
           0::numeric as unit_price, 0::numeric as line_total, 0::numeric as cost, 0::numeric as share, 0::int as comp_n
    from jsonb_array_elements(p_items) with ordinality as e(j, ord)
    cross join lateral jsonb_to_record(e.j) as x(menu_item_id uuid, quantity int, half boolean, soups jsonb)
    join public.menu_items m on m.id = x.menu_item_id and m.active;
  select count(*) into v_found from _cart;
  if v_found <> v_n then raise exception 'An item in the cart is no longer on the menu. Refresh and try again.'; end if;
  if exists (select 1 from _cart where quantity is null or quantity < 1 or quantity > 999) then
    raise exception 'Quantities must be between 1 and 999';
  end if;
  if exists (select 1 from _cart where jsonb_typeof(soups) <> 'array' or jsonb_array_length(soups) > 5) then
    raise exception 'Choose up to five soups for one swallow';
  end if;
  select string_agg(name, ', ') into v_bad from _cart where half and half_price is null;
  if v_bad is not null then raise exception '% is not sold as a half plate. The admin sets a half price in Menu and Prices.', v_bad; end if;
  select string_agg(name, ', ') into v_bad from _cart where jsonb_array_length(soups) > 0 and not with_soup;
  if v_bad is not null then raise exception '% is not served with soup', v_bad; end if;
  if (select count(distinct (menu_item_id, half, (select coalesce(jsonb_agg(v order by v), '[]') from jsonb_array_elements_text(soups) v))) from _cart) <> v_n then
    raise exception 'An item appears twice in the cart. Refresh and try again.';
  end if;

  -- Soups served with a swallow: free, half of each when two are mixed, half again on a half plate.
  create temp table _soup on commit drop as
    select k.ln, s.ord::int as sn, m.id as menu_item_id, m.name, m.is_soup, k.quantity,
           k.portion / jsonb_array_length(k.soups) as portion, jsonb_array_length(k.soups) as n
    from _cart k
    cross join lateral jsonb_array_elements_text(k.soups) with ordinality as s(v, ord)
    left join public.menu_items m on m.id = s.v::uuid and m.active;
  if exists (select 1 from _soup where menu_item_id is null or not is_soup) then
    raise exception 'A soup in the cart is no longer on the menu. Refresh and try again.';
  end if;
  if exists (select 1 from _soup group by ln having count(distinct menu_item_id) <> count(*)) then
    raise exception 'Choose each soup only once';
  end if;

  -- How many go at the companion price: e.g. up to 2 eggs at N300 for each Noodles in the cart.
  update _cart k set comp_n = least(k.quantity, k.companion_max * coalesce((select sum(o.quantity) from _cart o where o.menu_item_id = k.companion_id), 0))
   where k.companion_id is not null and not k.half;
  -- Prices: staff price, then a half price, then the companion price (Egg with Noodles), then multi-buy offers.
  update _cart k set unit_price = case
      when v_staff_prices and k.staff_price is not null then
        case when k.half then least(k.half_price, round(k.staff_price / 2, 2)) else k.staff_price end
      when k.half then k.half_price else k.price end
   where true;
  update _cart k set line_total = case
      when v_staff_prices and k.staff_price is not null then k.quantity * k.unit_price
      when k.half then k.quantity * k.unit_price
      when k.companion_id is not null then
        k.comp_n * k.companion_price + private.line_total(k.quantity - k.comp_n, k.price, k.deal_qty, k.deal_price)
      else private.line_total(k.quantity, k.price, k.deal_qty, k.deal_price) end
   where true;   -- Supabase refuses an UPDATE with no WHERE, even on a temporary table
  select string_agg(name, ', ') into v_bad from _cart where is_soup and unit_price = 0;
  if v_bad is not null then
    raise exception '% has no price on its own yet. Serve it with a swallow, or ask the admin to set a price for it alone.', v_bad;
  end if;
  -- Cost of the plate includes the soup served with it.
  update _cart k set cost = round(private.menu_item_cost(k.menu_item_id) * k.portion
      + coalesce((select sum(private.menu_item_cost(s.menu_item_id) * s.portion) from _soup s where s.ln = k.ln), 0), 2)
   where true;

  select sum(line_total) into v_sub from _cart;
  if coalesce(p_staff_meal, false) then
    select meal_limit into v_meal_limit from public.staff where id = v_staff_id;
    v_meal_used := private.meals_today(v_staff_id);
    if v_meal_used + v_sub > v_meal_limit then
      raise exception '% has % of free meal left today (the limit is %). Sell the rest as a normal staff sale.',
        v_staff_name, private.naira(greatest(v_meal_limit - v_meal_used, 0)), private.naira(v_meal_limit);
    end if;
    p_discount := v_sub; p_discount_reason := 'Staff meal: ' || v_staff_name;
  end if;
  v_disc := round(coalesce(p_discount, 0), 2);
  v_reason := trim(coalesce(p_discount_reason, ''));
  if v_disc < 0 then raise exception 'A discount cannot be below zero'; end if;
  if v_disc > v_sub then raise exception 'The discount is more than the sale (%)', private.naira(v_sub); end if;
  if v_disc > 0 then
    if char_length(v_reason) < 3 then raise exception 'Give a reason for the discount'; end if;
    if not public.is_admin() and not coalesce(p_staff_meal, false) then
      select cashier_discount_max into v_cap from public.settings where id = 1;
      if v_disc > v_cap then
        raise exception 'A cashier can take off up to % on a sale. Ask the owner for more.', private.naira(v_cap);
      end if;
    end if;
    -- Spread the discount over the lines so item reports show what was really received.
    update _cart set share = round(line_total * v_disc / v_sub, 2) where line_total > 0;
    select ln into v_big from _cart order by line_total desc, ln limit 1;
    update _cart set share = share + (v_disc - (select sum(share) from _cart)) where ln = v_big;
  end if;
  if v_staff_id is not null and v_reason = '' then v_reason := 'Staff: ' || v_staff_name; end if;
  v_total := v_sub - v_disc;

  if p_method::text = 'credit' then
    -- Credit: only an approved debtor, and never past their limit
    select * into v_debtor from public.debtors where id = p_debtor and active for update;
    if not found then raise exception 'Choose an approved debtor for a credit sale'; end if;
    v_owed := private.debtor_balance(v_debtor.id);
    if v_owed + v_total > v_debtor.credit_limit then
      raise exception '% can only take % more on credit (owes %, limit %)', v_debtor.name,
        private.naira(greatest(v_debtor.credit_limit - v_owed, 0)), private.naira(v_owed), private.naira(v_debtor.credit_limit);
    end if;
    p_tendered := 0;
  elsif p_method = 'cash' then
    p_debtor := null;
    if p_tendered is null or p_tendered < v_total then raise exception 'Cash received is less than the total'; end if;
  else
    p_debtor := null;
    p_tendered := v_total;
  end if;

  select id into v_shift from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_shift is null then
    raise exception 'Open your shift first: tap Shift, count the cash in the till, then tap Open Shift.';
  end if;

  insert into public.sales (shift_id, cashier_id, total, payment_method, amount_tendered, change_due, debtor_id,
                            discount, discount_reason, staff_id, staff_meal)
  values (v_shift, auth.uid(), v_total, p_method, p_tendered, greatest(p_tendered - v_total, 0), p_debtor,
          v_disc, left(v_reason, 200), v_staff_id, coalesce(p_staff_meal, false))
  returning * into v_sale;

  insert into public.sale_lines (sale_id, menu_item_id, name, quantity, unit_price, unit_cost, line_total, discount, portion)
  select v_sale.id, menu_item_id, name, quantity, unit_price, cost, line_total - share,
         quantity * unit_price - (line_total - share), portion
  from (select k.ln, 0 as sn, k.menu_item_id, case when k.half then k.name || ' (Half)' else k.name end as name,
               k.quantity, k.unit_price, k.cost, k.line_total, k.share, k.portion from _cart k
        union all
        select s.ln, s.sn, s.menu_item_id,
               '  with ' || s.name || case s.n when 1 then '' when 2 then ' (half)' else ' (1/' || s.n || ')' end,
               s.quantity, 0, 0, 0, 0, s.portion from _soup s) x
  order by ln, sn;

  -- Every item must be linked to food or a drink the kitchen counts. Nothing is sold past zero.
  select string_agg(k.name, ', ') into v_unlinked from (select menu_item_id, name from _cart union select menu_item_id, name from _soup) k
   where not exists (select 1 from public.menu_item_components mc left join public.materials mt on mt.id = mc.material_id
                      where mc.menu_item_id = k.menu_item_id and (mc.recipe_id is not null or mt.kind = 'resale'));
  if v_unlinked is not null then
    raise exception '% cannot be sold yet: it is not linked to any food or drink the kitchen counts. The admin sets this in Menu and Prices > Made from.', v_unlinked;
  end if;
  for c in
    select coalesce(mc.recipe_id, mc.material_id) as item_id, sum(mc.quantity * k.quantity * k.portion) as qty
    from (select menu_item_id, quantity, portion from _cart union all select menu_item_id, quantity, portion from _soup) k
    join public.menu_item_components mc on mc.menu_item_id = k.menu_item_id
    left join public.materials mt on mt.id = mc.material_id
    where mc.recipe_id is not null or mt.kind = 'resale'
    group by 1 order by 1
  loop
    perform private.counter_move(c.item_id, 'sale', -c.qty, '', v_sale.id);
  end loop;
  drop table _cart;
  drop table _soup;

  v_result := jsonb_build_object(
    'id', v_sale.id, 'receipt_no', v_sale.receipt_no, 'total', v_sale.total,
    'payment_method', v_sale.payment_method, 'amount_tendered', v_sale.amount_tendered,
    'change_due', v_sale.change_due, 'created_at', v_sale.created_at,
    'cashier', (select full_name from public.profiles where id = auth.uid()),
    'debtor', v_debtor.name,
    'debtor_balance', case when v_debtor.id is not null then v_owed + v_total end,
    'discount', v_sale.discount, 'discount_reason', v_sale.discount_reason, 'staff', v_staff_name, 'staff_meal', v_sale.staff_meal,
    'lines', (select jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity,
              'unit_price', unit_price, 'line_total', line_total, 'discount', discount, 'portion', portion) order by id)
              from public.sale_lines where sale_id = v_sale.id));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace view private.cash_events as
  select private.local_date(created_at) as d,
         (case when payment_method = 'cash' then 'cash' else 'bank' end)::public.money_account as account,
         total as amount, 'sales_' || payment_method::text as kind
    from public.sales where status <> 'void' and payment_method::text <> 'credit'
  union all
  select private.local_date(paid_at), (case when method = 'cash' then 'cash' else 'bank' end)::public.money_account,
         amount, 'debt_repayments'
    from public.debt_repayments
  union all
  select private.local_date(created_at), account, -total_cost, 'stock_purchases'
    from public.stock_movements where type = 'receive'
  union all
  select expense_date, account, -amount, case when cost_type = 'production' then 'production_costs' else 'expenses' end from public.expenses
  union all
  select advance_date, account, -amount, 'salaries' from public.salary_advances
  union all
  select case when method = 'cheque' then status_on else paid_on end,
         (case when method = 'cash' then 'cash' else 'bank' end)::public.money_account, -amount, 'salaries'
    from public.salary_payments where status in ('paid','cleared')
  union all
  select day, 'cash'::public.money_account, -transport_paid, 'salaries' from public.staff_attendance where transport_paid > 0
  union all
  select paid_on, account, -amount, 'salaries' from public.statutory_remittances
  union all
  select entry_date, account,
         case when type in ('opening_balance','owner_in') then amount else -amount end,
         case type when 'opening_balance' then 'owner_in' else type::text end
    from public.capital_entries where type <> 'equipment_opening';

-- ---------- audit log, security and permissions for the new tables ----------
do $$ declare t text; begin
  foreach t in array array['staff_statutory','staff_attendance','salary_payments','statutory_remittances'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function private.audit()', t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
drop policy if exists statutory_all on public.staff_statutory;
drop policy if exists attendance_read on public.staff_attendance;
drop policy if exists salary_payments_read on public.salary_payments;
drop policy if exists salary_payments_delete on public.salary_payments;
drop policy if exists remittances_read on public.statutory_remittances;
drop policy if exists remittances_delete on public.statutory_remittances;
create policy statutory_all on public.staff_statutory for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy attendance_read on public.staff_attendance for select to authenticated using (public.is_admin());
create policy salary_payments_read on public.salary_payments for select to authenticated using (public.is_admin());
create policy salary_payments_delete on public.salary_payments for delete to authenticated using (public.is_admin() and status in ('paid','issued'));
create policy remittances_read on public.statutory_remittances for select to authenticated using (public.is_admin());
create policy remittances_delete on public.statutory_remittances for delete to authenticated using (public.is_admin());
revoke all on public.staff_statutory, public.staff_attendance, public.salary_payments, public.statutory_remittances from anon, authenticated;
grant select, insert, update, delete on public.staff_statutory to authenticated;
grant select on public.staff_attendance, public.salary_payments, public.statutory_remittances to authenticated;
grant delete on public.salary_payments, public.statutory_remittances to authenticated;
grant select on public.pay_run_lines to authenticated;

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 12 installed: attendance and transport, staff meals, statutory deductions, salary payments and cheques' as result;
