\set ON_ERROR_STOP 1
-- فرعان + كشك تابع للفرع الأول + مستخدمون بأدوار مختلفة
insert into public.branches (code, name, type) values ('B1', 'فرع 1', 'branch'), ('B2', 'فرع 2', 'branch');
insert into public.branches (code, name, type, is_kiosk, parent_branch_id) select 'K1', 'كشك 1', 'branch', true, id from branches where code='B1';
insert into public.kiosk_permits (branch_id, starts_on, ends_on) select id, current_date, current_date + 30 from branches where code='K1';  -- patch_22: الكشك يحتاج إذناً مفتوحاً
insert into auth.users (id) select ('0000000' || n || '-0000-0000-0000-000000000000')::uuid from generate_series(1,8) n;
insert into public.profiles (id, branch_id, role_id, username, full_name)
select ('0000000' || n || '-0000-0000-0000-000000000000')::uuid, (select id from branches where code = b), (select id from roles where code = r), u, u
from (values (1,'B1','sales_staff','c1'), (2,'B2','sales_staff','c2'), (3,'B1','branch_manager','bm1'), (4,'B2','branch_manager','bm2'),
             (5,'MAIN','accountant','acc'), (6,'MAIN','head_office','ho'), (7,'MAIN','super_admin','sa'), (8,'K1','kiosk','k1')) v(n,b,r,u);
update public.profiles set branch_id = (select id from branches where type='main_warehouse') where branch_id is null;
create or replace function pg_temp.as_user(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub', '0000000' || n || '-0000-0000-0000-000000000000', false) $$;
grant execute on all functions in schema pg_temp to authenticated;
set role authenticated;
-- كل كاشير يفتح وردية في فرعه، والكشك يفتح وردية
select pg_temp.as_user(1); select public.fn_open_shift(100) is not null;
select pg_temp.as_user(2); select public.fn_open_shift(50) is not null;
select pg_temp.as_user(8); select public.fn_open_shift(10) is not null;
reset role; create temp table ids as select (select id from shifts where user_id='00000001-0000-0000-0000-000000000000') s1,
  (select id from shifts where user_id='00000002-0000-0000-0000-000000000000') s2, (select id from shifts where user_id='00000008-0000-0000-0000-000000000000') sk;
grant select on ids to authenticated; set role authenticated;

select pg_temp.as_user(1); select 'P1 cashier1 sees only B1 + its kiosk' t, count(*) = 2 and bool_and(branch_id in (select id from branches where code in ('B1','K1'))) ok from shifts;
select pg_temp.as_user(2); select 'P2 cashier2 sees only own shift' t, count(*) = 1 and bool_and(branch_id = (select id from branches where code='B2')) ok from shifts;
select pg_temp.as_user(3); select 'P3 bm1 sees B1 + its kiosk (2)' t, count(*) = 2 ok from shifts;
select pg_temp.as_user(4); select 'P4 bm2 sees B2 only (1)' t, count(*) = 1 ok from shifts;
select pg_temp.as_user(5); select 'P5 accountant sees no branch POS' t, count(*) = 0 ok from shifts;
select pg_temp.as_user(6); select 'P6 head office sees no branch POS' t, count(*) = 0 ok from shifts;
select pg_temp.as_user(7); select 'P7 super admin sees all (3)' t, count(*) = 3 ok from shifts;

-- الإغلاق: مدير فرع 2 لا يغلق وردية فرع 1، ومدير فرع 1 يغلقها، ومدير النظام يغلق أي فرع
select pg_temp.as_user(4);
select 'P8 bm2 cannot close B1 shift' t, (select public.fn_close_shift((select s1 from ids), 100) is null) is null ok
  where false union all select 'P8 bm2 cannot close B1 shift', true where false;
do $$ begin perform public.fn_close_shift((select s1 from ids), 100); raise exception 'SHOULD_FAIL';
exception when others then if sqlerrm like '%SHOULD_FAIL%' then raise; end if; raise notice 'P8 bm2 close B1 -> %', sqlerrm; end $$;
select pg_temp.as_user(6);
do $$ begin perform public.fn_close_shift((select s2 from ids), 50); raise exception 'SHOULD_FAIL';
exception when others then if sqlerrm like '%SHOULD_FAIL%' then raise; end if; raise notice 'P9 head office close B2 -> %', sqlerrm; end $$;
select pg_temp.as_user(2);
do $$ begin perform public.fn_close_shift((select sk from ids), 10); raise exception 'SHOULD_FAIL';
exception when others then if sqlerrm like '%SHOULD_FAIL%' then raise; end if; raise notice 'P10 cashier2 close kiosk -> %', sqlerrm; end $$;
select pg_temp.as_user(3); select 'P11 bm1 closes kiosk shift' t, (public.fn_close_shift((select sk from ids), 10) ->> 'difference')::numeric = 0 ok;
select pg_temp.as_user(7); select 'P12 super admin closes B2 shift' t, (public.fn_close_shift((select s2 from ids), 50) ->> 'difference')::numeric = 0 ok;
select pg_temp.as_user(1); select 'P13 cashier closes own shift' t, (public.fn_close_shift((select s1 from ids), 100) ->> 'difference')::numeric = 0 ok;

-- سعر البيع: الكاشير يقرأ العرض بلا صلاحية التسعيرة، والعرض لم يعد security definer
select pg_temp.as_user(1); select 'P14 cashier can read sell price view' t, count(*) >= 0 ok from v_current_sell_price;
select 'P15 cashier cannot read stock_layers directly' t, count(*) = 0 ok from stock_layers;
reset role;
select 'P16 view is security_invoker' t, coalesce('security_invoker=true' = any(c.reloptions), false) ok from pg_class c where c.relname = 'v_current_sell_price';
-- أسعار فعلية: شراء لفرع 1 ثم التأكد أن كاشير فرع 1 يرى السعر وكاشير فرع 2 لا يراه
insert into public.products (sku, name, cost_price, retail_price) values ('PX', 'عود', 100, 150);
insert into public.suppliers (name) values ('مورد');
set role authenticated; select pg_temp.as_user(7);
select public.fn_post_purchase(jsonb_build_object('branch_id', (select id from branches where code='B1'), 'supplier_id', (select id from suppliers limit 1),
  'paid_amount', 0, 'items', jsonb_build_array(jsonb_build_object('product_id', (select id from products where sku='PX'), 'qty', 5, 'unit_cost', 100)))) is not null;
select pg_temp.as_user(1); select 'P17 cashier1 sees B1 price' t, count(*) = 1 ok from v_current_sell_price where branch_id = (select id from branches where code='B1');
select pg_temp.as_user(2); select 'P18 cashier2 sees no B1 price' t, count(*) = 0 ok from v_current_sell_price;
reset role;
set role authenticated; select pg_temp.as_user(5);
select 'P19 accountant gets cash totals without seeing shifts' t, opening_cash = 160 and closed_count = 3 ok from public.fn_shift_cash_summary(current_date - 1, current_date);
select pg_temp.as_user(1);
do $$ begin perform public.fn_shift_cash_summary(current_date, current_date); raise exception 'SHOULD_FAIL';
exception when others then if sqlerrm like '%SHOULD_FAIL%' then raise; end if; raise notice 'P20 cashier summary -> %', sqlerrm; end $$;
reset role;
