-- اختبار فصل المهام (يُشغَّل بعد roles_lifecycle.sql على نفس القاعدة)
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.as_(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub', '0000000'||n||'-0000-0000-0000-000000000000', false) $$;
create or replace function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v,'(null)'); exception when others then return 'ERR '||sqlerrm; end $$;
create or replace function pg_temp.br(c text) returns text language sql as $$ select id::text from public.branches where code = c $$;
create or replace function pg_temp.pr(c text) returns text language sql as $$ select id::text from public.products where sku = c $$;
create or replace function pg_temp.last_appr() returns text language sql as $$ select id::text from public.approval_requests order by created_at desc, request_no desc limit 1 $$;
begin;
update public.sod_policies set enabled = true;
set role authenticated;

-- 1) المصروف
select pg_temp.as_(5);
select '1a bm expense 100 → ' || pg_temp.try(format($q$select fn_sod_insert('{"kind":"expense","row":{"branch_id":"%s","category_id":"%s","amount":100,"description":"صيانة"}}')->>'request_no'$q$, pg_temp.br('B1'), (select id from expense_categories limit 1 offset 1)));
select '1b bm expense 10 → ' || pg_temp.try(format($q$select (fn_sod_insert('{"kind":"expense","row":{"branch_id":"%s","category_id":"%s","amount":10}}') ? 'id')::text$q$, pg_temp.br('B1'), (select id from expense_categories limit 1 offset 1)));
select '1c bm direct insert 100 → ' || pg_temp.try(format($q$with x as (insert into expenses (branch_id, category_id, amount) values ('%s','%s',100) returning 1) select count(*)::text from x$q$, pg_temp.br('B1'), (select id from expense_categories limit 1 offset 1)));
select '1d bm approves own → ' || pg_temp.try('select fn_approval_decide('''||pg_temp.last_appr()||''', true)::text');
select pg_temp.as_(2);
select '1e ho approves → ' || pg_temp.try('select (fn_approval_decide((select id from approval_requests where module=''expense'' and status=''pending'' limit 1), true))->>''status''');
reset role;
select '1f expense 100 created_by bm? ' || (select (created_by = '00000005-0000-0000-0000-000000000000')::text from expenses where amount = 100 order by created_at desc limit 1);
set role authenticated;

-- 2) تستر ومسروق في الكشك
select pg_temp.as_(7);
select '2a ki tester → ' || pg_temp.try(format($q$select coalesce(fn_sod_insert('{"kind":"loss","row":{"branch_id":"%s","product_id":"%s","qty":1,"loss_type":"tester"}}')->>'request_no','direct')$q$, pg_temp.br('K1'), pg_temp.pr('P1')));
select '2b ki stolen → ' || pg_temp.try(format($q$select coalesce(fn_sod_insert('{"kind":"loss","row":{"branch_id":"%s","product_id":"%s","qty":1,"loss_type":"stolen","reason":"فقد"}}')->>'request_no','direct')$q$, pg_temp.br('K1'), pg_temp.pr('P1')));
select '2c ki sees own requests: ' || pg_temp.try('select count(*)::text from approval_requests');
select pg_temp.as_(8);
select '2d bm2 (other branch) sees: ' || pg_temp.try('select count(*)::text from approval_requests where module like ''loss%''');
select '2e bm2 approve → ' || pg_temp.try('select fn_approval_decide((select id from approval_requests where module=''loss_damage'' and status=''pending'' limit 1), true)::text');
select pg_temp.as_(5);
reset role; select '   stock K1 P1 before: ' || (select qty_on_hand from stock_balances where branch_id = pg_temp.br('K1')::uuid and product_id = pg_temp.pr('P1')::uuid); set role authenticated;
select '2f bm approves tester → ' || pg_temp.try('select (fn_approval_decide((select id from approval_requests where module=''loss_damage'' and status=''pending'' limit 1), true))->>''status''');
select '2g bm rejects stolen → ' || pg_temp.try('select (fn_approval_decide((select id from approval_requests where module=''loss_theft'' and status=''pending'' limit 1), false, ''غير مثبت''))->>''status''');
reset role;
select '   stock K1 P1 after: ' || (select qty_on_hand from stock_balances where branch_id = pg_temp.br('K1')::uuid and product_id = pg_temp.pr('P1')::uuid);
select '2h damaged rows by ki: ' || (select string_agg(loss_type || ' by ' || substr(reported_by::text,1,8) || ' cost ' || unit_cost, ', ') from damaged_items where branch_id = pg_temp.br('K1')::uuid);
select '2i ki notified: ' || (select string_agg(title, ' | ') from notifications where user_id = '00000007-0000-0000-0000-000000000000');
set role authenticated;

-- 3) فاتورة الشراء الكبيرة + التحقق التجريبي
select pg_temp.as_(4);
select '3a wm big purchase → ' || pg_temp.try(format($q$select fn_post_purchase('{"supplier_id":"%s","branch_id":"%s","items":[{"product_id":"%s","qty":50,"unit_cost":100}]}')->>'request_no'$q$, (select id from suppliers limit 1), pg_temp.br('MAIN'), pg_temp.pr('P1')));
select '3b wm big invalid purchase → ' || pg_temp.try(format($q$select fn_post_purchase('{"supplier_id":"%s","branch_id":"%s","items":[{"product_id":"%s","qty":-5,"unit_cost":1000}]}')::text$q$, (select id from suppliers limit 1), pg_temp.br('MAIN'), pg_temp.pr('P1')));
select '3c wm small purchase → ' || pg_temp.try(format($q$select fn_post_purchase('{"supplier_id":"%s","branch_id":"%s","items":[{"product_id":"%s","qty":2,"unit_cost":100}]}') ? 'invoice_no'$q$, (select id from suppliers limit 1), pg_temp.br('MAIN'), pg_temp.pr('P1')));
select pg_temp.as_(2);
select '3d ho approves purchase → ' || pg_temp.try('select (fn_approval_decide((select id from approval_requests where module=''purchase'' and status=''pending'' limit 1), true))->''result''->>''total''');
reset role;
select '3e approved purchase: ' || (select string_agg(invoice_no || ' by ' || substr(created_by::text,1,8) || ' total ' || total, ', ' order by invoice_no) from purchase_invoices where total in (5000, 200));
set role authenticated;

-- 4) من يستلم لا يدفع
select pg_temp.as_(3);
select '4a acc purchase small → ' || pg_temp.try(format($q$select fn_post_purchase('{"supplier_id":"%s","branch_id":"%s","items":[{"product_id":"%s","qty":1,"unit_cost":50}]}')->>'invoice_no'$q$, (select id from suppliers limit 1), pg_temp.br('MAIN'), pg_temp.pr('P2')));
select '4b acc pays own invoice → ' || pg_temp.try(format($q$select fn_create_voucher('{"voucher_type":"payment","party_type":"supplier","supplier_id":"%s","purchase_invoice_id":"%s","branch_id":"%s","payment_method_id":"%s","amount":50}')::text$q$,
  (select id from suppliers limit 1), (select id from purchase_invoices where created_by='00000003-0000-0000-0000-000000000000' order by invoice_no desc limit 1), pg_temp.br('MAIN'), (select id from payment_methods where name='نقدي')));
select pg_temp.as_(2);
select '4c ho pays it → ' || pg_temp.try(format($q$select fn_create_voucher('{"voucher_type":"payment","party_type":"supplier","supplier_id":"%s","purchase_invoice_id":"%s","branch_id":"%s","payment_method_id":"%s","amount":50}') ? 'id'$q$,
  (select id from suppliers limit 1), (select id from purchase_invoices where created_by='00000003-0000-0000-0000-000000000000' order by invoice_no desc limit 1), pg_temp.br('MAIN'), (select id from payment_methods where name='نقدي')));

-- 5) حد الخصم
select pg_temp.as_(6);
select '   ss open shift: ' || pg_temp.try('select (fn_open_shift(0) is not null)::text');
select '5a ss 20%% discount → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_phone":"95550000","customer_name":"زبون","branch_id":"%s","items":[{"product_id":"%s","qty":1,"unit_price":150}],"discount":30,"payments":[{"payment_method_id":"%s","amount":120}]}')::text$q$, pg_temp.br('B1'), pg_temp.pr('P1'), (select id from payment_methods where name='نقدي')));
select '5b ss 5%% discount → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_phone":"95550000","customer_name":"زبون","branch_id":"%s","items":[{"product_id":"%s","qty":1,"unit_price":150}],"discount":7,"payments":[{"payment_method_id":"%s","amount":143}]}') ? 'invoice_no'$q$, pg_temp.br('B1'), pg_temp.pr('P1'), (select id from payment_methods where name='نقدي')));

-- 6) لا يعتمد ما طلبه + إعفاء المدير العام مع التسجيل
select pg_temp.as_(2);
select '6a ho request → ' || pg_temp.try(format($q$select fn_create_stock_request('{"branch_id":"%s","items":[{"product_id":"%s","qty":1}]}')::text$q$, pg_temp.br('B2'), pg_temp.pr('P2')));
select '6b ho approves own request → ' || pg_temp.try('select fn_approve_request((select id from stock_requests where created_by=''00000002-0000-0000-0000-000000000000'' order by created_at desc limit 1))');
select pg_temp.as_(1);
select '6c sa request+approve → ' || pg_temp.try(format($q$select fn_approve_request((fn_create_stock_request('{"branch_id":"%s","items":[{"product_id":"%s","qty":1}]}')->>'id')::uuid)$q$, pg_temp.br('B2'), pg_temp.pr('P2')));
select '6d exceptions logged: ' || pg_temp.try('select string_agg(rule, '','') from sod_exceptions');

-- 7) سحب الطلب + تقرير التعارض + تعديل السياسة
select pg_temp.as_(5);
select '7a bm expense 80 → ' || pg_temp.try(format($q$select fn_sod_insert('{"kind":"expense","row":{"branch_id":"%s","category_id":"%s","amount":80}}')->>'request_no'$q$, pg_temp.br('B1'), (select id from expense_categories limit 1 offset 1)));
select '7b bm withdraws → ' || pg_temp.try('select fn_approval_withdraw((select id from approval_requests where requested_by=''00000005-0000-0000-0000-000000000000'' and status=''pending'' limit 1))::text');
select '7c bm sets policy → ' || pg_temp.try('select fn_set_sod_policy(''expense'', true, 500)::text');
select pg_temp.as_(2);
select '7d ho sets policy (admin only) → ' || pg_temp.try('select fn_set_sod_policy(''expense'', true, 500)::text');
select '7e conflicts: ' || pg_temp.try('select string_agg(full_name||'': ''||conflict, '' | '') from fn_sod_conflicts()');
select pg_temp.as_(6);
select '7f ss conflicts → ' || pg_temp.try('select count(*)::text from fn_sod_conflicts()');
rollback;
