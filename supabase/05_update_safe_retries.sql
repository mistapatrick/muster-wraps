-- =====================================================================
-- Update 2: safe retries (17 Nov 2026)
-- Stops a sale, delivery, issue, shift, expense, advance or capital entry from being recorded twice
-- when a reply is lost on a weak network and the user taps again.
-- For a Supabase project set up before 17 Nov 2026. Run 04 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
-- =====================================================================
begin;

create table if not exists public.request_log (
  client_ref uuid primary key,
  kind text not null,
  user_id uuid,
  result jsonb,
  created_at timestamptz not null default now()
);
alter table public.request_log enable row level security;
revoke all on public.request_log from public, anon, authenticated;

alter table public.expenses add column if not exists client_ref uuid unique;
alter table public.capital_entries add column if not exists client_ref uuid unique;
alter table public.salary_advances add column if not exists client_ref uuid unique;

create or replace function private.claim_request(p_ref uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.request_log;
begin
  if p_ref is null then return null; end if;
  insert into public.request_log (client_ref, kind, user_id) values (p_ref, p_kind, auth.uid())
  on conflict (client_ref) do nothing;
  if found then return null; end if;
  -- A concurrent first attempt has committed by now (the insert above waited for it).
  select * into r from public.request_log where client_ref = p_ref;
  if r.user_id is distinct from auth.uid() or r.kind <> p_kind then
    raise exception 'This request reference has already been used';
  end if;
  if r.result is null then raise exception 'This request is still being processed. Wait a moment, then check before trying again.'; end if;
  return r.result;
end $$;
create or replace function private.remember_request(p_ref uuid, p_result jsonb)
returns void language sql security definer set search_path = public as $$
  update public.request_log set result = p_result where client_ref = p_ref and p_ref is not null
$$;

-- The functions below gain a p_ref parameter, so the old versions are removed first.
drop function if exists public.create_sale(jsonb, public.pay_method, numeric);
drop function if exists public.receive_stock(uuid, numeric, numeric, public.money_account, text, boolean);
drop function if exists public.issue_stock(jsonb, text);
drop function if exists public.open_shift(numeric, text);
drop function if exists public.close_shift(numeric, numeric, text);
drop function if exists public.admin_close_shift(uuid, numeric, numeric, text);

create or replace function public.receive_stock(p_material uuid, p_purchase_units numeric, p_amount numeric,
  p_account public.money_account default 'cash', p_supplier text default '', p_opening boolean default false,
  p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare m public.materials; v_qty numeric; v_base numeric; v_prev jsonb;
begin
  if not public.is_store() then raise exception 'Not allowed'; end if;
  if p_opening and not public.is_admin() then raise exception 'Only the admin can enter opening stock'; end if;
  v_prev := private.claim_request(p_ref, 'receive_stock');
  if v_prev is not null then return (v_prev->>'qty')::numeric; end if;
  if p_purchase_units is null or p_purchase_units <= 0 or p_purchase_units > 100000 then raise exception 'Enter a quantity above zero'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 1000000000 then raise exception 'Enter a valid amount'; end if;
  select * into m from public.materials where id = p_material for update;
  if not found then raise exception 'Item not found'; end if;
  v_qty := round(p_purchase_units * m.units_per_purchase, 3);
  v_base := greatest(m.stock_qty, 0);
  insert into public.stock_movements (material_id, type, quantity, total_cost, account, supplier)
  values (p_material, case when p_opening then 'opening' else 'receive' end::public.movement_type,
          v_qty, round(p_amount, 2), case when p_opening then null else p_account end, left(coalesce(p_supplier, ''), 80));
  update public.materials
     set avg_cost = (v_base * private.unit_cost_now(p_material) + p_amount) / (v_base + v_qty),
         stock_qty = stock_qty + v_qty
   where id = p_material;
  perform private.remember_request(p_ref, jsonb_build_object('qty', v_qty));
  return v_qty;
end $$;

create or replace function public.issue_stock(p_items jsonb, p_note text default '', p_ref uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare it record; m public.materials; n int := 0; v_prev jsonb;
begin
  if not public.is_store() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'issue_stock');
  if v_prev is not null then return (v_prev->>'count')::int; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 100 then
    raise exception 'Choose at least one item';
  end if;
  for it in select * from jsonb_to_recordset(p_items) as x(material_id uuid, quantity numeric) loop
    if it.quantity is null or it.quantity <= 0 then raise exception 'Quantities must be above zero'; end if;
    select * into m from public.materials where id = it.material_id for update;
    if not found then raise exception 'Item not found'; end if;
    if it.quantity > m.stock_qty then
      raise exception 'Only % % of % in stock', trim(to_char(m.stock_qty, 'FM999999990.###')), m.base_unit, m.name;
    end if;
    insert into public.stock_movements (material_id, type, quantity, total_cost, note)
    values (m.id, 'issue', -it.quantity, -round(it.quantity * private.unit_cost_now(m.id), 2), left(coalesce(p_note, ''), 200));
    update public.materials set stock_qty = stock_qty - it.quantity where id = m.id;
    n := n + 1;
  end loop;
  perform private.remember_request(p_ref, jsonb_build_object('count', n));
  return n;
end $$;

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
  p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_n int; v_found int; c record; v_prev jsonb; v_result jsonb;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  -- A repeat of a sale that was already saved returns the original receipt.
  v_prev := private.claim_request(p_ref, 'create_sale');
  if v_prev is not null then return v_prev; end if;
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

  v_result := jsonb_build_object(
    'id', v_sale.id, 'receipt_no', v_sale.receipt_no, 'total', v_sale.total,
    'payment_method', v_sale.payment_method, 'amount_tendered', v_sale.amount_tendered,
    'change_due', v_sale.change_due, 'created_at', v_sale.created_at,
    'cashier', (select full_name from public.profiles where id = auth.uid()),
    'lines', (select jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity,
              'unit_price', unit_price, 'line_total', line_total) order by id)
              from public.sale_lines where sale_id = v_sale.id));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.request_void(p_sale uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason for the void'; end if;
  update public.sales set status = 'void_requested', void_reason = left(trim(p_reason), 200)
   where id = p_sale and status = 'completed' and (cashier_id = auth.uid() or public.is_admin());
  if found then return; end if;
  -- Already requested: a repeat is not an error.
  perform 1 from public.sales where id = p_sale and status = 'void_requested' and (cashier_id = auth.uid() or public.is_admin());
  if not found then raise exception 'Sale not found or already voided'; end if;
end $$;

create or replace function public.decide_void(p_sale uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = public as $$
declare mv record;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if not p_approve then
    update public.sales set status = 'completed' where id = p_sale and status = 'void_requested';
    if found then return; end if;
    perform 1 from public.sales where id = p_sale and status = 'completed';
    if found then return; end if; -- already rejected
    raise exception 'No void request on this sale';
  end if;
  update public.sales set status = 'void' where id = p_sale and status in ('void_requested','completed');
  if not found then
    perform 1 from public.sales where id = p_sale and status = 'void';
    if found then return; end if; -- already voided: stock was returned the first time
    raise exception 'Sale not found';
  end if;
  for mv in select material_id, quantity, total_cost from public.stock_movements where sale_id = p_sale and type = 'sale' loop
    insert into public.stock_movements (material_id, type, quantity, total_cost, sale_id, note)
    values (mv.material_id, 'void_return', -mv.quantity, -mv.total_cost, p_sale, 'Sale voided');
    update public.materials set stock_qty = stock_qty - mv.quantity where id = mv.material_id;
  end loop;
end $$;

create or replace function public.open_shift(p_float numeric, p_note text default '', p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev public.shifts; v_id uuid; v_diff numeric; v_from text; v_done jsonb; v_result jsonb;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  v_done := private.claim_request(p_ref, 'open_shift');
  if v_done is not null then return v_done; end if;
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
  v_result := jsonb_build_object('id', v_id, 'opening_float', round(p_float, 2), 'expected_float', v_prev.cash_left,
    'handover_difference', v_diff, 'handover_from', v_from);
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.close_shift(p_counted numeric, p_left numeric default 0, p_note text default '', p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_done jsonb; v_result jsonb;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  v_done := private.claim_request(p_ref, 'close_shift');
  if v_done is not null then return v_done; end if;
  select id into v_id from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_id is null then raise exception 'No open shift'; end if;
  v_result := private.do_close_shift(v_id, p_counted, p_left, p_note);
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.admin_close_shift(p_shift uuid, p_counted numeric, p_left numeric default 0, p_note text default '',
  p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_done jsonb; v_result jsonb;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  v_done := private.claim_request(p_ref, 'admin_close_shift');
  if v_done is not null then return v_done; end if;
  v_result := private.do_close_shift(p_shift, p_counted, p_left, coalesce(nullif(trim(p_note), ''), 'Closed by admin'));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.approve_pay_run(p_run uuid, p_account public.money_account, p_pay_date date default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_date date := coalesce(p_pay_date, private.today());
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  perform 1 from public.pay_runs where id = p_run and status = 'draft' for update;
  if not found then
    perform 1 from public.pay_runs where id = p_run and status = 'approved';
    if found then return; end if; -- already approved: nothing to do
    raise exception 'Pay run not found';
  end if;
  -- Recover every outstanding advance dated on or before the pay date
  update public.salary_advances a set recovered_run = p_run
   where a.recovered_run is null and a.advance_date <= v_date
     and a.staff_id in (select staff_id from public.pay_run_lines where run_id = p_run);
  update public.pay_run_lines l set advances = coalesce(
    (select sum(a.amount) from public.salary_advances a where a.recovered_run = p_run and a.staff_id = l.staff_id), 0)
   where l.run_id = p_run;
  if exists (select 1 from public.pay_run_lines where run_id = p_run and net < 0) then
    raise exception 'A staff member has advances and deductions above their pay. Reduce the deduction or add a bonus.';
  end if;
  update public.pay_runs set status = 'approved', pay_date = v_date, account = p_account where id = p_run;
end $$;

revoke execute on function private.claim_request(uuid, text) from public, anon, authenticated;
revoke execute on function private.remember_request(uuid, jsonb) from public, anon, authenticated;
revoke execute on function public.create_sale(jsonb, public.pay_method, numeric, uuid) from public, anon;
revoke execute on function public.receive_stock(uuid, numeric, numeric, public.money_account, text, boolean, uuid) from public, anon;
revoke execute on function public.issue_stock(jsonb, text, uuid) from public, anon;
revoke execute on function public.open_shift(numeric, text, uuid) from public, anon;
revoke execute on function public.close_shift(numeric, numeric, text, uuid) from public, anon;
revoke execute on function public.admin_close_shift(uuid, numeric, numeric, text, uuid) from public, anon;
revoke execute on function public.request_void(uuid, text) from public, anon;
revoke execute on function public.decide_void(uuid, boolean) from public, anon;
revoke execute on function public.approve_pay_run(uuid, public.money_account, date) from public, anon;
grant execute on function public.create_sale(jsonb, public.pay_method, numeric, uuid) to authenticated;
grant execute on function public.receive_stock(uuid, numeric, numeric, public.money_account, text, boolean, uuid) to authenticated;
grant execute on function public.issue_stock(jsonb, text, uuid) to authenticated;
grant execute on function public.open_shift(numeric, text, uuid) to authenticated;
grant execute on function public.close_shift(numeric, numeric, text, uuid) to authenticated;
grant execute on function public.admin_close_shift(uuid, numeric, numeric, text, uuid) to authenticated;
grant execute on function public.request_void(uuid, text) to authenticated;
grant execute on function public.decide_void(uuid, boolean) to authenticated;
grant execute on function public.approve_pay_run(uuid, public.money_account, date) to authenticated;
grant insert (client_ref) on public.salary_advances to authenticated;

commit;

select 'Update 2 installed: safe retries' as result;
