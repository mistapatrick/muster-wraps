\set ON_ERROR_STOP on
\pset pager off
insert into auth.users (id, email) values
 ('00000000-0000-0000-0000-000000000001','dev'),('00000000-0000-0000-0000-000000000002','admin'),
 ('00000000-0000-0000-0000-000000000003','cashier'),('00000000-0000-0000-0000-000000000004','store'),
 ('00000000-0000-0000-0000-000000000005','entry'),('00000000-0000-0000-0000-000000000007','storedata');
update public.profiles set active = true, role = case right(id::text,1)
  when '1' then 'super_admin' when '2' then 'admin' when '3' then 'cashier' when '4' then 'storekeeper' when '7' then 'store_data' else 'data_entry' end::app_role,
  full_name = 'User ' || right(id::text,1);
-- The older checks below sell without cooking first, so the kitchen rule starts switched off.
update public.settings set sell_only_prepared = false;
-- The till only sells what the kitchen has handed over, so the older checks start with plenty at the counter.
update public.recipes set ready_qty = 500;
update public.materials set ready_qty = 500 where kind = 'resale';

\echo '== ADMIN: costs vs spreadsheet =='
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select name, price, unit_cost, markup_pct, margin_pct from menu_costs();
select * from recipe_line_costs((select id from recipes where name='Fish Pie')) limit 4;

\echo '== STOREKEEPER =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false);
select count(*) as materials_visible_should_be_0 from materials;
select count(*) as stock_levels_visible from stock_levels;
select receive_stock((select id from stock_levels where name='Rice'), 10, 19000, 'cash', 'Kasuwa');
select receive_stock((select id from stock_levels where name='Bottle Coke'), 2, 11000, 'bank', 'Depot');
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Rice'),'quantity',2600)), 'Morning');
select count_stock((select id from stock_levels where name='Rice'), 10000, 'weekly count');
do $$ begin perform menu_costs(); raise exception 'FAIL: storekeeper read costs'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: storekeeper blocked from costs (%)', sqlerrm; end $$;
do $$ begin perform dashboard(); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: storekeeper blocked from dashboard'; end $$;
do $$ begin update materials set stock_qty = 999; raise notice 'rows updated by storekeeper: 0 expected'; exception when insufficient_privilege then raise notice 'ok: direct stock edit denied'; end $$;

\echo '== CASHIER =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $$ begin perform create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',1)),'pos',0); raise exception 'FAIL: sold without an open shift'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: no sale before opening shift (%)', left(sqlerrm, 40); end $$;
select shift_summary() as before_open;
do $$ begin perform open_shift(-5); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: negative float refused'; end $$;
select open_shift(10000, 'Morning float') as opened;
do $$ begin perform open_shift(10000); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: cannot open twice'; end $$;
select create_sale(jsonb_build_array(
  jsonb_build_object('menu_item_id',(select id from menu_items where name='Jollof Rice'),'quantity',3),
  jsonb_build_object('menu_item_id',(select id from menu_items where name='Chicken'),'quantity',1),
  jsonb_build_object('menu_item_id',(select id from menu_items where name='Bottle Coke'),'quantity',2)),'cash',7000);
select create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Meat Pie'),'quantity',2)),'transfer',0) ->> 'total' as transfer_sale;
select create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',5)),'pos',0) ->> 'receipt_no' as third_receipt;
do $$ begin perform create_sale('[]'::jsonb,'cash',0); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: empty cart refused'; end $$;
do $$ begin perform create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',5)),'cash',100); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: short cash refused'; end $$;
do $$ begin perform unit_cost from sale_lines; raise exception 'FAIL: cashier read unit_cost'; exception when insufficient_privilege then raise notice 'ok: cashier cannot read unit_cost'; end $$;
select count(*) as cashier_sale_lines from (select id, name, quantity from sale_lines) x;
select count(*) as cashier_sees_materials_0 from materials;
select count(*) as cashier_sees_expenses_0 from expenses;
do $$ begin insert into sales (shift_id,cashier_id,total,payment_method) select id, cashier_id, 1, 'cash' from shifts limit 1; raise exception 'FAIL: direct sale insert'; exception when insufficient_privilege then raise notice 'ok: direct sale insert denied'; end $$;
do $$ begin perform admin_set_profile('00000000-0000-0000-0000-000000000003','x','admin',true); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: cashier cannot promote self'; end $$;
select request_void((select id from sales order by receipt_no desc limit 1), 'Customer changed mind');
select shift_summary();
do $$ begin perform close_shift(5000, 9000); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: cannot leave more than counted'; end $$;
-- Cash sale: 3 Jollof + 1 Chicken + 2 Coke = 6,300; float 10,000 so 16,300 expected. Count 15,800 = short 500, leave 10,000.
select close_shift(15800, 10000, 'Envelope to admin') as closed;
do $$ declare r record; begin select * into r from shifts order by opened_at desc limit 1;
  if r.expected_cash <> 16300 or r.difference <> -500 or r.cash_left <> 10000 or r.cash_removed <> 5800 then raise exception 'FAIL: close figures %', row_to_json(r); end if;
  raise notice 'ok: close = float + cash sales, short 500, 5,800 to admin'; end $$;

\echo '== HANDOVER: second cashier (admin acting as till) takes over and counts 9,800 =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select (shift_summary()->'last_close') as waiting_handover;
select open_shift(9800, 'From cashier') as opened_by_admin;
do $$ declare r record; begin select * into r from shifts where closed_at is null;
  if r.expected_float <> 10000 or r.handover_difference <> -200 then raise exception 'FAIL: handover %', row_to_json(r); end if;
  raise notice 'ok: handover short 200 recorded'; end $$;
select dashboard('today')->'attention'->'handover_differences' as handover_on_dashboard;

\echo '== ADMIN closes a forgotten shift for the cashier =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select open_shift(0) as cashier_reopens;
select (shift_summary()->>'open') as cashier_open;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select admin_close_shift((select id from shifts where closed_at is null and cashier_id='00000000-0000-0000-0000-000000000003'), 0, 0) as admin_closed;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $$ begin perform admin_close_shift((select id from shifts where closed_at is null limit 1), 0, 0); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: cashier cannot use admin close'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select close_shift(9800, 9800) as admin_closes_own;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);

\echo '== DATA ENTRY (records only), STORE + DATA ENTRY (both) =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false);
update menu_items set price = 1200 where name = 'Jollof Rice';
update materials set purchase_price = 70000 where name = 'Flour';
insert into expenses (category, description, amount, account) values ('Fuel','Generator',5000,'cash');
insert into expenses (expense_date, category, amount, account, covers_from, covers_to)
  values (current_date, 'Rent', 1500000, 'bank', current_date, current_date + 364);
do $$ begin perform receive_stock((select id from materials where name='Flour'), 1, 70000, 'cash', 'Market'); raise exception 'FAIL';
exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: data entry no longer does store work (separate role)'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000007',false);
select receive_stock((select id from stock_levels where name='Flour'), 1, 70000, 'cash', 'Market');
do $$ begin if (select count(*) from expenses) < 2 then raise exception 'FAIL: store_data cannot see expenses'; end if;
  raise notice 'ok: store + data entry account receives stock and sees the records'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false);
do $$ begin perform dashboard(); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'ok: data entry blocked from dashboard'; end $$;
select count(*) as data_entry_sees_staff_0 from staff;

\echo '== ADMIN: approvals, payroll, statements =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into capital_entries (type, account, amount, description) values ('opening_balance','cash',100000,'Cash at hand'),('opening_balance','bank',2000000,'Bank'),('equipment_opening',null,350000,'Kitchen equipment'),('equipment','bank',45000,'Blender');
select receive_stock((select id from materials where name='Beef'), 3, 19500, 'cash', '', true);
select decide_void((select id from sales where status='void_requested'), true);
insert into staff (name, job_title, pay_type, rate) values ('Amina','Cook','monthly',40000),('Musa','Cleaner','daily',1500);
insert into salary_advances (staff_id, amount, account) select id, 5000, 'cash' from staff where name='Amina';
select create_pay_run(current_date) as run \gset
update pay_run_lines set bonus = 2000 where run_id = :'run' and staff_name = 'Musa';
select approve_pay_run(:'run', 'bank');
select staff_name, gross, bonus, advances, deductions, net from pay_run_lines;
select jsonb_pretty(income_statement(current_date - 30, current_date));
select jsonb_pretty(cash_flow(current_date - 30, current_date));
select jsonb_pretty(financial_position(current_date));
select jsonb_pretty(dashboard('today'));
select * from item_performance(current_date - 7, current_date) limit 5;
select * from daily_sales(current_date - 2, current_date);
select action, entity, count(*) from audit_log group by 1,2 order by 3 desc limit 8;
do $$ begin if (financial_position(current_date)->>'difference')::numeric <> 0 then raise exception 'FAIL: balance sheet does not balance'; end if; raise notice 'ok: statement of financial position balances'; end $$;
reset role;

\echo '== SAFE RETRIES (idempotency) =='
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false) is null;
select open_shift(5000, '', 'aaaaaaaa-0000-4000-8000-000000000001')->>'opening_float' as open1;
select open_shift(5000, '', 'aaaaaaaa-0000-4000-8000-000000000001')->>'opening_float' as open_retry_same_ref;
create temp table r (k text, v text);
insert into r select 'sale1', create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',2)),'cash',500,'bbbbbbbb-0000-4000-8000-000000000001')->>'receipt_no';
insert into r select 'sale1_retry', create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',2)),'cash',500,'bbbbbbbb-0000-4000-8000-000000000001')->>'receipt_no';
insert into r select 'sale2_new_ref', create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',2)),'cash',500,'bbbbbbbb-0000-4000-8000-000000000002')->>'receipt_no';
do $$ declare a text; b text; c text; begin
  select v into a from r where k='sale1'; select v into b from r where k='sale1_retry'; select v into c from r where k='sale2_new_ref';
  if a <> b then raise exception 'FAIL: retry made a second receipt % %', a, b; end if;
  if c = a then raise exception 'FAIL: a new reference did not make a new sale'; end if;
  if (select count(*) from sales where shift_id = (select id from shifts where closed_at is null and cashier_id = auth.uid())) <> 2 then raise exception 'FAIL: wrong number of sales on shift'; end if;
  raise notice 'ok: same reference returns the same receipt (%), new reference makes a new one (%)', a, c; end $$;
insert into r select 'close1', close_shift(5600, 5000, '', 'c0ffee00-0000-4000-8000-000000000011')::text;
insert into r select 'close2', close_shift(5600, 5000, '', 'c0ffee00-0000-4000-8000-000000000011')::text;
do $$ begin
  if (select v from r where k='close1') <> (select v from r where k='close2') then raise exception 'FAIL: close retry differs'; end if;
  if (select count(*) from shifts where cashier_id = auth.uid() and closed_at is null) <> 0 then raise exception 'FAIL: shift still open'; end if;
  raise notice 'ok: closing twice with the same reference returns the same figures: %', (select v from r where k='close1'); end $$;

-- The admin can also sell, so use the admin to try replaying the cashier's reference.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false) is null;
do $$ begin perform create_sale(jsonb_build_array(jsonb_build_object('menu_item_id',(select id from menu_items where name='Buns'),'quantity',1)),'pos',0,'bbbbbbbb-0000-4000-8000-000000000001'); raise exception 'FAIL'; exception when others then if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm not like '%already been used%' then raise exception 'FAIL: wrong refusal: %', sqlerrm; end if;
  raise notice 'ok: another user cannot replay a reference (%)', sqlerrm; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false) is null;
select receive_stock((select id from stock_levels where name='Sugar'), 1, 1555, 'cash', 'Retry test', false, 'dddddddd-0000-4000-8000-000000000001');
select receive_stock((select id from stock_levels where name='Sugar'), 1, 1555, 'cash', 'Retry test', false, 'dddddddd-0000-4000-8000-000000000001');
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Sugar'),'quantity',100)), 'Retry test', 'dddddddd-0000-4000-8000-000000000002');
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Sugar'),'quantity',100)), 'Retry test', 'dddddddd-0000-4000-8000-000000000002');
do $$ begin
  if (select count(*) from stock_history where material_name='Sugar' and (supplier='Retry test' or note='Retry test')) <> 2 then raise exception 'FAIL: stock retries recorded twice'; end if;
  if (select stock_qty from stock_levels where name='Sugar') <> 900 then raise exception 'FAIL: sugar stock %', (select stock_qty from stock_levels where name='Sugar'); end if;
  raise notice 'ok: receive and issue retries recorded once (sugar 1,000 g in, 100 g out = 900 g)'; end $$;

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false) is null;
insert into expenses (category, amount, account, client_ref) values ('Fuel', 8000, 'cash', 'eeeeeeee-0000-4000-8000-000000000001') on conflict (client_ref) do nothing;
insert into expenses (category, amount, account, client_ref) values ('Fuel', 8000, 'cash', 'eeeeeeee-0000-4000-8000-000000000001') on conflict (client_ref) do nothing;
do $$ begin if (select count(*) from expenses where client_ref='eeeeeeee-0000-4000-8000-000000000001') <> 1 then raise exception 'FAIL: expense duplicated'; end if;
  raise notice 'ok: expense retry recorded once (insert on conflict works under row-level security)'; end $$;

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false) is null;
insert into salary_advances (staff_id, amount, account, client_ref) select id, 1000, 'cash', 'ffffffff-0000-4000-8000-000000000001' from staff where name='Amina' on conflict (client_ref) do nothing;
insert into salary_advances (staff_id, amount, account, client_ref) select id, 1000, 'cash', 'ffffffff-0000-4000-8000-000000000001' from staff where name='Amina' on conflict (client_ref) do nothing;
insert into capital_entries (type, account, amount, client_ref) values ('owner_in','bank',1000,'ffffffff-0000-4000-8000-000000000002') on conflict (client_ref) do nothing;
insert into capital_entries (type, account, amount, client_ref) values ('owner_in','bank',1000,'ffffffff-0000-4000-8000-000000000002') on conflict (client_ref) do nothing;
do $$ begin
  if (select count(*) from salary_advances where client_ref='ffffffff-0000-4000-8000-000000000001') <> 1 then raise exception 'FAIL: advance duplicated'; end if;
  if (select count(*) from capital_entries where client_ref='ffffffff-0000-4000-8000-000000000002') <> 1 then raise exception 'FAIL: capital duplicated'; end if;
  raise notice 'ok: advance and capital retries recorded once'; end $$;
-- Deciding a void twice, and approving a pay run twice, are not errors and change nothing the second time.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false) is null;
select request_void((select id from sales where status='completed' order by receipt_no desc limit 1), 'Retry test');
select request_void((select id from sales where status='void_requested' order by receipt_no desc limit 1), 'Retry test');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false) is null;
select decide_void((select id from sales where void_reason='Retry test'), true);
select decide_void((select id from sales where void_reason='Retry test'), true);
select approve_pay_run((select id from pay_runs limit 1), 'bank');
do $$ begin raise notice 'ok: second void request, second void approval and second pay run approval are accepted quietly'; end $$;
do $$ begin if (financial_position(current_date)->>'difference')::numeric <> 0 then raise exception 'FAIL: balance sheet does not balance after retries'; end if;
  raise notice 'ok: statement of financial position still balances'; end $$;
reset role;
select count(*) as request_log_rows from request_log;
\echo '== app users cannot read the request log =='
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false) is null;
do $$ begin perform count(*) from request_log; raise exception 'FAIL'; exception when insufficient_privilege then raise notice 'ok: request log hidden from app users'; end $$;
reset role;

-- =====================================================================
\echo '== KITCHEN, AVAILABILITY, OFFERS, CREDIT AND DEBTORS =='
-- =====================================================================
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000006','kitchen');
update public.profiles set active = true, role = 'kitchen', full_name = 'Cook Six' where id = '00000000-0000-0000-0000-000000000006';
create function pg_temp.fails(p_sql text, p_label text, p_like text default '%') returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL: % was allowed', p_label;
exception when others then
  if sqlerrm like 'FAIL:%' then raise; end if;
  if sqlerrm not like p_like then raise exception 'FAIL: % refused for the wrong reason: %', p_label, sqlerrm; end if;
  raise notice 'ok: % (%)', p_label, left(sqlerrm, 100);
end $$;
create function pg_temp.ok(p_cond boolean, p_label text, p_detail text default '') returns void language plpgsql as $$
begin
  if p_cond is not true then raise exception 'FAIL: % %', p_label, p_detail; end if;
  raise notice 'ok: % %', p_label, p_detail;
end $$;
create function pg_temp.as_user(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000' || n, false)::void $$;
create function pg_temp.item(p text) returns jsonb language sql as $$
  select jsonb_build_object('menu_item_id', (select id from public.menu_items where name = p), 'quantity', 1) $$;
create function pg_temp.cart(p text, q int) returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object('menu_item_id', (select id from public.menu_items where name = p), 'quantity', q)) $$;
create function pg_temp.rid(p text) returns uuid language sql security definer as $$
  select id from public.recipes where name = p $$;
create function pg_temp.ready(p text) returns numeric language sql security definer as $$
  select ready_qty from public.recipes where name = p $$;
-- Start this section from a clean kitchen
delete from public.prepared_movements;
update public.recipes set ready_qty = 0;
update public.materials set ready_qty = 0;

set role authenticated;
select pg_temp.as_user(3);
select pg_temp.fails('select set_sell_only_prepared(true)', 'cashier cannot switch the kitchen rule');
select pg_temp.as_user(2);
select set_sell_only_prepared(true);
select pg_temp.ok((dashboard('today')->>'sell_only_prepared')::boolean, 'admin switched on: sell only what is prepared');

\echo '-- Store issues to the kitchen; the kitchen confirms or reports a shortfall'
select pg_temp.as_user(4);
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Rice'),'quantity',1000)), 'Lunch rice');
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Sugar'),'quantity',100)), 'Sugar for pastry');
select pg_temp.ok(jsonb_array_length(kitchen_issues()) >= 2, 'storekeeper sees the issues waiting');
select pg_temp.fails($$select confirm_issue((select id from issue_batches where note='Lunch rice'), true)$$, 'storekeeper cannot confirm for the kitchen');
select pg_temp.as_user(6);
select pg_temp.ok((select count(*) from materials) = 0, 'kitchen cannot see raw material prices');
select pg_temp.fails('select menu_costs()', 'kitchen cannot read menu costs');
select pg_temp.fails($$select create_sale(pg_temp.cart('Buns',1),'cash',100)$$, 'kitchen cannot sell');
select confirm_issue((select id from issue_batches where note='Lunch rice'), true);
select confirm_issue((select id from issue_batches where note='Lunch rice'), true);
select pg_temp.fails($$select confirm_issue((select id from issue_batches where note='Sugar for pastry'), false, '')$$, 'a shortfall needs a note');
select confirm_issue((select id from issue_batches where note='Sugar for pastry'), false, 'Only 80 g arrived');
select pg_temp.fails($$select confirm_issue((select id from issue_batches where note='Sugar for pastry'), true)$$, 'cannot flip a reported shortfall');
select pg_temp.ok((select status from issue_batches where note='Lunch rice') = 'confirmed', 'rice issue confirmed by the kitchen');
select pg_temp.as_user(7);
select issue_stock(jsonb_build_array(jsonb_build_object('material_id',(select id from stock_levels where name='Rice'),'quantity',100)), 'Own issue');
select pg_temp.fails($$select confirm_issue((select id from issue_batches where note='Own issue'), true)$$, 'store + data entry cannot confirm an issue they made themselves');

\echo '-- Kitchen records what it prepared'
select pg_temp.as_user(6);
select record_production(pg_temp.rid('Jollof Rice'), 5, 'Lunch', '11111111-0000-4000-8000-000000000001');
select record_production(pg_temp.rid('Jollof Rice'), 5, 'Lunch', '11111111-0000-4000-8000-000000000001');
select record_production(pg_temp.rid('Egusi Soup'), 3);
select record_production(pg_temp.rid('Semo'), 10);
select pg_temp.fails($$select record_production(pg_temp.rid('Semo'), 0)$$, 'zero production refused');
select pg_temp.ok(pg_temp.ready('Jollof Rice') = 5, 'retried production counted once', pg_temp.ready('Jollof Rice')::text);
select pg_temp.ok(jsonb_array_length(prepared_balances()) > 5, 'kitchen balance list', jsonb_array_length(prepared_balances())::text);

\echo '-- Cashier sees what is available, and it counts down'
select pg_temp.as_user(3);
select open_shift(2000, 'Kitchen test') ->> 'opening_float' as float;
select (menu_availability()->'items'->>(select id::text from menu_items where name='Jollof Rice')) as jollof_available,
       (menu_availability()->'items'->>(select id::text from menu_items where name='Semo')) as semo_available,
       (menu_availability()->'items'->>(select id::text from menu_items where name='Bottle Coke')) as coke_available;
select pg_temp.ok((menu_availability()->'items'->>(select id::text from menu_items where name='Semo'))::numeric = 10, 'Semo shows 10 ready');
select pg_temp.ok((menu_availability()->'items'->>(select id::text from menu_items where name='Egusi Soup'))::numeric = 3, 'Egusi Soup shows 3 ready');
select create_sale(pg_temp.cart('Jollof Rice', 2), 'cash', 2400) ->> 'total' as jollof_cash_sale;
select pg_temp.ok((menu_availability()->'items'->>(select id::text from menu_items where name='Jollof Rice'))::int = 3, 'Jollof counted down to 3');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 4), 'cash', 10000)$$, 'cannot sell more Jollof than prepared', 'Not enough Jollof Rice ready: 3 left%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Beef', 1), 'cash', 1000)$$, 'cannot sell beef before it is fried', 'Not enough Fried Beef%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Bottle Coke', 500), 'cash', 1000000)$$, 'cannot sell more Coke than in stock', 'Not enough Bottle Coke ready%');
select pg_temp.fails($$select create_sale(jsonb_build_array(pg_temp.item('Buns'), pg_temp.item('Buns')), 'pos', 0)$$, 'same item twice in a cart refused');
select pg_temp.as_user(6);
select record_production(pg_temp.rid('Fried Beef'), 10);
select record_production(pg_temp.rid('Buns'), 20);

\echo '-- Offer: beef N300 each or 2 for N500, so 3 beef = N800'
select pg_temp.as_user(3);
select create_sale(pg_temp.cart('Beef', 3), 'cash', 1000) as beef_sale \gset
select pg_temp.ok((:'beef_sale'::jsonb->>'total')::numeric = 800, 'three beef cost N800', :'beef_sale'::jsonb->>'total');
select pg_temp.ok((:'beef_sale'::jsonb->'lines'->0->>'discount')::numeric = 100, 'receipt shows N100 saved by the offer');
select pg_temp.ok(pg_temp.ready('Fried Beef') = 7, 'beef counted down to 7');

\echo '-- Debtors: approved list, limit, repayment, days running and days to clear'
select pg_temp.fails($$insert into debtors (name, credit_limit) values ('Cashier friend', 100000)$$, 'cashier cannot add a debtor');
select pg_temp.as_user(5);
insert into debtors (name, phone, credit_limit, client_ref) values ('Mallam Sani', '08030000000', 3000, '22222222-0000-4000-8000-000000000001') on conflict (client_ref) do nothing;
insert into debtors (name, phone, credit_limit, client_ref) values ('Mallam Sani', '08030000000', 3000, '22222222-0000-4000-8000-000000000001') on conflict (client_ref) do nothing;
insert into debtors (name, credit_limit) values ('Office Canteen', 10000);
select pg_temp.ok((select count(*) from debtors) = 2, 'debtor retry saved once');
select pg_temp.as_user(3);
update debtors set credit_limit = 999999;
select pg_temp.ok((select max(credit_limit) from debtors) = 10000, 'cashier cannot raise a limit (no rows changed)');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'credit', 0)$$, 'credit sale needs a debtor', 'Choose an approved debtor%');
select create_sale(pg_temp.cart('Jollof Rice', 2), 'credit', 0, null, (select id from debtors where name='Mallam Sani')) as credit_sale \gset
select pg_temp.ok(:'credit_sale'::jsonb->>'debtor' = 'Mallam Sani' and (:'credit_sale'::jsonb->>'debtor_balance')::numeric = 2400, 'credit receipt shows debtor and balance 2,400');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'credit', 0, null, (select id from debtors where name='Mallam Sani'))$$, 'credit limit enforced', 'Mallam Sani can only take ₦600 more%');
select pg_temp.fails($$select record_repayment((select id from debtors where name='Mallam Sani'), 5000, 'cash')$$, 'cannot pay more than owed', '%more than Mallam Sani owes (₦2,400)%');
select pg_temp.fails($$select record_repayment((select id from debtors where name='Mallam Sani'), 100, 'credit')$$, 'repayment cannot be on credit');
select record_repayment((select id from debtors where name='Mallam Sani'), 1000, 'cash', 'Part payment', '33333333-0000-4000-8000-000000000001') ->> 'balance_after' as after_first;
select record_repayment((select id from debtors where name='Mallam Sani'), 1000, 'cash', 'Part payment', '33333333-0000-4000-8000-000000000001') ->> 'balance_after' as after_retry;
select pg_temp.ok((select count(*) from debt_repayments) = 1, 'repayment retry saved once');
select pg_temp.ok((shift_summary()->>'credit')::numeric = 2400 and (shift_summary()->>'repayments_cash')::numeric = 1000, 'shift shows credit 2,400 and cash repaid 1,000');
-- Expected cash: float 2,000 + Jollof 2,400 + beef 800 + repayment 1,000 = 6,200
select close_shift(6200, 2000, 'Kitchen test close') as closed \gset
select pg_temp.ok((:'closed'::jsonb->>'expected_cash')::numeric = 6200 and (:'closed'::jsonb->>'difference')::numeric = 0, 'close includes cash repaid by debtors', :'closed');
select pg_temp.as_user(2);
select record_repayment((select id from debtors where name='Mallam Sani'), 1400, 'transfer', 'Balance') ->> 'balance_after' as cleared;
select debtor_ledger((select id from debtors where name='Mallam Sani')) as ledger \gset
select pg_temp.ok((:'ledger'::jsonb->'debtor'->>'balance')::numeric = 0 and (:'ledger'::jsonb->'sales'->0->>'days_to_clear')::int = 0
  and (:'ledger'::jsonb->'stats'->>'cleared_count')::int = 1, 'ledger shows the debt cleared, and how long it took', :'ledger'::jsonb->>'stats');
select pg_temp.fails($$select delete_repayment((select id from debt_repayments where method='cash'))$$, 'payment in a closed shift cannot be removed', '%already closed%');
select delete_repayment((select id from debt_repayments where method='transfer'));
select pg_temp.ok((debtor_ledger((select id from debtors where name='Mallam Sani'))->'debtor'->>'balance')::numeric = 1400, 'admin removed a mistaken transfer, balance back to 1,400');
select record_repayment((select id from debtors where name='Mallam Sani'), 1400, 'transfer', 'Balance again') ->> 'balance_after' as cleared_again;

\echo '-- An old debt shows as overdue on the dashboard'
select pg_temp.as_user(3);
select open_shift(2000) ->> 'opening_float';
select create_sale(pg_temp.cart('Buns', 5), 'credit', 0, null, (select id from debtors where name='Office Canteen')) ->> 'total' as canteen_credit;
reset role;
update public.sales set created_at = now() - interval '40 days' where debtor_id = (select id from public.debtors where name = 'Office Canteen');
set role authenticated;
select pg_temp.as_user(2);
select dashboard('today') as dash \gset
select pg_temp.ok(jsonb_array_length(:'dash'::jsonb->'attention'->'overdue_debts') = 1 and (:'dash'::jsonb->'debtors'->>'owed')::numeric = 500, 'dashboard: N500 owed, one debt over 30 days', :'dash'::jsonb->>'debtors');
select pg_temp.ok(jsonb_array_length(:'dash'::jsonb->'attention'->'issues_disputed') = 1, 'dashboard: egusi shortfall listed');
select pg_temp.ok((select (x->>'days_running')::int from jsonb_array_elements(debtors_summary()) x where x->>'name' = 'Office Canteen') = 40, 'canteen debt running 40 days');

\echo '-- Void returns food to the kitchen; write-off, count, old food'
select decide_void((select id from sales where total = 2400 and payment_method = 'cash' order by created_at desc limit 1), true);
select pg_temp.ok(pg_temp.ready('Jollof Rice') = 3, 'voided Jollof back in the kitchen balance', pg_temp.ready('Jollof Rice')::text);
select pg_temp.as_user(6);
select pg_temp.fails($$select write_off_prepared(pg_temp.rid('Egusi Soup'), 1, 'Staff meal')$$, 'a cook cannot write off', 'Only the owner%');
select pg_temp.fails($$select count_prepared(pg_temp.rid('Semo'), 8)$$, 'a cook cannot reset or correct', 'Only the owner%');
select pg_temp.as_user(5);
select pg_temp.fails($$select write_off_prepared(pg_temp.rid('Egusi Soup'), 1, 'Staff meal')$$, 'data entry cannot write off', 'Only the owner%');
select pg_temp.as_user(2);
select pg_temp.fails($$select write_off_prepared(pg_temp.rid('Egusi Soup'), 1, '')$$, 'write-off needs a reason');
select pg_temp.fails($$select write_off_prepared(pg_temp.rid('Egusi Soup'), 9, 'spoiled')$$, 'cannot write off more than ready');
select write_off_prepared(pg_temp.rid('Egusi Soup'), 1, 'Spilled');
select count_prepared(pg_temp.rid('Semo'), 8, 'Evening count');
reset role;
update public.prepared_movements set created_at = now() - interval '6 days'
 where recipe_id = (select id from public.recipes where name = 'Egusi Soup') and type = 'produce';
set role authenticated;
select pg_temp.as_user(6);
select pg_temp.ok((select (x->>'old_qty')::numeric from jsonb_array_elements(prepared_balances()) x where x->>'name' = 'Egusi Soup') = 2, 'egusi cooked 6 days ago (keeps 4) flagged as old');
select pg_temp.fails($$select kitchen_report(current_date - 7, current_date)$$, 'kitchen role cannot open the cost report');

\echo '-- Kitchen and stock report for the owner'
select pg_temp.as_user(5);
select kitchen_report(current_date - 7, current_date) as rep \gset
select jsonb_pretty(:'rep'::jsonb->'totals');
select (x->>'name') as food, x->>'opening' as opening, x->>'produced' as cooked, x->>'sold' as sold, x->>'written_off' as written_off, x->>'count_change' as count_change, x->>'closing' as left_now
  from jsonb_array_elements(:'rep'::jsonb->'food') x;
select (x->>'name') as ingredient, x->>'issued' as issued, x->>'expected' as recipes_needed, x->>'difference' as difference, x->>'difference_cost' as naira
  from jsonb_array_elements(:'rep'::jsonb->'ingredients') x limit 6;
select (x->>'name') as resale, x->>'received' as received, x->>'sold' as sold, x->>'closing' as closing from jsonb_array_elements(:'rep'::jsonb->'resale') x;
select pg_temp.ok((select (x->>'closing')::numeric from jsonb_array_elements(:'rep'::jsonb->'food') x where x->>'name'='Jollof Rice') = pg_temp.ready('Jollof Rice'), 'report closing matches the kitchen balance');
select pg_temp.ok((select (x->>'sold')::numeric from jsonb_array_elements(:'rep'::jsonb->'food') x where x->>'name'='Jollof Rice') = 2, 'report: Jollof sold 2 net of the void (2 cash voided + 2 credit)');

\echo '-- Statements with credit sales and repayments'
select pg_temp.as_user(2);
select financial_position(current_date) as pos \gset
select pg_temp.ok((:'pos'::jsonb->>'difference')::numeric = 0, 'statement of financial position balances with debtors', 'debtors ' || (:'pos'::jsonb->>'debtors'));
select pg_temp.ok((:'pos'::jsonb->>'debtors')::numeric = 500, 'debtors on the statement = N500');
select pg_temp.ok((cash_flow(current_date - 60, current_date)->'lines'->>'debt_repayments')::numeric = 2400, 'cash flow shows N2,400 repaid');
select pg_temp.ok((cash_flow(current_date - 60, current_date)->'lines'->>'sales_credit') is null, 'credit sales are not counted as cash');
reset role;  -- unit cost is hidden from every app login, so compare as the database owner
select pg_temp.ok((select profit from item_performance(current_date - 60, current_date) where name = 'Beef') =
  (select sum(line_total - quantity * unit_cost) from sale_lines where name = 'Beef'), 'profit uses the offer price');
reset role;

\echo '== ONLY WHAT THE KITCHEN HANDED OVER, NEVER BELOW ZERO =='
set role authenticated;
select pg_temp.as_user(2);
select set_sell_only_prepared(false);
select count_prepared(pg_temp.rid('Meat Pie'), 0, 'start');
select pg_temp.as_user(6);
select record_production(pg_temp.rid('Meat Pie'), 2);
select pg_temp.as_user(3);
select open_shift(0) where not exists (select 1 from shifts where closed_at is null and cashier_id = auth.uid());
select pg_temp.fails($$select create_sale(pg_temp.cart('Meat Pie', 3), 'cash', 5000)$$, 'cannot sell 3 when 2 were handed over, even with the old switch off', 'Not enough Meat Pie ready: 2 left%');
select pg_temp.ok((menu_availability()->>'enforced')::boolean, 'till limit is always on');
reset role;
insert into public.menu_items (name, category, price) values ('Test Plate', 'Meals', 500);
set role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok((menu_availability()->'items'->>(select id::text from menu_items where name='Test Plate'))::int = 0
  and menu_availability()->'unlinked' ? (select id::text from menu_items where name='Test Plate'), 'unlinked menu item shows 0 and is flagged');
select pg_temp.fails($$select create_sale(pg_temp.cart('Test Plate', 1), 'cash', 500)$$, 'unlinked menu item cannot be sold', 'Test Plate cannot be sold yet%');
reset role;
delete from public.menu_items where name = 'Test Plate';
set role authenticated;

\echo '-- Drinks: the kitchen hands them to the cashier; the till sells only those'
select pg_temp.as_user(6);
reset role;
select set_config('my.coke', (select id::text from public.materials where name = 'Bottle Coke'), false);
select set_config('my.coke_store', (select stock_qty::text from public.materials where name = 'Bottle Coke'), false);
set role authenticated;
select pg_temp.as_user(6);
select record_production(current_setting('my.coke')::uuid, 12, 'Fridge');
select pg_temp.ok(jsonb_path_exists(prepared_balances(), '$[*] ? (@.name == "Bottle Coke" && @.kind == "resale" && @.ready_qty == 12)'), 'kitchen list shows 12 Coke at the counter');
select pg_temp.as_user(3);
select create_sale(pg_temp.cart('Bottle Coke', 3), 'cash', 1200) ->> 'total' as coke_sale;
reset role;
select pg_temp.ok((select ready_qty from public.materials where name='Bottle Coke') = 9, 'Coke counted down to 9 at the counter');
select pg_temp.ok((select stock_qty::text from public.materials where name='Bottle Coke') = current_setting('my.coke_store'), 'store stock not touched by the sale (it was issued already)');
set role authenticated;
select pg_temp.fails($$select create_sale(pg_temp.cart('Bottle Coke', 10), 'cash', 10000)$$, 'cannot sell 10 Coke when 9 are left', 'Not enough Bottle Coke ready: 9 left%');

\echo '-- Removing a wrong entry, and reset'
select pg_temp.as_user(6);
select record_production(pg_temp.rid('Meat Pie'), 50, 'typed 50 instead of 5');
select pg_temp.fails($$select undo_production((select max(id) from prepared_movements where type='produce'))$$, 'a cook cannot remove an entry', 'Only the owner%');
select pg_temp.as_user(5);
select pg_temp.fails($$select undo_production((select max(id) from prepared_movements where type='produce'))$$, 'data entry cannot remove an entry', 'Only the owner%');
select pg_temp.as_user(2);
select pg_temp.ok(jsonb_array_length(recent_production(pg_temp.rid('Meat Pie'))) >= 2, 'recent entries listed for checking');
select undo_production((select (x->>'id')::bigint from jsonb_array_elements(recent_production(pg_temp.rid('Meat Pie'))) x where x->>'note' = 'typed 50 instead of 5'));
select pg_temp.ok(pg_temp.ready('Meat Pie') = 2, 'wrong entry removed, back to 2');
reset role;
select pg_temp.ok(exists (select 1 from public.audit_log where entity = 'prepared_movements' and action = 'delete'), 'removal recorded in the activity log');
set role authenticated;
select pg_temp.as_user(3);
select create_sale(pg_temp.cart('Meat Pie', 1), 'cash', 1000) ->> 'total';
select pg_temp.as_user(2);
select pg_temp.fails($$select undo_production((select (x->>'id')::bigint from jsonb_array_elements(recent_production(pg_temp.rid('Meat Pie'))) x order by x->>'at' desc limit 1))$$,
  'cannot remove an entry once some was sold', '%already been sold%');
select pg_temp.as_user(2);
select count_prepared(pg_temp.rid('Meat Pie'), 0, 'Reset to zero by admin');
select pg_temp.ok(pg_temp.ready('Meat Pie') = 0, 'admin reset Meat Pie to zero');
select pg_temp.fails($$select count_prepared(pg_temp.rid('Meat Pie'), -1)$$, 'negative count refused');
select pg_temp.fails($$select write_off_prepared(pg_temp.rid('Meat Pie'), 1, 'spoiled')$$, 'cannot write off below zero', 'Not enough Meat Pie ready: 0 left%');
reset role;
select pg_temp.fails($$update public.recipes set ready_qty = -1 where name = 'Meat Pie'$$, 'the database itself refuses a negative balance', '%ready_qty_check%');

\echo '== PAYROLL: DEDUCTIONS FOR INFRACTIONS, DAMAGES AND ADVANCES =='
set role authenticated;
select pg_temp.as_user(5);
reset role;
create function pg_temp.sid(p text) returns uuid language sql security definer as $$ select id from public.staff where name = p $$;
set role authenticated;
select pg_temp.as_user(5);
select pg_temp.fails($$insert into staff_deductions (staff_id, kind, reason, amount) values (pg_temp.sid('Amina'), 'damage', 'Broke plates', 5000)$$, 'data entry cannot add a deduction', '%row-level security%');
select pg_temp.as_user(2);
insert into salary_advances (staff_id, amount, account) select id, 10000, 'cash' from staff where name='Amina';
insert into staff_deductions (staff_id, kind, reason, amount, client_ref) select id, 'infraction', 'Late three times', 2000, 'dddddddd-0000-4000-8000-000000000001' from staff where name='Amina' on conflict (client_ref) do nothing;
insert into staff_deductions (staff_id, kind, reason, amount, client_ref) select id, 'infraction', 'Late three times', 2000, 'dddddddd-0000-4000-8000-000000000001' from staff where name='Amina' on conflict (client_ref) do nothing;
insert into staff_deductions (staff_id, kind, reason, amount) select id, 'damage', 'Broke a plate set', 5000 from staff where name='Amina';
select pg_temp.fails($$insert into staff_deductions (staff_id, kind, reason, amount) select id, 'damage', '', 500 from staff where name='Amina'$$, 'a deduction needs a reason');
select create_pay_run((current_date + interval '1 month')::date) as run2 \gset
select pay_run_detail(:'run2') as det \gset
select pg_temp.ok((select (x->>'advances')::numeric = 11000 and (x->>'deductions')::numeric = 7000 and (x->>'net')::numeric = 22000
  and jsonb_array_length(x->'items') = 4 and (x->>'carried')::numeric = 0
  from jsonb_array_elements(:'det'::jsonb) x where x->>'staff_name' = 'Amina'),
  'Amina: 40,000 pay - 11,000 advances - 2,000 lateness - 5,000 damage = 22,000 to pay (retry saved once)');
insert into staff_deductions (staff_id, kind, reason, amount) select id, 'damage', 'Dropped the blender', 30000 from staff where name='Amina';
select pay_run_detail(:'run2') as det \gset
select pg_temp.ok((select (x->>'net')::numeric = 22000 and (x->>'carried')::numeric = 30000
  from jsonb_array_elements(:'det'::jsonb) x where x->>'staff_name' = 'Amina'),
  'a deduction bigger than what is left of the pay waits for next month; pay never goes below zero');
update pay_run_lines set bonus = 10000 where run_id = :'run2' and staff_name = 'Amina';
select pay_run_detail(:'run2') as det \gset
select pg_temp.ok((select (x->>'net')::numeric = 2000 and (x->>'carried')::numeric = 0
  from jsonb_array_elements(:'det'::jsonb) x where x->>'staff_name' = 'Amina'),
  'with a 10,000 bonus the blender now fits: 50,000 - 48,000 = 2,000 to pay');
update pay_run_lines set bonus = 0 where run_id = :'run2' and staff_name = 'Amina';
select pg_temp.fails($$update pay_run_lines set deductions = 0 where staff_name = 'Amina'$$, 'deductions cannot be typed over', '%permission%');
select approve_pay_run(:'run2', 'cash');
select pg_temp.ok((select count(*) from staff_deductions where recovered_run = :'run2') = 2
  and (select recovered_run is null from staff_deductions where reason = 'Dropped the blender'), 'approved: lateness and plates taken, blender still owed for next month');
select pg_temp.ok((select net from pay_run_lines where run_id = :'run2' and staff_name = 'Amina') = 22000, 'approved balance paid to Amina: 22,000');
delete from staff_deductions where reason = 'Late three times';
select pg_temp.ok((select count(*) from staff_deductions where reason = 'Late three times') = 1, 'a deduction already taken cannot be deleted');
select pg_temp.ok((financial_position(current_date + 40)->>'difference')::numeric = 0, 'statements still balance after deductions');
reset role;

\echo '== DELETING MENU ITEMS, RECIPES AND RAW MATERIALS =='
set role authenticated;
select pg_temp.as_user(3);
select pg_temp.fails($$select delete_item('menu', (select id from menu_items where name='Buns'))$$, 'cashier cannot delete');
select pg_temp.as_user(6);
select pg_temp.fails($$select delete_item('menu', (select id from menu_items where name='Buns'))$$, 'kitchen cannot delete');
select pg_temp.as_user(5);
select pg_temp.ok(delete_item('menu', (select id from menu_items where name='Jollof Rice'))->>'result' = 'hidden', 'sold menu item is hidden, not deleted');
select pg_temp.ok((select not active from menu_items where name='Jollof Rice'), 'Jollof now off the menu, sales kept');
update menu_items set active = true where name = 'Jollof Rice';
select pg_temp.ok(delete_item('menu', (select id from menu_items where name='Moi Moi'))->>'result' = 'deleted', 'never-sold menu item deleted');
select pg_temp.ok(not exists (select 1 from menu_items where name='Moi Moi'), 'Moi Moi gone');
select pg_temp.fails($$select delete_item('recipe', pg_temp.rid('Egusi Soup'))$$, 'recipe used by menu items refused', '%used by the menu item(s): Egusi Soup%');
select pg_temp.fails($$select delete_item('recipe', pg_temp.rid('Meat Stock'))$$, 'sub-recipe in use refused', '%used inside the recipe(s)%');
select pg_temp.ok(delete_item('recipe', pg_temp.rid('Moi Moi'))->>'result' = 'deleted', 'recipe no longer on the menu and never cooked: deleted');
select pg_temp.fails($$select delete_item('material', (select id from materials where name='Rice'))$$, 'material in recipes refused', '%used in the recipe(s)%');
insert into materials (name, base_unit, purchase_unit, units_per_purchase, purchase_price, kind) values ('Test Spice', 'g', 'Pack', 100, 500, 'ingredient');
select pg_temp.ok(delete_item('material', (select id from materials where name='Test Spice'))->>'result' = 'deleted', 'unused material deleted');
select delete_item('menu', (select id from menu_items where name='Bottle Coke')) ->> 'message' as coke;
update menu_items set active = true where name = 'Bottle Coke';
reset role;
delete from public.menu_item_components where material_id = (select id from public.materials where name = 'Bottle Coke');
update public.materials set stock_qty = 0, ready_qty = 0 where name = 'Bottle Coke';
set role authenticated;
select pg_temp.as_user(5);
select pg_temp.ok(delete_item('material', (select id from materials where name='Bottle Coke'))->>'result' = 'hidden', 'material with stock history hidden');
select pg_temp.ok(delete_item('material', (select id from materials where name='Bottle Coke'))->>'result' = 'hidden', 'repeat delete is harmless');
reset role;

\echo '== ALL SPENDING: FOOD STUFF, RESALE, PRODUCTION AND RUNNING COSTS =='
reset role;
select set_config('my.rice_before', (select stock_qty::text from public.materials where name = 'Rice'), false);
create function pg_temp.mid(p text) returns uuid language sql security definer as $$ select id from public.materials where name = p $$;
set role authenticated;
select pg_temp.as_user(3);
select pg_temp.fails($$select record_purchase(jsonb_build_array(jsonb_build_object('material_id', pg_temp.mid('Rice'), 'purchase_units', 1, 'amount', 38000)), 'cash')$$, 'cashier cannot record purchases');
select pg_temp.as_user(5);
select record_purchase(jsonb_build_array(
  jsonb_build_object('material_id', pg_temp.mid('Rice'), 'purchase_units', 2, 'amount', 76000),
  jsonb_build_object('material_id', pg_temp.mid('Bottle Coke'), 'purchase_units', 1, 'amount', 5500)),
  'cash', 'Kasuwa market', current_date, '9a1d0000-0000-4000-8000-0000000000a1');
select record_purchase(jsonb_build_array(
  jsonb_build_object('material_id', pg_temp.mid('Rice'), 'purchase_units', 2, 'amount', 76000),
  jsonb_build_object('material_id', pg_temp.mid('Bottle Coke'), 'purchase_units', 1, 'amount', 5500)),
  'cash', 'Kasuwa market', current_date, '9a1d0000-0000-4000-8000-0000000000a1');
select pg_temp.fails($$select record_purchase(jsonb_build_array(jsonb_build_object('material_id', pg_temp.mid('Rice'), 'purchase_units', 1, 'amount', 38000)), 'cash', '', current_date + 1)$$, 'purchase cannot be dated in the future');
select pg_temp.fails($$select record_purchase(jsonb_build_array(jsonb_build_object('material_id', pg_temp.mid('Rice'), 'purchase_units', 1, 'amount', 0)), 'cash')$$, 'purchase needs an amount');
select record_purchase(jsonb_build_array(jsonb_build_object('material_id', pg_temp.mid('Sugar'), 'purchase_units', 1, 'amount', 1500)), 'bank', 'Shoprite', current_date - 3);
reset role;
select pg_temp.ok((select stock_qty from public.materials where name = 'Rice') - current_setting('my.rice_before')::numeric
  = 2 * (select units_per_purchase from public.materials where name = 'Rice'), 'rice bought on the Expenses screen goes into stock (retry counted once)');
select pg_temp.ok((select private.local_date(max(created_at)) from public.stock_movements where supplier = 'Shoprite') = current_date - 3, 'an earlier purchase keeps its date');
set role authenticated;
select pg_temp.as_user(5);
insert into expenses (category, amount, account, cost_type) values ('Firewood and charcoal', 4000, 'cash', 'production');
insert into expenses (category, amount, account, cost_type) values ('Gas refill', 18000, 'cash', 'production');
insert into expenses (category, amount, account) values ('Generator repair', 7000, 'cash');
select pg_temp.fails($$insert into expenses (category, amount, account, cost_type) values ('X', 100, 'cash', 'other')$$, 'only production or running cost');
select spending_report(current_date - 3, current_date) as sp \gset
select pg_temp.ok((select count(*) from jsonb_array_elements(:'sp'::jsonb->'groups') g where g->>'group' in ('ingredients','resale','production','running')) = 4,
  'spending report groups: ingredients, resale, production, running', :'sp'::jsonb->>'groups');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(:'sp'::jsonb->'groups') g where g->>'group' = 'salaries'), 'data entry does not see salaries in spending');
select pg_temp.ok((select (g->>'amount')::numeric from jsonb_array_elements(:'sp'::jsonb->'groups') g where g->>'group' = 'production') >= 22000, 'production costs total includes gas and firewood');
select pg_temp.as_user(2);
select pg_temp.ok(exists (select 1 from jsonb_array_elements(spending_report(current_date - 60, current_date + 40)->'groups') g where g->>'group' = 'salaries'), 'owner sees salaries in spending');
select income_statement(current_date, current_date) as inc \gset
select pg_temp.ok((:'inc'::jsonb->>'production_total')::numeric >= 22000
  and (:'inc'::jsonb->>'cost_of_sales')::numeric = (:'inc'::jsonb->>'ingredients_used')::numeric + (:'inc'::jsonb->>'production_total')::numeric
  and not jsonb_path_exists(:'inc'::jsonb, '$.expenses[*] ? (@.category == "Gas refill")')
  and jsonb_path_exists(:'inc'::jsonb, '$.expenses[*] ? (@.category == "Generator repair")'),
  'income statement: gas and firewood in cost of sales, generator repair in running costs');
select pg_temp.ok((cash_flow(current_date, current_date)->'lines'->>'production_costs')::numeric <= -22000, 'cash flow shows production costs on their own line');
select pg_temp.ok((financial_position(current_date + 40)->>'difference')::numeric = 0, 'statements still balance');
reset role;

\echo '== ACTIVITY LOG: EVERY STAFF ACTION, OWNER AND SUPER ADMIN ONLY =='
set role authenticated;
select pg_temp.as_user(3);
select log_event('sign_in');
select pg_temp.fails($$select log_event('anything')$$, 'only known events can be logged');
select pg_temp.ok((select count(*) from audit_log) = 0, 'cashier cannot read the activity log');
select pg_temp.fails($$select audit_summary(current_date, current_date)$$, 'cashier cannot see the summary');
select pg_temp.as_user(5);
select pg_temp.ok((select count(*) from audit_log) = 0, 'data entry cannot read the activity log');
select pg_temp.fails($$select audit_summary(current_date, current_date)$$, 'data entry cannot see the summary');
select pg_temp.fails($$delete from audit_log$$, 'nobody can delete log entries', '%permission%');
select pg_temp.as_user(6);
select record_production(pg_temp.rid('Buns'), 12, 'Morning tray');
select log_event('sign_out');
select pg_temp.as_user(2);
select pg_temp.ok(exists (select 1 from audit_log where entity = 'prepared_movements' and action = 'insert' and actor_role = 'kitchen'
  and (details->>'quantity')::numeric = 12), 'kitchen posting 12 buns is logged with the role Kitchen');
select pg_temp.ok(exists (select 1 from audit_log where action = 'sign_in' and actor_role = 'cashier'), 'cashier sign-in logged');
select pg_temp.ok(exists (select 1 from audit_log where action = 'sign_out' and actor_role = 'kitchen'), 'kitchen sign-out logged');
select pg_temp.ok(exists (select 1 from audit_log where entity = 'sales' and actor_role = 'cashier'), 'sales logged against the cashier');
select pg_temp.ok((select count(*) from jsonb_array_elements(audit_summary(current_date, current_date)) x where x->>'role' in ('cashier','kitchen')) = 2,
  'owner sees a summary per person for today');
select pg_temp.as_user(1);
select pg_temp.ok((select count(*) from audit_log) > 0, 'super admin reads the log');
reset role;

\echo '== SOUP AND SWALLOW, HALF PLATES, DISCOUNTS, COMPANION PRICE, QUICK ADD =='
reset role;
update public.recipes set ready_qty = 10 where name in ('Semo','Egusi Soup','Ogbono Soup','Vegetable Soup','Jollof Rice');
update public.menu_items set half_price = 600, staff_price = 800 where name = 'Jollof Rice';
update public.menu_items set price = 800, staff_price = 500 where name = 'Ogbono Soup';
update public.settings set cashier_discount_max = 500;
create function pg_temp.line(p text, q int, half boolean default false, soups text[] default '{}') returns jsonb language sql as $$
  select jsonb_build_object('menu_item_id', (select id from public.menu_items where name = p), 'quantity', q, 'half', half,
    'soups', (select coalesce(jsonb_agg((select id from public.menu_items where name = x)), '[]') from unnest(soups) x)) $$;
set role authenticated;
select pg_temp.as_user(3);
select coalesce((select 1 from shifts where cashier_id = auth.uid() and closed_at is null), (open_shift(0)->>'opening_float')::numeric::int) as shift_open;

select create_sale(jsonb_build_array(pg_temp.line('Semo', 1, false, array['Egusi Soup','Ogbono Soup'])), 'cash', 1000) as mix \gset
select pg_temp.ok((:'mix'::jsonb->>'total')::numeric = 1000, 'swallow with two soups costs the swallow price only');
select pg_temp.ok(jsonb_array_length(:'mix'::jsonb->'lines') = 3 and :'mix'::jsonb->'lines'->1->>'name' = '  with Egusi Soup (half)', 'receipt lists each soup, half each', :'mix'::jsonb->'lines'->1->>'name');
select pg_temp.ok(pg_temp.ready('Semo') = 9 and pg_temp.ready('Egusi Soup') = 9.5 and pg_temp.ready('Ogbono Soup') = 9.5, 'half of each soup taken from the kitchen');
reset role;
select pg_temp.ok((select unit_cost from public.sale_lines l where l.sale_id = (:'mix'::jsonb->>'id')::uuid and l.portion = 1)
  = round(private.menu_item_cost((select id from public.menu_items where name = 'Semo'))
     + 0.5 * private.menu_item_cost((select id from public.menu_items where name = 'Egusi Soup'))
     + 0.5 * private.menu_item_cost((select id from public.menu_items where name = 'Ogbono Soup')), 2), 'the soup cost is counted in the swallow');
select pg_temp.ok((select sum(unit_cost) from public.sale_lines l where l.sale_id = (:'mix'::jsonb->>'id')::uuid and l.portion < 1) = 0, 'soup lines carry no price and no cost');
set role authenticated;
select pg_temp.as_user(3);
select create_sale(jsonb_build_array(pg_temp.line('Semo', 2, false, array['Vegetable Soup'])), 'cash', 2000) ->> 'total' as one_soup;
select pg_temp.ok(pg_temp.ready('Vegetable Soup') = 8, 'two plates with one soup take two portions');
select create_sale(jsonb_build_array(pg_temp.line('Semo', 3, false, array['Egusi Soup','Ogbono Soup','Vegetable Soup'])), 'cash', 3000) as three \gset
select pg_temp.ok((:'three'::jsonb->>'total')::numeric = 3000 and :'three'::jsonb->'lines'->1->>'name' = '  with Egusi Soup (1/3)', 'three soups: a third of each', :'three'::jsonb->'lines'->1->>'name');
select pg_temp.ok(pg_temp.ready('Egusi Soup') = 8.5 and pg_temp.ready('Ogbono Soup') = 8.5 and pg_temp.ready('Vegetable Soup') = 7 and pg_temp.ready('Semo') = 4,
  '3 plates with three soups take one portion of each soup');
select pg_temp.fails($$select create_sale(jsonb_build_array(pg_temp.line('Semo', 1, false, array['Egusi Soup','Ogbono Soup','Vegetable Soup','Egusi Soup'])), 'cash', 1000)$$, 'a soup listed twice refused', 'Choose each soup only once%');
select pg_temp.fails($$select create_sale(jsonb_build_array(pg_temp.line('Semo', 1, false, array['Egusi Soup','Egusi Soup'])), 'cash', 1000)$$, 'same soup twice refused', 'Choose each soup only once%');
select pg_temp.fails($$select create_sale(jsonb_build_array(pg_temp.line('Semo', 1, true)), 'cash', 1000)$$, 'no half plate without a half price', '%not sold as a half plate%');
select pg_temp.fails($$select create_sale(jsonb_build_array(pg_temp.line('Jollof Rice', 1, false, array['Egusi Soup'])), 'cash', 2000)$$, 'soup only with a swallow', '%not served with soup%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Egusi Soup', 1), 'cash', 1000)$$, 'a soup with no price of its own is refused alone', '%no price on its own%');
select pg_temp.ok((create_sale(pg_temp.cart('Ogbono Soup', 1), 'cash', 800)->>'total')::numeric = 800, 'soup alone at its own price');

\echo '-- Half plates'
select pg_temp.ok((create_sale(jsonb_build_array(pg_temp.line('Jollof Rice', 2, true)), 'cash', 1200)->>'total')::numeric = 1200, 'two half plates at N600');
select pg_temp.ok(pg_temp.ready('Jollof Rice') = 9, 'two halves take one plate');
reset role;
update public.recipes set ready_qty = 0.5 where name = 'Jollof Rice';
set role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok((menu_availability()->'items'->>(select id::text from menu_items where name='Jollof Rice'))::numeric = 0.5, 'half a plate left shows as 0.5');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 1200)$$, 'a full plate refused when only half is left', 'Not enough Jollof Rice%');
select create_sale(jsonb_build_array(pg_temp.line('Jollof Rice', 1, true)), 'cash', 600) ->> 'total' as last_half;
select pg_temp.ok(pg_temp.ready('Jollof Rice') = 0, 'last half sold');
reset role;
update public.recipes set ready_qty = 10 where name = 'Jollof Rice';
set role authenticated;
select pg_temp.as_user(3);

\echo '-- Staff prices and discounts'
select pg_temp.ok(jsonb_array_length(to_jsonb(array(select name from staff_for_till()))) >= 1, 'cashier sees staff names for a staff sale');
select create_sale(pg_temp.cart('Ogbono Soup', 2), 'cash', 1000, null, null, 0, '', (select id from staff_for_till() limit 1)) as staff_sale \gset
select pg_temp.ok((:'staff_sale'::jsonb->>'total')::numeric = 1000, 'staff pay the staff price for soup (2 x N500)');
select pg_temp.ok((select staff_id is not null and discount_reason like 'Staff: %' from sales where id = (:'staff_sale'::jsonb->>'id')::uuid), 'sale marked as a staff sale');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 1200, null, null, 0, '', gen_random_uuid())$$, 'unknown staff refused', 'Choose a member of staff%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 1200, null, null, 300, '')$$, 'discount needs a reason', 'Give a reason%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 1200, null, null, 600, 'Regular customer')$$, 'cashier capped at N500', 'A cashier can take off up to%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 1200, null, null, 1300, 'Too much')$$, 'discount above the sale refused', 'The discount is more than the sale%');
select create_sale(jsonb_build_array(pg_temp.item('Jollof Rice'), pg_temp.item('Ogbono Soup')), 'cash', 1500, null, null, 500, 'Regular customer') as disc \gset
select pg_temp.ok((:'disc'::jsonb->>'total')::numeric = 1500 and (:'disc'::jsonb->>'discount')::numeric = 500, 'N500 off N2,000');
select pg_temp.ok((select sum(line_total) from sale_lines where sale_id = (:'disc'::jsonb->>'id')::uuid) = 1500
  and (select line_total from sale_lines where sale_id = (:'disc'::jsonb->>'id')::uuid and name = 'Jollof Rice') = 900, 'discount spread over the lines (Jollof 900, soup 600)');
select pg_temp.fails($$select set_cashier_discount_max(100000)$$, 'cashier cannot raise the limit', 'Only the owner%');

\echo '-- Quick add, posting by Data Entry, companion price (Egg with Noodles)'
select pg_temp.fails($$select create_sale_item('Sprite', 'Drinks', 400, 'resale')$$, 'cashier cannot add items', 'Not allowed');
select pg_temp.as_user(5);
select create_sale_item('Sprite', 'Drinks', 400, 'resale', '', 'Crate of 12', 4800, 12, null, '44444444-1200-4000-8000-000000000001') as sprite \gset
select pg_temp.ok(create_sale_item('Sprite', 'Drinks', 400, 'resale', '', 'Crate of 12', 4800, 12, null, '44444444-1200-4000-8000-000000000001') = :'sprite'::uuid, 'quick add retry made it once');
select pg_temp.fails($$select create_sale_item('sprite', 'Drinks', 400, 'resale')$$, 'same name refused', '%already on the menu%');
select create_sale_item('Plain Noodles', 'Meals', 1000, 'cooked', 'Plate') as noodles \gset
select create_sale_item('Fried Egg', 'Proteins', 350, 'cooked', 'Piece') as egg \gset
select pg_temp.ok((select count(*) from menu_item_components where menu_item_id in (:'sprite', :'noodles', :'egg')) = 3, 'each quick-add item is linked for the till');
update menu_items set companion_id = :'noodles', companion_price = 300, companion_max = 2 where id = :'egg';
select record_production((select id from materials where name = 'Sprite'), 6, 'From store');
select record_production(pg_temp.rid('Plain Noodles'), 5);
select record_production(pg_temp.rid('Fried Egg'), 10);
select pg_temp.ok((select ready_qty from materials where name = 'Sprite') = 6, 'data entry posted Sprite to the till');
select pg_temp.as_user(3);
select pg_temp.ok((create_sale(pg_temp.cart('Sprite', 2), 'cash', 800)->>'total')::numeric = 800, 'Sprite sells at N400');
select pg_temp.ok((create_sale(jsonb_build_array(pg_temp.line('Plain Noodles', 1), pg_temp.line('Fried Egg', 2)), 'cash', 1600)->>'total')::numeric = 1600, 'noodles + 2 eggs = 1,000 + 2 x 300');
select pg_temp.ok((create_sale(jsonb_build_array(pg_temp.line('Plain Noodles', 1), pg_temp.line('Fried Egg', 3)), 'cash', 2000)->>'total')::numeric = 1950, 'third egg at the full N350');
select pg_temp.ok((create_sale(pg_temp.cart('Fried Egg', 1), 'cash', 350)->>'total')::numeric = 350, 'egg alone N350');

\echo '-- Voiding a swallow returns its soup'
select request_void((:'mix'::jsonb->>'id')::uuid, 'Customer changed mind');
select pg_temp.as_user(2);
select decide_void((:'mix'::jsonb->>'id')::uuid, true);
select pg_temp.ok(pg_temp.ready('Egusi Soup') = 9 and pg_temp.ready('Semo') = 5, 'voided sale puts the swallow and soup back', pg_temp.ready('Egusi Soup')::text);
reset role;

\echo '== PAYROLL: ATTENDANCE, TRANSPORT, STAFF MEALS, STATUTORY, PAYMENTS AND CHEQUES =='
reset role;
update public.staff set transport_daily = 500 where name = 'Amina';
update public.staff set transport_daily = 300 where name = 'Musa';
update public.recipes set ready_qty = 10 where name = 'Jollof Rice';
update public.materials set ready_qty = 20 where name = 'Bottle Coke';
set role authenticated;
select pg_temp.as_user(3);
select coalesce((select 1 from shifts where cashier_id = auth.uid() and closed_at is null), (open_shift(0)->>'opening_float')::numeric::int) as shift_open2;
select pg_temp.ok(jsonb_array_length(attendance_today()->'staff') >= 2 and not (select bool_or((x->>'marked')::boolean) from jsonb_array_elements(attendance_today()->'staff') x), 'the till lists the staff, none marked yet today');
select record_attendance(jsonb_build_array(jsonb_build_object('staff_id', pg_temp.sid('Amina'), 'present', true),
                                           jsonb_build_object('staff_id', pg_temp.sid('Musa'), 'present', false)), '55555555-1500-4000-8000-000000000001') as att \gset
select pg_temp.ok((:'att'::jsonb->>'marked')::int = 2 and (:'att'::jsonb->>'transport_paid')::numeric = 500, 'Amina present (N500 transport from the till), Musa absent (nothing)');
select pg_temp.ok(record_attendance(jsonb_build_array(jsonb_build_object('staff_id', pg_temp.sid('Amina'), 'present', true)), '55555555-1500-4000-8000-000000000001') = :'att'::jsonb, 'the same tap sent twice pays once');
select pg_temp.ok((record_attendance(jsonb_build_array(jsonb_build_object('staff_id', pg_temp.sid('Musa'), 'present', true)))->>'already_marked')::int = 1, 'a day already marked cannot be changed at the till');
select pg_temp.ok((shift_summary()->>'transport_paid')::numeric = 500 and (shift_summary()->>'attendance_done')::boolean, 'the shift shows the transport paid out');
select pg_temp.fails($$select correct_attendance(pg_temp.sid('Musa'), current_date, true, true)$$, 'cashier cannot correct attendance', 'Only the owner%');

\echo '-- free staff meals, up to N1,300 a day at menu prices'
select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 0, null, null, 0, '', pg_temp.sid('Amina'), true) as meal \gset
select pg_temp.ok((:'meal'::jsonb->>'total')::numeric = 0 and (:'meal'::jsonb->>'discount')::numeric = 1200 and (:'meal'::jsonb->>'staff_meal')::boolean, 'staff meal: N0 to pay, N1,200 of meal recorded');
select pg_temp.ok(pg_temp.ready('Jollof Rice') = 9, 'the meal comes off the kitchen count');
select pg_temp.fails($$select create_sale(pg_temp.cart('Bottle Coke', 1), 'cash', 0, null, null, 0, '', pg_temp.sid('Amina'), true)$$, 'meal over the daily limit refused', 'Amina has ₦100 of free meal left today%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 0, null, null, 200, 'x', pg_temp.sid('Musa'), true)$$, 'no money off on a free meal', 'A staff meal is already free%');
select pg_temp.fails($$select create_sale(pg_temp.cart('Jollof Rice', 1), 'cash', 0, null, null, 0, '', null, true)$$, 'a staff meal needs the person', 'Choose who the staff meal is for');

\echo '-- the owner corrects attendance and sees the month'
select pg_temp.as_user(2);
select correct_attendance(pg_temp.sid('Musa'), current_date, true, true, 'Came late, forgot to mark');
select attendance_month(current_date) as am \gset
select pg_temp.ok((select (x->>'present')::int = 1 and (x->>'transport')::numeric = 500 and (x->>'meals')::numeric = 1200 from jsonb_array_elements(:'am'::jsonb->'staff') x where x->>'name' = 'Amina')
              and (select (x->>'present')::int = 1 and (x->>'transport')::numeric = 300 from jsonb_array_elements(:'am'::jsonb->'staff') x where x->>'name' = 'Musa'), 'month view: days present, transport and meals per person');
select pg_temp.ok(((income_statement(current_date, current_date)->>'staff_transport')::numeric) = 800, 'transport counts as a staff cost (N800 today)');

\echo '-- statutory deductions take effect only once entered'
select create_pay_run((current_date + interval '2 months')::date) as run3 \gset
select pg_temp.ok((select statutory from pay_run_lines where run_id = :'run3' and staff_name = 'Amina') = 0, 'nothing statutory is taken while none is set');
insert into staff_statutory (staff_id, kind, amount) values (pg_temp.sid('Amina'), 'paye', 2000);
insert into staff_statutory (staff_id, kind, percent) values (pg_temp.sid('Amina'), 'pension', 8);
select pg_temp.ok((select (x->>'statutory')::numeric = 5200 and jsonb_array_length(x->'statutory_detail') = 2
                     and (x->>'net')::numeric = (x->>'gross')::numeric + (x->>'bonus')::numeric - (x->>'advances')::numeric - (x->>'deductions')::numeric - 5200
                   from jsonb_array_elements(pay_run_detail(:'run3')) x where x->>'staff_name' = 'Amina'), 'PAYE N2,000 + pension 8% of N40,000 = N5,200 off Amina''s pay');
select pg_temp.fails($$select record_salary_payment((select id from pay_runs where period_month = date_trunc('month', current_date + interval '2 months')::date), pg_temp.sid('Amina'), 'cash', 100)$$, 'no payment on a draft run', 'Approve the pay run before paying salaries');
insert into staff_deductions (staff_id, kind, reason, amount) values (pg_temp.sid('Musa'), 'lateness', 'Late four days', 400);
select pg_temp.ok(exists (select 1 from staff_deductions where kind = 'lateness'), 'late coming is a deduction kind');

\echo '-- paying salaries: transfer, cheque (post-dated, bounced), then everyone else in cash'
select id as run1 from pay_runs where period_month = date_trunc('month', current_date)::date \gset
select record_salary_payment(:'run1', pg_temp.sid('Musa'), 'transfer', 10000, null, 'TRF-778') is not null as paid_transfer;
select pg_temp.fails($$select record_salary_payment((select id from pay_runs where period_month = date_trunc('month', current_date)::date), pg_temp.sid('Musa'), 'cash', 99999999)$$, 'cannot pay more than is owed', 'Musa is owed only%');
select record_salary_payment(:'run1', pg_temp.sid('Amina'), 'cheque', 20000, null, '', 'CHQ-001', 'GTBank', current_date + 10) as chq \gset
select pg_temp.ok((select (x->>'post_dated')::boolean and x->>'status' = 'issued' from jsonb_array_elements(salary_cheques()) x where x->>'cheque_no' = 'CHQ-001'), 'post-dated cheque listed as issued');
select pg_temp.fails($$select set_cheque_status((select id from salary_payments where cheque_no = 'CHQ-001'), 'cleared')$$, 'a post-dated cheque cannot clear early', '%cannot clear before that date%');
select financial_position(current_date) as fp \gset
select pg_temp.ok((:'fp'::jsonb->>'cheques_not_cleared')::numeric = 20000 and (:'fp'::jsonb->>'difference')::numeric = 0, 'cheque not yet cleared shown as owed by the bank, statements balance');
select set_cheque_status(:'chq', 'bounced');
select pg_temp.ok((select (x->>'paid')::numeric = 0 from jsonb_array_elements(pay_run_detail(:'run1')) x where x->>'staff_name' = 'Amina'), 'a bounced cheque is owed again');
select pay_all_salaries(:'run1', 'cash') as n_paid \gset
select pg_temp.ok(:n_paid = 2 and (select bool_and((x->>'owed')::numeric = 0) from jsonb_array_elements(pay_run_detail(:'run1')) x), 'pay everyone the rest in cash');
select pg_temp.ok((financial_position(current_date)->>'difference')::numeric = 0 and (financial_position(current_date)->>'cheques_not_cleared')::numeric = 0, 'statements balance after paying');
select record_remittance('paye', 1000, null, 'bank', 'FIRS-123') is not null as remitted;
select pg_temp.ok((select (x->>'remitted')::numeric = 1000 from jsonb_array_elements(statutory_owed()) x where x->>'kind' = 'paye'), 'PAYE paid to the government recorded');
select pg_temp.ok((financial_position(current_date)->>'difference')::numeric = 0, 'statements balance after a remittance');
select pg_temp.as_user(5);
select pg_temp.fails($$select record_salary_payment((select id from pay_runs where period_month = date_trunc('month', current_date)::date), pg_temp.sid('Musa'), 'cash', 1)$$, 'data entry cannot pay salaries', 'Not allowed');
select pg_temp.fails($$insert into staff_statutory (staff_id, kind, amount) values (pg_temp.sid('Musa'), 'paye', 100)$$, 'data entry cannot set statutory deductions', '%row-level security%');
reset role;

\echo '== DELETE TEST DATA =='
set role authenticated;
select pg_temp.as_user(1);
select pg_temp.fails($$select private.delete_test_data('DELETE ALL TEST DATA')$$, 'not reachable from the app', '%permission denied%');
reset role;
select pg_temp.fails($$select private.delete_test_data('TYPE THE WORDS HERE')$$, 'placeholder words delete nothing', 'Nothing deleted%');
select private.delete_test_data('DELETE ALL TEST DATA');
select pg_temp.ok((select count(*) from sales) + (select count(*) from shifts) + (select count(*) from stock_movements) + (select count(*) from prepared_movements)
  + (select count(*) from debtors) + (select count(*) from expenses) + (select count(*) from pay_runs) + (select count(*) from capital_entries)
  + (select count(*) from audit_log) + (select count(*) from issue_batches) = 0, 'activity cleared');
select pg_temp.ok((select count(*) from menu_items) = 24 and (select count(*) from recipes) = 22 and (select count(*) from materials) = 54
  and (select count(*) from staff) = 2 and (select count(*) from profiles) = 7, 'setup kept: menu, recipes, materials, staff, logins');
select pg_temp.ok((select sum(stock_qty) + sum(ready_qty) from materials) = 0 and (select sum(ready_qty) from recipes) = 0, 'stock and kitchen balances back to zero');
select pg_temp.ok((select price from menu_items where name = 'Jollof Rice') = 1200, 'prices kept');
set role authenticated;
select pg_temp.as_user(3);
select open_shift(0) ->> 'opening_float';
reset role;
update public.materials set ready_qty = 1 where name = 'Sachet Water';
set role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok((create_sale(pg_temp.cart('Sachet Water', 1), 'cash', 50)->>'receipt_no')::int = 1, 'receipts start again at MW-000001');
reset role;
select 'ALL KITCHEN AND CREDIT CHECKS PASSED' as result;
