-- =====================================================================
-- Update 1: shift opening and cashier handover (16 Nov 2026)
-- For a Supabase project that already ran the earlier 01_schema.sql.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
-- =====================================================================
begin;

alter table public.shifts add column if not exists opening_float numeric(14,2) not null default 0 check (opening_float >= 0);
alter table public.shifts add column if not exists opening_note text not null default '' check (char_length(opening_note) <= 200);
alter table public.shifts add column if not exists handover_from uuid references public.shifts(id);
alter table public.shifts add column if not exists expected_float numeric(14,2);
alter table public.shifts add column if not exists handover_difference numeric(14,2);
alter table public.shifts add column if not exists closed_by uuid references public.profiles(id);
alter table public.shifts add column if not exists cash_left numeric(14,2) check (cash_left >= 0);
alter table public.shifts add column if not exists cash_removed numeric(14,2);
alter table public.shifts add column if not exists closing_note text not null default '' check (char_length(closing_note) <= 200);
alter table public.shifts add column if not exists handed_over boolean not null default false;

-- Shifts closed before this update have nothing to hand over.
update public.shifts set handed_over = true where closed_at is not null and not handed_over;

drop function if exists public.close_shift(numeric);

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_n int; v_found int; c record;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  if jsonb_typeof(p_items) <> 'array' then raise exception 'The cart is empty'; end if;
  v_n := jsonb_array_length(p_items);
  if v_n = 0 or v_n > 100 then raise exception 'The cart is empty'; end if;

  create temp table _cart on commit drop as
    select m.id as menu_item_id, m.name, x.quantity, m.price, round(private.menu_item_cost(m.id), 2) as cost
    from jsonb_to_recordset(p_items) as x(menu_item_id uuid, quantity int)
    join public.menu_items m on m.id = x.menu_item_id and m.active;
  select count(*), sum(quantity * price) into v_found, v_total from _cart;
  if v_found <> v_n then raise exception 'An item in the cart is no longer on the menu. Refresh and try again.'; end if;
  if exists (select 1 from _cart where quantity is null or quantity < 1 or quantity > 999) then
    raise exception 'Quantities must be between 1 and 999';
  end if;
  if p_method = 'cash' then
    if p_tendered is null or p_tendered < v_total then raise exception 'Cash received is less than the total'; end if;
  else
    p_tendered := v_total;
  end if;

  select id into v_shift from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_shift is null then
    raise exception 'Open your shift first: tap Shift, count the cash in the till, then tap Open Shift.';
  end if;

  insert into public.sales (shift_id, cashier_id, total, payment_method, amount_tendered, change_due)
  values (v_shift, auth.uid(), v_total, p_method, p_tendered, p_tendered - v_total)
  returning * into v_sale;

  insert into public.sale_lines (sale_id, menu_item_id, name, quantity, unit_price, unit_cost, line_total)
  select v_sale.id, menu_item_id, name, quantity, price, cost, quantity * price from _cart;

  -- Resale items (drinks, water) leave stock at the moment of sale
  for c in
    select mc.material_id, sum(mc.quantity * k.quantity) as qty
    from _cart k
    join public.menu_item_components mc on mc.menu_item_id = k.menu_item_id and mc.material_id is not null
    join public.materials mt on mt.id = mc.material_id and mt.kind = 'resale'
    group by mc.material_id
  loop
    insert into public.stock_movements (material_id, type, quantity, total_cost, sale_id)
    values (c.material_id, 'sale', -c.qty, -round(c.qty * private.unit_cost_now(c.material_id), 2), v_sale.id);
    update public.materials set stock_qty = stock_qty - c.qty where id = c.material_id;
  end loop;
  drop table _cart;

  return jsonb_build_object(
    'id', v_sale.id, 'receipt_no', v_sale.receipt_no, 'total', v_sale.total,
    'payment_method', v_sale.payment_method, 'amount_tendered', v_sale.amount_tendered,
    'change_due', v_sale.change_due, 'created_at', v_sale.created_at,
    'cashier', (select full_name from public.profiles where id = auth.uid()),
    'lines', (select jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity,
              'unit_price', unit_price, 'line_total', line_total) order by id)
              from public.sale_lines where sale_id = v_sale.id));
end $$;

create or replace function public.open_shift(p_float numeric, p_note text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev public.shifts; v_id uuid; v_diff numeric; v_from text;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  if p_float is null or p_float < 0 or p_float > 100000000 then
    raise exception 'Enter the cash you counted in the till (enter 0 if it is empty)';
  end if;
  if exists (select 1 from public.shifts where cashier_id = auth.uid() and closed_at is null) then
    raise exception 'Your shift is already open';
  end if;
  select * into v_prev from public.shifts
   where closed_at is not null and not handed_over and cash_left is not null
   order by closed_at desc limit 1 for update;
  if found then
    v_diff := p_float - v_prev.cash_left;
    select full_name into v_from from public.profiles where id = v_prev.cashier_id;
  end if;
  -- Every earlier unclaimed close is superseded by this handover.
  update public.shifts set handed_over = true where closed_at is not null and not handed_over;
  insert into public.shifts (cashier_id, opening_float, opening_note, handover_from, expected_float, handover_difference)
  values (auth.uid(), round(p_float, 2), left(trim(coalesce(p_note, '')), 200), v_prev.id, v_prev.cash_left, v_diff)
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'opening_float', round(p_float, 2), 'expected_float', v_prev.cash_left,
    'handover_difference', v_diff, 'handover_from', v_from);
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
      'pos', coalesce(sum(total) filter (where status <> 'void' and payment_method = 'pos'), 0))
    from public.sales where shift_id = s.id);
end $$;

create or replace function private.do_close_shift(p_shift uuid, p_counted numeric, p_left numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.shifts; v_expected numeric;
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
  update public.shifts set closed_at = now(), closed_by = auth.uid(), expected_cash = v_expected,
         counted_cash = p_counted, difference = p_counted - v_expected,
         cash_left = round(p_left, 2), cash_removed = round(p_counted - p_left, 2),
         closing_note = left(trim(coalesce(p_note, '')), 200)
   where id = s.id;
  return jsonb_build_object('opening_float', s.opening_float, 'expected_cash', v_expected, 'counted_cash', p_counted,
    'difference', p_counted - v_expected, 'cash_left', round(p_left, 2), 'cash_removed', round(p_counted - p_left, 2));
end $$;

create or replace function public.close_shift(p_counted numeric, p_left numeric default 0, p_note text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  select id into v_id from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_id is null then raise exception 'No open shift'; end if;
  return private.do_close_shift(v_id, p_counted, p_left, p_note);
end $$;

create or replace function public.admin_close_shift(p_shift uuid, p_counted numeric, p_left numeric default 0, p_note text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return private.do_close_shift(p_shift, p_counted, p_left, coalesce(nullif(trim(p_note), ''), 'Closed by admin'));
end $$;

create or replace function public.dashboard(p_period text default 'month') returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_today date := private.today();
  v_month date := date_trunc('month', private.today())::date;
  v_from date; v_to date;
  v_fixed numeric; v_contrib numeric; v_income jsonb; v_pos jsonb; v_target numeric;
  v_perf jsonb; v_margins jsonb;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  case p_period
    when 'today' then v_from := v_today; v_to := v_today;
    when '7d' then v_from := v_today - 6; v_to := v_today;
    when 'last_month' then v_from := (v_month - interval '1 month')::date; v_to := v_month - 1;
    else v_from := v_month; v_to := v_today;
  end case;
  select target_markup_pct into v_target from public.settings where id = 1;
  select coalesce(sum(annual_amount), 0) / 365 into v_fixed from public.fixed_costs;

  -- Contribution per meal: real sales mix over 30 days, else the menu average
  select sum(l.quantity * (l.unit_price - l.unit_cost)) / nullif(sum(l.quantity), 0) into v_contrib
    from public.sale_lines l join public.sales s on s.id = l.sale_id
    join public.menu_items m on m.id = l.menu_item_id
   where s.status <> 'void' and m.counts_as_meal and s.created_at > now() - interval '30 days';
  if v_contrib is null or v_contrib <= 0 then
    select avg(price - private.menu_item_cost(id)) into v_contrib from public.menu_items where active and counts_as_meal;
  end if;

  v_income := private.income(v_month, v_today);
  v_pos := private.position(v_today);

  with perf as (
    select m.id, m.name, coalesce(sum(l.quantity), 0) as units,
           coalesce(sum(l.quantity * (l.unit_price - l.unit_cost)), 0) as profit
    from public.menu_items m
    left join (public.sale_lines l join public.sales s on s.id = l.sale_id and s.status <> 'void'
               and private.local_date(s.created_at) between v_from and v_to) on l.menu_item_id = m.id
    where m.active and m.counts_as_meal group by m.id)
  select jsonb_build_object(
    'has_sales', (select coalesce(sum(units), 0) > 0 from perf),
    'best_selling', (select jsonb_build_object('name', name, 'units', units, 'profit', round(profit, 2)) from perf order by units desc, name limit 1),
    'best_performing', (select jsonb_build_object('name', name, 'units', units, 'profit', round(profit, 2)) from perf order by profit desc, name limit 1),
    'worst_performing', (select jsonb_build_object('name', name, 'units', units, 'profit', round(profit, 2)) from perf order by profit asc, name limit 1))
  into v_perf;

  with mc as (
    select m.name, m.price, private.menu_item_cost(m.id) as cost
    from public.menu_items m where m.active and m.counts_as_meal and m.price > 0)
  select jsonb_build_object(
    'best_margin', (select jsonb_build_object('name', name, 'margin_pct', round((price - cost) / price * 100, 1), 'profit', round(price - cost, 2)) from mc order by (price - cost) / price desc, name limit 1),
    'least_margin', (select jsonb_build_object('name', name, 'margin_pct', round((price - cost) / price * 100, 1), 'profit', round(price - cost, 2)) from mc order by (price - cost) / price asc, name limit 1),
    'below_target', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'markup_pct', round((price - cost) / cost * 100, 1)) order by (price - cost) / cost), '[]'::jsonb)
                       from mc where cost > 0 and (price - cost) / cost * 100 < v_target))
  into v_margins;

  return jsonb_build_object(
    'period', p_period, 'period_from', v_from, 'period_to', v_to,
    'meals_24h', (select coalesce(sum(l.quantity), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                    join public.menu_items m on m.id = l.menu_item_id
                   where s.status <> 'void' and m.counts_as_meal and s.created_at > now() - interval '24 hours'),
    'meals_prev_24h', (select coalesce(sum(l.quantity), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                    join public.menu_items m on m.id = l.menu_item_id
                   where s.status <> 'void' and m.counts_as_meal
                     and s.created_at > now() - interval '48 hours' and s.created_at <= now() - interval '24 hours'),
    'sales_today', (select jsonb_build_object(
        'total', coalesce(sum(total), 0),
        'cash', coalesce(sum(total) filter (where payment_method = 'cash'), 0),
        'transfer', coalesce(sum(total) filter (where payment_method = 'transfer'), 0),
        'pos', coalesce(sum(total) filter (where payment_method = 'pos'), 0),
        'orders', count(*))
      from public.sales where status <> 'void' and private.local_date(created_at) = v_today),
    'sales_yesterday', (select coalesce(sum(total), 0) from public.sales
                         where status <> 'void' and private.local_date(created_at) = v_today - 1),
    'meals_today', (select coalesce(sum(l.quantity), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                    join public.menu_items m on m.id = l.menu_item_id
                   where s.status <> 'void' and m.counts_as_meal and private.local_date(s.created_at) = v_today),
    'break_even', jsonb_build_object('daily_fixed', round(v_fixed, 2), 'contribution', round(coalesce(v_contrib, 0), 2),
        'meals_needed', case when coalesce(v_contrib, 0) > 0 then ceil(v_fixed / v_contrib) end),
    'meals_this_month', (select coalesce(sum(l.quantity), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                    join public.menu_items m on m.id = l.menu_item_id
                   where s.status <> 'void' and m.counts_as_meal and private.local_date(s.created_at) >= v_month),
    'meals_last_month', (select coalesce(sum(l.quantity), 0) from public.sale_lines l join public.sales s on s.id = l.sale_id
                    join public.menu_items m on m.id = l.menu_item_id
                   where s.status <> 'void' and m.counts_as_meal
                     and private.local_date(s.created_at) >= (v_month - interval '1 month')::date
                     and private.local_date(s.created_at) < v_month),
    'performance', v_perf,
    'margins', v_margins,
    'month', jsonb_build_object('sales', v_income->'sales', 'gross_profit', v_income->'gross_profit', 'net_profit', v_income->'net_profit'),
    'cash', v_pos->'cash', 'bank', v_pos->'bank',
    'attention', jsonb_build_object(
      'low_stock', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'stock_qty', stock_qty, 'base_unit', base_unit, 'reorder_level', reorder_level) order by name), '[]'::jsonb)
                      from public.materials where active and reorder_level > 0 and stock_qty <= reorder_level),
      'pending_voids', (select count(*) from public.sales where status = 'void_requested'),
      'shift_differences', (select coalesce(jsonb_agg(jsonb_build_object('cashier', p.full_name, 'closed_at', s.closed_at, 'difference', s.difference) order by s.closed_at desc), '[]'::jsonb)
                      from public.shifts s join public.profiles p on p.id = s.cashier_id
                     where s.closed_at > now() - interval '7 days' and s.difference <> 0),
      'handover_differences', (select coalesce(jsonb_agg(jsonb_build_object('cashier', p.full_name, 'from', f.full_name, 'opened_at', s.opened_at, 'difference', s.handover_difference) order by s.opened_at desc), '[]'::jsonb)
                      from public.shifts s join public.profiles p on p.id = s.cashier_id
                      left join public.shifts h on h.id = s.handover_from left join public.profiles f on f.id = h.cashier_id
                     where s.opened_at > now() - interval '7 days' and s.handover_difference <> 0),
      'open_too_long', (select coalesce(jsonb_agg(jsonb_build_object('cashier', p.full_name, 'opened_at', s.opened_at) order by s.opened_at), '[]'::jsonb)
                      from public.shifts s join public.profiles p on p.id = s.cashier_id
                     where s.closed_at is null and s.opened_at < now() - interval '16 hours'),
      'price_changes', (select coalesce(jsonb_agg(jsonb_build_object('name', m.name, 'old_price', h.old_price, 'new_price', h.new_price, 'changed_at', h.changed_at, 'by', p.full_name) order by h.changed_at desc), '[]'::jsonb)
                      from public.menu_price_history h join public.menu_items m on m.id = h.menu_item_id
                      left join public.profiles p on p.id = h.changed_by
                     where h.changed_at > now() - interval '7 days'),
      'stock_adjustments', (select coalesce(jsonb_agg(jsonb_build_object('name', m.name, 'quantity', s.quantity, 'base_unit', m.base_unit, 'cost', s.total_cost, 'at', s.created_at, 'note', s.note) order by s.created_at desc), '[]'::jsonb)
                      from public.stock_movements s join public.materials m on m.id = s.material_id
                     where s.type = 'adjust' and s.created_at > now() - interval '7 days')));
end $$;

revoke execute on function public.open_shift(numeric, text) from public, anon;
revoke execute on function public.close_shift(numeric, numeric, text) from public, anon;
revoke execute on function public.admin_close_shift(uuid, numeric, numeric, text) from public, anon;
revoke execute on function private.do_close_shift(uuid, numeric, numeric, text) from public, anon, authenticated;
grant execute on function public.open_shift(numeric, text) to authenticated;
grant execute on function public.close_shift(numeric, numeric, text) to authenticated;
grant execute on function public.admin_close_shift(uuid, numeric, numeric, text) to authenticated;

commit;

select 'Update 1 installed: shift opening and handover' as result;
