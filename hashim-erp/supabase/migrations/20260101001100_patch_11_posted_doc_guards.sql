-- =====================================================================
--  patch_11: حماية المستندات المرحّلة من التعديل المباشر (نتيجة الفحص الشامل)
--  المشكلة: بعض الجداول تقبل UPDATE مباشراً من التطبيق بعد ترحيل قيدها، فكان ممكناً:
--   • تعديل مبلغ مصروف/إيراد مرحّل فيختلف المستند عن قيده وعن حركة الصندوق.
--   • تغيير حالة الراتب إلى «مصروف» دون صرف فعلي (بلا حركة صندوق ولا طريقة دفع).
--   • تعديل مبلغ سلفة موظف بعد ترحيلها، أو عمولة/فترة رواتب بعد احتسابها.
--  الحل: Trigger يمنع تغيير الحقول المالية عند التعديل من جلسة المستخدم (authenticated)،
--  بينما دوال النظام (SECURITY DEFINER) تعمل كالمعتاد. الواجهة لا تستخدم أي تعديل ممنوع:
--  المصروف يُلغى فقط (posted ← cancelled) ويُعكس قيده تلقائياً.
-- =====================================================================

create or replace function public.trg_lock_posted_fields() returns trigger
language plpgsql set search_path = public as $$
begin
  -- دوال النظام تعمل بصلاحية المالك؛ القيود هنا لتعديلات التطبيق المباشرة فقط
  if current_user not in ('authenticated', 'anon') then return new; end if;

  if tg_table_name = 'expenses' then
    if (new.amount, new.branch_id, new.payment_method_id, new.expense_date, new.category_id, new.cost_center_id, new.shift_id, new.payroll_id)
       is distinct from (old.amount, old.branch_id, old.payment_method_id, old.expense_date, old.category_id, old.cost_center_id, old.shift_id, old.payroll_id) then
      raise exception 'POSTED_DOC_LOCKED';
    end if;
    if new.status is distinct from old.status and not (old.status = 'posted' and new.status = 'cancelled') then
      raise exception 'POSTED_DOC_LOCKED';
    end if;

  elsif tg_table_name = 'other_incomes' then
    if (new.amount, new.branch_id, new.payment_method_id, new.income_date, new.income_type_id, new.shift_id)
       is distinct from (old.amount, old.branch_id, old.payment_method_id, old.income_date, old.income_type_id, old.shift_id) then
      raise exception 'POSTED_DOC_LOCKED';
    end if;

  elsif tg_table_name = 'employee_adjustments' then
    -- السلفة تُرحَّل عند تسجيلها، وأي بند دخل في كشف راتب صار جزءاً منه
    if (old.adj_type = 'advance' or old.payroll_id is not null)
       and (new.amount, new.adj_type, new.employee_id, new.adj_date, new.payroll_id, new.payment_method_id)
           is distinct from (old.amount, old.adj_type, old.employee_id, old.adj_date, old.payroll_id, old.payment_method_id) then
      raise exception 'POSTED_DOC_LOCKED';
    end if;
    if new.adj_type = 'advance' and old.adj_type <> 'advance' then raise exception 'POSTED_DOC_LOCKED'; end if;

  elsif tg_table_name = 'payrolls' then
    -- الاحتساب والاعتماد والصرف من شاشة الرواتب فقط (تُنشئ القيود وحركة الصندوق)
    if (new.status, new.base_salary, new.commission_amount, new.bonuses, new.deductions, new.advances, new.net_salary,
        new.employee_id, new.period_id, new.branch_id, new.paid_at, new.payment_method_id)
       is distinct from (old.status, old.base_salary, old.commission_amount, old.bonuses, old.deductions, old.advances, old.net_salary,
        old.employee_id, old.period_id, old.branch_id, old.paid_at, old.payment_method_id) then
      raise exception 'USE_PAYROLL_SCREEN';
    end if;

  elsif tg_table_name = 'payroll_periods' then
    if (new.status, new.year, new.month) is distinct from (old.status, old.year, old.month) then
      raise exception 'USE_PAYROLL_SCREEN';
    end if;

  elsif tg_table_name = 'commissions' then
    if (new.amount, new.status, new.rate, new.total_sales, new.eligible_sales, new.payroll_id, new.employee_id, new.period_id)
       is distinct from (old.amount, old.status, old.rate, old.total_sales, old.eligible_sales, old.payroll_id, old.employee_id, old.period_id) then
      raise exception 'USE_PAYROLL_SCREEN';
    end if;
  end if;
  return new;
end $$;
revoke all on function public.trg_lock_posted_fields() from public, anon, authenticated;

create or replace trigger lock_posted_fields before update on public.expenses for each row execute function public.trg_lock_posted_fields();
create or replace trigger lock_posted_fields before update on public.other_incomes for each row execute function public.trg_lock_posted_fields();
create or replace trigger lock_posted_fields before update on public.employee_adjustments for each row execute function public.trg_lock_posted_fields();
create or replace trigger lock_posted_fields before update on public.payrolls for each row execute function public.trg_lock_posted_fields();
create or replace trigger lock_posted_fields before update on public.payroll_periods for each row execute function public.trg_lock_posted_fields();
create or replace trigger lock_posted_fields before update on public.commissions for each row execute function public.trg_lock_posted_fields();

-- بنود الجرد: تعديلها لمن يملك صلاحية الجرد وعلى فرعه فقط
alter policy upd on public.stock_count_items
  using (public.has_permission('stock_counts','update') and exists (
           select 1 from public.stock_counts c where c.id = stock_count_items.count_id and c.status = 'in_progress' and public.can_access_branch(c.branch_id)))
  with check (exists (
           select 1 from public.stock_counts c where c.id = stock_count_items.count_id and c.status = 'in_progress' and public.can_access_branch(c.branch_id)));

-- مدير الفرع يسجّل توريد نقد فرعه للإدارة (يبقى «بانتظار الاعتماد» حتى يعتمده المحاسب؛
-- الاعتماد المباشر محمي في trg_settlement_apply بصلاحية branch_accounts:approve)
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r, public.permissions p
 where r.code = 'branch_manager' and p.module = 'branch_accounts' and p.action = 'create'
on conflict do nothing;
