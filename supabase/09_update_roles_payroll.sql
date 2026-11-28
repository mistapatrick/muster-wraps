-- =====================================================================
-- Update 6 (28 Nov 2026): Store + Data Entry role, owner-only kitchen corrections, payroll deductions
-- For a Supabase project set up before this date. Run 04 to 08 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
--
-- After it runs:
--  * Data Entry no longer does store work. A new role, Store + Data Entry, does both, for when one person covers both jobs.
--    If your Data Entry person also runs the store, change their role in More > User Accounts.
--  * Only the owner (Admin) and Super Admin can reset, correct, remove or write off what is at the till.
--  * Payroll: the owner records deductions (infraction, damage, other) per staff member; pay runs take them automatically.
-- =====================================================================
begin;

alter type public.app_role add value if not exists 'store_data';

create or replace function public.is_office() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','data_entry','store_data'), false) $$;

create or replace function public.is_store() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','storekeeper','store_data'), false) $$;

create or replace function public.is_kitchen() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','data_entry','store_data','kitchen'), false) $$;

create or replace function public.write_off_prepared(p_recipe uuid, p_qty numeric, p_reason text, p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_ready numeric;
begin
  if not public.is_admin() then raise exception 'Only the owner can mark food or drinks as staff meal, waste or charity'; end if;
  v_prev := private.claim_request(p_ref, 'write_off_prepared');
  if v_prev is not null then return (v_prev->>'ready')::numeric; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason, for example: spoiled, staff meal'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter a quantity above zero'; end if;
  v_ready := private.counter_move(p_recipe, 'write_off', -round(p_qty, 3), trim(p_reason));
  perform private.remember_request(p_ref, jsonb_build_object('ready', v_ready));
  return v_ready;
end $$;

create or replace function public.count_prepared(p_recipe uuid, p_counted numeric, p_note text default '')
returns numeric language plpgsql security definer set search_path = public as $$
declare v_now numeric; v_diff numeric;
begin
  if not public.is_admin() then raise exception 'Only the owner can reset or correct what is at the till'; end if;
  if p_counted is null or p_counted < 0 or p_counted > 100000 then raise exception 'Enter a valid count'; end if;
  perform 1 from public.recipes where id = p_recipe for update;
  perform 1 from public.materials where id = p_recipe for update;
  select ready into v_now from private.counter_item(p_recipe);
  if v_now is null then raise exception 'Item not found'; end if;
  v_diff := round(p_counted - v_now, 3);
  if v_diff = 0 then return 0; end if;
  perform private.counter_move(p_recipe, 'count', v_diff, trim(coalesce(p_note, '')));
  return v_diff;
end $$;

create or replace function public.undo_production(p_movement bigint)
returns numeric language plpgsql security definer set search_path = public as $$
declare mv public.prepared_movements; v_ready numeric; v_id uuid;
begin
  if not public.is_admin() then raise exception 'Only the owner can remove an entry'; end if;
  select * into mv from public.prepared_movements where id = p_movement and type = 'produce' for update;
  if not found then return null; end if;   -- already removed
  v_id := coalesce(mv.recipe_id, mv.material_id);
  update public.recipes set ready_qty = ready_qty - mv.quantity where id = v_id and ready_qty >= mv.quantity returning ready_qty into v_ready;
  if not found then
    update public.materials set ready_qty = ready_qty - mv.quantity where id = v_id and ready_qty >= mv.quantity returning ready_qty into v_ready;
  end if;
  if not found then
    raise exception 'Some of this has already been sold or written off, so it cannot be removed. Use Reset or Count instead.';
  end if;
  delete from public.prepared_movements where id = p_movement;
  return v_ready;
end $$;

create or replace function public.kitchen_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_food jsonb; v_resale jsonb; v_ingr jsonb; v_issued numeric; v_expected numeric;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;

  -- Food portions: brought forward, cooked, sold, written off, count corrections, left
  select coalesce(jsonb_agg(to_jsonb(f) order by f.name), '[]'::jsonb) into v_food from (
    select r.id, r.name, r.unit, r.unit_cost,
           coalesce(sum(pm.quantity) filter (where private.local_date(pm.created_at) < p_from), 0) as opening,
           coalesce(sum(pm.quantity) filter (where pm.type = 'produce' and private.local_date(pm.created_at) between p_from and p_to), 0) as produced,
           coalesce(-sum(pm.quantity) filter (where pm.type in ('sale','void_return') and private.local_date(pm.created_at) between p_from and p_to), 0) as sold,
           coalesce(-sum(pm.quantity) filter (where pm.type = 'write_off' and private.local_date(pm.created_at) between p_from and p_to), 0) as written_off,
           coalesce(sum(pm.quantity) filter (where pm.type = 'count' and private.local_date(pm.created_at) between p_from and p_to), 0) as count_change,
           coalesce(sum(pm.quantity) filter (where private.local_date(pm.created_at) <= p_to), 0) as closing
      from (select id, name, yield_unit as unit, round(private.recipe_unit_cost(id), 2) as unit_cost from public.recipes
            union all
            select id, name, base_unit, round(private.unit_cost_now(id), 2) from public.materials where kind = 'resale') r
      join public.prepared_movements pm on coalesce(pm.recipe_id, pm.material_id) = r.id
     where private.local_date(pm.created_at) <= p_to
     group by r.id, r.name, r.unit, r.unit_cost) f
   where f.opening <> 0 or f.produced <> 0 or f.sold <> 0 or f.written_off <> 0 or f.count_change <> 0;

  -- Drinks and other items bought to resell: the store side (received, issued, counted)
  select coalesce(jsonb_agg(to_jsonb(x) order by x.name), '[]'::jsonb) into v_resale from (
    select m.id, m.name, m.base_unit as unit, round(private.unit_cost_now(m.id), 2) as unit_cost,
           coalesce(sum(s.quantity) filter (where private.local_date(s.created_at) < p_from), 0) as opening,
           coalesce(sum(s.quantity) filter (where s.type in ('opening','receive') and private.local_date(s.created_at) between p_from and p_to), 0) as received,
           coalesce(-sum(s.quantity) filter (where s.type in ('sale','void_return') and private.local_date(s.created_at) between p_from and p_to), 0) as sold,
           coalesce(-sum(s.quantity) filter (where s.type = 'issue' and private.local_date(s.created_at) between p_from and p_to), 0) as issued,
           coalesce(sum(s.quantity) filter (where s.type = 'adjust' and private.local_date(s.created_at) between p_from and p_to), 0) as count_change,
           coalesce(sum(s.quantity) filter (where private.local_date(s.created_at) <= p_to), 0) as closing
      from public.materials m join public.stock_movements s on s.material_id = m.id
     where m.kind = 'resale' and private.local_date(s.created_at) <= p_to
     group by m.id) x;

  -- Ingredients: what the store issued against what the recipes say the cooked food needed
  select coalesce(jsonb_agg(to_jsonb(g) order by abs(g.difference_cost) desc, g.name), '[]'::jsonb),
         coalesce(sum(g.issued_cost), 0), coalesce(sum(g.expected_cost), 0)
    into v_ingr, v_issued, v_expected from (
    select m.id, m.name, m.base_unit as unit,
           round(coalesce(i.qty, 0), 3) as issued, round(coalesce(i.cost, 0), 2) as issued_cost,
           round(coalesce(e.qty, 0), 3) as expected,
           round(coalesce(e.qty, 0) * coalesce(i.cost / nullif(i.qty, 0), private.unit_cost_now(m.id)), 2) as expected_cost,
           round(coalesce(i.qty, 0) - coalesce(e.qty, 0), 3) as difference,
           round(coalesce(i.cost, 0) - coalesce(e.qty, 0) * coalesce(i.cost / nullif(i.qty, 0), private.unit_cost_now(m.id)), 2) as difference_cost
      from public.materials m
      left join (select s.material_id, -sum(s.quantity) as qty, -sum(s.total_cost) as cost from public.stock_movements s
                  where s.type = 'issue' and private.local_date(s.created_at) between p_from and p_to group by s.material_id) i
             on i.material_id = m.id
      left join private.expected_usage(p_from, p_to) e on e.material_id = m.id
     where (i.qty is not null or e.qty is not null)) g;

  return jsonb_build_object('from', p_from, 'to', p_to, 'food', v_food, 'resale', v_resale, 'ingredients', v_ingr,
    'totals', jsonb_build_object(
      'issued_cost', round(v_issued, 2),
      'expected_cost', round(v_expected, 2),
      'difference_cost', round(v_issued - v_expected, 2),
      'produced_value', (select coalesce(round(sum((f->>'produced')::numeric * (f->>'unit_cost')::numeric), 2), 0) from jsonb_array_elements(v_food) f),
      'sold_value', (select coalesce(round(sum((f->>'sold')::numeric * (f->>'unit_cost')::numeric), 2), 0) from jsonb_array_elements(v_food) f),
      'written_off_value', (select coalesce(round(sum((f->>'written_off')::numeric * (f->>'unit_cost')::numeric), 2), 0) from jsonb_array_elements(v_food) f),
      'food_sales', (select coalesce(sum(l.line_total), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                      where s.status <> 'void' and private.local_date(s.created_at) between p_from and p_to
                        and exists (select 1 from public.menu_item_components c where c.menu_item_id = l.menu_item_id and c.recipe_id is not null)),
      'written_off_reasons', (select coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'value', value) order by value desc), '[]'::jsonb) from (
          select pm.note as reason, round(sum(-pm.quantity * case when pm.recipe_id is not null then private.recipe_unit_cost(pm.recipe_id)
                                                                 else private.unit_cost_now(pm.material_id) end), 2) as value
            from public.prepared_movements pm
           where pm.type = 'write_off' and private.local_date(pm.created_at) between p_from and p_to
           group by pm.note) w),
      'issues_pending', (select count(*) from public.issue_batches where status = 'pending' and private.local_date(issued_at) <= p_to),
      'issues_disputed', (select count(*) from public.issue_batches where status = 'disputed' and private.local_date(issued_at) between p_from and p_to)));
end $$;

-- Payroll deductions
create table if not exists public.staff_deductions (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  deduction_date date not null default ((now() at time zone 'Africa/Lagos')::date),
  kind text not null check (kind in ('infraction','damage','other')),
  reason text not null check (char_length(trim(reason)) between 3 and 200),
  amount numeric(12,2) not null check (amount > 0),
  recovered_run uuid references public.pay_runs(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create index if not exists staff_deductions_staff on public.staff_deductions (staff_id) where recovered_run is null;

create or replace function private.pay_items(p_run uuid, p_upto date)
returns table (staff_id uuid, item_id uuid, item text, item_date date, amount numeric, reason text, included boolean)
language sql stable security definer set search_path = public as $$
  with r as (select * from public.pay_runs where id = p_run),
  lines as (select l.staff_id, l.gross + l.bonus as pay from public.pay_run_lines l where l.run_id = p_run),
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
returns void language sql security definer set search_path = public as $$
  update public.pay_run_lines l
     set advances = coalesce((select sum(p.amount) from private.pay_items(p_run, p_upto) p
                               where p.staff_id = l.staff_id and p.included and p.item = 'advance'), 0),
         deductions = coalesce((select sum(p.amount) from private.pay_items(p_run, p_upto) p
                                 where p.staff_id = l.staff_id and p.included and p.item <> 'advance'), 0)
   where l.run_id = p_run and exists (select 1 from public.pay_runs r where r.id = p_run and r.status = 'draft')
$$;

create or replace function public.create_pay_run(p_month date)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_run uuid; v_month date := date_trunc('month', p_month)::date;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if exists (select 1 from public.pay_runs where period_month = v_month) then
    raise exception 'A pay run for that month already exists';
  end if;
  insert into public.pay_runs (period_month) values (v_month) returning id into v_run;
  insert into public.pay_run_lines (run_id, staff_id, staff_name, days_worked, gross)
  select v_run, s.id, s.name, 26, case s.pay_type when 'monthly' then s.rate else s.rate * 26 end
  from public.staff s where s.active;
  perform private.refresh_pay_run(v_run, private.today());
  return v_run;
end $$;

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
                            where p.staff_id = l.staff_id and not p.included), 0))
      order by l.staff_name)
    from public.pay_run_lines l where l.run_id = p_run), '[]'::jsonb);
end $$;

create or replace function public.approve_pay_run(p_run uuid, p_account public.money_account, p_pay_date date default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_date date := coalesce(p_pay_date, private.today()); v_take uuid[];
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  perform 1 from public.pay_runs where id = p_run and status = 'draft' for update;
  if not found then
    perform 1 from public.pay_runs where id = p_run and status = 'approved';
    if found then return; end if; -- already approved: nothing to do
    raise exception 'Pay run not found';
  end if;
  -- Take every advance and deduction that fits in each person's pay; the rest waits for next month
  perform private.refresh_pay_run(p_run, v_date);
  -- Decide every item at once, before marking any, so marking one cannot change what fits
  select coalesce(array_agg(item_id), '{}') into v_take from private.pay_items(p_run, v_date) where included;
  update public.salary_advances set recovered_run = p_run where id = any(v_take);
  update public.staff_deductions set recovered_run = p_run where id = any(v_take);
  if exists (select 1 from public.pay_run_lines where run_id = p_run and net < 0) then
    raise exception 'A staff member has advances and deductions above their pay.';
  end if;
  update public.pay_runs set status = 'approved', pay_date = v_date, account = p_account where id = p_run;
end $$;

create or replace function private.delete_test_data(p_confirm text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_confirm is distinct from 'DELETE ALL TEST DATA' then
    raise exception 'Nothing deleted. Type the words DELETE ALL TEST DATA exactly, in capitals, between the quotes.';
  end if;
  truncate table public.prepared_movements, public.stock_movements, public.issue_batches, public.sale_lines,
    public.debt_repayments, public.sales, public.shifts, public.debtors, public.expenses, public.salary_advances, public.staff_deductions,
    public.pay_run_lines, public.pay_runs, public.capital_entries, public.request_log restart identity;
  update public.materials set stock_qty = 0, avg_cost = 0, ready_qty = 0 where stock_qty <> 0 or avg_cost <> 0 or ready_qty <> 0;
  update public.recipes set ready_qty = 0 where ready_qty <> 0;
  alter sequence public.receipt_seq restart with 1;
  truncate table public.audit_log restart identity;
  return 'Test data deleted. The next receipt will be MW-000001.';
end $$;

create or replace trigger audit_staff_deductions after insert or update or delete on public.staff_deductions
  for each row execute function private.audit();

alter table public.staff_deductions enable row level security;
drop policy if exists deductions_read on public.staff_deductions;
drop policy if exists deductions_insert on public.staff_deductions;
drop policy if exists deductions_delete on public.staff_deductions;
create policy deductions_read on public.staff_deductions for select to authenticated using (public.is_admin());
create policy deductions_insert on public.staff_deductions for insert to authenticated with check (public.is_admin() and recovered_run is null);
create policy deductions_delete on public.staff_deductions for delete to authenticated using (public.is_admin() and recovered_run is null);

revoke all on public.staff_deductions from anon, public, authenticated;
grant select, delete on public.staff_deductions to authenticated;
grant insert (client_ref, staff_id, deduction_date, kind, reason, amount) on public.staff_deductions to authenticated;
-- Deductions on a pay run now come from the recorded items, so they are no longer typed in
revoke update on public.pay_run_lines from authenticated;
grant update (days_worked, gross, bonus) on public.pay_run_lines to authenticated;

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 6 installed: Store + Data Entry role, owner-only kitchen corrections, payroll deductions' as result;
