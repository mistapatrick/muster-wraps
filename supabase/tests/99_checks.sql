\set ON_ERROR_STOP on
\pset pager off
insert into auth.users (id, email) values
 ('00000000-0000-0000-0000-000000000001','dev'),('00000000-0000-0000-0000-000000000002','admin'),
 ('00000000-0000-0000-0000-000000000003','cashier'),('00000000-0000-0000-0000-000000000004','store'),
 ('00000000-0000-0000-0000-000000000005','entry');
update public.profiles set active = true, role = case right(id::text,1)
  when '1' then 'super_admin' when '2' then 'admin' when '3' then 'cashier' when '4' then 'storekeeper' else 'data_entry' end::app_role,
  full_name = 'User ' || right(id::text,1);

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

\echo '== DATA ENTRY (also store) =='
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false);
update menu_items set price = 1200 where name = 'Jollof Rice';
update materials set purchase_price = 70000 where name = 'Flour';
insert into expenses (category, description, amount, account) values ('Fuel','Generator',5000,'cash');
insert into expenses (expense_date, category, amount, account, covers_from, covers_to)
  values (current_date, 'Rent', 1500000, 'bank', current_date, current_date + 364);
select receive_stock((select id from stock_levels where name='Flour'), 1, 70000, 'cash', 'Market');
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
insert into r select 'close1', close_shift(5600, 5000, '', 'cccccccc-0000-4000-8000-000000000001')::text;
insert into r select 'close2', close_shift(5600, 5000, '', 'cccccccc-0000-4000-8000-000000000001')::text;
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
