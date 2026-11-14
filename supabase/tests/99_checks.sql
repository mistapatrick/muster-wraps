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
select close_shift(4900);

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
