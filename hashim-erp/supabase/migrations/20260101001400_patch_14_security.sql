-- =====================================================================
--  تصحيح 14: الأمان للإضافات الجديدة
--  RLS لكل جدول جديد · الصلاحيات وتوزيعها على الأدوار · صلاحيات التنفيذ · سجل العمليات
--  القاعدة: القراءة حسب صلاحية القسم والفرع، والكتابة على المستندات المالية عبر الدوال فقط.
-- =====================================================================

-- ───────────────────────── 1) تفعيل RLS ─────────────────────────
do $$
declare t text;
begin
  foreach t in array array['currencies','exchange_rates','fx_revaluations','supplier_bills','supplier_bill_lines','party_notes',
    'fund_transfers','bad_debt_entries','loans','loan_installments','custodies','custody_settlements','custody_settlement_lines',
    'zakat_calculations','vat_returns','amortization_schedules','document_attachments','sales_orders','sales_order_items',
    'purchase_orders','purchase_order_items','product_batches','batch_moves','leave_types','leave_requests','attendance']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists sel on public.%I', t);
    execute format('drop policy if exists ins on public.%I', t);
    execute format('drop policy if exists upd on public.%I', t);
    execute format('drop policy if exists del on public.%I', t);
  end loop;
end $$;

-- ───────────────────────── 2) السياسات ─────────────────────────
-- العملات وأسعار الصرف: بيانات مرجعية يقرؤها الجميع
create policy sel on public.currencies for select to authenticated using (true);
create policy ins on public.currencies for insert to authenticated with check (public.has_permission('currencies','create'));
create policy upd on public.currencies for update to authenticated
  using (public.has_permission('currencies','update')) with check (public.has_permission('currencies','update'));
create policy del on public.currencies for delete to authenticated using (public.has_permission('currencies','delete'));

create policy sel on public.exchange_rates for select to authenticated using (true);
create policy ins on public.exchange_rates for insert to authenticated with check (public.has_permission('currencies','create'));
create policy upd on public.exchange_rates for update to authenticated
  using (public.has_permission('currencies','update')) with check (public.has_permission('currencies','update'));
create policy del on public.exchange_rates for delete to authenticated using (public.has_permission('currencies','delete'));

create policy sel on public.fx_revaluations for select to authenticated using (public.has_permission('accounting','view'));

-- المستندات المالية (قراءة فقط؛ الإنشاء والإلغاء عبر الدوال)
create policy sel on public.supplier_bills for select to authenticated
  using (public.has_permission('supplier_bills','view') and public.can_access_branch(branch_id));
create policy sel on public.supplier_bill_lines for select to authenticated
  using (exists (select 1 from public.supplier_bills b where b.id = bill_id));
create policy sel on public.party_notes for select to authenticated
  using (public.has_permission('party_notes','view') and public.can_access_branch(branch_id));
create policy sel on public.fund_transfers for select to authenticated
  using (public.has_permission('fund_transfers','view') and (public.can_access_branch(from_branch_id) or public.can_access_branch(to_branch_id)));
create policy sel on public.bad_debt_entries for select to authenticated
  using (public.has_permission('bad_debts','view') and public.can_access_branch(branch_id));
create policy sel on public.loans for select to authenticated
  using (public.has_permission('loans','view') and public.can_access_branch(branch_id));
create policy sel on public.loan_installments for select to authenticated
  using (exists (select 1 from public.loans l where l.id = loan_id));
create policy sel on public.custodies for select to authenticated
  using ((public.has_permission('custody','view') and public.can_access_branch(branch_id))
         or employee_id = (select employee_id from public.profiles where id = auth.uid()));
create policy sel on public.custody_settlements for select to authenticated
  using (exists (select 1 from public.custodies c where c.id = custody_id));
create policy sel on public.custody_settlement_lines for select to authenticated
  using (exists (select 1 from public.custody_settlements s where s.id = settlement_id));
create policy sel on public.zakat_calculations for select to authenticated using (public.has_permission('zakat','view'));
create policy sel on public.vat_returns for select to authenticated using (public.has_permission('vat_returns','view'));
create policy sel on public.amortization_schedules for select to authenticated
  using (public.has_permission('amortization','view') and public.can_access_branch(branch_id));

-- المرفقات: حسب صلاحية القسم صاحب المستند
create policy sel on public.document_attachments for select to authenticated
  using (public.has_permission(public.internal_entity_module(entity_type), 'view'));
create policy ins on public.document_attachments for insert to authenticated
  with check (public.has_permission(public.internal_entity_module(entity_type), 'view') and uploaded_by = auth.uid());
create policy del on public.document_attachments for delete to authenticated
  using (uploaded_by = auth.uid() or public.has_permission(public.internal_entity_module(entity_type), 'delete'));

-- عروض الأسعار وأوامر البيع والشراء
create policy sel on public.sales_orders for select to authenticated
  using (public.has_permission('sales_orders','view') and public.can_access_branch(branch_id));
create policy sel on public.sales_order_items for select to authenticated
  using (exists (select 1 from public.sales_orders o where o.id = order_id));
create policy sel on public.purchase_orders for select to authenticated
  using (public.has_permission('purchase_orders','view') and public.can_access_branch(branch_id));
create policy sel on public.purchase_order_items for select to authenticated
  using (exists (select 1 from public.purchase_orders o where o.id = po_id));

-- الدفعات وتواريخ الانتهاء
create policy sel on public.product_batches for select to authenticated
  using ((public.has_permission('inventory','view') or public.has_permission('purchases','view') or public.has_permission('pos','create'))
         and public.can_access_branch(branch_id));
create policy sel on public.batch_moves for select to authenticated
  using (exists (select 1 from public.product_batches b where b.id = batch_id));

-- الإجازات والحضور
create policy sel on public.leave_types for select to authenticated using (true);
create policy ins on public.leave_types for insert to authenticated with check (public.has_permission('leaves','update'));
create policy upd on public.leave_types for update to authenticated
  using (public.has_permission('leaves','update')) with check (public.has_permission('leaves','update'));
create policy del on public.leave_types for delete to authenticated using (public.has_permission('leaves','delete'));

create policy sel on public.leave_requests for select to authenticated
  using (employee_id = (select employee_id from public.profiles where id = auth.uid())
         or (public.has_permission('leaves','view')
             and exists (select 1 from public.employees e where e.id = employee_id and public.can_access_branch(e.branch_id))));
-- الموظف يلغي طلبه المعلّق فقط
create policy upd on public.leave_requests for update to authenticated
  using (status = 'pending' and employee_id = (select employee_id from public.profiles where id = auth.uid()))
  with check (status = 'cancelled' and employee_id = (select employee_id from public.profiles where id = auth.uid()));

create policy sel on public.attendance for select to authenticated
  using (employee_id = (select employee_id from public.profiles where id = auth.uid())
         or (public.has_permission('attendance','view')
             and exists (select 1 from public.employees e where e.id = employee_id and public.can_access_branch(e.branch_id))));

-- ───────────────────────── 3) الصلاحيات وتوزيعها على الأدوار ─────────────────────────
insert into public.permissions (module, action)
select m, a from unnest(array['currencies','supplier_bills','party_notes','fund_transfers','bad_debts','loans','custody','zakat',
                              'vat_returns','amortization','sales_orders','purchase_orders','attendance','leaves']) m,
                 unnest(array['view','create','update','delete','print','export','approve','cancel']) a
on conflict do nothing;

-- الإدارة الرئيسية: كل شيء
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module in ('currencies','supplier_bills','party_notes','fund_transfers','bad_debts','loans','custody','zakat',
                  'vat_returns','amortization','sales_orders','purchase_orders','attendance','leaves')
where r.code in ('super_admin','head_office')
on conflict do nothing;

-- المحاسب: كل الأقسام المالية عدا الحذف، ومتابعة أوامر البيع والشراء والحضور
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on (p.module in ('currencies','supplier_bills','party_notes','fund_transfers','bad_debts','loans','custody','zakat','vat_returns','amortization')
      and p.action <> 'delete')
  or (p.module in ('sales_orders','purchase_orders','attendance','leaves') and p.action in ('view','print','export'))
where r.code = 'accountant'
on conflict do nothing;

-- مدير الفرع: عروض وأوامر البيع، الحضور والإجازات، العُهد والتحويل بين صناديق فرعه
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on (p.module = 'sales_orders' and p.action in ('view','create','update','print','cancel'))
  or (p.module = 'attendance' and p.action in ('view','create','update','print','export'))
  or (p.module = 'leaves' and p.action in ('view','create','approve','print'))
  or (p.module = 'custody' and p.action in ('view','create','print'))
  or (p.module = 'fund_transfers' and p.action in ('view','create','print'))
  or (p.module in ('supplier_bills','party_notes','purchase_orders','currencies') and p.action in ('view','print'))
where r.code = 'branch_manager'
on conflict do nothing;

-- مدير المخزن: أوامر الشراء
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on (p.module = 'purchase_orders' and p.action in ('view','create','update','print','export'))
  or (p.module = 'currencies' and p.action = 'view')
where r.code = 'warehouse_manager'
on conflict do nothing;

-- موظف المبيعات: عروض الأسعار وأوامر البيع
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module = 'sales_orders' and p.action in ('view','create','update','print')
where r.code = 'sales_staff'
on conflict do nothing;

-- ───────────────────────── 4) صلاحيات التنفيذ ─────────────────────────
do $$
declare r record;
begin
  -- دوال داخلية: لا تُستدعى من الواجهة
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('internal_line_fc','internal_party_book_rate','internal_hr_tz','internal_post_je','internal_reverse_je',
                         'internal_post_purchase','internal_post_purchase_return','internal_post_supplier_payment',
                         'internal_post_customer_payment','internal_post_sales_return','internal_post_customer_opening',
                         'internal_post_supplier_opening')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;

  -- دوال الـ Trigger
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'trg\_%' and p.prorettype = 'trigger'::regtype
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;

  -- دوال الواجهة: للمستخدمين المسجّلين فقط (عدا دالتي شاشة الدخول)
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'fn\_%' and p.prokind = 'f'
       and p.proname not in ('fn_needs_setup','fn_public_branding')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;

  -- تُستخدم داخل العروض والسياسات بصلاحية المستخدم
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('internal_base_currency','internal_entity_module')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;

-- ملاحظة Supabase: دالة rls_auto_enable (من المنصة) لا يحتاجها الزوار
do $$
begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'rls_auto_enable') then
    execute 'revoke all on function public.rls_auto_enable() from public, anon, authenticated';
  end if;
end $$;

-- عروض جديدة: للمستخدمين المسجّلين فقط
revoke all on public.v_batch_stock, public.v_leave_balance from anon;
revoke all on public.v_customer_balance, public.v_supplier_balance from anon;

-- ───────────────────────── 5) سجل العمليات ─────────────────────────
do $do$
declare r record;
begin
  for r in select * from (values
    ('currencies','currencies'), ('exchange_rates','currencies'), ('supplier_bills','supplier_bills'), ('party_notes','party_notes'),
    ('fund_transfers','fund_transfers'), ('bad_debt_entries','bad_debts'), ('loans','loans'), ('loan_installments','loans'),
    ('custodies','custody'), ('custody_settlements','custody'), ('zakat_calculations','zakat'), ('vat_returns','vat_returns'),
    ('amortization_schedules','amortization'), ('sales_orders','sales_orders'), ('purchase_orders','purchase_orders'),
    ('leave_types','leaves'), ('leave_requests','leaves'), ('attendance','attendance'), ('fx_revaluations','accounting'),
    ('document_attachments','accounting')
  ) as t(tbl, module)
  loop
    execute format('drop trigger if exists audit on public.%I', r.tbl);
    execute format('create trigger audit after insert or update or delete on public.%I for each row execute function public.trg_audit(%L)', r.tbl, r.module);
  end loop;
end $do$;

-- المزامنة اللحظية للمستندات الجديدة
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.sales_orders, public.purchase_orders, public.leave_requests;
    exception when duplicate_object then null;
    end;
  end if;
end $$;
