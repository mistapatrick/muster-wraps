-- =====================================================================
-- Update 3: kitchen, food available to sell, offers, credit sales and debtors (27 Nov 2026)
-- For a Supabase project set up before 27 Nov 2026. Run 04 and 05 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
-- After it runs, the rule "cashier can only sell what the kitchen has prepared" is OFF.
-- The admin switches it on in More > Business details once the kitchen has entered its first counts.
-- =====================================================================
begin;

-- New choices: the Kitchen role and the Credit payment method
alter type public.app_role add value if not exists 'kitchen';
alter type public.pay_method add value if not exists 'credit';
do $$ begin
  create type public.prepared_move as enum ('produce','sale','void_return','write_off','count');
exception when duplicate_object then null; end $$;

create or replace function public.is_kitchen() returns boolean language sql stable as $$
  select coalesce(public.my_role()::text in ('super_admin','admin','data_entry','kitchen'), false) $$;
create or replace function private.qty_text(n numeric) returns text
language sql immutable as $$
  select case when n = trunc(n) then trunc(n)::text else rtrim(n::text, '0') end $$;
create or replace function private.naira(n numeric) returns text
language sql immutable as $$ select '₦' || trim(to_char(round(n), 'FM999,999,999,990')) $$;

-- New columns
alter table public.settings add column if not exists sell_only_prepared boolean not null default false;
alter table public.recipes add column if not exists keeps_days int not null default 2 check (keeps_days between 1 and 30);
alter table public.recipes add column if not exists made_to_order boolean not null default false;
alter table public.recipes add column if not exists ready_qty numeric(14,3) not null default 0;
alter table public.menu_items add column if not exists deal_qty int check (deal_qty between 2 and 100);
alter table public.menu_items add column if not exists deal_price numeric(12,2) check (deal_price >= 0);
do $$ begin
  alter table public.menu_items add constraint menu_items_deal_pair check ((deal_qty is null) = (deal_price is null));
exception when duplicate_object then null; end $$;
-- Soups keep for four days; everything else starts at two (today and tomorrow). Change them on the recipe screen.
update public.recipes set keeps_days = 4 where keeps_days = 2 and name in ('Egusi Soup','Vegetable Soup','Ogbono Soup');

create table if not exists public.issue_batches (
  id uuid primary key default gen_random_uuid(),
  issued_by uuid default auth.uid() references public.profiles(id),
  issued_at timestamptz not null default now(),
  note text not null default '' check (char_length(note) <= 200),
  status text not null default 'pending' check (status in ('pending','confirmed','disputed')),
  decided_by uuid references public.profiles(id),
  decided_at timestamptz,
  kitchen_note text not null default '' check (char_length(kitchen_note) <= 200)
);
create index if not exists issue_batches_issued_at on public.issue_batches (issued_at);
alter table public.stock_movements add column if not exists batch_id uuid references public.issue_batches(id);
create index if not exists stock_movements_batch on public.stock_movements (batch_id) where batch_id is not null;

create table if not exists public.prepared_movements (
  id bigint generated always as identity primary key,
  recipe_id uuid not null references public.recipes(id) on delete restrict,
  type public.prepared_move not null,
  quantity numeric(14,3) not null,           -- portions, signed
  note text not null default '' check (char_length(note) <= 200),
  sale_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists prepared_movements_recipe on public.prepared_movements (recipe_id, created_at);
create index if not exists prepared_movements_sale on public.prepared_movements (sale_id) where sale_id is not null;

create table if not exists public.debtors (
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
create unique index if not exists debtors_name_phone on public.debtors (lower(trim(name)), phone);
alter table public.sales add column if not exists debtor_id uuid references public.debtors(id);
do $$ begin
  alter table public.sales add constraint sales_credit_needs_debtor check ((payment_method::text = 'credit') = (debtor_id is not null));
exception when duplicate_object then null; end $$;
create index if not exists sales_debtor on public.sales (debtor_id) where debtor_id is not null;
alter table public.sale_lines add column if not exists discount numeric(14,2) not null default 0;

create table if not exists public.debt_repayments (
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
create index if not exists debt_repayments_debtor on public.debt_repayments (debtor_id, paid_at);
create index if not exists debt_repayments_shift on public.debt_repayments (shift_id) where shift_id is not null;

-- Functions (the same as a fresh install)
drop function if exists public.create_sale(jsonb, public.pay_method, numeric, uuid);
create or replace function private.line_total(p_qty int, p_price numeric, p_deal_qty int, p_deal_price numeric) returns numeric
language sql immutable as $$
  select case when p_deal_qty is null or p_deal_price is null or p_deal_qty < 2 then p_qty * p_price
              else (p_qty / p_deal_qty) * p_deal_price + (p_qty % p_deal_qty) * p_price end
$$;

create or replace function private.debtor_balance(p_debtor uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(total) from public.sales where debtor_id = p_debtor and status <> 'void'), 0)
       - coalesce((select sum(amount) from public.debt_repayments where debtor_id = p_debtor), 0)
$$;

create or replace function private.debtor_sales(p_debtor uuid)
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

create or replace function private.debtor_rows()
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

create or replace function private.prepared_rows()
returns table (id uuid, name text, yield_unit text, keeps_days int, ready_qty numeric, produced_today numeric,
               sold_today numeric, wasted_today numeric, old_qty numeric, on_menu boolean, last_cooked timestamptz)
language sql stable security definer set search_path = public as $$
  select r.id, r.name, r.yield_unit, r.keeps_days, r.ready_qty,
         coalesce(t.produced, 0), coalesce(t.sold, 0), coalesce(t.wasted, 0),
         greatest(0, r.ready_qty - coalesce(f.fresh, 0)),
         exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                  where c.recipe_id = r.id),
         (select max(created_at) from public.prepared_movements pm where pm.recipe_id = r.id and pm.type = 'produce')
    from public.recipes r
    left join lateral (
      select sum(quantity) filter (where type = 'produce') as produced,
             -sum(quantity) filter (where type in ('sale','void_return')) as sold,
             -sum(quantity) filter (where type = 'write_off') as wasted
        from public.prepared_movements pm
       where pm.recipe_id = r.id and pm.created_at >= (private.today()::timestamp at time zone 'Africa/Lagos')) t on true
    left join lateral (
      select sum(quantity) as fresh from public.prepared_movements pm
       where pm.recipe_id = r.id and pm.type = 'produce'
         and pm.created_at >= ((private.today() - r.keeps_days + 1)::timestamp at time zone 'Africa/Lagos')) f on true
   where not r.made_to_order
     and (r.ready_qty <> 0 or t.produced is not null or t.sold is not null
          or exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                      where c.recipe_id = r.id))
$$;

create or replace function private.expected_usage(p_from date, p_to date)
returns table (material_id uuid, qty numeric)
language sql stable security definer set search_path = public as $$
  with recursive x(recipe_id, qty, depth) as (
    select pm.recipe_id, sum(pm.quantity), 0 from public.prepared_movements pm
     where pm.type = 'produce' and private.local_date(pm.created_at) between p_from and p_to
     group by pm.recipe_id
    union all
    select l.sub_recipe_id, x.qty * l.quantity / r.yield_qty, x.depth + 1
      from x join public.recipes r on r.id = x.recipe_id
      join public.recipe_lines l on l.recipe_id = x.recipe_id and l.kind = 'recipe'
     where x.depth < 6)
  select l.material_id, sum(x.qty * l.quantity / r.yield_qty)
    from x join public.recipes r on r.id = x.recipe_id
    join public.recipe_lines l on l.recipe_id = x.recipe_id and l.kind = 'material'
   group by l.material_id
$$;

create or replace function public.issue_stock(p_items jsonb, p_note text default '', p_ref uuid default null)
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

create or replace function public.kitchen_issues(p_days int default 3) returns jsonb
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

create or replace function public.confirm_issue(p_batch uuid, p_ok boolean, p_note text default '')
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

create or replace function public.record_production(p_recipe uuid, p_qty numeric, p_note text default '', p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_ready numeric; r public.recipes;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'record_production');
  if v_prev is not null then return (v_prev->>'ready')::numeric; end if;
  if p_qty is null or p_qty <= 0 or p_qty > 100000 then raise exception 'Enter how many you prepared (above zero)'; end if;
  select * into r from public.recipes where id = p_recipe for update;
  if not found then raise exception 'Item not found'; end if;
  if r.made_to_order then raise exception '% is made to order and is not counted', r.name; end if;
  update public.recipes set ready_qty = ready_qty + round(p_qty, 3) where id = p_recipe returning ready_qty into v_ready;
  insert into public.prepared_movements (recipe_id, type, quantity, note)
  values (p_recipe, 'produce', round(p_qty, 3), left(trim(coalesce(p_note, '')), 200));
  perform private.remember_request(p_ref, jsonb_build_object('ready', v_ready));
  return v_ready;
end $$;

create or replace function public.write_off_prepared(p_recipe uuid, p_qty numeric, p_reason text, p_ref uuid default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_ready numeric; r public.recipes;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  v_prev := private.claim_request(p_ref, 'write_off_prepared');
  if v_prev is not null then return (v_prev->>'ready')::numeric; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason, for example: spoiled, staff meal'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter a quantity above zero'; end if;
  select * into r from public.recipes where id = p_recipe for update;
  if not found then raise exception 'Item not found'; end if;
  if p_qty > r.ready_qty then
    raise exception 'Only % % of % ready', private.qty_text(greatest(r.ready_qty, 0)), r.yield_unit, r.name;
  end if;
  update public.recipes set ready_qty = ready_qty - round(p_qty, 3) where id = p_recipe returning ready_qty into v_ready;
  insert into public.prepared_movements (recipe_id, type, quantity, note)
  values (p_recipe, 'write_off', -round(p_qty, 3), left(trim(p_reason), 200));
  perform private.remember_request(p_ref, jsonb_build_object('ready', v_ready));
  return v_ready;
end $$;

create or replace function public.count_prepared(p_recipe uuid, p_counted numeric, p_note text default '')
returns numeric language plpgsql security definer set search_path = public as $$
declare r public.recipes; v_diff numeric;
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  if p_counted is null or p_counted < 0 or p_counted > 100000 then raise exception 'Enter a valid count'; end if;
  select * into r from public.recipes where id = p_recipe for update;
  if not found then raise exception 'Item not found'; end if;
  v_diff := round(p_counted - r.ready_qty, 3);
  if v_diff = 0 then return 0; end if;
  insert into public.prepared_movements (recipe_id, type, quantity, note)
  values (p_recipe, 'count', v_diff, left(trim(coalesce(p_note, '')), 200));
  update public.recipes set ready_qty = round(p_counted, 3) where id = p_recipe;
  return v_diff;
end $$;

create or replace function public.prepared_balances() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_kitchen() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(p) order by p.on_menu desc, p.name) from private.prepared_rows() p), '[]'::jsonb);
end $$;

create or replace function public.menu_availability() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_till() or public.is_kitchen()) then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'enforced', (select sell_only_prepared from public.settings where id = 1),
    'items', coalesce((select jsonb_object_agg(x.id, x.available) from (
        select m.id, min(floor(greatest(coalesce(r.ready_qty, mt.stock_qty), 0) / c.quantity))::int as available
          from public.menu_items m
          join public.menu_item_components c on c.menu_item_id = m.id
          left join public.recipes r on r.id = c.recipe_id and not r.made_to_order
          left join public.materials mt on mt.id = c.material_id and mt.kind = 'resale'
         where m.active and (r.id is not null or mt.id is not null)
         group by m.id) x), '{}'::jsonb));
end $$;

create or replace function public.set_sell_only_prepared(p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only the admin can change this'; end if;
  update public.settings set sell_only_prepared = coalesce(p_on, true) where id = 1;
end $$;

create or replace function public.debtors_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_till() or public.is_office()) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.active desc, x.balance desc, x.name)
                     from private.debtor_rows() x), '[]'::jsonb);
end $$;

create or replace function public.debtor_ledger(p_debtor uuid) returns jsonb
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

create or replace function public.record_repayment(p_debtor uuid, p_amount numeric, p_method public.pay_method,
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

create or replace function public.delete_repayment(p_id uuid)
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

create or replace function public.create_sale(p_items jsonb, p_method public.pay_method, p_tendered numeric default 0,
  p_ref uuid default null, p_debtor uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_shift uuid; v_sale public.sales; v_total numeric; v_n int; v_found int; c record; v_prev jsonb; v_result jsonb;
  v_enforce boolean; v_left numeric; v_debtor public.debtors; v_owed numeric := 0;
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

  select sell_only_prepared into v_enforce from public.settings where id = 1;

  -- Cooked food leaves the kitchen balance at the moment of sale
  for c in
    select mc.recipe_id, r.name, r.yield_unit, sum(mc.quantity * k.quantity) as qty
    from _cart k
    join public.menu_item_components mc on mc.menu_item_id = k.menu_item_id and mc.recipe_id is not null
    join public.recipes r on r.id = mc.recipe_id and not r.made_to_order
    group by mc.recipe_id, r.name, r.yield_unit order by mc.recipe_id
  loop
    update public.recipes set ready_qty = ready_qty - c.qty
     where id = c.recipe_id and (not v_enforce or ready_qty >= c.qty)
    returning ready_qty into v_left;
    if not found then
      select ready_qty into v_left from public.recipes where id = c.recipe_id;
      raise exception 'Not enough % ready: % left. The kitchen must record more before you can sell it.',
        c.name, private.qty_text(floor(greatest(v_left, 0)));
    end if;
    insert into public.prepared_movements (recipe_id, type, quantity, sale_id)
    values (c.recipe_id, 'sale', -c.qty, v_sale.id);
  end loop;

  -- Resale items (drinks, water) leave stock at the moment of sale
  for c in
    select mc.material_id, mt.name, sum(mc.quantity * k.quantity) as qty
    from _cart k
    join public.menu_item_components mc on mc.menu_item_id = k.menu_item_id and mc.material_id is not null
    join public.materials mt on mt.id = mc.material_id and mt.kind = 'resale'
    group by mc.material_id, mt.name order by mc.material_id
  loop
    update public.materials set stock_qty = stock_qty - c.qty
     where id = c.material_id and (not v_enforce or stock_qty >= c.qty)
    returning stock_qty into v_left;
    if not found then
      select stock_qty into v_left from public.materials where id = c.material_id;
      raise exception 'Not enough % in stock: % left.', c.name, private.qty_text(floor(greatest(v_left, 0)));
    end if;
    insert into public.stock_movements (material_id, type, quantity, total_cost, sale_id)
    values (c.material_id, 'sale', -c.qty, -round(c.qty * private.unit_cost_now(c.material_id), 2), v_sale.id);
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
  -- Food portions go back to the kitchen balance
  for pv in select recipe_id, quantity from public.prepared_movements where sale_id = p_sale and type = 'sale' loop
    insert into public.prepared_movements (recipe_id, type, quantity, sale_id, note)
    values (pv.recipe_id, 'void_return', -pv.quantity, p_sale, 'Sale voided');
    update public.recipes set ready_qty = ready_qty - pv.quantity where id = pv.recipe_id;
  end loop;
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
      'repayments_other', (select coalesce(sum(amount), 0) from public.debt_repayments where shift_id = s.id and method <> 'cash'))
    from public.sales where shift_id = s.id);
end $$;

create or replace function private.do_close_shift(p_shift uuid, p_counted numeric, p_left numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.shifts; v_expected numeric; v_repaid numeric;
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
  v_expected := v_expected + v_repaid;
  update public.shifts set closed_at = now(), closed_by = auth.uid(), expected_cash = v_expected,
         counted_cash = p_counted, difference = p_counted - v_expected,
         cash_left = round(p_left, 2), cash_removed = round(p_counted - p_left, 2),
         closing_note = left(trim(coalesce(p_note, '')), 200)
   where id = s.id;
  return jsonb_build_object('opening_float', s.opening_float, 'repayments_cash', v_repaid,
    'expected_cash', v_expected, 'counted_cash', p_counted,
    'difference', p_counted - v_expected, 'cash_left', round(p_left, 2), 'cash_removed', round(p_counted - p_left, 2));
end $$;

create or replace function private.audit() returns trigger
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
  insert into public.audit_log (user_id, action, entity, entity_id, details)
  values (auth.uid(), lower(tg_op), tg_table_name, v_row->>'id',
          case tg_op when 'UPDATE' then v_old else v_row - 'stock_qty' - 'avg_cost' - 'ready_qty' end);
  return coalesce(new, old);
end $$;

create or replace function private.position(p_as_of date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_cash numeric; v_bank numeric; v_inv numeric; v_prepaid numeric; v_accrued numeric; v_adv numeric;
        v_equip numeric; v_capital numeric; v_retained numeric; v_assets numeric; v_debt numeric; v_ccredit numeric;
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
  v_assets := v_cash + v_bank + v_inv + v_debt + v_prepaid + v_adv + v_equip;
  return jsonb_build_object('as_of', p_as_of,
    'cash', round(v_cash, 2), 'bank', round(v_bank, 2), 'inventory', round(v_inv, 2), 'debtors', round(v_debt, 2),
    'prepaid', round(v_prepaid, 2),
    'staff_advances', round(v_adv, 2), 'equipment', round(v_equip, 2), 'total_assets', round(v_assets, 2),
    'accrued_expenses', round(v_accrued, 2), 'customer_credit', round(v_ccredit, 2),
    'total_liabilities', round(v_accrued + v_ccredit, 2),
    'owner_capital', round(v_capital, 2), 'retained_profit', round(v_retained, 2),
    'total_equity', round(v_capital + v_retained, 2),
    'difference', round(v_assets - v_accrued - v_ccredit - v_capital - v_retained, 2));
end $$;

create or replace function public.item_performance(p_from date, p_to date)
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

create or replace function public.kitchen_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_food jsonb; v_resale jsonb; v_ingr jsonb; v_issued numeric; v_expected numeric;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;

  -- Food portions: brought forward, cooked, sold, written off, count corrections, left
  select coalesce(jsonb_agg(to_jsonb(f) order by f.name), '[]'::jsonb) into v_food from (
    select r.id, r.name, r.yield_unit as unit, round(private.recipe_unit_cost(r.id), 2) as unit_cost,
           coalesce(sum(pm.quantity) filter (where private.local_date(pm.created_at) < p_from), 0) as opening,
           coalesce(sum(pm.quantity) filter (where pm.type = 'produce' and private.local_date(pm.created_at) between p_from and p_to), 0) as produced,
           coalesce(-sum(pm.quantity) filter (where pm.type in ('sale','void_return') and private.local_date(pm.created_at) between p_from and p_to), 0) as sold,
           coalesce(-sum(pm.quantity) filter (where pm.type = 'write_off' and private.local_date(pm.created_at) between p_from and p_to), 0) as written_off,
           coalesce(sum(pm.quantity) filter (where pm.type = 'count' and private.local_date(pm.created_at) between p_from and p_to), 0) as count_change,
           coalesce(sum(pm.quantity) filter (where private.local_date(pm.created_at) <= p_to), 0) as closing
      from public.recipes r join public.prepared_movements pm on pm.recipe_id = r.id
     where private.local_date(pm.created_at) <= p_to
     group by r.id) f
   where f.opening <> 0 or f.produced <> 0 or f.sold <> 0 or f.written_off <> 0 or f.count_change <> 0;

  -- Drinks and other items bought to resell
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
     where m.kind <> 'resale' and (i.qty is not null or e.qty is not null)) g;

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

create or replace function private.delete_test_data(p_confirm text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_confirm is distinct from 'DELETE ALL TEST DATA' then
    raise exception 'Nothing deleted. Type the words DELETE ALL TEST DATA exactly, in capitals, between the quotes.';
  end if;
  truncate table public.prepared_movements, public.stock_movements, public.issue_batches, public.sale_lines,
    public.debt_repayments, public.sales, public.shifts, public.debtors, public.expenses, public.salary_advances,
    public.pay_run_lines, public.pay_runs, public.capital_entries, public.request_log restart identity;
  update public.materials set stock_qty = 0, avg_cost = 0 where stock_qty <> 0 or avg_cost <> 0;
  update public.recipes set ready_qty = 0 where ready_qty <> 0;
  alter sequence public.receipt_seq restart with 1;
  truncate table public.audit_log restart identity;
  return 'Test data deleted. The next receipt will be MW-000001.';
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
  select expense_date, account, -amount, 'expenses' from public.expenses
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

-- Changes to these are recorded in the activity log
do $$
declare t text;
begin
  foreach t in array array['issue_batches','debtors','debt_repayments'] loop
    execute format('create or replace trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function private.audit()', t);
  end loop;
end $$;

-- Row-level security on the new tables
alter table public.issue_batches enable row level security;
alter table public.prepared_movements enable row level security;
alter table public.debtors enable row level security;
alter table public.debt_repayments enable row level security;
drop policy if exists batches_read on public.issue_batches;
drop policy if exists prepared_read on public.prepared_movements;
drop policy if exists debtors_read on public.debtors;
drop policy if exists debtors_insert on public.debtors;
drop policy if exists debtors_update on public.debtors;
drop policy if exists repayments_read on public.debt_repayments;
create policy batches_read on public.issue_batches for select to authenticated using (public.is_store() or public.is_kitchen());
create policy prepared_read on public.prepared_movements for select to authenticated using (public.is_admin());
create policy debtors_read on public.debtors for select to authenticated using (public.is_till() or public.is_office());
create policy debtors_insert on public.debtors for insert to authenticated with check (public.is_office());
create policy debtors_update on public.debtors for update to authenticated using (public.is_office()) with check (public.is_office());
create policy repayments_read on public.debt_repayments for select to authenticated using (public.is_till() or public.is_office());

-- Privileges
revoke all on public.issue_batches, public.prepared_movements, public.debtors, public.debt_repayments from anon, public, authenticated;
grant select on public.issue_batches, public.prepared_movements, public.debtors, public.debt_repayments to authenticated;
revoke insert, update on public.recipes from authenticated;
grant insert (name, yield_qty, yield_unit, quantities_estimated, keeps_days, made_to_order) on public.recipes to authenticated;
grant update (name, yield_qty, yield_unit, quantities_estimated, keeps_days, made_to_order) on public.recipes to authenticated;
grant insert (client_ref, name, phone, credit_limit, note, active) on public.debtors to authenticated;
grant update (name, phone, credit_limit, note, active) on public.debtors to authenticated;
grant select (discount) on public.sale_lines to authenticated;
revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 3 installed: kitchen, availability, offers, credit sales and debtors' as result;
