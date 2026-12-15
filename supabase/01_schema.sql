-- =====================================================================
-- Muster Wraps Business App: database schema, security rules, functions
-- Run once in the Supabase SQL Editor on a new project (then 02_seed.sql)
-- The whole file runs as one transaction: if any line fails, nothing is kept.
-- =====================================================================
begin;

create schema if not exists private;

-- ---------- Types ----------------------------------------------------
create type public.app_role as enum ('super_admin','admin','cashier','storekeeper','data_entry','kitchen','store_data');
create type public.material_kind as enum ('ingredient','consumable','resale');
create type public.line_kind as enum ('material','recipe','gas','fixed');
create type public.movement_type as enum ('opening','receive','issue','sale','adjust','void_return');
create type public.pay_method as enum ('cash','transfer','pos','credit');
create type public.money_account as enum ('cash','bank');
create type public.sale_status as enum ('completed','void_requested','void');
create type public.capital_type as enum ('opening_balance','owner_in','owner_out','equipment','equipment_opening');
create type public.pay_type as enum ('monthly','daily');
create type public.run_status as enum ('draft','approved');
create type public.prepared_move as enum ('produce','sale','void_return','write_off','count');

-- ---------- People ---------------------------------------------------
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '' check (char_length(full_name) <= 80),
  role public.app_role not null default 'cashier',
  active boolean not null default false,
  created_at timestamptz not null default now()
);

-- Every new login starts inactive with the lowest role until an admin enables it.
create function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', ''))
  on conflict (id) do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

create function public.my_role() returns public.app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and active
$$;
create function public.is_admin() returns boolean language sql stable as $$
  select coalesce(public.my_role() in ('super_admin','admin'), false) $$;
-- store_data = one person doing both data entry and the store, when the restaurant has no one for each
create function public.is_office() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','data_entry','store_data'), false) $$;
create function public.is_store() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','storekeeper','store_data'), false) $$;
create function public.is_till() returns boolean language sql stable as $$
  select coalesce(public.my_role() in ('super_admin','admin','cashier'), false) $$;
-- Kitchen work (recording food prepared): the cooks, data entry, the admin and the super admin.
create function public.is_kitchen() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','data_entry','store_data','kitchen'), false) $$;

create function private.local_date(ts timestamptz) returns date
language sql immutable as $$ select (ts at time zone 'Africa/Lagos')::date $$;
create function private.today() returns date
language sql stable as $$ select (now() at time zone 'Africa/Lagos')::date $$;
create function private.qty_text(n numeric) returns text
language sql immutable as $$
  select case when n = trunc(n) then trunc(n)::text else rtrim(n::text, '0') end $$;
create function private.naira(n numeric) returns text
language sql immutable as $$ select '₦' || trim(to_char(round(n), 'FM999,999,999,990')) $$;

-- ---------- Settings -------------------------------------------------
create table public.settings (
  id int primary key default 1 check (id = 1),
  business_name text not null default 'Muster Wraps Limited' check (char_length(business_name) between 1 and 80),
  address text not null default 'Kaduna, Nigeria' check (char_length(address) <= 160),
  phone text not null default '' check (char_length(phone) <= 40),
  receipt_footer text not null default 'Thank you for your patronage!' check (char_length(receipt_footer) <= 160),
  gas_price_per_kg numeric(12,2) not null default 1178 check (gas_price_per_kg >= 0),
  target_markup_pct numeric(6,2) not null default 35 check (target_markup_pct between 0 and 1000),
  -- No longer used: since 27 Nov 2026 the till always sells only what the kitchen has handed over.
  sell_only_prepared boolean not null default true,
  -- The most a cashier may take off a sale on their own (the owner has no limit).
  cashier_discount_max numeric(12,2) not null default 500 check (cashier_discount_max >= 0)
);
insert into public.settings (id) values (1);

create table public.fixed_costs (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 1 and 80),
  annual_amount numeric(14,2) not null default 0 check (annual_amount >= 0)
);

-- ---------- Request log (idempotency) ---------------------------------
-- The app sends a fresh reference (uuid) with every save that moves money or stock.
-- If the same reference arrives again, for example when a reply was lost on a weak network
-- and the user taps again, the first result is returned and nothing is recorded twice.
create table public.request_log (
  client_ref uuid primary key,
  kind text not null,
  user_id uuid,
  result jsonb,
  created_at timestamptz not null default now()
);

-- Returns null for a new reference (carry on), or the stored result of an earlier identical request.
create function private.claim_request(p_ref uuid, p_kind text)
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

create function private.remember_request(p_ref uuid, p_result jsonb)
returns void language sql security definer set search_path = public as $$
  update public.request_log set result = p_result where client_ref = p_ref and p_ref is not null
$$;

-- ---------- Raw materials and costing --------------------------------
create table public.materials (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 1 and 80),
  kind public.material_kind not null default 'ingredient',
  purchase_unit text not null default 'Unit' check (char_length(purchase_unit) <= 40),
  purchase_price numeric(14,2) not null default 0 check (purchase_price >= 0),
  units_per_purchase numeric(14,3) not null default 1 check (units_per_purchase > 0),
  base_unit text not null default 'g' check (base_unit in ('g','ml','piece')),
  reorder_level numeric(14,3) not null default 0 check (reorder_level >= 0),
  price_estimated boolean not null default false,
  active boolean not null default true,
  stock_qty numeric(14,3) not null default 0,
  avg_cost numeric(14,6) not null default 0,
  ready_qty numeric(14,3) not null default 0 check (ready_qty >= 0),  -- drinks handed to the cashier; changed only by kitchen and sales functions
  created_at timestamptz not null default now()
);

create table public.material_price_history (
  id bigint generated always as identity primary key,
  material_id uuid not null references public.materials(id) on delete cascade,
  old_price numeric(14,2), new_price numeric(14,2),
  old_units numeric(14,3), new_units numeric(14,3),
  changed_by uuid default auth.uid(),
  changed_at timestamptz not null default now()
);
create function private.log_material_price() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.purchase_price is distinct from old.purchase_price
     or new.units_per_purchase is distinct from old.units_per_purchase then
    insert into public.material_price_history (material_id, old_price, new_price, old_units, new_units)
    values (new.id, old.purchase_price, new.purchase_price, old.units_per_purchase, new.units_per_purchase);
  end if;
  return new;
end $$;
create trigger material_price_log after update on public.materials
  for each row execute function private.log_material_price();

create table public.gas_settings (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 1 and 40),
  burn_rate_kg_per_min numeric(10,5) not null check (burn_rate_kg_per_min >= 0)
);

create table public.recipes (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 1 and 80),
  yield_qty numeric(12,3) not null default 1 check (yield_qty > 0),
  yield_unit text not null default 'Plate' check (char_length(yield_unit) <= 30),
  quantities_estimated boolean not null default false,
  keeps_days int not null default 2 check (keeps_days between 1 and 30),   -- days cooked food stays good to sell
  made_to_order boolean not null default false,                            -- no longer used: every item is counted
  active boolean not null default true,                                      -- false = deleted but kept for its history
  ready_qty numeric(14,3) not null default 0 check (ready_qty >= 0),        -- portions ready; changed only by the kitchen and sales functions
  created_at timestamptz not null default now()
);

create table public.recipe_lines (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null references public.recipes(id) on delete cascade,
  kind public.line_kind not null,
  material_id uuid references public.materials(id) on delete restrict,
  sub_recipe_id uuid references public.recipes(id) on delete restrict,
  gas_setting_id uuid references public.gas_settings(id) on delete restrict,
  quantity numeric(14,3) not null default 0 check (quantity >= 0),
  fixed_cost numeric(14,2) not null default 0 check (fixed_cost >= 0),
  label text not null default '' check (char_length(label) <= 80),
  check (
    (kind = 'material' and material_id is not null and sub_recipe_id is null and gas_setting_id is null) or
    (kind = 'recipe' and sub_recipe_id is not null and material_id is null and gas_setting_id is null and sub_recipe_id <> recipe_id) or
    (kind = 'gas' and gas_setting_id is not null and material_id is null and sub_recipe_id is null) or
    (kind = 'fixed' and material_id is null and sub_recipe_id is null and gas_setting_id is null)
  )
);
create index on public.recipe_lines (recipe_id);

create table public.menu_items (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 1 and 80),
  category text not null default 'Meals' check (category in ('Meals','Soup & Swallow','Proteins','Pastries','Drinks')),
  price numeric(12,2) not null default 0 check (price >= 0),
  counts_as_meal boolean not null default true,
  active boolean not null default true,
  sort_order int not null default 0,
  deal_qty int check (deal_qty between 2 and 100),          -- multi-buy offer, e.g. 2 for N500
  deal_price numeric(12,2) check (deal_price >= 0),
  created_at timestamptz not null default now(),
  half_price numeric(12,2) check (half_price >= 0),         -- set to allow a half plate
  staff_price numeric(12,2) check (staff_price >= 0),       -- price when sold to a member of staff
  with_soup boolean not null default false,                 -- a swallow: the customer picks one soup, or two halves, at no charge
  is_soup boolean not null default false,                   -- a soup: free with a swallow; its own price applies when sold alone
  companion_id uuid references public.menu_items(id) on delete set null, -- e.g. Egg is cheaper with Noodles
  companion_price numeric(12,2) check (companion_price >= 0),
  companion_max int check (companion_max between 1 and 10),  -- how many at the lower price for each companion bought
  constraint menu_items_deal_pair check ((deal_qty is null) = (deal_price is null)),
  constraint menu_items_soup_kind check (not (with_soup and is_soup)),
  constraint menu_items_companion_set check ((companion_id is null) = (companion_price is null) and (companion_id is null) = (companion_max is null)),
  constraint menu_items_companion_self check (companion_id is null or companion_id <> id)
);

create table public.menu_item_components (
  id uuid primary key default gen_random_uuid(),
  menu_item_id uuid not null references public.menu_items(id) on delete cascade,
  recipe_id uuid references public.recipes(id) on delete restrict,
  material_id uuid references public.materials(id) on delete restrict,
  quantity numeric(12,3) not null default 1 check (quantity > 0),
  check ((recipe_id is not null) <> (material_id is not null))
);
create index on public.menu_item_components (menu_item_id);

create table public.menu_price_history (
  id bigint generated always as identity primary key,
  menu_item_id uuid not null references public.menu_items(id) on delete cascade,
  old_price numeric(12,2), new_price numeric(12,2),
  changed_by uuid default auth.uid(),
  changed_at timestamptz not null default now()
);
create function private.log_menu_price() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.price is distinct from old.price then
    insert into public.menu_price_history (menu_item_id, old_price, new_price)
    values (new.id, old.price, new.price);
  end if;
  return new;
end $$;
create trigger menu_price_log after update on public.menu_items
  for each row execute function private.log_menu_price();

-- Cost engine (internal; reached only through the guarded functions below)
create function private.material_cost(p_material uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(purchase_price / nullif(units_per_purchase, 0), 0) from public.materials where id = p_material
$$;

create function private.recipe_unit_cost(p_recipe uuid, p_depth int default 0) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare
  v_total numeric := 0;
  v_gas numeric;
  v_yield numeric;
  r record;
begin
  if p_depth > 6 then
    raise exception 'Recipes are nested too deeply. Check for a recipe that uses itself.';
  end if;
  select gas_price_per_kg into v_gas from public.settings where id = 1;
  select yield_qty into v_yield from public.recipes where id = p_recipe;
  if v_yield is null then return 0; end if;
  for r in
    select l.kind, l.quantity, l.fixed_cost, l.material_id, l.sub_recipe_id, g.burn_rate_kg_per_min
    from public.recipe_lines l
    left join public.gas_settings g on g.id = l.gas_setting_id
    where l.recipe_id = p_recipe
  loop
    v_total := v_total + case r.kind
      when 'material' then r.quantity * private.material_cost(r.material_id)
      when 'recipe' then r.quantity * private.recipe_unit_cost(r.sub_recipe_id, p_depth + 1)
      when 'gas' then r.quantity * coalesce(r.burn_rate_kg_per_min, 0) * coalesce(v_gas, 0)
      else r.fixed_cost end;
  end loop;
  return v_total / v_yield;
end $$;

create function private.menu_item_cost(p_item uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(case
    when c.recipe_id is not null then c.quantity * private.recipe_unit_cost(c.recipe_id)
    else c.quantity * private.material_cost(c.material_id) end), 0)
  from public.menu_item_components c where c.menu_item_id = p_item
$$;

-- Line total with a multi-buy offer: 3 beef at N300 each or 2 for N500 = N500 + N300.
create function private.line_total(p_qty int, p_price numeric, p_deal_qty int, p_deal_price numeric) returns numeric
language sql immutable as $$
  select case when p_deal_qty is null or p_deal_price is null or p_deal_qty < 2 then p_qty * p_price
              else (p_qty / p_deal_qty) * p_deal_price + (p_qty % p_deal_qty) * p_price end
$$;

create function public.menu_costs()
returns table (id uuid, name text, category text, price numeric, active boolean, counts_as_meal boolean,
               unit_cost numeric, profit numeric, markup_pct numeric, margin_pct numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  return query
  select m.id, m.name, m.category, m.price, m.active, m.counts_as_meal,
         round(c.cost, 2), round(m.price - c.cost, 2),
         case when c.cost > 0 then round((m.price - c.cost) / c.cost * 100, 1) end,
         case when m.price > 0 then round((m.price - c.cost) / m.price * 100, 1) end
  from public.menu_items m
  cross join lateral (select private.menu_item_cost(m.id) as cost) c
  order by m.sort_order, m.name;
end $$;

create function public.recipe_costs()
returns table (id uuid, name text, yield_qty numeric, yield_unit text, quantities_estimated boolean,
               batch_cost numeric, unit_cost numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  return query
  select r.id, r.name, r.yield_qty, r.yield_unit, r.quantities_estimated,
         round(c.cost * r.yield_qty, 2), round(c.cost, 2)
  from public.recipes r
  cross join lateral (select private.recipe_unit_cost(r.id) as cost) c
  order by r.name;
end $$;

create function public.recipe_line_costs(p_recipe uuid)
returns table (id uuid, kind public.line_kind, label text, quantity numeric, unit text, line_cost numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_gas numeric;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  select gas_price_per_kg into v_gas from public.settings where settings.id = 1;
  return query
  select l.id, l.kind,
    case l.kind when 'material' then m.name when 'recipe' then sr.name
                when 'gas' then 'Gas: ' || g.name else l.label end,
    l.quantity,
    case l.kind when 'material' then m.base_unit when 'recipe' then sr.yield_unit
                when 'gas' then 'min' else '' end,
    round(case l.kind
      when 'material' then l.quantity * private.material_cost(l.material_id)
      when 'recipe' then l.quantity * private.recipe_unit_cost(l.sub_recipe_id, 1)
      when 'gas' then l.quantity * g.burn_rate_kg_per_min * v_gas
      else l.fixed_cost end, 2)
  from public.recipe_lines l
  left join public.materials m on m.id = l.material_id
  left join public.recipes sr on sr.id = l.sub_recipe_id
  left join public.gas_settings g on g.id = l.gas_setting_id
  where l.recipe_id = p_recipe
  order by l.kind, 3;
end $$;

-- ---------- Inventory ------------------------------------------------
-- Each issue from the store to the kitchen is one batch. The kitchen confirms it or reports a shortfall.
create table public.issue_batches (
  id uuid primary key default gen_random_uuid(),
  issued_by uuid default auth.uid() references public.profiles(id),
  issued_at timestamptz not null default now(),
  note text not null default '' check (char_length(note) <= 200),
  status text not null default 'pending' check (status in ('pending','confirmed','disputed')),
  decided_by uuid references public.profiles(id),
  decided_at timestamptz,
  kitchen_note text not null default '' check (char_length(kitchen_note) <= 200)
);
create index on public.issue_batches (issued_at);

create table public.stock_movements (
  id bigint generated always as identity primary key,
  material_id uuid not null references public.materials(id) on delete restrict,
  type public.movement_type not null,
  quantity numeric(14,3) not null,           -- base units, signed
  total_cost numeric(14,2) not null,         -- naira, signed
  account public.money_account,              -- for 'receive': where the money came from
  supplier text not null default '' check (char_length(supplier) <= 80),
  note text not null default '' check (char_length(note) <= 200),
  sale_id uuid,
  batch_id uuid references public.issue_batches(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index on public.stock_movements (material_id);
create index on public.stock_movements (batch_id) where batch_id is not null;
create index on public.stock_movements (created_at);

create function private.unit_cost_now(p_material uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(avg_cost, 0), purchase_price / nullif(units_per_purchase, 0), 0)
  from public.materials where id = p_material
$$;

-- Shared by Stock > Receive and purchases entered on the Expenses screen
create function private.do_receive(p_material uuid, p_purchase_units numeric, p_amount numeric,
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

create function public.receive_stock(p_material uuid, p_purchase_units numeric, p_amount numeric,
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

-- Food stuff, ingredients, packaging and drinks bought for resale, entered from the Expenses screen.
-- They go into stock exactly like Stock > Receive, so recipe costs, margins and the store count stay right.
create function public.record_purchase(p_items jsonb, p_account public.money_account, p_supplier text default '',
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

-- Everything spent in a period, in one place: purchases into stock, production costs, running costs and salaries.
-- Cash basis: each item on the day it was paid. The income statement spreads period payments such as rent.
create function public.spending_report(p_from date, p_to date) returns jsonb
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

create function public.issue_stock(p_items jsonb, p_note text default '', p_ref uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare it record; m public.materials; n int := 0; v_prev jsonb; v_batch uuid;
begin
  if not public.is_store() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'issue_stock');
  if v_prev is not null then return (v_prev->>'count')::int; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 100 then
    raise exception 'Choose at least one item';
  end if;
  insert into public.issue_batches (note) values (left(coalesce(p_note, ''), 200)) returning id into v_batch;
  for it in select * from jsonb_to_recordset(p_items) as x(material_id uuid, quantity numeric) loop
    if it.quantity is null or it.quantity <= 0 then raise exception 'Quantities must be above zero'; end if;
    select * into m from public.materials where id = it.material_id for update;
    if not found then raise exception 'Item not found'; end if;
    if it.quantity > m.stock_qty then
      raise exception 'Only % % of % in stock', trim(to_char(m.stock_qty, 'FM999999990.###')), m.base_unit, m.name;
    end if;
    insert into public.stock_movements (material_id, type, quantity, total_cost, note, batch_id)
    values (m.id, 'issue', -it.quantity, -round(it.quantity * private.unit_cost_now(m.id), 2), left(coalesce(p_note, ''), 200), v_batch);
    update public.materials set stock_qty = stock_qty - it.quantity where id = m.id;
    n := n + 1;
  end loop;
  perform private.remember_request(p_ref, jsonb_build_object('count', n, 'batch', v_batch));
  return n;
end $$;

create function public.count_stock(p_material uuid, p_counted numeric, p_note text default '')
returns numeric language plpgsql security definer set search_path = public as $$
declare m public.materials; v_diff numeric;
begin
  if not public.is_store() then raise exception 'Not allowed'; end if;
  if p_counted is null or p_counted < 0 or p_counted > 100000000 then raise exception 'Enter a valid count'; end if;
  select * into m from public.materials where id = p_material for update;
  if not found then raise exception 'Item not found'; end if;
  v_diff := round(p_counted - m.stock_qty, 3);
  if v_diff = 0 then return 0; end if;
  insert into public.stock_movements (material_id, type, quantity, total_cost, note)
  values (m.id, 'adjust', v_diff, round(v_diff * private.unit_cost_now(m.id), 2), left(coalesce(p_note, ''), 200));
  update public.materials set stock_qty = p_counted where id = m.id;
  return v_diff;
end $$;

-- Stock list without prices, for the store roles
create view public.stock_levels as
  select id, name, kind, purchase_unit, units_per_purchase, base_unit, reorder_level, stock_qty, active
  from public.materials where public.is_store();

create view public.stock_history as
  select s.id, s.material_id, m.name as material_name, m.base_unit, s.type, s.quantity, s.note, s.supplier,
         s.created_at, p.full_name as by_name
  from public.stock_movements s
  join public.materials m on m.id = s.material_id
  left join public.profiles p on p.id = s.created_by
  where public.is_store();

-- ---------- Kitchen: issues received, food prepared --------------------
-- Portions of each recipe that are ready to sell. Store issues are already costed when they leave the store,
-- so this is a count of portions, not money.
create table public.prepared_movements (
  id bigint generated always as identity primary key,
  recipe_id uuid references public.recipes(id) on delete restrict,
  material_id uuid references public.materials(id) on delete restrict,   -- a drink handed to the cashier
  type public.prepared_move not null,
  quantity numeric(14,3) not null,           -- portions, signed
  note text not null default '' check (char_length(note) <= 200),
  sale_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
alter table public.prepared_movements add constraint prepared_movements_one_item check (num_nonnulls(recipe_id, material_id) = 1);
create index on public.prepared_movements (recipe_id, created_at);
create index on public.prepared_movements (material_id, created_at) where material_id is not null;
create index on public.prepared_movements (sale_id) where sale_id is not null;

-- Store issues the kitchen still has to confirm, plus recent ones
create function public.kitchen_issues(p_days int default 3) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_kitchen() or public.is_store()) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', b.id, 'issued_at', b.issued_at, 'issued_by', p.full_name, 'note', b.note, 'status', b.status,
      'decided_by', q.full_name, 'decided_at', b.decided_at, 'kitchen_note', b.kitchen_note,
      'mine', b.issued_by = auth.uid(),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('name', m.name, 'quantity', -s.quantity, 'base_unit', m.base_unit)
                        order by m.name), '[]'::jsonb)
                  from public.stock_movements s join public.materials m on m.id = s.material_id where s.batch_id = b.id))
      order by b.issued_at desc)
    from public.issue_batches b
    left join public.profiles p on p.id = b.issued_by
    left join public.profiles q on q.id = b.decided_by
   where b.status = 'pending'
      or b.issued_at > now() - make_interval(days => greatest(1, least(coalesce(p_days, 3), 60)))), '[]'::jsonb);
end $$;

-- The kitchen confirms what the store issued, or reports what was short.
create function public.confirm_issue(p_batch uuid, p_ok boolean, p_note text default '')
returns void language plpgsql security definer set search_path = public as $$
declare b public.issue_batches; v_status text := case when p_ok then 'confirmed' else 'disputed' end;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  if not coalesce(p_ok, false) and char_length(trim(coalesce(p_note, ''))) < 3 then
    raise exception 'Say what was short or wrong';
  end if;
  select * into b from public.issue_batches where id = p_batch for update;
  if not found then raise exception 'Issue not found'; end if;
  if b.status = v_status then return; end if;   -- a repeat tap
  if b.status <> 'pending' then raise exception 'This issue has already been marked as %', b.status; end if;
  if b.issued_by = auth.uid() and not public.is_admin() then
    raise exception 'Someone in the kitchen must confirm what you issued';
  end if;
  update public.issue_batches set status = v_status, decided_by = auth.uid(), decided_at = now(),
         kitchen_note = left(trim(coalesce(p_note, '')), 200)
   where id = p_batch;
end $$;

-- One counter item: cooked food (a recipe) or a drink handed over for resale (a resale material).
create function private.counter_item(p_id uuid, out kind text, out name text, out unit text, out ready numeric)
language sql stable security definer set search_path = public as $$
  select 'food', r.name, r.yield_unit, r.ready_qty from public.recipes r where r.id = p_id
  union all
  select 'resale', m.name, m.base_unit, m.ready_qty from public.materials m where m.id = p_id and m.kind = 'resale'
  limit 1
$$;

-- Adds to (or takes from) the counter balance and logs it. Refuses anything that would go below zero.
create function private.counter_move(p_id uuid, p_type public.prepared_move, p_qty numeric, p_note text, p_sale uuid default null)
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

create function public.record_production(p_recipe uuid, p_qty numeric, p_note text default '', p_ref uuid default null)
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

-- The owner marks food or drinks as eaten by staff, wasted, given to charity, and so on. A reason is required.
create function public.write_off_prepared(p_recipe uuid, p_qty numeric, p_reason text, p_ref uuid default null)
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

-- The owner sets the balance to what is really there (zero resets it). A repeat changes nothing.
create function public.count_prepared(p_recipe uuid, p_counted numeric, p_note text default '')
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

-- An entry typed by mistake: the owner removes it. Refused if the food has already been sold.
create function public.undo_production(p_movement bigint)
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

-- Recent entries the kitchen made today and yesterday, so a mistake can be found and removed
create function public.recent_production(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', pm.id, 'quantity', pm.quantity, 'note', pm.note,
            'at', pm.created_at, 'by', p.full_name) order by pm.created_at desc)
     from public.prepared_movements pm left join public.profiles p on p.id = pm.created_by
    where coalesce(pm.recipe_id, pm.material_id) = p_id and pm.type = 'produce'
      and pm.created_at >= ((private.today() - 1)::timestamp at time zone 'Africa/Lagos')), '[]'::jsonb);
end $$;

-- One row per counted recipe: what is ready, today's movement, and portions older than they keep.
-- Older portions are worked out first in, first out: the newest cooking is assumed to be what is left.
create function private.prepared_rows()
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

create function public.prepared_balances() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(p) order by p.on_menu desc, p.name) from private.prepared_rows() p), '[]'::jsonb);
end $$;

-- How many of each menu item can be sold: the smallest count over its food and drink parts.
-- A menu item with no food or drink part linked cannot be counted, so it cannot be sold (listed as unlinked).
create function public.menu_availability() returns jsonb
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

-- Only the owner sets how much a cashier may take off a sale.
create function public.set_cashier_discount_max(p_amount numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only the owner can change the cashier discount limit'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 10000000 then raise exception 'Enter an amount of zero or more'; end if;
  update public.settings set cashier_discount_max = round(p_amount, 2) where id = 1;
end $$;

-- Staff names for a staff sale at the till (no pay details).
create function public.staff_for_till() returns table (id uuid, name text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_till() then raise exception 'Not allowed'; end if;
  return query select s.id, s.name from public.staff s where s.active order by s.name;
end $$;

-- Quick add: one step to put a new item on the till.
--   p_kind 'resale' = bought and resold as it is (drinks, water): makes the store item, the menu item and the link.
--   p_kind 'cooked' = made in the kitchen: makes the recipe (ingredients can be added later), the menu item and the link.
-- The kitchen (or data entry) can then post it to the till.
create function public.create_sale_item(p_name text, p_category text, p_price numeric, p_kind text,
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

-- Only the admin and super admin can switch the "sell only what is prepared" rule.
create function public.set_sell_only_prepared(p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only the admin can change this'; end if;
  update public.settings set sell_only_prepared = coalesce(p_on, true) where id = 1;
end $$;

-- ---------- Sales ----------------------------------------------------
create sequence public.receipt_seq;

create table public.shifts (
  id uuid primary key default gen_random_uuid(),
  cashier_id uuid not null default auth.uid() references public.profiles(id),
  opened_at timestamptz not null default now(),
  opening_float numeric(14,2) not null default 0 check (opening_float >= 0),
  opening_note text not null default '' check (char_length(opening_note) <= 200),
  handover_from uuid references public.shifts(id),
  expected_float numeric(14,2),
  handover_difference numeric(14,2),
  closed_at timestamptz,
  closed_by uuid references public.profiles(id),
  expected_cash numeric(14,2),
  counted_cash numeric(14,2),
  difference numeric(14,2),
  cash_left numeric(14,2) check (cash_left >= 0),
  cash_removed numeric(14,2),
  closing_note text not null default '' check (char_length(closing_note) <= 200),
  handed_over boolean not null default false
);
create unique index one_open_shift on public.shifts (cashier_id) where closed_at is null;

-- Customers allowed to buy on credit. Only the admin and data entry add them and set the limit.
create table public.debtors (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 2 and 80),
  phone text not null default '' check (char_length(phone) <= 40),
  credit_limit numeric(14,2) not null default 0 check (credit_limit between 0 and 100000000),
  note text not null default '' check (char_length(note) <= 200),
  active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create unique index debtors_name_phone on public.debtors (lower(trim(name)), phone);

create table public.sales (
  id uuid primary key default gen_random_uuid(),
  receipt_no bigint not null unique default nextval('public.receipt_seq'),
  shift_id uuid not null references public.shifts(id),
  cashier_id uuid not null references public.profiles(id),
  total numeric(14,2) not null check (total >= 0),
  payment_method public.pay_method not null,
  amount_tendered numeric(14,2) not null default 0,
  change_due numeric(14,2) not null default 0,
  status public.sale_status not null default 'completed',
  void_reason text not null default '' check (char_length(void_reason) <= 200),
  debtor_id uuid references public.debtors(id),
  created_at timestamptz not null default now(),
  discount numeric(14,2) not null default 0 check (discount >= 0),   -- money taken off the whole sale
  discount_reason text not null default '' check (char_length(discount_reason) <= 200),
  staff_meal boolean not null default false,          -- a free staff meal (the discount is the meal's value at menu prices)
  constraint sales_credit_needs_debtor check ((payment_method::text = 'credit') = (debtor_id is not null))
);
create index on public.sales (created_at);
create index on public.sales (cashier_id);
create index on public.sales (debtor_id) where debtor_id is not null;

create table public.sale_lines (
  id bigint generated always as identity primary key,
  sale_id uuid not null references public.sales(id) on delete cascade,
  menu_item_id uuid not null references public.menu_items(id),
  name text not null,
  quantity int not null check (quantity > 0),
  unit_price numeric(12,2) not null,
  unit_cost numeric(12,2) not null,
  line_total numeric(14,2) not null,
  discount numeric(14,2) not null default 0,      -- money off: multi-buy offer, companion price, staff price or a discount
  portion numeric(5,3) not null default 1 check (portion > 0 and portion <= 1)  -- 0.5 = half plate; soups with a swallow are 1, 0.5 or 0.25
);
create index on public.sale_lines (sale_id);
create index on public.sale_lines (menu_item_id);

-- ---------- Debtors book ----------------------------------------------
-- Money paid in by a debtor. Cash taken at the till during a shift is added to that shift's expected cash.
create table public.debt_repayments (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  debtor_id uuid not null references public.debtors(id),
  amount numeric(14,2) not null check (amount > 0),
  method public.pay_method not null check (method::text <> 'credit'),
  shift_id uuid references public.shifts(id),
  note text not null default '' check (char_length(note) <= 200),
  received_by uuid default auth.uid() references public.profiles(id),
  paid_at timestamptz not null default now()
);
create index on public.debt_repayments (debtor_id, paid_at);
create index on public.debt_repayments (shift_id) where shift_id is not null;

create function private.debtor_balance(p_debtor uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(total) from public.sales where debtor_id = p_debtor and status <> 'void'), 0)
       - coalesce((select sum(amount) from public.debt_repayments where debtor_id = p_debtor), 0)
$$;

-- Each credit sale with what is still owed on it. Payments clear the oldest sales first.
-- days_running: days since the sale for anything still owed. days_to_clear: how long a cleared sale took to pay off.
create function private.debtor_sales(p_debtor uuid)
returns table (sale_id uuid, receipt_no bigint, sold_at timestamptz, total numeric, outstanding numeric,
               cleared_at timestamptz, days_running int, days_to_clear int)
language sql stable security definer set search_path = public as $$
  with s as (
    select id, receipt_no, created_at, total, sum(total) over (order by created_at, receipt_no) as cum
      from public.sales where debtor_id = p_debtor and status <> 'void'),
  r as (
    select paid_at, sum(amount) over (order by paid_at, id) as cum
      from public.debt_repayments where debtor_id = p_debtor),
  paid as (select coalesce(sum(amount), 0) as amt from public.debt_repayments where debtor_id = p_debtor)
  select s.id, s.receipt_no, s.created_at, s.total,
         greatest(0, least(s.total, s.cum - paid.amt)),
         c.at,
         case when c.at is null then private.today() - private.local_date(s.created_at) end,
         case when c.at is not null then private.local_date(c.at) - private.local_date(s.created_at) end
    from s cross join paid
    left join lateral (
      select case when min(r.paid_at) is null then null else greatest(min(r.paid_at), s.created_at) end as at
        from r where r.cum >= s.cum) c on true
   order by s.created_at desc
$$;

create function private.debtor_rows()
returns table (id uuid, name text, phone text, credit_limit numeric, note text, active boolean, balance numeric,
               available numeric, oldest_unpaid timestamptz, days_running int, last_paid timestamptz)
language sql stable security definer set search_path = public as $$
  select d.id, d.name, d.phone, d.credit_limit, d.note, d.active, b.balance,
         greatest(d.credit_limit - b.balance, 0),
         o.oldest, coalesce(o.days, 0),
         (select max(paid_at) from public.debt_repayments where debtor_id = d.id)
    from public.debtors d
    cross join lateral (select private.debtor_balance(d.id) as balance) b
    left join lateral (select min(x.sold_at) as oldest, max(x.days_running) as days
                         from private.debtor_sales(d.id) x where x.outstanding > 0) o on true
$$;

create function public.debtors_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_till() or public.is_office()) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.active desc, x.balance desc, x.name)
                     from private.debtor_rows() x), '[]'::jsonb);
end $$;

create function public.debtor_ledger(p_debtor uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d record;
begin
  if not (public.is_till() or public.is_office()) then raise exception 'Not allowed'; end if;
  select * into d from private.debtor_rows() x where x.id = p_debtor;
  if not found then raise exception 'Debtor not found'; end if;
  return jsonb_build_object('debtor', to_jsonb(d),
    'sales', (select coalesce(jsonb_agg(to_jsonb(x) order by x.sold_at desc), '[]'::jsonb) from private.debtor_sales(p_debtor) x),
    'repayments', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'amount', r.amount, 'method', r.method,
                       'paid_at', r.paid_at, 'note', r.note, 'received_by', p.full_name,
                       'shift_open', s.id is not null and s.closed_at is null) order by r.paid_at desc), '[]'::jsonb)
                     from public.debt_repayments r left join public.profiles p on p.id = r.received_by
                     left join public.shifts s on s.id = r.shift_id where r.debtor_id = p_debtor),
    'stats', (select jsonb_build_object(
                 'total_credit', coalesce(sum(x.total), 0),
                 'total_paid', (select coalesce(sum(amount), 0) from public.debt_repayments where debtor_id = p_debtor),
                 'cleared_count', count(*) filter (where x.cleared_at is not null),
                 'avg_days_to_clear', round(avg(x.days_to_clear), 1),
                 'longest_days_to_clear', max(x.days_to_clear),
                 'open_count', count(*) filter (where x.outstanding > 0),
                 'longest_running', max(x.days_running))
                from private.debtor_sales(p_debtor) x));
end $$;

create function public.record_repayment(p_debtor uuid, p_amount numeric, p_method public.pay_method,
  p_note text default '', p_ref uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d public.debtors; v_prev jsonb; v_owed numeric; v_shift uuid; v_id uuid; v_result jsonb;
begin
  if not (public.is_till() or public.is_office()) then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'record_repayment');
  if v_prev is not null then return v_prev; end if;
  if p_method is null or p_method::text = 'credit' then raise exception 'Choose how the money was paid'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 1000000000 then raise exception 'Enter the amount paid'; end if;
  select * into d from public.debtors where id = p_debtor for update;
  if not found then raise exception 'Debtor not found'; end if;
  v_owed := private.debtor_balance(d.id);
  if v_owed <= 0 then raise exception '% does not owe anything', d.name; end if;
  if round(p_amount, 2) > v_owed then
    raise exception 'That is more than % owes (%)', d.name, private.naira(v_owed);
  end if;
  select id into v_shift from public.shifts where cashier_id = auth.uid() and closed_at is null;
  if v_shift is null and public.my_role() = 'cashier' then
    raise exception 'Open your shift first: tap Shift, count the cash in the till, then tap Open Shift.';
  end if;
  insert into public.debt_repayments (client_ref, debtor_id, amount, method, shift_id, note)
  values (p_ref, d.id, round(p_amount, 2), p_method, v_shift, left(trim(coalesce(p_note, '')), 200))
  returning id into v_id;
  v_result := jsonb_build_object('id', v_id, 'debtor', d.name, 'amount', round(p_amount, 2), 'method', p_method,
    'balance_before', v_owed, 'balance_after', v_owed - round(p_amount, 2), 'paid_at', now(),
    'in_till', v_shift is not null and p_method = 'cash',
    'received_by', (select full_name from public.profiles where id = auth.uid()));
  perform private.remember_request(p_ref, v_result);
  return v_result;
end $$;

-- For a payment recorded by mistake. Not allowed once the shift it belongs to has been closed.
create function public.delete_repayment(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r public.debt_repayments; v_closed boolean;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into r from public.debt_repayments where id = p_id for update;
  if not found then return; end if;   -- already removed
  select closed_at is not null into v_closed from public.shifts where id = r.shift_id;
  if coalesce(v_closed, false) then
    raise exception 'This payment was counted in a shift that is already closed, so it cannot be removed';
  end if;
  delete from public.debt_repayments where id = p_id;
end $$;

-- One sale. Each cart line is {menu_item_id, quantity, half, soups}: half = a half plate (needs a half price);
-- soups = the soups served free with a swallow, shared equally (two = half of each, three = a third of each). Staff prices apply when p_staff is set,
-- and p_discount takes money off the whole sale with a reason (a cashier is capped; the owner is not).
-- p_staff_meal: a free meal for that staff member, up to their daily limit at menu prices.
create function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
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

create function public.request_void(p_sale uuid, p_reason text)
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

create function public.decide_void(p_sale uuid, p_approve boolean)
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

-- Shifts: a cashier opens a shift by counting the cash already in the till (the float).
-- The count is checked against what the previous cashier said they left: that is the handover.
create function public.open_shift(p_float numeric, p_note text default '', p_ref uuid default null)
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

create function public.shift_summary()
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

-- Shared closing logic. Expected cash = opening float + cash sales + cash paid in by debtors - staff transport paid out.
create function private.do_close_shift(p_shift uuid, p_counted numeric, p_left numeric, p_note text)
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

create function public.close_shift(p_counted numeric, p_left numeric default 0, p_note text default '', p_ref uuid default null)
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

-- For a shift someone forgot to close. The admin counts the till and closes it on their behalf.
create function public.admin_close_shift(p_shift uuid, p_counted numeric, p_left numeric default 0, p_note text default '',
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

-- ---------- Money: expenses, capital, payroll -------------------------
create table public.expenses (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  expense_date date not null default ((now() at time zone 'Africa/Lagos')::date),
  category text not null check (char_length(category) between 1 and 60),
  description text not null default '' check (char_length(description) <= 200),
  amount numeric(14,2) not null check (amount > 0),
  -- production: used up in making food and not kept in stock (gas refills, firewood, grinding); counted in cost of sales.
  -- operating: running the business (rent, power, repairs).
  cost_type text not null default 'operating' check (cost_type in ('production','operating')),
  account public.money_account not null default 'cash',
  covers_from date,
  covers_to date,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check ((covers_from is null and covers_to is null) or (covers_from is not null and covers_to is not null and covers_to >= covers_from))
);
create index on public.expenses (expense_date);

create table public.capital_entries (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  entry_date date not null default ((now() at time zone 'Africa/Lagos')::date),
  type public.capital_type not null,
  account public.money_account,
  amount numeric(14,2) not null check (amount > 0),
  description text not null default '' check (char_length(description) <= 200),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check ((type = 'equipment_opening' and account is null) or (type <> 'equipment_opening' and account is not null))
);

create table public.staff (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  job_title text not null default '' check (char_length(job_title) <= 60),
  phone text not null default '' check (char_length(phone) <= 40),
  pay_type public.pay_type not null default 'monthly',
  rate numeric(12,2) not null default 0 check (rate >= 0),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  transport_daily numeric(12,2) not null default 0 check (transport_daily >= 0),   -- paid from the till on each day present
  meal_limit numeric(12,2) not null default 1300 check (meal_limit >= 0)           -- free food per day, at menu prices
);
-- Set on a sale when a member of staff is buying (staff prices apply).
alter table public.sales add column staff_id uuid references public.staff(id);

create table public.pay_runs (
  id uuid primary key default gen_random_uuid(),
  period_month date not null unique check (extract(day from period_month) = 1),
  status public.run_status not null default 'draft',
  pay_date date,
  account public.money_account,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.salary_advances (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  advance_date date not null default ((now() at time zone 'Africa/Lagos')::date),
  amount numeric(12,2) not null check (amount > 0),
  account public.money_account not null default 'cash',
  recovered_run uuid references public.pay_runs(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.pay_run_lines (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.pay_runs(id) on delete cascade,
  staff_id uuid not null references public.staff(id) on delete restrict,
  staff_name text not null,
  days_worked numeric(5,1) not null default 26 check (days_worked between 0 and 31),
  gross numeric(12,2) not null default 0 check (gross >= 0),
  bonus numeric(12,2) not null default 0 check (bonus >= 0),
  advances numeric(12,2) not null default 0 check (advances >= 0),
  deductions numeric(12,2) not null default 0 check (deductions >= 0),
  statutory numeric(12,2) not null default 0 check (statutory >= 0),     -- PAYE, pension, NHF... as set by the owner
  statutory_detail jsonb not null default '[]'::jsonb,
  transport numeric(12,2) not null default 0,                           -- for information: already paid daily from the till
  meals numeric(12,2) not null default 0,                               -- for information: free staff meals, at menu prices
  days_present int not null default 0,
  net numeric(12,2) generated always as (gross + bonus - advances - deductions - statutory) stored,
  unique (run_id, staff_id)
);





-- Deductions the owner records against a staff member: infractions, damages and anything else.
-- Each is taken from the next pay run automatically, oldest first, never more than the month's pay.
create table public.staff_deductions (
  client_ref uuid unique,
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  deduction_date date not null default ((now() at time zone 'Africa/Lagos')::date),
  kind text not null check (kind in ('infraction','damage','lateness','punishment','other')),
  reason text not null check (char_length(trim(reason)) between 3 and 200),
  amount numeric(12,2) not null check (amount > 0),
  recovered_run uuid references public.pay_runs(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index staff_deductions_staff on public.staff_deductions (staff_id) where recovered_run is null;

-- Statutory deductions per staff member (PAYE, pension, NHF, NHIS or other). Nothing is taken until the owner adds one.
-- Each is a fixed amount per month or a percentage of that month's pay (salary plus bonus).
create table public.staff_statutory (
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

-- Who came and completed a shift each day. Transport is paid from the till for each day present.
create table public.staff_attendance (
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
create index staff_attendance_day on public.staff_attendance (day);

-- Salary paid out after a pay run is approved: cash, transfer or cheque, in one or more parts.
-- A cheque counts as paid to the staff member when issued, but leaves the bank only when it clears.
create table public.salary_payments (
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
create index salary_payments_run on public.salary_payments (run_id, staff_id);

-- Money paid to the government for PAYE, pension, NHF or NHIS withheld from salaries.
create table public.statutory_remittances (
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

-- Every advance and deduction a pay run takes, or would take. Advances come first, then deductions, in the order recorded.
-- An item is included while the running total stays within that person's pay plus bonus, after statutory deductions;
-- the rest waits for next month.
create function private.pay_items(p_run uuid, p_upto date)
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

-- Recalculates a draft run from the records: days present, transport and meals (for information), statutory
-- deductions, then the advances and deductions that fit.
create function private.refresh_pay_run(p_run uuid, p_upto date)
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

create function public.create_pay_run(p_month date)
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

-- A pay run with each person's advances and deductions itemised, what is carried to next month, and the balance to pay
create function public.pay_run_detail(p_run uuid) returns jsonb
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

create function public.approve_pay_run(p_run uuid, p_account public.money_account, p_pay_date date default null)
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

-- Salary counted as paid to a staff member for a run: cash, transfers and cheques handed over (not bounced or cancelled).
create function private.salary_paid(p_run uuid, p_staff uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) from public.salary_payments
   where run_id = p_run and staff_id = p_staff and status in ('paid','issued','cleared')
$$;

-- Pay a staff member some or all of what an approved run owes them, by cash, transfer or cheque.
create function public.record_salary_payment(p_run uuid, p_staff uuid, p_method text, p_amount numeric,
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

-- Pay everyone the rest of what they are owed on an approved run, in one go (cash or transfer).
create function public.pay_all_salaries(p_run uuid, p_method text, p_paid_on date default null)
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

-- A cheque given to a staff member clears, bounces or is cancelled. A bounced or cancelled cheque is owed again.
create function public.set_cheque_status(p_payment uuid, p_status text, p_on date default null)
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

-- Every salary cheque, newest first, with what is still waiting to clear.
create function public.salary_cheques() returns jsonb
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

-- Statutory deductions withheld from approved runs, what has been paid to the government, and what is still owed, by kind.
create function public.statutory_owed() returns jsonb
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

create function public.record_remittance(p_kind text, p_amount numeric, p_paid_on date default null,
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

-- ---------- Daily attendance and transport ----------------------------
-- For the till: today's staff list with transport due, what each has had as free meals today, and who is already marked.
create function public.attendance_today() returns jsonb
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

-- Free meals a staff member has had today, at menu prices
create function private.meals_today(p_staff uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(discount), 0) from public.sales
   where staff_id = p_staff and staff_meal and status <> 'void' and private.local_date(created_at) = private.today()
$$;

-- The cashier marks who came and completed the shift; each one present is paid the day's transport from the till.
-- Items: [{staff_id, present}]. Anyone already marked today is left as it is (only the owner can change it).
create function public.record_attendance(p_items jsonb, p_ref uuid default null)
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

-- The owner corrects a day. Transport already paid stays recorded (it left the till); p_pay_transport pays it
-- from the owner's cash when someone present was missed.
create function public.correct_attendance(p_staff uuid, p_day date, p_present boolean, p_pay_transport boolean default false,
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

-- A month of attendance for the owner: each person's days, transport paid and free meals; days open = days a till shift ran.
create function public.attendance_month(p_month date) returns jsonb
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

-- ---------- Audit log -------------------------------------------------
create table public.audit_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  user_id uuid,
  actor_role text,            -- the person's role when they did it
  action text not null,
  entity text not null,
  entity_id text,
  details jsonb
);
create index on public.audit_log (at desc);
create index audit_log_user_at on public.audit_log (user_id, at desc);

create function private.audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_row jsonb; v_old jsonb;
begin
  if tg_op = 'DELETE' then v_row := to_jsonb(old); else v_row := to_jsonb(new); end if;
  if tg_op = 'UPDATE' then
    select jsonb_object_agg(n.key, jsonb_build_object('from', o.value, 'to', n.value)) into v_old
    from jsonb_each(to_jsonb(new)) n join jsonb_each(to_jsonb(old)) o on o.key = n.key
    where n.value is distinct from o.value and n.key not in ('stock_qty','avg_cost','ready_qty');
    if v_old is null then return new; end if;
  end if;
  insert into public.audit_log (user_id, actor_role, action, entity, entity_id, details)
  values (auth.uid(), public.my_role()::text, lower(tg_op), tg_table_name, v_row->>'id',
          case tg_op when 'UPDATE' then v_old else v_row - 'stock_qty' - 'avg_cost' - 'ready_qty' end);
  return coalesce(new, old);
end $$;

do $$
declare t text;
begin
  foreach t in array array['profiles','settings','fixed_costs','materials','gas_settings','recipes','recipe_lines',
    'menu_items','menu_item_components','expenses','capital_entries','staff','salary_advances','staff_deductions','pay_runs',
    'pay_run_lines','sales','shifts','stock_movements','issue_batches','debtors','debt_repayments',
    'staff_statutory','staff_attendance','salary_payments','statutory_remittances'] loop
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function private.audit()', t);
  end loop;
end $$;

-- ---------- Admin: user profiles --------------------------------------
create function public.admin_set_profile(p_user uuid, p_full_name text, p_role public.app_role, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_me public.app_role := public.my_role(); v_target public.app_role;
begin
  if v_me is null or v_me not in ('super_admin','admin') then raise exception 'Not allowed'; end if;
  select role into v_target from public.profiles where id = p_user;
  if not found then raise exception 'User not found'; end if;
  if v_me = 'admin' and (v_target = 'super_admin' or p_role = 'super_admin') then
    raise exception 'Only the Super Admin can manage a Super Admin account';
  end if;
  if p_user = auth.uid() and (p_role <> v_target or not p_active) then
    raise exception 'You cannot change your own role or disable yourself';
  end if;
  update public.profiles set full_name = left(trim(coalesce(p_full_name, '')), 80), role = p_role, active = p_active
   where id = p_user;
end $$;

-- ---------- Financial statements --------------------------------------
create view private.cash_events as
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

-- Share of an expense that belongs to the window [p_from, p_to]
create function private.expense_share(e public.expenses, p_from date, p_to date) returns numeric
language sql immutable as $$
  select case
    when e.covers_from is null then case when e.expense_date between p_from and p_to then e.amount else 0 end
    else e.amount * greatest(0, least(e.covers_to, p_to) - greatest(e.covers_from, p_from) + 1)
         / (e.covers_to - e.covers_from + 1) end
$$;

create function private.income(p_from date, p_to date) returns jsonb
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

create function public.income_statement(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;
  return private.income(p_from, p_to);
end $$;

create function public.cash_flow(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_open numeric; v_lines jsonb; v_net numeric;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;
  select coalesce(sum(amount), 0) into v_open from private.cash_events where d < p_from;
  select coalesce(jsonb_object_agg(kind, round(amt, 2)), '{}'::jsonb), coalesce(sum(amt), 0) into v_lines, v_net
    from (select kind, sum(amount) as amt from private.cash_events where d between p_from and p_to group by kind) x;
  return jsonb_build_object('from', p_from, 'to', p_to, 'opening', round(v_open, 2), 'lines', v_lines,
    'net_change', round(v_net, 2), 'closing', round(v_open + v_net, 2),
    'closing_cash', (select coalesce(round(sum(amount), 2), 0) from private.cash_events where d <= p_to and account = 'cash'),
    'closing_bank', (select coalesce(round(sum(amount), 2), 0) from private.cash_events where d <= p_to and account = 'bank'));
end $$;

create function private.position(p_as_of date) returns jsonb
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

create function public.financial_position(p_as_of date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_as_of is null then raise exception 'Choose a date'; end if;
  return private.position(p_as_of);
end $$;

-- ---------- Analytics and dashboard -----------------------------------
create function public.item_performance(p_from date, p_to date)
returns table (id uuid, name text, category text, counts_as_meal boolean, units bigint, revenue numeric, profit numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return query
  select m.id, m.name, m.category, m.counts_as_meal,
         coalesce(sum(l.quantity), 0)::bigint,
         coalesce(sum(l.line_total), 0),
         coalesce(sum((l.line_total - l.quantity * l.unit_cost)), 0)
  from public.menu_items m
  left join (public.sale_lines l join public.sales s on s.id = l.sale_id and s.status <> 'void'
             and private.local_date(s.created_at) between p_from and p_to) on l.menu_item_id = m.id
  where m.active or l.id is not null
  group by m.id order by 5 desc, m.name;
end $$;

create function public.daily_sales(p_from date, p_to date)
returns table (day date, sales numeric, meals bigint, orders bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return query
  select g.d::date,
    coalesce((select sum(s.total) from public.sales s where s.status <> 'void' and private.local_date(s.created_at) = g.d::date), 0),
    coalesce((select sum(l.quantity) from public.sale_lines l join public.sales s on s.id = l.sale_id
               join public.menu_items m on m.id = l.menu_item_id
              where s.status <> 'void' and m.counts_as_meal and private.local_date(s.created_at) = g.d::date), 0)::bigint,
    (select count(*) from public.sales s where s.status <> 'void' and private.local_date(s.created_at) = g.d::date)
  from generate_series(p_from, least(p_to, p_from + 92), interval '1 day') g(d);
end $$;

create function public.dashboard(p_period text default 'month') returns jsonb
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
  select sum((l.line_total - l.quantity * l.unit_cost)) / nullif(sum(l.quantity), 0) into v_contrib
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
           coalesce(sum((l.line_total - l.quantity * l.unit_cost)), 0) as profit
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
        'credit', coalesce(sum(total) filter (where payment_method::text = 'credit'), 0),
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
    'sell_only_prepared', (select sell_only_prepared from public.settings where id = 1),
    'kitchen', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'unit', yield_unit, 'produced', produced_today,
                    'sold', sold_today, 'wasted', wasted_today, 'left', ready_qty, 'old', old_qty)
                    order by sold_today desc, produced_today desc, name), '[]'::jsonb)
                  from private.prepared_rows() where on_menu or ready_qty <> 0),
    'debtors', (select jsonb_build_object('owed', coalesce(sum(balance) filter (where balance > 0), 0),
                    'count', count(*) filter (where balance > 0),
                    'overdue_count', count(*) filter (where balance > 0 and days_running > 30),
                    'overdue_amount', coalesce(sum(balance) filter (where balance > 0 and days_running > 30), 0))
                  from private.debtor_rows()),
    'attention', jsonb_build_object(
      'issues_pending', (select count(*) from public.issue_batches where status = 'pending' and issued_at < now() - interval '6 hours'),
      'issues_disputed', (select coalesce(jsonb_agg(jsonb_build_object('at', b.issued_at, 'by', p.full_name, 'note', b.kitchen_note) order by b.issued_at desc), '[]'::jsonb)
                      from public.issue_batches b left join public.profiles p on p.id = b.decided_by
                     where b.status = 'disputed' and b.issued_at > now() - interval '7 days'),
      'old_food', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'old', old_qty, 'unit', yield_unit, 'keeps_days', keeps_days) order by name), '[]'::jsonb)
                      from private.prepared_rows() where old_qty > 0),
      'overdue_debts', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'balance', balance, 'days', days_running) order by days_running desc), '[]'::jsonb)
                      from private.debtor_rows() where balance > 0 and days_running > 30),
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

-- ---------- Deleting menu items, recipes and raw materials --------------
-- The admin, super admin and data entry can delete. Anything with history (sales, stock or kitchen records)
-- is hidden instead, so past receipts and reports stay correct. Something still in use is refused with its users named.
create function public.delete_item(p_kind text, p_id uuid) returns jsonb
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

-- Bring back a hidden recipe
create function public.restore_recipe(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  update public.recipes set active = true where id = p_id;
end $$;

-- ---------- Kitchen and stock report ----------------------------------
-- Raw materials the recipes say were needed for the food the kitchen recorded as prepared.
-- Sub-recipes (bases, pastes) are opened up into their own materials.
create function private.expected_usage(p_from date, p_to date)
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

create function public.kitchen_report(p_from date, p_to date) returns jsonb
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

-- ---------- Clearing test data ----------------------------------------
-- Keeps the setup (menu, prices, recipes, raw materials, settings, logins, staff list) and removes all activity.
-- Not reachable from the app. Run supabase/90_delete_test_data.sql in the SQL Editor to use it.
create function private.delete_test_data(p_confirm text) returns text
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

create trigger audit_prepared_removed after delete on public.prepared_movements
  for each row execute function private.audit();
-- Food and drinks posted to the till, write-offs and count corrections (each sale is already logged as a sale)
create trigger audit_prepared_added after insert on public.prepared_movements
  for each row when (new.type in ('produce','write_off','count')) execute function private.audit();

-- Sign-ins and sign-outs, recorded by the app for the person signed in
create function public.log_event(p_action text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  if p_action not in ('sign_in','sign_out','idle_sign_out') then raise exception 'Unknown event'; end if;
  insert into public.audit_log (user_id, actor_role, action, entity) values (auth.uid(), public.my_role()::text, p_action, 'session');
end $$;

-- How much each person did in a period, for the top of the Activity Log. Owner and Super Admin only.
create function public.audit_summary(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.actions desc) from (
    select a.user_id, coalesce(p.full_name, 'Database (no login)') as name, coalesce(p.role::text, max(a.actor_role)) as role,
           count(*) as actions, max(a.at) as last_at,
           max(a.at) filter (where a.action = 'sign_in') as last_sign_in
      from public.audit_log a left join public.profiles p on p.id = a.user_id
     where a.at >= (p_from::timestamp at time zone 'Africa/Lagos') and a.at < ((p_to + 1)::timestamp at time zone 'Africa/Lagos')
     group by a.user_id, p.full_name, p.role) x), '[]'::jsonb);
end $$;

-- ---------- Row-level security ----------------------------------------
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- profiles: read own row; admins read all. Changes only through admin_set_profile().
create policy profiles_read on public.profiles for select to authenticated using (id = auth.uid() or public.is_admin());

create policy settings_read on public.settings for select to authenticated using (public.my_role() is not null);
create policy settings_write on public.settings for update to authenticated using (public.is_office()) with check (public.is_office());

create policy fixed_costs_all on public.fixed_costs for all to authenticated using (public.is_office()) with check (public.is_office());
create policy materials_all on public.materials for all to authenticated using (public.is_office()) with check (public.is_office());
create policy mph_read on public.material_price_history for select to authenticated using (public.is_office());
create policy gas_all on public.gas_settings for all to authenticated using (public.is_office()) with check (public.is_office());
create policy recipes_all on public.recipes for all to authenticated using (public.is_office()) with check (public.is_office());
create policy recipe_lines_all on public.recipe_lines for all to authenticated using (public.is_office()) with check (public.is_office());

create policy menu_read on public.menu_items for select to authenticated using (public.my_role() is not null);
create policy menu_insert on public.menu_items for insert to authenticated with check (public.is_office());
create policy menu_update on public.menu_items for update to authenticated using (public.is_office()) with check (public.is_office());
create policy menu_delete on public.menu_items for delete to authenticated using (public.is_office());
create policy components_all on public.menu_item_components for all to authenticated using (public.is_office()) with check (public.is_office());
create policy menu_history_read on public.menu_price_history for select to authenticated using (public.is_admin());

-- Records below are written only by the guarded functions, never directly.
create policy movements_read on public.stock_movements for select to authenticated using (public.is_admin());
create policy shifts_read on public.shifts for select to authenticated using (public.is_admin() or cashier_id = auth.uid());
create policy sales_read on public.sales for select to authenticated using (public.is_admin() or cashier_id = auth.uid());
create policy sale_lines_read on public.sale_lines for select to authenticated using (
  exists (select 1 from public.sales s where s.id = sale_id and (public.is_admin() or s.cashier_id = auth.uid())));

create policy expenses_read on public.expenses for select to authenticated using (public.is_office());
create policy expenses_insert on public.expenses for insert to authenticated with check (public.is_office());
create policy expenses_update on public.expenses for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy expenses_delete on public.expenses for delete to authenticated using (public.is_admin());

create policy capital_all on public.capital_entries for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy staff_all on public.staff for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy advances_read on public.salary_advances for select to authenticated using (public.is_admin());
create policy advances_insert on public.salary_advances for insert to authenticated with check (public.is_admin() and recovered_run is null);
create policy advances_delete on public.salary_advances for delete to authenticated using (public.is_admin() and recovered_run is null);
create policy deductions_read on public.staff_deductions for select to authenticated using (public.is_admin());
create policy deductions_insert on public.staff_deductions for insert to authenticated with check (public.is_admin() and recovered_run is null);
create policy deductions_delete on public.staff_deductions for delete to authenticated using (public.is_admin() and recovered_run is null);
create policy statutory_all on public.staff_statutory for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy attendance_read on public.staff_attendance for select to authenticated using (public.is_admin());
create policy salary_payments_read on public.salary_payments for select to authenticated using (public.is_admin());
-- A payment typed by mistake can be removed, but not a cheque that has cleared, bounced or been cancelled
create policy salary_payments_delete on public.salary_payments for delete to authenticated using (public.is_admin() and status in ('paid','issued'));
create policy remittances_read on public.statutory_remittances for select to authenticated using (public.is_admin());
create policy remittances_delete on public.statutory_remittances for delete to authenticated using (public.is_admin());
create policy runs_read on public.pay_runs for select to authenticated using (public.is_admin());
create policy runs_delete on public.pay_runs for delete to authenticated using (public.is_admin() and status = 'draft');
create policy run_lines_read on public.pay_run_lines for select to authenticated using (public.is_admin());
create policy run_lines_update on public.pay_run_lines for update to authenticated
  using (public.is_admin() and exists (select 1 from public.pay_runs r where r.id = run_id and r.status = 'draft'))
  with check (public.is_admin());
create policy audit_read on public.audit_log for select to authenticated using (public.is_admin());

create policy batches_read on public.issue_batches for select to authenticated using (public.is_store() or public.is_kitchen());
create policy prepared_read on public.prepared_movements for select to authenticated using (public.is_admin());
create policy debtors_read on public.debtors for select to authenticated using (public.is_till() or public.is_office());
create policy debtors_insert on public.debtors for insert to authenticated with check (public.is_office());
create policy debtors_update on public.debtors for update to authenticated using (public.is_office()) with check (public.is_office());
create policy repayments_read on public.debt_repayments for select to authenticated using (public.is_till() or public.is_office());

-- ---------- Privileges -------------------------------------------------
revoke all on all tables in schema public from anon, public;
revoke all on all sequences in schema public from anon, public;
revoke execute on all functions in schema public from anon, public;
revoke all on schema private from anon, authenticated, public;
revoke all on all tables in schema private from anon, authenticated, public;
revoke execute on all functions in schema private from anon, authenticated, public;

revoke all on all tables in schema public from authenticated;
grant usage on schema public to authenticated;
grant select on public.profiles, public.settings, public.material_price_history, public.menu_price_history,
  public.stock_movements, public.shifts, public.sales, public.salary_advances, public.pay_runs, public.pay_run_lines,
  public.audit_log, public.stock_levels, public.stock_history,
  public.issue_batches, public.prepared_movements, public.debtors, public.debt_repayments to authenticated;
grant update (business_name, address, phone, receipt_footer, gas_price_per_kg, target_markup_pct) on public.settings to authenticated;
grant select, insert, update, delete on public.fixed_costs, public.gas_settings, public.recipe_lines,
  public.menu_items, public.menu_item_components, public.expenses, public.capital_entries, public.staff to authenticated;
-- Stock quantity and average cost can never be typed in directly
grant select, delete on public.materials to authenticated;
grant insert (name, kind, purchase_unit, purchase_price, units_per_purchase, base_unit, reorder_level, price_estimated, active) on public.materials to authenticated;
grant update (name, kind, purchase_unit, purchase_price, units_per_purchase, base_unit, reorder_level, price_estimated, active) on public.materials to authenticated;
-- Portions ready can only change through the kitchen and sales functions
grant select, delete on public.recipes to authenticated;
grant insert (name, yield_qty, yield_unit, quantities_estimated, keeps_days, made_to_order) on public.recipes to authenticated;
grant update (name, yield_qty, yield_unit, quantities_estimated, keeps_days, made_to_order) on public.recipes to authenticated;
-- Debtors: the balance is always worked out from sales and repayments, never typed in
grant insert (client_ref, name, phone, credit_limit, note, active) on public.debtors to authenticated;
grant update (name, phone, credit_limit, note, active) on public.debtors to authenticated;
-- Unit cost on a sale line stays hidden from the till
grant select (id, sale_id, menu_item_id, name, quantity, unit_price, line_total, discount, portion) on public.sale_lines to authenticated;
grant insert (staff_id, advance_date, amount, account, client_ref), delete on public.salary_advances to authenticated;
grant delete on public.pay_runs to authenticated;
grant update (days_worked, gross, bonus) on public.pay_run_lines to authenticated;
grant select, delete on public.staff_deductions to authenticated;
grant insert (client_ref, staff_id, deduction_date, kind, reason, amount) on public.staff_deductions to authenticated;
-- Statutory settings are typed in by the owner; attendance, payments and remittances only through the functions
grant select, insert, update, delete on public.staff_statutory to authenticated;
grant select on public.staff_attendance, public.salary_payments, public.statutory_remittances to authenticated;
grant delete on public.salary_payments, public.statutory_remittances to authenticated;
grant execute on all functions in schema public to authenticated;

commit;
