-- =====================================================================
-- Update 11 (14 Dec 2026): fix "UPDATE requires a WHERE clause" when completing a sale
-- Run 12 and 13 first. Run this once in the Supabase SQL Editor; running it again does no harm.
--
--  * Supabase refuses any database change written without a WHERE condition. Three steps inside "Complete Sale"
--    (working out prices and costs) were written that way, so every sale failed. They now carry "where true".
-- =====================================================================
begin;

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
      when v_staff_id is not null and k.staff_price is not null then
        case when k.half then least(k.half_price, round(k.staff_price / 2, 2)) else k.staff_price end
      when k.half then k.half_price else k.price end
   where true;
  update _cart k set line_total = case
      when v_staff_id is not null and k.staff_price is not null then k.quantity * k.unit_price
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

select 'Update 11 installed: sales can be completed again' as result;
