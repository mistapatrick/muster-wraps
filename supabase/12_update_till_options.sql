-- =====================================================================
-- Update 9 (12 Dec 2026): swallow with free soup, half plates, discounts, staff and companion prices, quick add
-- For a Supabase project set up before this date. Run 04 to 11 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
--
--  * A swallow is sold on its own; the customer picks one soup, or two to mix (half of each), at no charge.
--    The soup served is taken from the kitchen's count and its cost is added to the swallow's cost.
--  * Half plates: give an item a half price and the till offers Full or Half; a half takes half a portion.
--  * Staff prices: a staff sale uses each item's staff price.
--  * Discounts: money off a sale with a reason. A cashier can give up to a limit the owner sets (N500 to start).
--  * Companion price: e.g. Egg at N300 (up to 2) with each Noodles, N350 on its own.
--  * Quick add: one form makes a new drink or dish and links it so it can be posted to the till.
-- The existing "Soup + Swallow" combo items are not changed here. Run 12a afterwards to replace them (optional).
-- =====================================================================
begin;

alter table public.settings add column if not exists cashier_discount_max numeric(12,2) not null default 500
  check (cashier_discount_max >= 0);
alter table public.menu_items add column if not exists half_price numeric(12,2) check (half_price >= 0);
alter table public.menu_items add column if not exists staff_price numeric(12,2) check (staff_price >= 0);
alter table public.menu_items add column if not exists with_soup boolean not null default false;
alter table public.menu_items add column if not exists is_soup boolean not null default false;
alter table public.menu_items add column if not exists companion_id uuid references public.menu_items(id) on delete set null;
alter table public.menu_items add column if not exists companion_price numeric(12,2) check (companion_price >= 0);
alter table public.menu_items add column if not exists companion_max int check (companion_max between 1 and 10);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'menu_items_soup_kind') then
    alter table public.menu_items add constraint menu_items_soup_kind check (not (with_soup and is_soup));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'menu_items_companion_set') then
    alter table public.menu_items add constraint menu_items_companion_set
      check ((companion_id is null) = (companion_price is null) and (companion_id is null) = (companion_max is null));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'menu_items_companion_self') then
    alter table public.menu_items add constraint menu_items_companion_self check (companion_id is null or companion_id <> id);
  end if;
end $$;
alter table public.sales add column if not exists discount numeric(14,2) not null default 0 check (discount >= 0);
alter table public.sales add column if not exists discount_reason text not null default '' check (char_length(discount_reason) <= 200);
alter table public.sales add column if not exists staff_id uuid references public.staff(id);
alter table public.sale_lines add column if not exists portion numeric(5,3) not null default 1 check (portion > 0 and portion <= 1);
grant select (portion) on public.sale_lines to authenticated;

drop function if exists public.create_sale(jsonb, public.pay_method, numeric, uuid, uuid);

create or replace function public.menu_availability() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_till() or public.is_kitchen()) then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'enforced', true,
    'items', coalesce((select jsonb_object_agg(m.id, coalesce(x.available, 0)) from public.menu_items m
        left join (
          -- Whole plates, or a half when half a plate is left (only sold as a half when the item has a half price)
          select c.menu_item_id, (min(floor(greatest(coalesce(r.ready_qty, mt.ready_qty), 0) / c.quantity * 2)) / 2)::float8 as available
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

create or replace function public.set_cashier_discount_max(p_amount numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only the owner can change the cashier discount limit'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 10000000 then raise exception 'Enter an amount of zero or more'; end if;
  update public.settings set cashier_discount_max = round(p_amount, 2) where id = 1;
end $$;

create or replace function public.staff_for_till() returns table (id uuid, name text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  return query select s.id, s.name from public.staff s where s.active order by s.name;
end $$;

create or replace function public.create_sale_item(p_name text, p_category text, p_price numeric, p_kind text,
  p_unit text default 'Plate', p_pack text default 'Unit', p_pack_price numeric default 0, p_pack_qty numeric default 1,
  p_half_price numeric default null, p_ref uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_name text := trim(coalesce(p_name, '')); v_item uuid; v_src uuid; v_kind public.material_kind;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'create_sale_item');
  if v_prev is not null then return (v_prev->>'id')::uuid; end if;
  if char_length(v_name) < 2 then raise exception 'Type the item name'; end if;
  if p_price is null or p_price < 0 then raise exception 'Enter the selling price'; end if;
  if p_half_price is not null and (p_half_price <= 0 or p_half_price > p_price) then raise exception 'The half price must be above zero and not more than the full price'; end if;
  if p_category is null or p_category not in ('Meals','Soup & Swallow','Proteins','Pastries','Drinks') then raise exception 'Choose a category'; end if;
  if p_kind not in ('resale','cooked') then raise exception 'Choose bought for resale or made in the kitchen'; end if;
  if exists (select 1 from public.menu_items where lower(name) = lower(v_name)) then
    raise exception '% is already on the menu. Open it in Menu and Prices instead.', v_name;
  end if;
  if p_kind = 'resale' then
    if p_pack_qty is null or p_pack_qty <= 0 then raise exception 'Enter how many come in a pack'; end if;
    select id, kind into v_src, v_kind from public.materials where lower(name) = lower(v_name);
    if v_src is null then
      insert into public.materials (name, kind, purchase_unit, purchase_price, units_per_purchase, base_unit)
      values (v_name, 'resale', left(coalesce(nullif(trim(p_pack), ''), 'Unit'), 40), greatest(coalesce(p_pack_price, 0), 0), p_pack_qty, 'piece')
      returning id into v_src;
    elsif v_kind <> 'resale' then
      raise exception '% is already in the store as an ingredient. Use a different name.', v_name;
    else
      update public.materials set active = true where id = v_src;
    end if;
  else
    select id into v_src from public.recipes where lower(name) = lower(v_name);
    if v_src is null then
      insert into public.recipes (name, yield_qty, yield_unit, quantities_estimated)
      values (v_name, 1, left(coalesce(nullif(trim(p_unit), ''), 'Plate'), 30), true) returning id into v_src;
    else
      update public.recipes set active = true where id = v_src;
    end if;
  end if;
  insert into public.menu_items (name, category, price, half_price, counts_as_meal, sort_order)
  values (v_name, p_category, p_price, p_half_price, p_category not in ('Drinks'), 1000)
  returning id into v_item;
  insert into public.menu_item_components (menu_item_id, recipe_id, material_id, quantity)
  values (v_item, case when p_kind = 'cooked' then v_src end, case when p_kind = 'resale' then v_src end, 1);
  perform private.remember_request(p_ref, jsonb_build_object('id', v_item));
  return v_item;
end $$;

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
  p_ref uuid default null, p_debtor uuid default null, p_discount numeric default 0, p_discount_reason text default '',
  p_staff uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_sub numeric; v_disc numeric := 0; v_n int; v_found int; c record;
  v_prev jsonb; v_result jsonb; v_unlinked text; v_debtor public.debtors; v_owed numeric := 0; v_reason text;
  v_staff_id uuid; v_staff_name text; v_cap numeric; v_big int; v_bad text;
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
  if exists (select 1 from _cart where jsonb_typeof(soups) <> 'array' or jsonb_array_length(soups) > 2) then
    raise exception 'Choose one soup, or two to mix';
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
           k.portion / jsonb_array_length(k.soups) as portion
    from _cart k
    cross join lateral jsonb_array_elements_text(k.soups) with ordinality as s(v, ord)
    left join public.menu_items m on m.id = s.v::uuid and m.active;
  if exists (select 1 from _soup where menu_item_id is null or not is_soup) then
    raise exception 'A soup in the cart is no longer on the menu. Refresh and try again.';
  end if;
  if exists (select 1 from _soup group by ln having count(distinct menu_item_id) <> count(*)) then
    raise exception 'Choose two different soups to mix';
  end if;

  -- How many go at the companion price: e.g. up to 2 eggs at N300 for each Noodles in the cart.
  update _cart k set comp_n = least(k.quantity, k.companion_max * coalesce((select sum(o.quantity) from _cart o where o.menu_item_id = k.companion_id), 0))
   where k.companion_id is not null and not k.half;
  -- Prices: staff price, then a half price, then the companion price (Egg with Noodles), then multi-buy offers.
  update _cart k set unit_price = case
      when v_staff_id is not null and k.staff_price is not null then
        case when k.half then least(k.half_price, round(k.staff_price / 2, 2)) else k.staff_price end
      when k.half then k.half_price else k.price end;
  update _cart k set line_total = case
      when v_staff_id is not null and k.staff_price is not null then k.quantity * k.unit_price
      when k.half then k.quantity * k.unit_price
      when k.companion_id is not null then
        k.comp_n * k.companion_price + private.line_total(k.quantity - k.comp_n, k.price, k.deal_qty, k.deal_price)
      else private.line_total(k.quantity, k.price, k.deal_qty, k.deal_price) end;
  select string_agg(name, ', ') into v_bad from _cart where is_soup and unit_price = 0;
  if v_bad is not null then
    raise exception '% has no price on its own yet. Serve it with a swallow, or ask the admin to set a price for it alone.', v_bad;
  end if;
  -- Cost of the plate includes the soup served with it.
  update _cart k set cost = round(private.menu_item_cost(k.menu_item_id) * k.portion
      + coalesce((select sum(private.menu_item_cost(s.menu_item_id) * s.portion) from _soup s where s.ln = k.ln), 0), 2);

  select sum(line_total) into v_sub from _cart;
  v_disc := round(coalesce(p_discount, 0), 2);
  v_reason := trim(coalesce(p_discount_reason, ''));
  if v_disc < 0 then raise exception 'A discount cannot be below zero'; end if;
  if v_disc > v_sub then raise exception 'The discount is more than the sale (%)', private.naira(v_sub); end if;
  if v_disc > 0 then
    if char_length(v_reason) < 3 then raise exception 'Give a reason for the discount'; end if;
    if not public.is_admin() then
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
                            discount, discount_reason, staff_id)
  values (v_shift, auth.uid(), v_total, p_method, p_tendered, greatest(p_tendered - v_total, 0), p_debtor,
          v_disc, left(v_reason, 200), v_staff_id)
  returning * into v_sale;

  insert into public.sale_lines (sale_id, menu_item_id, name, quantity, unit_price, unit_cost, line_total, discount, portion)
  select v_sale.id, menu_item_id, name, quantity, unit_price, cost, line_total - share,
         quantity * unit_price - (line_total - share), portion
  from (select k.ln, 0 as sn, k.menu_item_id, case when k.half then k.name || ' (Half)' else k.name end as name,
               k.quantity, k.unit_price, k.cost, k.line_total, k.share, k.portion from _cart k
        union all
        select s.ln, s.sn, s.menu_item_id,
               '  with ' || s.name || case when s.portion < 1 then ' (' || case s.portion when 0.5 then 'half' else 'quarter' end || ')' else '' end,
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
    'discount', v_sale.discount, 'discount_reason', v_sale.discount_reason, 'staff', v_staff_name,
    'lines', (select jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity,
              'unit_price', unit_price, 'line_total', line_total, 'discount', discount, 'portion', portion) order by id)
              from public.sale_lines where sale_id = v_sale.id));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 9 installed: swallow with free soup, half plates, discounts, staff and companion prices, quick add' as result;
