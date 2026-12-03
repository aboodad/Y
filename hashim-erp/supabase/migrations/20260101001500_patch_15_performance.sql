-- =====================================================================
--  تصحيح 15: الأداء — فهارس لكل استعلامات الواجهة والتقارير + تسريع سياسات RLS
--  1) فهارس مركّبة حسب أعمدة التصفية والترتيب الفعلية في الواجهة (فُحصت كل استدعاءات from() و rpc)
--  2) فهارس البحث النصي (ilike) بالـ trigram للمنتجات والعملاء والموردين
--  3) فهرس لكل مفتاح أجنبي بلا فهرس (يسرّع الربط والحذف والتحقق)
--  4) سياسات RLS: دوال الصلاحية ذات الوسائط الثابتة تُحسب مرة واحدة للاستعلام بدل كل صف
-- =====================================================================

-- ───────────────────────── 1) المبيعات ونقطة البيع ─────────────────────────
create index if not exists idx_sales_branch_date      on public.sales_invoices (branch_id, invoice_date desc);
create index if not exists idx_sales_date             on public.sales_invoices (invoice_date desc);
create index if not exists idx_sales_customer_status  on public.sales_invoices (customer_id, status) where customer_id is not null;
create index if not exists idx_sales_open_remaining   on public.sales_invoices (customer_id, due_date) where remaining > 0;
create index if not exists idx_sales_shift            on public.sales_invoices (shift_id);
create index if not exists idx_sales_sold_by          on public.sales_invoices (sold_by, invoice_date);
create index if not exists idx_sales_items_invoice    on public.sales_invoice_items (invoice_id);
create index if not exists idx_sales_items_product    on public.sales_invoice_items (product_id);
create index if not exists idx_sales_payments_invoice on public.sales_payments (invoice_id);
create index if not exists idx_sales_returns_date     on public.sales_returns (return_date desc);
create index if not exists idx_sales_returns_invoice  on public.sales_returns (invoice_id, status);
create index if not exists idx_sales_returns_shift    on public.sales_returns (shift_id, status);
create index if not exists idx_sales_return_items_ret on public.sales_return_items (return_id);
create index if not exists idx_sales_return_items_ii  on public.sales_return_items (invoice_item_id);
create index if not exists idx_exchanges_created      on public.exchanges (created_at desc);
create index if not exists idx_exchange_items_ex      on public.exchange_items (exchange_id, direction);
create index if not exists idx_shifts_user_status     on public.shifts (user_id, status);
create index if not exists idx_shifts_branch_status   on public.shifts (branch_id, status, opened_at desc);
create index if not exists idx_customer_pay_customer  on public.customer_payments (customer_id, paid_at desc);
create index if not exists idx_customer_pay_invoice   on public.customer_payments (invoice_id) where invoice_id is not null;

-- ───────────────────────── 2) المشتريات والموردون ─────────────────────────
create index if not exists idx_pur_supplier_status    on public.purchase_invoices (supplier_id, status);
create index if not exists idx_pur_date               on public.purchase_invoices (invoice_date desc);
create index if not exists idx_pur_open_remaining     on public.purchase_invoices (supplier_id, due_date) where remaining > 0;
create index if not exists idx_pur_items_invoice      on public.purchase_invoice_items (invoice_id, product_id);
create index if not exists idx_pur_returns_supplier   on public.purchase_returns (supplier_id, status);
create index if not exists idx_pur_returns_invoice    on public.purchase_returns (invoice_id, status);
create index if not exists idx_pur_return_items_ret   on public.purchase_return_items (return_id, product_id);
create index if not exists idx_supplier_pay_supplier  on public.supplier_payments (supplier_id, paid_at desc);
create index if not exists idx_supplier_pay_invoice   on public.supplier_payments (invoice_id) where invoice_id is not null;
create index if not exists idx_supplier_pay_bill      on public.supplier_payments (bill_id) where bill_id is not null;
create index if not exists idx_bills_supplier_status  on public.supplier_bills (supplier_id, status);
create index if not exists idx_bills_branch_date      on public.supplier_bills (branch_id, bill_date desc);
create index if not exists idx_bills_open             on public.supplier_bills (supplier_id, due_date) where remaining > 0;
create index if not exists idx_bill_lines_bill        on public.supplier_bill_lines (bill_id);
create index if not exists idx_po_supplier_status     on public.purchase_orders (supplier_id, status);
create index if not exists idx_po_branch_date         on public.purchase_orders (branch_id, order_date desc);
create index if not exists idx_po_items_po            on public.purchase_order_items (po_id);
create index if not exists idx_so_branch_date         on public.sales_orders (branch_id, order_date desc);
create index if not exists idx_so_customer            on public.sales_orders (customer_id) where customer_id is not null;
create index if not exists idx_so_kind_status         on public.sales_orders (doc_kind, status);
create index if not exists idx_so_items_order         on public.sales_order_items (order_id);

-- ───────────────────────── 3) المخزون ─────────────────────────
create index if not exists idx_mv_branch_product_date on public.stock_movements (branch_id, product_id, created_at desc);
create index if not exists idx_mv_product_date        on public.stock_movements (product_id, created_at desc);
create index if not exists idx_mv_ref                 on public.stock_movements (ref_type, ref_id);
create index if not exists idx_mv_created             on public.stock_movements (created_at desc);
create index if not exists idx_layers_branch_product  on public.stock_layers (branch_id, product_id) where qty_on_hand > 0;
create index if not exists idx_layer_moves_layer      on public.stock_layer_moves (layer_id, created_at desc);
create index if not exists idx_layer_moves_movement   on public.stock_layer_moves (movement_id);
create index if not exists idx_batches_fefo           on public.product_batches (branch_id, product_id, expiry_date, received_at) where qty_remaining > 0;
create index if not exists idx_batches_expiry         on public.product_batches (expiry_date) where qty_remaining > 0;
create index if not exists idx_batch_moves_movement   on public.batch_moves (movement_id);
create index if not exists idx_batch_moves_batch      on public.batch_moves (batch_id);
create index if not exists idx_transfers_to_status    on public.stock_transfers (to_branch_id, status);
create index if not exists idx_transfers_from_status  on public.stock_transfers (from_branch_id, status);
create index if not exists idx_transfers_date         on public.stock_transfers (transfer_date desc);
create index if not exists idx_transfer_items_tr      on public.stock_transfer_items (transfer_id);
create index if not exists idx_requests_status_date   on public.stock_requests (status, created_at desc);
create index if not exists idx_requests_branch        on public.stock_requests (branch_id, created_at desc);
create index if not exists idx_request_items_req      on public.stock_request_items (request_id);
create index if not exists idx_request_log_req        on public.stock_request_status_log (request_id, changed_at desc);
create index if not exists idx_count_items_count      on public.stock_count_items (count_id);
create index if not exists idx_damaged_date           on public.damaged_items (damaged_at desc);
create index if not exists idx_adj_items_adj          on public.stock_adjustment_items (adjustment_id);

-- ───────────────────────── 4) المالية والمحاسبة ─────────────────────────
create index if not exists idx_jl_account_entry       on public.journal_lines (account_id, entry_id);
create index if not exists idx_jl_party_entry         on public.journal_lines (party_type, party_id, entry_id) where party_id is not null;
create index if not exists idx_jl_currency            on public.journal_lines (currency_code, account_id, party_id) where currency_code is not null;
create index if not exists idx_jl_branch              on public.journal_lines (branch_id);
create index if not exists idx_je_date_id             on public.journal_entries (entry_date, id);
create index if not exists idx_je_reversal            on public.journal_entries (reversal_of) where reversal_of is not null;
create index if not exists idx_cash_branch_date       on public.cash_transactions (branch_id, created_at desc);
create index if not exists idx_cash_method_date       on public.cash_transactions (payment_method_id, created_at desc);
create index if not exists idx_cash_shift             on public.cash_transactions (shift_id) where shift_id is not null;
create index if not exists idx_cash_ref               on public.cash_transactions (ref_type, ref_id);
create index if not exists idx_expenses_branch_date   on public.expenses (branch_id, expense_date desc);
create index if not exists idx_expenses_date_status   on public.expenses (expense_date desc, status);
create index if not exists idx_income_branch_date     on public.other_incomes (branch_id, income_date desc);
create index if not exists idx_vouchers_party         on public.vouchers (customer_id, supplier_id);
create index if not exists idx_vouchers_type_date     on public.vouchers (voucher_type, voucher_date desc);
create index if not exists idx_cheques_due_date       on public.cheques (due_date);
create index if not exists idx_notes_branch_date      on public.party_notes (branch_id, note_date desc);
create index if not exists idx_notes_customer         on public.party_notes (customer_id) where customer_id is not null;
create index if not exists idx_notes_supplier         on public.party_notes (supplier_id) where supplier_id is not null;
create index if not exists idx_ftr_from_date          on public.fund_transfers (from_branch_id, transfer_date desc);
create index if not exists idx_ftr_to_date            on public.fund_transfers (to_branch_id, transfer_date desc);
create index if not exists idx_bad_debts_branch_date  on public.bad_debt_entries (branch_id, entry_date desc);
create index if not exists idx_loan_inst_due          on public.loan_installments (status, due_date);
create index if not exists idx_custody_employee       on public.custodies (employee_id, status);
create index if not exists idx_custody_branch_date    on public.custodies (branch_id, issue_date desc);
create index if not exists idx_custody_sett_custody   on public.custody_settlements (custody_id);
create index if not exists idx_custody_lines_sett     on public.custody_settlement_lines (settlement_id);
create index if not exists idx_amort_status           on public.amortization_schedules (status, branch_id);
create index if not exists idx_vat_period             on public.vat_returns (period_from, period_to) where status = 'posted';
create index if not exists idx_rates_lookup           on public.exchange_rates (currency_code, rate_date desc);
create index if not exists idx_attach_entity          on public.document_attachments (entity_type, entity_id);
create index if not exists idx_branch_ledger_branch   on public.branch_ledger (branch_id, entry_date desc);
create index if not exists idx_settlements_date       on public.branch_settlements (settlement_date desc);
create index if not exists idx_asset_dep_asset        on public.asset_depreciation (asset_id, period);
create index if not exists idx_budget_lines_budget    on public.budget_lines (budget_id);

-- ───────────────────────── 5) الموظفون والإدارة ─────────────────────────
create index if not exists idx_emp_adj_employee_date  on public.employee_adjustments (employee_id, adj_date desc);
create index if not exists idx_emp_adj_payroll        on public.employee_adjustments (payroll_id) where payroll_id is not null;
create index if not exists idx_payrolls_period        on public.payrolls (period_id);
create index if not exists idx_payrolls_employee      on public.payrolls (employee_id);
create index if not exists idx_commissions_period     on public.commissions (period_id, employee_id);
create index if not exists idx_employees_branch       on public.employees (branch_id, status);
create index if not exists idx_attendance_date        on public.attendance (work_date, branch_id);
create index if not exists idx_leave_req_employee     on public.leave_requests (employee_id, status, from_date);
create index if not exists idx_leave_req_status       on public.leave_requests (status, created_at desc);
create index if not exists idx_audit_created          on public.audit_logs (created_at desc);
create index if not exists idx_audit_table_record     on public.audit_logs (table_name, record_id);
create index if not exists idx_audit_user_date        on public.audit_logs (user_id, created_at desc);
create index if not exists idx_notifications_user     on public.notifications (user_id, is_read, created_at desc);
create index if not exists idx_role_perms_role        on public.role_permissions (role_id);
create index if not exists idx_settings_key           on public.settings (key, branch_id);

-- ───────────────────────── 6) البحث النصي (ilike '%..%') ─────────────────────────
create index if not exists idx_products_name_trgm  on public.products using gin (name gin_trgm_ops);
create index if not exists idx_products_barcode    on public.products (barcode) where barcode is not null;
create index if not exists idx_products_sku        on public.products (sku) where sku is not null;
create index if not exists idx_products_category   on public.products (category_id, is_active);
create index if not exists idx_customers_name_trgm on public.customers using gin (name gin_trgm_ops);
create index if not exists idx_customers_phone     on public.customers (phone) where phone is not null;
create index if not exists idx_suppliers_name_trgm on public.suppliers using gin (name gin_trgm_ops);

-- ───────────────────────── 7) فهرس لكل مفتاح أجنبي بلا فهرس ─────────────────────────
do $$
declare r record; v_name text;
begin
  for r in
    select c.conrelid::regclass as tbl, cl.relname as tname, a.attname as col
      from pg_constraint c
      join pg_class cl on cl.oid = c.conrelid
      join pg_namespace n on n.oid = cl.relnamespace
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and n.nspname = 'public'
       and not exists (select 1 from pg_index i where i.indrelid = c.conrelid and i.indkey[0] = c.conkey[1])
  loop
    v_name := left('idx_fk_' || r.tname || '_' || r.col, 63);
    execute format('create index if not exists %I on %s (%I)', v_name, r.tbl, r.col);
  end loop;
end $$;

-- ───────────────────────── 8) سياسات RLS: حساب الصلاحية مرة واحدة لكل استعلام ─────────────────────────
-- has_permission('قسم','إجراء') و is_super_admin() و sees_all_branches() و auth.uid() لا تتغير بين الصفوف؛
-- لفّها في (select ...) يجعل Postgres يحسبها مرة واحدة (initPlan) بدل كل صف.
do $$
declare r record; v_qual text; v_check text; v_sql text;
begin
  for r in select schemaname, tablename, policyname, qual, with_check from pg_policies where schemaname = 'public' loop
    v_qual := r.qual; v_check := r.with_check;
    v_qual := regexp_replace(v_qual, '(?<!SELECT )has_permission\(''([a-z_]+)''::text, ''([a-z]+)''::text\)',
                             '(SELECT public.has_permission(''\1''::text, ''\2''::text))', 'g');
    v_check := regexp_replace(v_check, '(?<!SELECT )has_permission\(''([a-z_]+)''::text, ''([a-z]+)''::text\)',
                              '(SELECT public.has_permission(''\1''::text, ''\2''::text))', 'g');
    v_qual := regexp_replace(v_qual, '(?<![A-Za-z_.])(sees_all_branches|is_super_admin)\(\)', '(SELECT public.\1())', 'g');
    v_check := regexp_replace(v_check, '(?<![A-Za-z_.])(sees_all_branches|is_super_admin)\(\)', '(SELECT public.\1())', 'g');
    v_qual := regexp_replace(v_qual, '(?<!SELECT )auth\.uid\(\)', '(SELECT auth.uid())', 'g');
    v_check := regexp_replace(v_check, '(?<!SELECT )auth\.uid\(\)', '(SELECT auth.uid())', 'g');
    if v_qual is distinct from r.qual or v_check is distinct from r.with_check then
      v_sql := format('alter policy %I on public.%I', r.policyname, r.tablename);
      if v_qual is not null then v_sql := v_sql || ' using (' || v_qual || ')'; end if;
      if v_check is not null then v_sql := v_sql || ' with check (' || v_check || ')'; end if;
      execute v_sql;
    end if;
  end loop;
end $$;

analyze;
