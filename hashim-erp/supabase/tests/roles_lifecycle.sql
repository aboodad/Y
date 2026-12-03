-- =====================================================================
--  دورة حياة كاملة: كل عملية ينفذها الدور المسؤول عنها فعلياً (لا مدير النظام)
--  الناتج: سطر لكل عملية OK أو نص الخطأ، ثم تحقق محاسبي ومخزني شامل
-- =====================================================================
\set QUIET 1
insert into public.branches (code, name, type) values ('B1','فرع 1','branch'), ('B2','فرع 2','branch');
insert into public.branches (code, name, type, is_kiosk, parent_branch_id) select 'K1','كشك 1','branch', true, id from branches where code='B1';
-- إذن تشغيل للكشك (patch_22: الكشك يعمل فقط خلال إذن مفتوح)
-- فصل المهام له اختبار مستقل (sod_test.sql)؛ هنا نختبر المسارات الأساسية بدونه
update public.sod_policies set enabled = false;
insert into public.kiosk_permits (branch_id, starts_on, ends_on) select id, current_date, current_date + 30 from branches where code='K1';
insert into public.products (sku, name, cost_price, retail_price, barcode) values ('P1','عود',100,150,'111'), ('P2','مسك',50,80,'222');
insert into public.customers (name) values ('عميل نقدي مسجل');

-- مستخدمون بأدوار النظام + موظف مرتبط بكل مستخدم (للرواتب)
create temp table u(n int, code text, role text, br text);
insert into u values (1,'sa','super_admin','MAIN'),(2,'ho','head_office','MAIN'),(3,'acc','accountant','MAIN'),(4,'wm','warehouse_manager','MAIN'),
  (5,'bm','branch_manager','B1'),(6,'ss','sales_staff','B1'),(7,'ki','kiosk','K1'),(8,'bm2','branch_manager','B2');
insert into auth.users (id) select ('0000000'||n||'-0000-0000-0000-000000000000')::uuid from u;
insert into public.employees (full_name, branch_id, base_salary, commission_rate)
  select code, (select id from branches where (u.br='MAIN' and type='main_warehouse') or code=u.br limit 1), 1000, 2 from u;
insert into public.profiles (id, branch_id, role_id, username, full_name, employee_id)
  select ('0000000'||n||'-0000-0000-0000-000000000000')::uuid, e.branch_id, (select id from roles where code=u.role), u.code, u.code, e.id
  from u join employees e on e.full_name = u.code;
grant select on u to authenticated;

create table if not exists public._res(seq serial, who text, op text, result text);
grant all on public._res to authenticated; grant usage on sequence public._res_seq_seq to authenticated;
create or replace function pg_temp.as_(c text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', (select ('0000000'||n||'-0000-0000-0000-000000000000') from u where code=c), false) $$;
-- تنفيذ عملية وتسجيل النتيجة دون إيقاف السكربت
create or replace function pg_temp.t(who text, op text, q text) returns void language plpgsql as $$
begin
  perform pg_temp.as_(who);
  begin execute q; insert into public._res(who,op,result) values (who, op, 'OK');
  exception when others then insert into public._res(who,op,result) values (who, op, 'ERR: '||sqlerrm); end;
end $$;
-- عملية يجب أن تُرفض
create or replace function pg_temp.f(who text, op text, q text) returns void language plpgsql as $$
begin
  perform pg_temp.as_(who);
  begin execute q; insert into public._res(who,op,result) values (who, op, 'SHOULD HAVE FAILED');
  exception when others then insert into public._res(who,op,result) values (who, op, 'refused OK ('||left(sqlerrm,40)||')'); end;
end $$;
grant execute on all functions in schema pg_temp to authenticated;
create temp table k as select (select id from branches where type='main_warehouse') main, (select id from branches where code='B1') b1,
  (select id from branches where code='B2') b2, (select id from branches where code='K1') k1,
  (select id from products where sku='P1') p1, (select id from products where sku='P2') p2,
  (select id from payment_methods where type='cash') cash, (select id from payment_methods where type='bank') bank;
grant select on k to authenticated;
set role authenticated;

-- ───── مدير المخزن: موردون ومشتريات وتسعير ─────
select pg_temp.t('wm','إضافة مورد', $q$insert into suppliers(name) values ('مورد العطور')$q$);
select pg_temp.t('wm','فاتورة شراء آجلة جزئياً P1', $q$select fn_post_purchase(jsonb_build_object('branch_id',(select main from k),'supplier_id',(select id from suppliers limit 1),
  'paid_amount',1000,'payment_method_id',(select cash from k),'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',50,'unit_cost',100))))$q$);
select pg_temp.t('wm','فاتورة شراء P2', $q$select fn_post_purchase(jsonb_build_object('branch_id',(select main from k),'supplier_id',(select id from suppliers limit 1),
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p2 from k),'qty',20,'unit_cost',50))))$q$);
select pg_temp.t('wm','تسعير دفعات P1', $q$select fn_set_product_lots_price((select main from k),(select p1 from k),150,130)$q$);
select pg_temp.t('wm','مرتجع مشتريات', $q$select fn_post_purchase_return(jsonb_build_object('invoice_id',(select id from purchase_invoices order by created_at limit 1),'reason','تالف',
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',2))))$q$);
select pg_temp.t('wm','تسوية مخزون زيادة', $q$select fn_post_stock_adjustment(jsonb_build_object('branch_id',(select main from k),'kind','increase','reason','فرق عد',
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p2 from k),'qty',1,'unit_cost',50))))$q$);

-- ───── طلب بضاعة ← اعتماد ← تحويل ← صرف ← استلام ─────
select pg_temp.t('bm','طلب بضاعة للفرع', $q$select fn_create_stock_request(jsonb_build_object('branch_id',(select b1 from k),
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',15),jsonb_build_object('product_id',(select p2 from k),'qty',8))))$q$);
select pg_temp.t('wm','اعتماد الطلب', $q$select fn_approve_request((select id from stock_requests limit 1),
  (select jsonb_agg(jsonb_build_object('item_id',id,'qty_approved',qty_requested)) from stock_request_items))$q$);
select pg_temp.t('wm','تحويل من الطلب', $q$select fn_create_transfer(jsonb_build_object('from_branch_id',(select main from k),'to_branch_id',(select b1 from k),
  'request_id',(select id from stock_requests limit 1),'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',15),jsonb_build_object('product_id',(select p2 from k),'qty',8))))$q$);
select pg_temp.t('wm','صرف التحويل', $q$select fn_issue_transfer((select id from stock_transfers order by created_at limit 1))$q$);
select pg_temp.t('bm','استلام التحويل', $q$select fn_receive_transfer((select id from stock_transfers order by created_at limit 1),
  (select jsonb_agg(jsonb_build_object('item_id',id,'qty_received',qty_sent)) from stock_transfer_items where transfer_id=(select id from stock_transfers order by created_at limit 1)))$q$);
select pg_temp.t('ki','طلب بضاعة للكشك', $q$select fn_create_stock_request(jsonb_build_object('branch_id',(select k1 from k),
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',4))))$q$);
select pg_temp.t('wm','تحويل للكشك', $q$select fn_create_transfer(jsonb_build_object('from_branch_id',(select main from k),'to_branch_id',(select k1 from k),
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',4))))$q$);
select pg_temp.t('wm','صرف تحويل الكشك', $q$select fn_issue_transfer((select id from stock_transfers where to_branch_id=(select k1 from k)))$q$);
select pg_temp.t('bm','استلام تحويل الكشك (مدير الفرع الأم)', $q$select fn_receive_transfer((select id from stock_transfers where to_branch_id=(select k1 from k)),
  (select jsonb_agg(jsonb_build_object('item_id',i.id,'qty_received',i.qty_sent)) from stock_transfer_items i join stock_transfers t on t.id=i.transfer_id where t.to_branch_id=(select k1 from k)))$q$);

-- ───── موظف المبيعات: وردية وبيع ومرتجع ─────
select pg_temp.t('ss','فتح وردية', $q$select fn_open_shift(100)$q$);
select pg_temp.t('ss','إضافة عميل', $q$insert into customers(name, phone) values ('عميل آجل','0500')$q$);
select pg_temp.t('ss','قراءة سعر البيع', $q$do $d$ begin if (select count(*) from v_current_sell_price where branch_id=(select b1 from k)) < 2 then raise exception 'NO_PRICES'; end if; end $d$$q$);
select pg_temp.t('ss','بيع نقدي', $q$select fn_create_sale(jsonb_build_object('customer_name','زبون جديد','customer_phone','9123 4567','items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',3,'unit_price',150)),
  'payments',jsonb_build_array(jsonb_build_object('payment_method_id',(select cash from k),'amount',450))))$q$);
select pg_temp.t('ss','بيع آجل جزئياً', $q$select fn_create_sale(jsonb_build_object('customer_id',(select id from customers where name='عميل آجل'),
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p2 from k),'qty',2,'unit_price',80)),
  'payments',jsonb_build_array(jsonb_build_object('payment_method_id',(select cash from k),'amount',60))))$q$);
select pg_temp.t('ss','مرتجع مبيعات', $q$select fn_post_sales_return(jsonb_build_object('invoice_id',(select id from sales_invoices order by created_at limit 1),
  'refund_method_id',(select cash from k),'reason','عيب','items',jsonb_build_array(jsonb_build_object('invoice_item_id',
  (select id from sales_invoice_items where invoice_id=(select id from sales_invoices order by created_at limit 1)),'qty',1,'condition','resalable'))))$q$);
select pg_temp.t('ss','تحصيل من عميل', $q$insert into customer_payments(customer_id, invoice_id, branch_id, shift_id, amount, payment_method_id)
  select c.id, (select id from sales_invoices where customer_id=c.id), (select b1 from k), (select id from shifts where status='open' and branch_id=(select b1 from k)), 40, (select cash from k)
  from customers c where c.name='عميل آجل'$q$);

-- ───── الكشك ─────
select pg_temp.t('ki','فتح وردية الكشك', $q$select fn_open_shift(20)$q$);
select pg_temp.t('ki','بيع في الكشك', $q$select fn_create_sale(jsonb_build_object('customer_phone','91234567','items',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',1,'unit_price',150)),
  'payments',jsonb_build_array(jsonb_build_object('payment_method_id',(select cash from k),'amount',150))))$q$);
select pg_temp.t('ki','استبدال في الكشك', $q$select fn_post_exchange(jsonb_build_object('invoice_id',(select id from sales_invoices where branch_id=(select k1 from k)),
  'settlement_method_id',(select cash from k),'returned',jsonb_build_array(jsonb_build_object('invoice_item_id',
   (select i.id from sales_invoice_items i join sales_invoices s on s.id=i.invoice_id where s.branch_id=(select k1 from k)),'qty',1,'condition','resalable')),
  'given',jsonb_build_array(jsonb_build_object('product_id',(select p1 from k),'qty',1,'unit_price',150))))$q$);

-- ───── مدير الفرع ─────
select pg_temp.t('bm','مصروف للفرع', $q$insert into expenses(branch_id, category_id, amount, payment_method_id, description)
  values ((select b1 from k),(select id from expense_categories limit 1),70,(select cash from k),'كهرباء')$q$);
select pg_temp.t('bm','إيراد آخر للفرع', $q$insert into other_incomes(income_type_id, branch_id, amount, payment_method_id) values ((select id from income_types limit 1),(select b1 from k),25,(select cash from k))$q$);
select pg_temp.t('bm','سند صرف لفرعه', $q$select fn_create_voucher(jsonb_build_object('voucher_type','payment','branch_id',(select b1 from k),'payment_method_id',(select cash from k),
  'amount',15,'party_type','account','counter_account_id',(select id from accounts where code='6299')))$q$);
select pg_temp.t('bm','جرد الفرع: بدء', $q$select fn_start_stock_count((select b1 from k),'جرد شهري')$q$);
select pg_temp.t('bm','جرد الفرع: إدخال الفعلي', $q$update stock_count_items set actual_qty = system_qty - case when product_id=(select p2 from k) then 1 else 0 end
  where count_id=(select id from stock_counts limit 1)$q$);
select pg_temp.t('bm','جرد الفرع: اعتماد', $q$select fn_approve_stock_count((select id from stock_counts limit 1))$q$);
select pg_temp.t('bm','تسجيل تالف', $q$insert into damaged_items(branch_id, product_id, qty, reason, source_type) values ((select b1 from k),(select p1 from k),1,'كسر','manual')$q$);
select pg_temp.t('bm','إغلاق وردية الكاشير', $q$select fn_close_shift((select id from shifts where user_id='00000006-0000-0000-0000-000000000000'), 400)$q$);
select pg_temp.t('bm','توريد نقد للإدارة (تسوية فرع)', $q$insert into branch_settlements(branch_id, amount, settlement_date, payment_method_id, status)
  values ((select b1 from k), 300, current_date, (select cash from k), 'pending')$q$);

-- ───── عزل الفروع ─────
select pg_temp.f('bm2','مدير فرع 2 يغلق وردية الكشك', $q$select fn_close_shift((select id from shifts where branch_id=(select k1 from k) and status='open'), 0)$q$);
select pg_temp.f('bm2','مدير فرع 2 يصرف سنداً لفرع 1', $q$select fn_create_voucher(jsonb_build_object('voucher_type','payment','branch_id',(select b1 from k),
  'payment_method_id',(select cash from k),'amount',1,'party_type','account','counter_account_id',(select id from accounts where code='6299')))$q$);
select pg_temp.f('ss','الكاشير ينشئ قيد يومية', $q$select fn_post_manual_journal(jsonb_build_object('lines',jsonb_build_array(
  jsonb_build_object('account_id',(select id from accounts where code='6299'),'debit',1),jsonb_build_object('account_id',(select id from accounts where code='1101'),'credit',1))))$q$);
select pg_temp.f('wm','مدير المخزن يصرف سنداً', $q$select fn_create_voucher(jsonb_build_object('voucher_type','payment','branch_id',(select main from k),
  'payment_method_id',(select cash from k),'amount',1,'party_type','account','counter_account_id',(select id from accounts where code='6299')))$q$);
select pg_temp.f('acc','المحاسب ينشئ تسوية مخزون', $q$select fn_post_stock_adjustment(jsonb_build_object('branch_id',(select main from k),'kind','increase','reason','x',
  'items',jsonb_build_array(jsonb_build_object('product_id',(select p2 from k),'qty',1,'unit_cost',50))))$q$);

-- ───── المحاسب ─────
select pg_temp.t('acc','اعتماد تسوية الفرع', $q$update branch_settlements set status='approved' where status='pending'$q$);
select pg_temp.t('acc','مركز تكلفة', $q$insert into cost_centers(code,name) values ('C1','الإدارة')$q$);
select pg_temp.t('acc','قيد يومية يدوي', $q$select fn_post_manual_journal(jsonb_build_object('description','إيجار','lines',jsonb_build_array(
  jsonb_build_object('account_id',(select id from accounts where code='6201'),'debit',200,'cost_center_id',(select id from cost_centers limit 1)),
  jsonb_build_object('account_id',(select id from accounts where code='1101'),'credit',200))))$q$);
select pg_temp.t('acc','عكس قيد', $q$select fn_reverse_journal_entry((select id from journal_entries where source_type is null and reversal_of is null order by created_at limit 1),'خطأ')$q$);
select pg_temp.t('acc','سند قبض من عميل على فاتورة', $q$select fn_create_voucher(jsonb_build_object('voucher_type','receipt','branch_id',(select b1 from k),'payment_method_id',(select cash from k),
  'amount',20,'party_type','customer','customer_id',(select id from customers where name='عميل آجل'),'sales_invoice_id',(select id from sales_invoices where customer_id is not null limit 1)))$q$);
select pg_temp.t('acc','سند صرف لمورد', $q$select fn_create_voucher(jsonb_build_object('voucher_type','payment','branch_id',(select main from k),'payment_method_id',(select bank from k),
  'amount',500,'party_type','supplier','supplier_id',(select id from suppliers limit 1),'purchase_invoice_id',(select id from purchase_invoices order by created_at limit 1)))$q$);
select pg_temp.t('acc','شيك صادر لمورد', $q$select fn_register_cheque(jsonb_build_object('direction','out','cheque_no','C1','due_date',current_date,'amount',300,
  'branch_id',(select main from k),'party_type','supplier','supplier_id',(select id from suppliers limit 1)))$q$);
select pg_temp.t('acc','صرف الشيك', $q$select fn_settle_cheque((select id from cheques where cheque_no='C1'),'collected',(select bank from k),current_date)$q$);
select pg_temp.t('acc','فئة أصول', $q$insert into asset_categories(name, default_life_months) values ('أثاث', 24)$q$);
select pg_temp.t('acc','تسجيل أصل', $q$select fn_create_fixed_asset(jsonb_build_object('name','مكتب','branch_id',(select main from k),'cost',2400,'category_id',(select id from asset_categories limit 1),
  'funding','method','payment_method_id',(select bank from k),'acquisition_date',date_trunc('month',current_date)::date))$q$);
select pg_temp.t('acc','إهلاك الشهر', $q$select fn_run_depreciation(current_date)$q$);
select pg_temp.t('acc','موازنة', $q$insert into budgets(name, year) values ('موازنة', extract(year from current_date)::int)$q$);
select pg_temp.t('acc','بند موازنة', $q$insert into budget_lines(budget_id, account_id, m01) values ((select id from budgets limit 1),(select id from accounts where code='6201'),100)$q$);
select pg_temp.t('acc','اعتماد الموازنة', $q$select fn_set_budget_status((select id from budgets limit 1),'approved')$q$);
select pg_temp.t('acc','فترة رواتب', $q$insert into payroll_periods(year, month) values (extract(year from current_date)::int, extract(month from current_date)::int)$q$);
select pg_temp.t('acc','سلفة/خصم موظف', $q$insert into employee_adjustments(employee_id, adj_type, amount, reason) values ((select id from employees where full_name='ss'),'deduction',50,'تأخير')$q$);
select pg_temp.t('acc','احتساب الرواتب', $q$select fn_calculate_payroll((select id from payroll_periods limit 1))$q$);
select pg_temp.t('acc','اعتماد الرواتب', $q$select fn_approve_payroll((select id from payroll_periods limit 1))$q$);
select pg_temp.t('acc','صرف راتب', $q$select fn_pay_payroll((select id from payrolls limit 1),(select bank from k))$q$);
select pg_temp.t('acc','مسودة قيد', $q$insert into journal_drafts(entry_date, branch_id, description, lines) values (current_date,(select main from k),'تسوية',jsonb_build_array(
  jsonb_build_object('account_id',(select id from accounts where code='6299'),'debit',10),jsonb_build_object('account_id',(select id from accounts where code='1101'),'credit',10)))$q$);
select pg_temp.t('acc','اعتماد المسودة', $q$select fn_post_journal_draft((select id from journal_drafts limit 1))$q$);
select pg_temp.t('acc','قيد دوري', $q$insert into recurring_entries(name, frequency, next_date, branch_id, lines) values ('إنترنت','monthly',current_date,(select main from k),jsonb_build_array(
  jsonb_build_object('account_id',(select id from accounts where code='6204'),'debit',30),jsonb_build_object('account_id',(select id from accounts where code='1101'),'credit',30)))$q$);
select pg_temp.t('acc','تشغيل الدورية', $q$select fn_run_recurring_entries(current_date)$q$);
select pg_temp.t('acc','مصروف الإدارة', $q$insert into expenses(branch_id, category_id, amount, payment_method_id) values ((select main from k),(select id from expense_categories limit 1),90,(select bank from k))$q$);
select pg_temp.t('acc','تسوية بنكية', $q$select fn_save_bank_reconciliation(jsonb_build_object('account_id',(select id from accounts where code='1102'),'statement_date',current_date,'statement_balance',0,
  'line_ids',(select coalesce(jsonb_agg(line_id),'[]') from fn_bank_unreconciled((select id from accounts where code='1102'),current_date))))$q$);
select pg_temp.t('acc','احتساب العمولات', $q$select fn_calculate_commissions((select id from payroll_periods limit 1))$q$);

-- ───── الكشك يغلق ورديته، والإدارة تقفل السنة ─────
select pg_temp.t('ki','إغلاق وردية الكشك', $q$select fn_close_shift((select id from shifts where branch_id=(select k1 from k) and status='open'), 170)$q$);
select pg_temp.t('ho','سنة مالية', $q$insert into fiscal_years(name, start_date, end_date) values ('2025', '2025-01-01', '2025-12-31')$q$);
select pg_temp.t('ho','إقفال السنة', $q$select fn_close_fiscal_year((select id from fiscal_years limit 1))$q$);
select pg_temp.t('ho','إعادة فتح السنة', $q$select fn_reopen_fiscal_year((select id from fiscal_years limit 1))$q$);
select pg_temp.t('ho','إقفال الفترة وفتحها', $q$select fn_set_accounting_lock(current_date - 400); select fn_set_accounting_lock(null)$q$);

reset role;
\set QUIET 0
\pset format aligned
select who, op, result from public._res order by seq;
-- التحقق الشامل
select 'TB balanced' chk, sum(period_debit) = sum(period_credit) ok from fn_trial_balance('2000-01-01', current_date + 1);
select 'all JEs balanced' chk, bool_and(d = c) ok from (select entry_id, sum(debit) d, sum(credit) c from journal_lines group by entry_id) z;
select 'subledgers = GL' chk, bool_and(round(ledger_balance - subledger_balance, 2) = 0) ok, string_agg(code||'='||round(ledger_balance - subledger_balance,2),' ') diffs from v_accounting_reconciliation;
select 'balance sheet' chk, round(sum(amount) filter (where account_type='asset') - sum(amount) filter (where account_type in ('liability','equity')), 2) = 0 ok from fn_balance_sheet(current_date + 1);
select 'stock = layers' chk, bool_and(b.qty_on_hand = coalesce(l.q,0)) ok from stock_balances b
  left join (select branch_id, product_id, sum(qty_on_hand) q from stock_layers group by 1,2) l using (branch_id, product_id);
select 'no negative stock' chk, bool_and(qty_on_hand >= 0) ok from stock_balances;
select 'stock by branch' chk, b.code, p.sku, s.qty_on_hand from stock_balances s join branches b on b.id=s.branch_id join products p on p.id=s.product_id order by 2,3;
select 'shifts closed' chk, bool_and(status='closed') ok, string_agg(round(difference,2)::text, ',') diffs from shifts;
-- بعد patch_11: توريد مدير الفرع يبقى معلقاً، وإلغاء المصروف من الواجهة يعمل
set role authenticated;
select pg_temp.t('bm','توريد نقد (بعد منح الصلاحية)', $q$insert into branch_settlements(branch_id, amount, settlement_date, payment_method_id, status)
  values ((select b1 from k), 50, current_date, (select cash from k), 'pending')$q$);
select pg_temp.f('bm','مدير الفرع يعتمد توريده بنفسه', $q$insert into branch_settlements(branch_id, amount, settlement_date, payment_method_id, status)
  values ((select b1 from k), 50, current_date, (select cash from k), 'approved')$q$);
select pg_temp.t('acc','إلغاء مصروف (كما في الواجهة)', $q$update expenses set status='cancelled' where amount=90$q$);
select pg_temp.f('acc','تعديل مبلغ مصروف مرحّل', $q$update expenses set amount=1 where amount=70$q$);
select pg_temp.f('acc','تحويل راتب لمصروف مباشرة', $q$update payrolls set status='paid' where status='approved'$q$);
reset role;
select who, op, result from public._res where seq > 70 order by seq;
select 'TB after cancel' chk, sum(period_debit) = sum(period_credit) ok from fn_trial_balance('2000-01-01', current_date + 1);
select 'expense cancel reversed' chk, (select count(*) from journal_entries where source_type='expenses' and reversal_of is not null) = 1 ok;
