-- =====================================================================
-- Update 5: the till sells only what the kitchen has handed over, never below zero (27 Nov 2026)
-- For a Supabase project set up before this date. Run 04, 05, 06 and 07 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
--
-- After it runs:
--  * Every menu item can be sold only up to what the kitchen has recorded. There is no switch to turn this off.
--  * Drinks and water: the store issues them to the kitchen (Issue to Kitchen), and the kitchen records what it
--    hands to the cashier on the Food Ready screen. The till sells only those.
--  * A menu item with no food or drink linked under Made from cannot be sold until it is linked.
--  * Any food balance that had gone below zero is set to zero (recorded as a count correction).
-- =====================================================================
begin;

-- Drinks at the counter, and a log that covers food and drinks
alter table public.materials add column if not exists ready_qty numeric(14,3) not null default 0 check (ready_qty >= 0);
alter table public.prepared_movements alter column recipe_id drop not null;
alter table public.prepared_movements add column if not exists material_id uuid references public.materials(id) on delete restrict;
do $$ begin
  alter table public.prepared_movements add constraint prepared_movements_one_item check (num_nonnulls(recipe_id, material_id) = 1);
exception when duplicate_object then null; end $$;
create index if not exists prepared_movements_material_id_created_at_idx on public.prepared_movements (material_id, created_at) where material_id is not null;

-- No negative balances: correct any that the old switch allowed, then forbid them
insert into public.prepared_movements (recipe_id, type, quantity, note)
select id, 'count', -ready_qty, 'Below zero before update 5: set to zero' from public.recipes where ready_qty < 0;
update public.recipes set ready_qty = 0 where ready_qty < 0;
do $$ begin
  alter table public.recipes add constraint recipes_ready_qty_check check (ready_qty >= 0);
exception when duplicate_object then null; end $$;
alter table public.settings alter column sell_only_prepared set default true;
update public.settings set sell_only_prepared = true where id = 1;

drop function if exists private.prepared_rows();

create or replace function private.counter_item(p_id uuid, out kind text, out name text, out unit text, out ready numeric)
language sql stable security definer set search_path = public as $$
  select 'food', r.name, r.yield_unit, r.ready_qty from public.recipes r where r.id = p_id
  union all
  select 'resale', m.name, m.base_unit, m.ready_qty from public.materials m where m.id = p_id and m.kind = 'resale'
  limit 1
$$;

create or replace function private.prepared_rows()
returns table (id uuid, name text, kind text, yield_unit text, keeps_days int, ready_qty numeric, produced_today numeric,
               sold_today numeric, wasted_today numeric, old_qty numeric, on_menu boolean, last_cooked timestamptz)
language sql stable security definer set search_path = public as $$
  with items as (
    select r.id, r.name, 'food'::text as kind, r.yield_unit, r.keeps_days, r.ready_qty
      from public.recipes r where r.active
    union all
    select m.id, m.name, 'resale', m.base_unit, 3650, m.ready_qty
      from public.materials m where m.kind = 'resale' and m.active)
  select i.id, i.name, i.kind, i.yield_unit, i.keeps_days, i.ready_qty,
         coalesce(t.produced, 0), coalesce(t.sold, 0), coalesce(t.wasted, 0),
         greatest(0, i.ready_qty - coalesce(f.fresh, 0)),
         exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                  where c.recipe_id = i.id or c.material_id = i.id),
         (select max(created_at) from public.prepared_movements pm where coalesce(pm.recipe_id, pm.material_id) = i.id and pm.type = 'produce')
    from items i
    left join lateral (
      select sum(quantity) filter (where type = 'produce') as produced,
             -sum(quantity) filter (where type in ('sale','void_return')) as sold,
             -sum(quantity) filter (where type = 'write_off') as wasted
        from public.prepared_movements pm
       where coalesce(pm.recipe_id, pm.material_id) = i.id
         and pm.created_at >= (private.today()::timestamp at time zone 'Africa/Lagos')) t on true
    left join lateral (
      select sum(quantity) as fresh from public.prepared_movements pm
       where coalesce(pm.recipe_id, pm.material_id) = i.id and pm.type = 'produce'
         and pm.created_at >= ((private.today() - i.keeps_days + 1)::timestamp at time zone 'Africa/Lagos')) f on true
   where i.ready_qty <> 0 or t.produced is not null or t.sold is not null
      or exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                  where c.recipe_id = i.id or c.material_id = i.id)
$$;

create or replace function private.expected_usage(p_from date, p_to date)
returns table (material_id uuid, qty numeric)
language sql stable security definer set search_path = public as $$
  with recursive x(recipe_id, qty, depth) as (
    select pm.recipe_id, sum(pm.quantity), 0 from public.prepared_movements pm
     where pm.type = 'produce' and pm.recipe_id is not null and private.local_date(pm.created_at) between p_from and p_to
     group by pm.recipe_id
    union all
    select l.sub_recipe_id, x.qty * l.quantity / r.yield_qty, x.depth + 1
      from x join public.recipes r on r.id = x.recipe_id
      join public.recipe_lines l on l.recipe_id = x.recipe_id and l.kind = 'recipe'
     where x.depth < 6)
  select material_id, sum(qty) from (
    select l.material_id, x.qty * l.quantity / r.yield_qty as qty
      from x join public.recipes r on r.id = x.recipe_id
      join public.recipe_lines l on l.recipe_id = x.recipe_id and l.kind = 'material'
    union all
    select pm.material_id, pm.quantity from public.prepared_movements pm
     where pm.type = 'produce' and pm.material_id is not null
       and private.local_date(pm.created_at) between p_from and p_to) u
   group by material_id
$$;

create or replace function private.counter_move(p_id uuid, p_type public.prepared_move, p_qty numeric, p_note text, p_sale uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_ready numeric; v_name text;
begin
  update public.recipes set ready_qty = ready_qty + p_qty where id = p_id and ready_qty + p_qty >= 0
  returning ready_qty, name into v_ready, v_name;
  if found then
    insert into public.prepared_movements (recipe_id, type, quantity, note, sale_id) values (p_id, p_type, p_qty, left(coalesce(p_note, ''), 200), p_sale);
    return v_ready;
  end if;
  update public.materials set ready_qty = ready_qty + p_qty where id = p_id and kind = 'resale' and ready_qty + p_qty >= 0
  returning ready_qty, name into v_ready, v_name;
  if found then
    insert into public.prepared_movements (material_id, type, quantity, note, sale_id) values (p_id, p_type, p_qty, left(coalesce(p_note, ''), 200), p_sale);
    return v_ready;
  end if;
  select c.name, c.ready into v_name, v_ready from private.counter_item(p_id) c;
  if v_name is null then raise exception 'Item not found'; end if;
  raise exception 'Not enough % ready: % left.', v_name, private.qty_text(floor(greatest(v_ready, 0)));
end $$;

create or replace function public.record_production(p_recipe uuid, p_qty numeric, p_note text default '', p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_ready numeric;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'record_production');
  if v_prev is not null then return (v_prev->>'ready')::numeric; end if;
  if p_qty is null or p_qty <= 0 or p_qty > 100000 then raise exception 'Enter how many (above zero)'; end if;
  v_ready := private.counter_move(p_recipe, 'produce', round(p_qty, 3), trim(coalesce(p_note, '')));
  perform private.remember_request(p_ref, jsonb_build_object('ready', v_ready));
  return v_ready;
end $$;

create or replace function public.write_off_prepared(p_recipe uuid, p_qty numeric, p_reason text, p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_ready numeric;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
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
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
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
  if not public.is_office() then raise exception 'Only the admin or data entry can remove an entry'; end if;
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

create or replace function public.recent_production(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', pm.id, 'quantity', pm.quantity, 'note', pm.note,
            'at', pm.created_at, 'by', p.full_name) order by pm.created_at desc)
     from public.prepared_movements pm left join public.profiles p on p.id = pm.created_by
    where coalesce(pm.recipe_id, pm.material_id) = p_id and pm.type = 'produce'
      and pm.created_at >= ((private.today() - 1)::timestamp at time zone 'Africa/Lagos')), '[]'::jsonb);
end $$;

create or replace function public.menu_availability() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_till() or public.is_kitchen()) then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'enforced', true,
    'items', coalesce((select jsonb_object_agg(m.id, coalesce(x.available, 0)) from public.menu_items m
        left join (
          select c.menu_item_id, min(floor(greatest(coalesce(r.ready_qty, mt.ready_qty), 0) / c.quantity))::int as available
            from public.menu_item_components c
            left join public.recipes r on r.id = c.recipe_id
            left join public.materials mt on mt.id = c.material_id and mt.kind = 'resale'
           where r.id is not null or mt.id is not null
           group by c.menu_item_id) x on x.menu_item_id = m.id
       where m.active), '{}'::jsonb),
    'unlinked', coalesce((select jsonb_agg(m.id) from public.menu_items m where m.active and not exists (
        select 1 from public.menu_item_components c left join public.materials mt on mt.id = c.material_id
         where c.menu_item_id = m.id and (c.recipe_id is not null or mt.kind = 'resale'))), '[]'::jsonb));
end $$;

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
  p_ref uuid default null, p_debtor uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_n int; v_found int; c record; v_prev jsonb; v_result jsonb;
  v_unlinked text; v_debtor public.debtors; v_owed numeric := 0;
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  -- A repeat of a sale that was already saved returns the original receipt.
  v_prev := private.claim_request(p_ref, 'create_sale');
  if v_prev is not null then return v_prev; end if;
  if p_method is null then raise exception 'Choose how the customer is paying'; end if;
  if jsonb_typeof(p_items) <> 'array' then raise exception 'The cart is empty'; end if;
  v_n := jsonb_array_length(p_items);
  if v_n = 0 or v_n > 100 then raise exception 'The cart is empty'; end if;

  create temp table _cart on commit drop as
    select m.id as menu_item_id, m.name, x.quantity, m.price, m.deal_qty, m.deal_price,
           round(private.menu_item_cost(m.id), 2) as cost
    from jsonb_to_recordset(p_items) as x(menu_item_id uuid, quantity int)
    join public.menu_items m on m.id = x.menu_item_id and m.active;
  select count(*) into v_found from _cart;
  if v_found <> v_n then raise exception 'An item in the cart is no longer on the menu. Refresh and try again.'; end if;
  if exists (select 1 from _cart where quantity is null or quantity < 1 or quantity > 999) then
    raise exception 'Quantities must be between 1 and 999';
  end if;
  if (select count(distinct menu_item_id) from _cart) <> v_n then raise exception 'An item appears twice in the cart. Refresh and try again.'; end if;
  select sum(private.line_total(quantity, price, deal_qty, deal_price)) into v_total from _cart;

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

  insert into public.sales (shift_id, cashier_id, total, payment_method, amount_tendered, change_due, debtor_id)
  values (v_shift, auth.uid(), v_total, p_method, p_tendered, greatest(p_tendered - v_total, 0), p_debtor)
  returning * into v_sale;

  insert into public.sale_lines (sale_id, menu_item_id, name, quantity, unit_price, unit_cost, line_total, discount)
  select v_sale.id, menu_item_id, name, quantity, price, cost, private.line_total(quantity, price, deal_qty, deal_price),
         quantity * price - private.line_total(quantity, price, deal_qty, deal_price)
  from _cart;

  -- Every item must be linked to food or a drink the kitchen counts. Nothing is sold past zero.
  select string_agg(k.name, ', ') into v_unlinked from _cart k
   where not exists (select 1 from public.menu_item_components mc left join public.materials mt on mt.id = mc.material_id
                      where mc.menu_item_id = k.menu_item_id and (mc.recipe_id is not null or mt.kind = 'resale'));
  if v_unlinked is not null then
    raise exception '% cannot be sold yet: it is not linked to any food or drink the kitchen counts. The admin sets this in Menu and Prices > Made from.', v_unlinked;
  end if;
  for c in
    select coalesce(mc.recipe_id, mc.material_id) as item_id, sum(mc.quantity * k.quantity) as qty
    from _cart k
    join public.menu_item_components mc on mc.menu_item_id = k.menu_item_id
    left join public.materials mt on mt.id = mc.material_id
    where mc.recipe_id is not null or mt.kind = 'resale'
    group by 1 order by 1
  loop
    perform private.counter_move(c.item_id, 'sale', -c.qty, '', v_sale.id);
  end loop;
  drop table _cart;

  v_result := jsonb_build_object(
    'id', v_sale.id, 'receipt_no', v_sale.receipt_no, 'total', v_sale.total,
    'payment_method', v_sale.payment_method, 'amount_tendered', v_sale.amount_tendered,
    'change_due', v_sale.change_due, 'created_at', v_sale.created_at,
    'cashier', (select full_name from public.profiles where id = auth.uid()),
    'debtor', v_debtor.name,
    'debtor_balance', case when v_debtor.id is not null then v_owed + v_total end,
    'lines', (select jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity,
              'unit_price', unit_price, 'line_total', line_total, 'discount', discount) order by id)
              from public.sale_lines where sale_id = v_sale.id));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

create or replace function public.decide_void(p_sale uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = public as $$
declare mv record; pv record;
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
  -- Food and drinks go back to the counter balance (older sales also return drinks to the store above)
  for pv in select coalesce(recipe_id, material_id) as item_id, quantity from public.prepared_movements where sale_id = p_sale and type = 'sale' loop
    perform private.counter_move(pv.item_id, 'void_return', -pv.quantity, 'Sale voided', p_sale);
  end loop;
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
      'issues_pending', (select count(*) from public.issue_batches where status = 'pending' and private.local_date(issued_at) <= p_to),
      'issues_disputed', (select count(*) from public.issue_batches where status = 'disputed' and private.local_date(issued_at) between p_from and p_to)));
end $$;

create or replace function public.delete_item(p_kind text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_name text; v_users text;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  if p_kind = 'menu' then
    select name into v_name from public.menu_items where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    if exists (select 1 from public.sale_lines where menu_item_id = p_id) then
      update public.menu_items set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has past sales, so it was taken off the menu instead. Its sales stay in the reports.');
    end if;
    delete from public.menu_items where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');

  elsif p_kind = 'recipe' then
    select name into v_name from public.recipes where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    select string_agg(distinct m.name, ', ') into v_users
      from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id where c.recipe_id = p_id;
    if v_users is not null then
      raise exception '% is used by the menu item(s): %. Remove it from those items first (Menu and Prices > item > Made from).', v_name, v_users;
    end if;
    select string_agg(distinct r.name, ', ') into v_users
      from public.recipe_lines l join public.recipes r on r.id = l.recipe_id where l.sub_recipe_id = p_id and r.active;
    if v_users is not null then
      raise exception '% is used inside the recipe(s): %. Remove that line from those recipes first.', v_name, v_users;
    end if;
    if exists (select 1 from public.prepared_movements where recipe_id = p_id) then
      if (select ready_qty from public.recipes where id = p_id) <> 0 then
        raise exception 'The kitchen still has % recorded. Ask the kitchen to write it off or count it to zero first.', v_name;
      end if;
      update public.recipes set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has kitchen records, so it was hidden instead. Its records stay in the reports.');
    end if;
    delete from public.recipes where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');

  elsif p_kind = 'material' then
    select name into v_name from public.materials where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    select string_agg(distinct r.name, ', ') into v_users
      from public.recipe_lines l join public.recipes r on r.id = l.recipe_id where l.material_id = p_id and r.active;
    if v_users is not null then
      raise exception '% is used in the recipe(s): %. Remove that line from those recipes first.', v_name, v_users;
    end if;
    select string_agg(distinct m.name, ', ') into v_users
      from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id where c.material_id = p_id;
    if v_users is not null then
      raise exception '% is sold as part of: %. Remove it from those menu items first.', v_name, v_users;
    end if;
    if exists (select 1 from public.stock_movements where material_id = p_id)
       or exists (select 1 from public.prepared_movements where material_id = p_id)
       or exists (select 1 from public.recipe_lines where material_id = p_id) then
      if (select ready_qty from public.materials where id = p_id) <> 0 then
        raise exception 'The cashier still has % recorded. Reset it to zero on the kitchen screen first.', v_name;
      end if;
      if (select stock_qty from public.materials where id = p_id) <> 0 then
        raise exception 'The store still has % in stock. Count it to zero first (Stock > Count).', v_name;
      end if;
      update public.materials set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has stock records, so it was hidden instead. Its records stay in the reports.');
    end if;
    delete from public.materials where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');
  end if;
  raise exception 'Unknown item type';
end $$;

create or replace function private.delete_test_data(p_confirm text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_confirm is distinct from 'DELETE ALL TEST DATA' then
    raise exception 'Nothing deleted. Type the words DELETE ALL TEST DATA exactly, in capitals, between the quotes.';
  end if;
  truncate table public.prepared_movements, public.stock_movements, public.issue_batches, public.sale_lines,
    public.debt_repayments, public.sales, public.shifts, public.debtors, public.expenses, public.salary_advances,
    public.pay_run_lines, public.pay_runs, public.capital_entries, public.request_log restart identity;
  update public.materials set stock_qty = 0, avg_cost = 0, ready_qty = 0 where stock_qty <> 0 or avg_cost <> 0 or ready_qty <> 0;
  update public.recipes set ready_qty = 0 where ready_qty <> 0;
  alter sequence public.receipt_seq restart with 1;
  truncate table public.audit_log restart identity;
  return 'Test data deleted. The next receipt will be MW-000001.';
end $$;

create or replace trigger audit_prepared_removed after delete on public.prepared_movements
  for each row execute function private.audit();

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 5 installed: the till sells only what the kitchen has handed over' as result;
