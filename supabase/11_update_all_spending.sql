-- =====================================================================
-- Update 8 (28 Nov 2026): all spending on the Expenses screen
-- For a Supabase project set up before this date. Run 04 to 10 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
--
--  * Food stuff, ingredients, packaging and drinks for resale can be entered on the Expenses screen; they go into stock.
--  * Production costs not kept in stock (gas refills, firewood, grinding) are counted in the cost of sales.
--  * A spending report shows everything spent in a period, by group and category.
-- Existing expenses stay as running costs. The owner can mark any that were production costs in Data Entry > Expenses.
-- =====================================================================
begin;

alter table public.expenses add column if not exists cost_type text not null default 'operating'
  check (cost_type in ('production','operating'));

create or replace function private.do_receive(p_material uuid, p_purchase_units numeric, p_amount numeric,
  p_account public.money_account, p_supplier text, p_opening boolean, p_at timestamptz default now())
returns numeric language plpgsql security definer set search_path = public as $$
declare m public.materials; v_qty numeric; v_base numeric;
begin
  if p_purchase_units is null or p_purchase_units <= 0 or p_purchase_units > 100000 then raise exception 'Enter a quantity above zero'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 1000000000 then raise exception 'Enter a valid amount'; end if;
  select * into m from public.materials where id = p_material for update;
  if not found then raise exception 'Item not found'; end if;
  v_qty := round(p_purchase_units * m.units_per_purchase, 3);
  v_base := greatest(m.stock_qty, 0);
  insert into public.stock_movements (material_id, type, quantity, total_cost, account, supplier, created_at)
  values (p_material, case when p_opening then 'opening' else 'receive' end::public.movement_type,
          v_qty, round(p_amount, 2), case when p_opening then null else p_account end, left(coalesce(p_supplier, ''), 80), coalesce(p_at, now()));
  update public.materials
     set avg_cost = (v_base * private.unit_cost_now(p_material) + p_amount) / (v_base + v_qty),
         stock_qty = stock_qty + v_qty
   where id = p_material;
  return v_qty;
end $$;

create or replace function public.receive_stock(p_material uuid, p_purchase_units numeric, p_amount numeric,
  p_account public.money_account default 'cash', p_supplier text default '', p_opening boolean default false,
  p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_qty numeric; v_prev jsonb;
begin
  if not public.is_store() then raise exception 'Not allowed'; end if;
  if p_opening and not public.is_admin() then raise exception 'Only the admin can enter opening stock'; end if;
  v_prev := private.claim_request(p_ref, 'receive_stock');
  if v_prev is not null then return (v_prev->>'qty')::numeric; end if;
  v_qty := private.do_receive(p_material, p_purchase_units, p_amount, p_account, p_supplier, p_opening);
  perform private.remember_request(p_ref, jsonb_build_object('qty', v_qty));
  return v_qty;
end $$;

create or replace function public.record_purchase(p_items jsonb, p_account public.money_account, p_supplier text default '',
  p_date date default null, p_ref uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare it record; n int := 0; v_prev jsonb; v_date date := coalesce(p_date, private.today()); v_at timestamptz;
begin
  if not (public.is_office() or public.is_store()) then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'record_purchase');
  if v_prev is not null then return (v_prev->>'count')::int; end if;
  if p_account is null then raise exception 'Choose whether it was paid from cash or bank'; end if;
  if v_date > private.today() or v_date < private.today() - 31 then raise exception 'The date must be within the last 31 days'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then
    raise exception 'Add at least one item';
  end if;
  -- Today: the time now. An earlier day: midday on that day.
  v_at := case when v_date = private.today() then now() else (v_date + time '12:00') at time zone 'Africa/Lagos' end;
  for it in select * from jsonb_to_recordset(p_items) as x(material_id uuid, purchase_units numeric, amount numeric) loop
    if it.amount is null or it.amount <= 0 then raise exception 'Enter the amount paid for each item'; end if;
    perform private.do_receive(it.material_id, it.purchase_units, it.amount, p_account, p_supplier, false, v_at);
    n := n + 1;
  end loop;
  perform private.remember_request(p_ref, jsonb_build_object('count', n));
  return n;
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
    select r.pay_date, 'salaries', 'Salaries and wages', 'Pay run ' || to_char(r.period_month, 'Mon YYYY'),
           sum(l.net), r.account::text, null, r.created_at
      from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
     where public.is_admin() and r.status = 'approved' and r.pay_date between p_from and p_to
     group by r.id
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

create or replace function private.income(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_sales numeric; v_cogs numeric; v_waste numeric; v_sal numeric; v_exp jsonb; v_exp_total numeric; v_prod numeric; v_prod_list jsonb;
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
    'expenses', v_exp, 'expenses_total', round(v_exp_total, 2), 'salaries', round(v_sal, 2), 'wastage', round(v_waste, 2),
    'total_operating', round(v_exp_total + v_sal + v_waste, 2),
    'net_profit', round(v_sales - v_cogs - v_prod - v_exp_total - v_sal - v_waste, 2));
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
  select r.pay_date, r.account, -sum(l.net), 'salaries'
    from public.pay_runs r join public.pay_run_lines l on l.run_id = r.id
   where r.status = 'approved' group by r.id, r.pay_date, r.account
  union all
  select entry_date, account,
         case when type in ('opening_balance','owner_in') then amount else -amount end,
         case type when 'opening_balance' then 'owner_in' else type::text end
    from public.capital_entries where type <> 'equipment_opening';

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 8 installed: all spending on the Expenses screen' as result;
