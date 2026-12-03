-- =====================================================================
--  هاشم للطيب والعطور — الإعداد الكامل لقاعدة البيانات في ملف واحد
--  ملف مولَّد تلقائياً من supabase/migrations — لا تعدّله يدوياً
--  أعد توليده بالأمر:  node scripts/build-full-setup.mjs
--  الصقه في Supabase > SQL Editor ونفّذه مرة واحدة على مشروع جديد فارغ
-- =====================================================================


-- ###################### 1) 20260101000000_schema.sql ######################
-- =====================================================================
--  نظام إدارة هاشم للطيب والعطور  |  Hashim Perfumes ERP
--  مخطط قاعدة البيانات الكامل لـ Supabase (PostgreSQL 15+)
--  شغّله مرة واحدة على مشروع جديد من: Supabase Dashboard > SQL Editor
-- =====================================================================
--  المحتويات:
--   1) الامتدادات والأنواع (Enums)
--   2) الجداول (54 جدولاً) + الفهارس
--   3) دوال مساعدة + Triggers
--   4) دوال العمليات الحرجة (RPC)
--   5) RLS (الأمان والصلاحيات)
--   6) Views للتقارير ولوحة التحكم
--   7) Storage + Realtime + بيانات أولية (Seed)
-- =====================================================================

create extension if not exists pg_trgm;

-- ───────────────────────── 1) الأنواع ─────────────────────────
create type branch_type        as enum ('main_warehouse','branch');
create type payment_method_type as enum ('cash','transfer','bank','other');
create type tax_applies_to     as enum ('sales','purchases','both');
create type employee_status    as enum ('active','suspended','terminated');
create type movement_type      as enum ('opening','purchase','purchase_return','sale','sale_return',
                                        'transfer_out','transfer_in','count_adjustment','damage',
                                        'exchange_in','exchange_out','adjustment');
create type doc_status         as enum ('draft','posted','cancelled');
create type pay_status         as enum ('unpaid','partial','paid');
create type count_status       as enum ('draft','in_progress','approved','cancelled');
create type request_status     as enum ('new','under_review','approved','partially_approved','rejected',
                                        'issued','in_transit','received');
create type transfer_status    as enum ('created','issued','in_transit','received','has_difference');
create type shift_status       as enum ('open','closed');
create type sale_status        as enum ('completed','partially_returned','returned','cancelled');
create type item_condition     as enum ('resalable','damaged');
create type exchange_direction as enum ('returned','given');
create type cash_tx_type       as enum ('opening','sale','refund','expense','collection','income',
                                        'settlement','supplier_payment','salary');
create type flow_direction     as enum ('in','out');
create type ledger_entry_type  as enum ('goods_received','goods_returned','settlement','adjustment');
create type approval_state     as enum ('pending','approved','rejected');
create type expense_kind       as enum ('salary','rent','electricity','water','internet','commission','other');
create type adjustment_type    as enum ('bonus','deduction','advance');
create type period_status      as enum ('open','calculated','approved','paid');
create type payroll_status     as enum ('draft','approved','paid');
create type commission_status  as enum ('pending','approved','paid');

-- ───────────────────────── 2) الجداول ─────────────────────────
-- ملاحظة: كل جدول يحمل الحقول المشتركة (created_at, updated_at, created_by)،
--         وجداول الحركات (السجلات غير القابلة للتعديل) تحمل (created_at, created_by) فقط.

-- ===== الأدوار والصلاحيات =====
create table public.roles (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  name        text not null,
  description text,
  is_system   boolean not null default false,
  all_branches boolean not null default false,   -- يرى كل الفروع (الإدارة/المحاسب/المخزن)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.permissions (
  id      uuid primary key default gen_random_uuid(),
  module  text not null,
  action  text not null check (action in ('view','create','update','delete','print','export','approve','cancel')),
  unique (module, action)
);

create table public.role_permissions (
  role_id       uuid not null references public.roles(id) on delete cascade,
  permission_id uuid not null references public.permissions(id) on delete cascade,
  primary key (role_id, permission_id)
);

-- ===== الفروع والموظفون =====
create table public.branches (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  type       branch_type not null default 'branch',
  manager_id uuid,                                  -- FK يُضاف بعد جدول employees
  phone      text,
  address    text,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
-- مخزن رئيسي واحد فقط
create unique index uq_single_main_warehouse on public.branches ((type)) where type = 'main_warehouse';

create table public.employees (
  id              uuid primary key default gen_random_uuid(),
  branch_id       uuid not null references public.branches(id),
  full_name       text not null,
  job_title       text,
  phone           text,
  national_id     text,
  hire_date       date,
  base_salary     numeric(14,2) not null default 0 check (base_salary >= 0),
  commission_rate numeric(5,2)  not null default 0 check (commission_rate between 0 and 100),
  status          employee_status not null default 'active',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
alter table public.branches
  add constraint fk_branches_manager foreign key (manager_id) references public.employees(id) on delete set null;

create table public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  employee_id   uuid references public.employees(id) on delete set null,
  branch_id     uuid not null references public.branches(id),
  role_id       uuid not null references public.roles(id),
  username      text unique,
  phone         text unique,
  full_name     text not null,
  is_active     boolean not null default true,
  last_login_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ===== الإعدادات والنظام =====
create table public.company_profile (
  id             uuid primary key default gen_random_uuid(),
  name           text not null,
  logo_url       text,
  tax_number     text,
  phone          text,
  address        text,
  invoice_footer text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.settings (
  id        uuid primary key default gen_random_uuid(),
  key       text not null,
  value     jsonb not null default '{}'::jsonb,
  branch_id uuid references public.branches(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index uq_settings_key_branch on public.settings (key, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid));

create table public.document_sequences (
  id        uuid primary key default gen_random_uuid(),
  doc_type  text not null,
  branch_id uuid not null references public.branches(id) on delete cascade,
  year      int  not null,
  prefix    text not null,
  next_no   int  not null default 1,
  unique (doc_type, branch_id, year)
);

create table public.audit_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid,                                   -- بدون FK عمداً: السجل غير قابل للتعديل
  module     text,
  action     text not null,
  table_name text,
  record_id  uuid,
  old_data   jsonb,
  new_data   jsonb,
  ip_address inet,
  created_at timestamptz not null default now()
);

create table public.notifications (
  id        uuid primary key default gen_random_uuid(),
  user_id   uuid references public.profiles(id) on delete cascade,
  role_id   uuid references public.roles(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete cascade,
  type      text not null,
  title     text not null,
  body      text,
  ref_table text,
  ref_id    uuid,
  is_read   boolean not null default false,   -- ملاحظة: إشعار الدور مشترك، قراءته تؤثر على الجميع
  created_at timestamptz not null default now()
);

create table public.approval_requests (
  id           uuid primary key default gen_random_uuid(),
  module       text not null,
  ref_table    text,
  ref_id       uuid,
  requested_by uuid references public.profiles(id) default auth.uid(),
  approved_by  uuid references public.profiles(id),
  status       approval_state not null default 'pending',
  note         text,
  decided_at   timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ===== البيانات الأساسية =====
create table public.tax_rates (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  rate       numeric(5,2) not null check (rate >= 0),
  applies_to tax_applies_to not null default 'both',
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.units (
  id           uuid primary key default gen_random_uuid(),
  name         text not null unique,
  abbreviation text,
  is_active    boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.categories (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  parent_id  uuid references public.categories(id) on delete set null,
  sort_order int not null default 0,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.products (
  id              uuid primary key default gen_random_uuid(),
  sku             text not null unique,
  barcode         text unique,
  name            text not null,
  category_id     uuid references public.categories(id),
  unit_id         uuid references public.units(id),
  size_label      text,
  image_url       text,
  cost_price      numeric(14,2) not null default 0 check (cost_price >= 0),
  wholesale_price numeric(14,2) not null default 0 check (wholesale_price >= 0),
  retail_price    numeric(14,2) not null default 0 check (retail_price >= 0),
  min_stock       numeric(14,3) not null default 0 check (min_stock >= 0),
  tax_rate_id     uuid references public.tax_rates(id),
  is_active       boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_products_name_trgm on public.products using gin (name gin_trgm_ops);
create index idx_products_category on public.products (category_id);

create table public.payment_methods (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  type         payment_method_type not null default 'cash',
  account_info text,
  is_cash      boolean not null default false,   -- يدخل في رصيد الصندوق النقدي
  is_active    boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.suppliers (
  id              uuid primary key default gen_random_uuid(),
  name            text not null,
  phone           text,
  address         text,
  tax_number      text,
  opening_balance numeric(14,2) not null default 0,
  is_active       boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.customers (
  id              uuid primary key default gen_random_uuid(),
  name            text not null,
  phone           text unique,
  address         text,
  notes           text,
  opening_balance numeric(14,2) not null default 0,
  is_active       boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_customers_name_trgm on public.customers using gin (name gin_trgm_ops);

-- ===== المخزون =====
create table public.stock_balances (
  branch_id    uuid not null references public.branches(id),
  product_id   uuid not null references public.products(id),
  qty_on_hand  numeric(14,3) not null default 0 check (qty_on_hand >= 0),
  qty_reserved numeric(14,3) not null default 0 check (qty_reserved >= 0),
  avg_cost     numeric(14,4) not null default 0,
  updated_at   timestamptz not null default now(),
  primary key (branch_id, product_id)
);
create index idx_stock_balances_product on public.stock_balances (product_id);

create table public.stock_movements (
  id            bigint generated always as identity primary key,
  branch_id     uuid not null references public.branches(id),
  product_id    uuid not null references public.products(id),
  movement_type movement_type not null,
  qty_in        numeric(14,3) not null default 0 check (qty_in >= 0),
  qty_out       numeric(14,3) not null default 0 check (qty_out >= 0),
  unit_cost     numeric(14,4) not null default 0,
  ref_type      text,
  ref_id        uuid,
  note          text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (qty_in > 0 or qty_out > 0)
);
create index idx_movements_product_branch on public.stock_movements (product_id, branch_id, created_at desc);
create index idx_movements_ref on public.stock_movements (ref_type, ref_id);

create table public.stock_counts (
  id          uuid primary key default gen_random_uuid(),
  count_no    text not null unique,
  branch_id   uuid not null references public.branches(id),
  status      count_status not null default 'draft',
  started_at  timestamptz,
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  note        text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.stock_count_items (
  id         uuid primary key default gen_random_uuid(),
  count_id   uuid not null references public.stock_counts(id) on delete cascade,
  product_id uuid not null references public.products(id),
  system_qty numeric(14,3) not null default 0,
  actual_qty numeric(14,3) check (actual_qty >= 0),
  diff_qty   numeric(14,3) generated always as (actual_qty - system_qty) stored,
  diff_value numeric(14,2),
  reason     text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (count_id, product_id)
);

create table public.damaged_items (
  id          uuid primary key default gen_random_uuid(),
  branch_id   uuid not null references public.branches(id),
  product_id  uuid not null references public.products(id),
  qty         numeric(14,3) not null check (qty > 0),
  unit_cost   numeric(14,4) not null default 0,
  total_value numeric(14,2) generated always as (round(qty * unit_cost, 2)) stored,
  reason      text,
  source_type text not null default 'manual' check (source_type in ('manual','sales_return','count')),
  source_id   uuid,
  reported_by uuid references public.profiles(id) default auth.uid(),
  damaged_at  date not null default current_date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ===== المشتريات =====
create table public.purchase_invoices (
  id             uuid primary key default gen_random_uuid(),
  invoice_no     text not null unique,
  supplier_id    uuid not null references public.suppliers(id),
  branch_id      uuid not null references public.branches(id),
  invoice_date   date not null default current_date,
  subtotal       numeric(14,2) not null default 0,
  discount       numeric(14,2) not null default 0,
  tax_amount     numeric(14,2) not null default 0,
  extra_costs    numeric(14,2) not null default 0,
  total          numeric(14,2) not null default 0,
  paid_amount    numeric(14,2) not null default 0,
  remaining      numeric(14,2) not null default 0,
  payment_status pay_status not null default 'unpaid',
  status         doc_status not null default 'posted',
  note           text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_purchase_inv_supplier on public.purchase_invoices (supplier_id, invoice_date desc);

create table public.purchase_invoice_items (
  id         uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.purchase_invoices(id) on delete cascade,
  product_id uuid not null references public.products(id),
  qty        numeric(14,3) not null check (qty > 0),
  unit_cost  numeric(14,4) not null check (unit_cost >= 0),
  discount   numeric(14,2) not null default 0,
  tax_rate   numeric(5,2)  not null default 0,
  line_total numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_purchase_items_invoice on public.purchase_invoice_items (invoice_id);

create table public.supplier_payments (
  id                uuid primary key default gen_random_uuid(),
  supplier_id       uuid not null references public.suppliers(id),
  invoice_id        uuid references public.purchase_invoices(id),
  amount            numeric(14,2) not null check (amount > 0),
  payment_method_id uuid references public.payment_methods(id),
  paid_at           date not null default current_date,
  ref_no            text,
  attachment_url    text,
  note              text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_supplier_payments_supplier on public.supplier_payments (supplier_id, paid_at desc);

create table public.purchase_returns (
  id          uuid primary key default gen_random_uuid(),
  return_no   text not null unique,
  invoice_id  uuid references public.purchase_invoices(id),
  supplier_id uuid not null references public.suppliers(id),
  branch_id   uuid not null references public.branches(id),
  return_date date not null default current_date,
  total       numeric(14,2) not null default 0,
  status      doc_status not null default 'draft',
  reason      text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.purchase_return_items (
  id         uuid primary key default gen_random_uuid(),
  return_id  uuid not null references public.purchase_returns(id) on delete cascade,
  product_id uuid not null references public.products(id),
  qty        numeric(14,3) not null check (qty > 0),
  unit_cost  numeric(14,4) not null default 0,
  line_total numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ===== طلبات البضاعة والتحويلات =====
create table public.stock_requests (
  id          uuid primary key default gen_random_uuid(),
  request_no  text not null unique,
  branch_id   uuid not null references public.branches(id),
  status      request_status not null default 'new',
  note        text,
  reviewed_by uuid references public.profiles(id),
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_requests_branch_status on public.stock_requests (branch_id, status);

create table public.stock_request_items (
  id            uuid primary key default gen_random_uuid(),
  request_id    uuid not null references public.stock_requests(id) on delete cascade,
  product_id    uuid not null references public.products(id),
  qty_requested numeric(14,3) not null check (qty_requested > 0),
  qty_approved  numeric(14,3) check (qty_approved >= 0),
  note          text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (request_id, product_id)
);

create table public.stock_request_status_log (
  id         bigint generated always as identity primary key,
  request_id uuid not null references public.stock_requests(id) on delete cascade,
  status     text not null,
  changed_by uuid references public.profiles(id) default auth.uid(),
  changed_at timestamptz not null default now(),
  note       text
);

create table public.stock_transfers (
  id                    uuid primary key default gen_random_uuid(),
  transfer_no           text not null unique,
  request_id            uuid references public.stock_requests(id),
  from_branch_id        uuid not null references public.branches(id),
  to_branch_id          uuid not null references public.branches(id),
  transfer_date         date not null default current_date,
  total_wholesale_value numeric(14,2) not null default 0,
  status                transfer_status not null default 'created',
  issued_by             uuid references public.profiles(id),
  received_by           uuid references public.profiles(id),
  received_at           timestamptz,
  note                  text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (from_branch_id <> to_branch_id)
);
create index idx_transfers_to on public.stock_transfers (to_branch_id, status);

create table public.stock_transfer_items (
  id              uuid primary key default gen_random_uuid(),
  transfer_id     uuid not null references public.stock_transfers(id) on delete cascade,
  product_id      uuid not null references public.products(id),
  qty_sent        numeric(14,3) not null check (qty_sent > 0),
  qty_received    numeric(14,3) check (qty_received >= 0),
  wholesale_price numeric(14,2) not null default 0,
  unit_cost       numeric(14,4) not null default 0,
  diff_qty        numeric(14,3) generated always as (qty_sent - coalesce(qty_received, qty_sent)) stored,
  diff_note       text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_transfer_items_transfer on public.stock_transfer_items (transfer_id);

-- ===== المبيعات =====
create table public.shifts (
  id            uuid primary key default gen_random_uuid(),
  branch_id     uuid not null references public.branches(id),
  user_id       uuid not null references public.profiles(id),
  employee_id   uuid references public.employees(id),
  opened_at     timestamptz not null default now(),
  closed_at     timestamptz,
  opening_cash  numeric(14,2) not null default 0,
  total_sales   numeric(14,2) not null default 0,
  cash_sales    numeric(14,2) not null default 0,
  other_sales   numeric(14,2) not null default 0,
  returns_total numeric(14,2) not null default 0,
  expected_cash numeric(14,2),
  actual_cash   numeric(14,2),
  difference    numeric(14,2),
  status        shift_status not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index uq_one_open_shift_per_user on public.shifts (user_id) where status = 'open';
create index idx_shifts_branch on public.shifts (branch_id, opened_at desc);

create table public.sales_invoices (
  id            uuid primary key default gen_random_uuid(),
  invoice_no    text not null unique,
  branch_id     uuid not null references public.branches(id),
  shift_id      uuid references public.shifts(id),
  customer_id   uuid references public.customers(id),
  sold_by       uuid references public.employees(id),
  invoice_date  timestamptz not null default now(),
  subtotal      numeric(14,2) not null default 0,
  discount      numeric(14,2) not null default 0,
  tax_amount    numeric(14,2) not null default 0,
  total         numeric(14,2) not null default 0,
  paid_amount   numeric(14,2) not null default 0,
  change_amount numeric(14,2) not null default 0,
  remaining     numeric(14,2) not null default 0,
  status        sale_status not null default 'completed',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_sales_branch_date on public.sales_invoices (branch_id, invoice_date desc);
create index idx_sales_customer on public.sales_invoices (customer_id);
create index idx_sales_shift on public.sales_invoices (shift_id);

create table public.sales_invoice_items (
  id         uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.sales_invoices(id) on delete cascade,
  product_id uuid not null references public.products(id),
  qty        numeric(14,3) not null check (qty > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  unit_cost  numeric(14,4) not null default 0,     -- لقطة التكلفة وقت البيع
  discount   numeric(14,2) not null default 0,
  tax_rate   numeric(5,2)  not null default 0,
  line_total numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_sales_items_invoice on public.sales_invoice_items (invoice_id);
create index idx_sales_items_product on public.sales_invoice_items (product_id);

create table public.sales_payments (
  id                uuid primary key default gen_random_uuid(),
  invoice_id        uuid not null references public.sales_invoices(id) on delete cascade,
  payment_method_id uuid not null references public.payment_methods(id),
  amount            numeric(14,2) not null check (amount > 0),
  received_amount   numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_sales_payments_invoice on public.sales_payments (invoice_id);

create table public.customer_payments (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers(id),
  invoice_id        uuid references public.sales_invoices(id),
  branch_id         uuid not null references public.branches(id),
  shift_id          uuid references public.shifts(id),
  amount            numeric(14,2) not null check (amount > 0),
  payment_method_id uuid not null references public.payment_methods(id),
  paid_at           date not null default current_date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.sales_returns (
  id               uuid primary key default gen_random_uuid(),
  return_no        text not null unique,
  invoice_id       uuid not null references public.sales_invoices(id),
  branch_id        uuid not null references public.branches(id),
  customer_id      uuid references public.customers(id),
  shift_id         uuid references public.shifts(id),
  return_date      timestamptz not null default now(),
  refund_amount    numeric(14,2) not null default 0,
  refund_method_id uuid references public.payment_methods(id),
  reason           text,
  status           doc_status not null default 'posted',
  approved_by      uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_sales_returns_branch on public.sales_returns (branch_id, return_date desc);

create table public.sales_return_items (
  id              uuid primary key default gen_random_uuid(),
  return_id       uuid not null references public.sales_returns(id) on delete cascade,
  invoice_item_id uuid not null references public.sales_invoice_items(id),
  product_id      uuid not null references public.products(id),
  qty             numeric(14,3) not null check (qty > 0),
  reason          text,
  condition       item_condition not null default 'resalable',
  refund_amount   numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.exchanges (
  id                   uuid primary key default gen_random_uuid(),
  exchange_no          text not null unique,
  original_invoice_id  uuid not null references public.sales_invoices(id),
  branch_id            uuid not null references public.branches(id),
  customer_id          uuid references public.customers(id),
  shift_id             uuid references public.shifts(id),
  returned_total       numeric(14,2) not null default 0,
  new_total            numeric(14,2) not null default 0,
  difference           numeric(14,2) not null default 0,   -- موجب: على العميل / سالب: للعميل
  settlement_method_id uuid references public.payment_methods(id),
  status               doc_status not null default 'posted',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.exchange_items (
  id          uuid primary key default gen_random_uuid(),
  exchange_id uuid not null references public.exchanges(id) on delete cascade,
  direction   exchange_direction not null,
  product_id  uuid not null references public.products(id),
  qty         numeric(14,3) not null check (qty > 0),
  unit_price  numeric(14,2) not null default 0,
  condition   item_condition not null default 'resalable',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ===== المالية =====
create table public.expense_categories (
  id        uuid primary key default gen_random_uuid(),
  name      text not null unique,
  kind      expense_kind not null default 'other',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.expenses (
  id                      uuid primary key default gen_random_uuid(),
  branch_id               uuid not null references public.branches(id),
  category_id             uuid not null references public.expense_categories(id),
  amount                  numeric(14,2) not null check (amount > 0),
  expense_date            date not null default current_date,
  payment_method_id       uuid references public.payment_methods(id),
  responsible_employee_id uuid references public.employees(id),
  shift_id                uuid references public.shifts(id),   -- إن دُفع من صندوق الوردية
  description             text,
  attachment_url          text,
  status                  doc_status not null default 'posted',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_expenses_branch_date on public.expenses (branch_id, expense_date desc);

create table public.income_types (
  id        uuid primary key default gen_random_uuid(),
  name      text not null unique,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.other_incomes (
  id                uuid primary key default gen_random_uuid(),
  income_type_id    uuid not null references public.income_types(id),
  branch_id         uuid not null references public.branches(id),
  amount            numeric(14,2) not null check (amount > 0),
  income_date       date not null default current_date,
  payment_method_id uuid references public.payment_methods(id),
  shift_id          uuid references public.shifts(id),
  description       text,
  attachment_url    text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.cash_transactions (
  id                bigint generated always as identity primary key,
  branch_id         uuid not null references public.branches(id),
  shift_id          uuid references public.shifts(id),
  payment_method_id uuid references public.payment_methods(id),
  tx_type           cash_tx_type not null,
  direction         flow_direction not null,
  amount            numeric(14,2) not null check (amount > 0),
  ref_type          text,
  ref_id            uuid,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_cash_tx_shift on public.cash_transactions (shift_id);
create index idx_cash_tx_branch_date on public.cash_transactions (branch_id, created_at desc);

create table public.branch_settlements (
  id                uuid primary key default gen_random_uuid(),
  branch_id         uuid not null references public.branches(id),
  amount            numeric(14,2) not null check (amount > 0),
  settlement_date   date not null default current_date,
  payment_method_id uuid references public.payment_methods(id),
  ref_no            text,
  note              text,
  attachment_url    text,
  approved_by       uuid references public.profiles(id),
  status            approval_state not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.branch_ledger (
  id         bigint generated always as identity primary key,
  branch_id  uuid not null references public.branches(id),
  entry_type ledger_entry_type not null,
  debit      numeric(14,2) not null default 0 check (debit >= 0),    -- على الفرع (بضاعة مستلمة)
  credit     numeric(14,2) not null default 0 check (credit >= 0),   -- للفرع (تسوية/مرتجع)
  ref_type   text,
  ref_id     uuid,
  entry_date date not null default current_date,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index idx_branch_ledger_branch on public.branch_ledger (branch_id, entry_date desc);

-- ===== الرواتب والعمولات =====
create table public.payroll_periods (
  id     uuid primary key default gen_random_uuid(),
  year   int not null,
  month  int not null check (month between 1 and 12),
  status period_status not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (year, month)
);

create table public.payrolls (
  id                uuid primary key default gen_random_uuid(),
  period_id         uuid not null references public.payroll_periods(id),
  employee_id       uuid not null references public.employees(id),
  branch_id         uuid not null references public.branches(id),
  base_salary       numeric(14,2) not null default 0,
  commission_amount numeric(14,2) not null default 0,
  bonuses           numeric(14,2) not null default 0,
  deductions        numeric(14,2) not null default 0,
  advances          numeric(14,2) not null default 0,
  net_salary        numeric(14,2) generated always as
                      (base_salary + commission_amount + bonuses - deductions - advances) stored,
  status            payroll_status not null default 'draft',
  approved_by       uuid references public.profiles(id),
  paid_at           timestamptz,
  payment_method_id uuid references public.payment_methods(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (period_id, employee_id)
);

create table public.employee_adjustments (
  id          uuid primary key default gen_random_uuid(),
  employee_id uuid not null references public.employees(id),
  adj_type    adjustment_type not null,
  amount      numeric(14,2) not null check (amount > 0),
  adj_date    date not null default current_date,
  reason      text,
  payroll_id  uuid references public.payrolls(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create table public.commissions (
  id             uuid primary key default gen_random_uuid(),
  employee_id    uuid not null references public.employees(id),
  branch_id      uuid not null references public.branches(id),
  period_id      uuid not null references public.payroll_periods(id),
  total_sales    numeric(14,2) not null default 0,
  eligible_sales numeric(14,2) not null default 0,
  rate           numeric(5,2)  not null default 0,
  amount         numeric(14,2) not null default 0,
  status         commission_status not null default 'pending',
  payroll_id     uuid references public.payrolls(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (period_id, employee_id)
);

-- ───────────────────────── 3) دوال مساعدة + Triggers ─────────────────────────

-- تحديث updated_at
create or replace function public.trg_set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

do $$
declare r record;
begin
  for r in
    select c.table_name
    from information_schema.columns c
    join information_schema.tables t
      on t.table_schema = c.table_schema and t.table_name = c.table_name and t.table_type = 'BASE TABLE'
    where c.table_schema = 'public' and c.column_name = 'updated_at'
  loop
    execute format('create trigger set_updated_at before update on public.%I
                    for each row execute function public.trg_set_updated_at()', r.table_name);
  end loop;
end $$;

-- ===== دوال الصلاحيات (تُستخدم في سياسات RLS) =====
create or replace function public.auth_branch_id() returns uuid
language sql stable security definer set search_path = public as $$
  select branch_id from public.profiles where id = auth.uid() and is_active
$$;

create or replace function public.is_super_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p join public.roles r on r.id = p.role_id
    where p.id = auth.uid() and p.is_active and r.code = 'super_admin')
$$;

create or replace function public.sees_all_branches() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles p join public.roles r on r.id = p.role_id
    where p.id = auth.uid() and p.is_active and (r.all_branches or r.code = 'super_admin'))
$$;

create or replace function public.can_access_branch(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_branch is not null and (public.sees_all_branches() or p_branch = public.auth_branch_id())
$$;

create or replace function public.has_permission(p_module text, p_action text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_super_admin() or exists (
    select 1
    from public.profiles p
    join public.role_permissions rp on rp.role_id = p.role_id
    join public.permissions pm on pm.id = rp.permission_id
    where p.id = auth.uid() and p.is_active and pm.module = p_module and pm.action = p_action)
$$;

-- ===== ترقيم المستندات (داخلي) =====
create or replace function public.internal_next_doc_no(p_doc_type text, p_branch uuid) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_year int := extract(year from now())::int;
  v_no int; v_prefix text; v_code text;
begin
  insert into public.document_sequences as ds (doc_type, branch_id, year, prefix, next_no)
  values (p_doc_type, p_branch, v_year,
          case p_doc_type when 'sale' then 'INV' when 'purchase' then 'PUR' when 'request' then 'REQ'
                          when 'transfer' then 'TRF' when 'sreturn' then 'RET' when 'preturn' then 'PRT'
                          when 'exchange' then 'EXC' when 'count' then 'CNT' else upper(left(p_doc_type, 3)) end,
          2)
  on conflict (doc_type, branch_id, year) do update set next_no = ds.next_no + 1
  returning ds.next_no - 1, ds.prefix into v_no, v_prefix;

  select code into v_code from public.branches where id = p_branch;
  return v_prefix || '-' || coalesce(v_code, 'X') || '-' || v_year || '-' || lpad(v_no::text, 6, '0');
end $$;

-- Trigger عام لتعبئة رقم المستند عند الإدخال: trg_set_doc_no('sale','invoice_no')
create or replace function public.trg_set_doc_no() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_col text := tg_argv[1];
  j jsonb := to_jsonb(new);
  v_branch uuid;
begin
  if j ->> v_col is null then
    v_branch := coalesce(j ->> 'branch_id', j ->> 'from_branch_id')::uuid;
    new := jsonb_populate_record(new, jsonb_build_object(v_col, public.internal_next_doc_no(tg_argv[0], v_branch)));
  end if;
  return new;
end $$;

create trigger doc_no before insert on public.sales_invoices    for each row execute function public.trg_set_doc_no('sale','invoice_no');
create trigger doc_no before insert on public.purchase_invoices for each row execute function public.trg_set_doc_no('purchase','invoice_no');
create trigger doc_no before insert on public.stock_requests    for each row execute function public.trg_set_doc_no('request','request_no');
create trigger doc_no before insert on public.stock_transfers   for each row execute function public.trg_set_doc_no('transfer','transfer_no');
create trigger doc_no before insert on public.sales_returns     for each row execute function public.trg_set_doc_no('sreturn','return_no');
create trigger doc_no before insert on public.purchase_returns  for each row execute function public.trg_set_doc_no('preturn','return_no');
create trigger doc_no before insert on public.exchanges         for each row execute function public.trg_set_doc_no('exchange','exchange_no');
create trigger doc_no before insert on public.stock_counts      for each row execute function public.trg_set_doc_no('count','count_no');

-- ===== الإشعارات (داخلي) =====
create or replace function public.internal_notify(
  p_type text, p_title text, p_body text, p_ref_table text, p_ref_id uuid, p_branch uuid, p_roles text[])
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.notifications (type, title, body, ref_table, ref_id, branch_id, role_id)
  select p_type, p_title, p_body, p_ref_table, p_ref_id, p_branch, r.id
  from public.roles r where r.code = any (p_roles);
end $$;

-- ===== تطبيق حركة المخزون على الأرصدة =====
create or replace function public.trg_stock_movement_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_old_qty numeric; v_old_avg numeric; v_new_avg numeric; v_new_qty numeric;
  v_min numeric; v_name text;
begin
  insert into public.stock_balances (branch_id, product_id) values (new.branch_id, new.product_id)
  on conflict do nothing;

  select qty_on_hand, avg_cost into v_old_qty, v_old_avg
  from public.stock_balances where branch_id = new.branch_id and product_id = new.product_id for update;

  v_new_qty := v_old_qty + new.qty_in - new.qty_out;
  if v_new_qty < 0 then
    raise exception 'INSUFFICIENT_STOCK: product %, branch %', new.product_id, new.branch_id;
  end if;

  v_new_avg := v_old_avg;
  if new.qty_in > 0 and new.movement_type in ('purchase','transfer_in','opening') and new.unit_cost > 0 then
    v_new_avg := ((v_old_qty * v_old_avg) + (new.qty_in * new.unit_cost)) / (v_old_qty + new.qty_in);
  end if;

  update public.stock_balances
     set qty_on_hand = v_new_qty, avg_cost = v_new_avg, updated_at = now()
   where branch_id = new.branch_id and product_id = new.product_id;

  -- تنبيه انخفاض المخزون عند عبور الحد الأدنى
  if new.qty_out > 0 then
    select min_stock, name into v_min, v_name from public.products where id = new.product_id;
    if v_min > 0 and v_old_qty > v_min and v_new_qty <= v_min then
      perform public.internal_notify('low_stock', 'انخفاض مخزون: ' || v_name,
        'الكمية الحالية ' || v_new_qty || ' (الحد الأدنى ' || v_min || ')',
        'products', new.product_id, new.branch_id, array['warehouse_manager','head_office','branch_manager']);
    end if;
  end if;
  return new;
end $$;

create trigger apply_movement after insert on public.stock_movements
  for each row execute function public.trg_stock_movement_apply();

-- منع تعديل/حذف حركات المخزون (دفتر غير قابل للتغيير)
create or replace function public.trg_immutable() returns trigger
language plpgsql as $$
begin
  raise exception 'IMMUTABLE_LEDGER: % on % is not allowed', tg_op, tg_table_name;
end $$;
create trigger immutable before update or delete on public.stock_movements for each row execute function public.trg_immutable();
create trigger immutable before update or delete on public.cash_transactions for each row execute function public.trg_immutable();
create trigger immutable before update or delete on public.branch_ledger for each row execute function public.trg_immutable();
create trigger immutable before update or delete on public.audit_logs for each row execute function public.trg_immutable();

-- ===== التالف اليدوي ينقص المخزون =====
create or replace function public.trg_damaged_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_cost numeric;
begin
  if new.source_type = 'manual' then
    select avg_cost into v_cost from public.stock_balances
     where branch_id = new.branch_id and product_id = new.product_id;
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id, note)
    values (new.branch_id, new.product_id, 'damage', new.qty, coalesce(v_cost, 0), 'damaged_items', new.id, new.reason);
  end if;
  return new;
end $$;
create trigger apply_damage after insert on public.damaged_items
  for each row execute function public.trg_damaged_apply();
-- تكلفة التالف تُعبّأ تلقائياً إن لم تُرسل
create or replace function public.trg_damaged_cost() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.unit_cost = 0 then
    select avg_cost into new.unit_cost from public.stock_balances
     where branch_id = new.branch_id and product_id = new.product_id;
    new.unit_cost := coalesce(new.unit_cost, 0);
  end if;
  return new;
end $$;
create trigger damage_cost before insert on public.damaged_items
  for each row execute function public.trg_damaged_cost();

-- ===== دفعات الموردين تحدّث الفاتورة =====
create or replace function public.trg_supplier_payment_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_inv public.purchase_invoices%rowtype;
begin
  if new.invoice_id is not null then
    select * into v_inv from public.purchase_invoices where id = new.invoice_id for update;
    if not found or v_inv.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
    if v_inv.supplier_id <> new.supplier_id then raise exception 'SUPPLIER_MISMATCH'; end if;
    if new.amount > v_inv.remaining then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
    update public.purchase_invoices
       set paid_amount = paid_amount + new.amount,
           remaining = total - (paid_amount + new.amount),
           payment_status = (case when total - (paid_amount + new.amount) <= 0 then 'paid'
                                  else 'partial' end)::pay_status
     where id = new.invoice_id;
  end if;
  return new;
end $$;
create trigger apply_payment after insert on public.supplier_payments
  for each row execute function public.trg_supplier_payment_apply();

-- ===== تحصيل العملاء يحدّث الفاتورة والصندوق =====
create or replace function public.trg_customer_payment_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_inv public.sales_invoices%rowtype;
begin
  if new.invoice_id is not null then
    select * into v_inv from public.sales_invoices where id = new.invoice_id for update;
    if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
    if new.amount > v_inv.remaining then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
    update public.sales_invoices
       set paid_amount = paid_amount + new.amount,
           remaining = remaining - new.amount
     where id = new.invoice_id;
  end if;
  insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (new.branch_id, new.shift_id, new.payment_method_id, 'collection', 'in', new.amount, 'customer_payments', new.id);
  return new;
end $$;
create trigger apply_payment after insert on public.customer_payments
  for each row execute function public.trg_customer_payment_apply();

-- ===== المصروفات والإيرادات تُسجَّل في دفتر الصندوق =====
create or replace function public.trg_expense_cash() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (new.branch_id, new.shift_id, new.payment_method_id, 'expense', 'out', new.amount, 'expenses', new.id);
  return new;
end $$;
create trigger cash_entry after insert on public.expenses
  for each row execute function public.trg_expense_cash();

create or replace function public.trg_income_cash() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (new.branch_id, new.shift_id, new.payment_method_id, 'income', 'in', new.amount, 'other_incomes', new.id);
  return new;
end $$;
create trigger cash_entry after insert on public.other_incomes
  for each row execute function public.trg_income_cash();

-- ===== تسوية الفرع: عند الاعتماد تُقيَّد في حساب الفرع =====
create or replace function public.trg_settlement_apply() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' and (tg_op = 'INSERT' or old.status is distinct from 'approved') then
    if auth.uid() is not null and not public.has_permission('branch_accounts', 'approve') then
      raise exception 'FORBIDDEN: approve settlement';
    end if;
    new.approved_by := coalesce(auth.uid(), new.approved_by);
    insert into public.branch_ledger (branch_id, entry_type, credit, ref_type, ref_id, entry_date)
    values (new.branch_id, 'settlement', new.amount, 'branch_settlements', new.id, new.settlement_date);
  end if;
  return new;
end $$;
create trigger apply_settlement before insert or update on public.branch_settlements
  for each row execute function public.trg_settlement_apply();
-- ملاحظة: القيد في branch_ledger يُنشأ داخل BEFORE trigger؛ ref_id يشير لصف موجود لأن id له قيمة افتراضية.

-- ===== سجل حالات الطلب + إشعارات =====
create or replace function public.trg_request_events() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or old.status is distinct from new.status then
    insert into public.stock_request_status_log (request_id, status) values (new.id, new.status::text);
  end if;
  if tg_op = 'INSERT' then
    perform public.internal_notify('new_request', 'طلب بضاعة جديد', 'طلب رقم ' || new.request_no,
      'stock_requests', new.id, new.branch_id, array['warehouse_manager','head_office']);
  elsif old.status is distinct from new.status and new.status in ('approved','partially_approved','rejected') then
    perform public.internal_notify('request_decision', 'تم البتّ في طلبكم رقم ' || new.request_no,
      'الحالة الجديدة: ' || new.status::text, 'stock_requests', new.id, new.branch_id, array['branch_manager']);
  end if;
  return new;
end $$;
create trigger request_events after insert or update of status on public.stock_requests
  for each row execute function public.trg_request_events();

-- ===== سجل العمليات (Audit) =====
create or replace function public.trg_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end;
begin
  if tg_op = 'UPDATE' and v_old - 'updated_at' = v_new - 'updated_at' then
    return new;
  end if;
  insert into public.audit_logs (user_id, module, action, table_name, record_id, old_data, new_data)
  values (auth.uid(), tg_argv[0], lower(tg_op), tg_table_name,
          nullif(coalesce(v_new ->> 'id', v_old ->> 'id'), '')::uuid, v_old, v_new);
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

do $$
declare r record;
begin
  for r in select * from (values
    ('sales_invoices','sales'), ('purchase_invoices','purchases'), ('stock_transfers','transfers'),
    ('stock_requests','requests'), ('stock_counts','stock_counts'), ('expenses','expenses'),
    ('other_incomes','income'), ('branch_settlements','branch_accounts'), ('payrolls','payroll'),
    ('employee_adjustments','payroll'), ('employees','employees'), ('profiles','users'),
    ('role_permissions','roles'), ('roles','roles'), ('products','products'),
    ('sales_returns','returns'), ('exchanges','exchanges'), ('damaged_items','damaged'),
    ('settings','settings'), ('shifts','shifts'), ('customers','customers'), ('suppliers','suppliers')
  ) as t(tbl, module)
  loop
    execute format('create trigger audit after insert or update or delete on public.%I
                    for each row execute function public.trg_audit(%L)', r.tbl, r.module);
  end loop;
end $$;

-- ───────────────────────── 4) دوال العمليات (RPC) ─────────────────────────
-- تُستدعى من الواجهة: supabase.rpc('fn_create_sale', { p: {...} })
-- كل دالة تعمل داخل معاملة واحدة (كل شيء أو لا شيء).

-- ===== فتح وردية =====
create or replace function public.fn_open_shift(p_opening_cash numeric default 0) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_prof public.profiles%rowtype; v_id uuid;
begin
  if not public.has_permission('shifts','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_prof from public.profiles where id = auth.uid() and is_active;
  if not found then raise exception 'NO_PROFILE'; end if;
  if exists (select 1 from public.shifts where user_id = auth.uid() and status = 'open') then
    raise exception 'SHIFT_ALREADY_OPEN';
  end if;
  insert into public.shifts (branch_id, user_id, employee_id, opening_cash)
  values (v_prof.branch_id, v_prof.id, v_prof.employee_id, coalesce(p_opening_cash, 0))
  returning id into v_id;
  return v_id;
end $$;

-- ===== إغلاق وردية =====
create or replace function public.fn_close_shift(p_shift uuid, p_actual_cash numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.shifts%rowtype;
  v_total numeric; v_cash_sales numeric; v_other numeric; v_returns numeric; v_net_cash numeric; v_expected numeric;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found then raise exception 'SHIFT_NOT_FOUND'; end if;
  if s.status <> 'open' then raise exception 'SHIFT_NOT_OPEN'; end if;
  if s.user_id <> auth.uid() and not public.has_permission('shifts','approve') then raise exception 'FORBIDDEN'; end if;
  if p_actual_cash is null or p_actual_cash < 0 then raise exception 'INVALID_ACTUAL_CASH'; end if;

  select coalesce(sum(total), 0) into v_total
    from public.sales_invoices where shift_id = s.id and status <> 'cancelled';

  select coalesce(sum(sp.amount) filter (where pm.is_cash), 0),
         coalesce(sum(sp.amount) filter (where not pm.is_cash), 0)
    into v_cash_sales, v_other
    from public.sales_payments sp
    join public.sales_invoices si on si.id = sp.invoice_id
    join public.payment_methods pm on pm.id = sp.payment_method_id
   where si.shift_id = s.id and si.status <> 'cancelled';

  select coalesce(sum(refund_amount), 0) into v_returns
    from public.sales_returns where shift_id = s.id and status = 'posted';

  select coalesce(sum(case when ct.direction = 'in' then ct.amount else -ct.amount end), 0) into v_net_cash
    from public.cash_transactions ct
    join public.payment_methods pm on pm.id = ct.payment_method_id
   where ct.shift_id = s.id and pm.is_cash;

  v_expected := s.opening_cash + v_net_cash;

  update public.shifts
     set closed_at = now(), status = 'closed',
         total_sales = v_total, cash_sales = v_cash_sales, other_sales = v_other, returns_total = v_returns,
         expected_cash = v_expected, actual_cash = p_actual_cash, difference = p_actual_cash - v_expected
   where id = s.id;

  return jsonb_build_object('shift_id', s.id, 'total_sales', v_total, 'cash_sales', v_cash_sales,
    'other_sales', v_other, 'returns_total', v_returns, 'expected_cash', v_expected,
    'actual_cash', p_actual_cash, 'difference', p_actual_cash - v_expected);
end $$;

-- ===== إنشاء فاتورة بيع (POS) =====
-- p = {
--   customer_id?, discount?,                       -- خصم على مستوى الفاتورة
--   items:    [{product_id, qty, unit_price?, discount?}],
--   payments: [{payment_method_id, amount, received_amount?}]
-- }
-- الضريبة تُحسب غير شاملة (تُضاف فوق السعر) حسب نسبة ضريبة المنتج.
create or replace function public.fn_create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_shift public.shifts%rowtype;
  v_prof public.profiles%rowtype;
  v_inv uuid; v_inv_no text;
  it jsonb; pay jsonb;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_subtotal numeric := 0; v_discount numeric := 0; v_taxtotal numeric := 0;
  v_header_disc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_total numeric; v_paid numeric := 0; v_received numeric := 0; v_amt numeric; v_recv numeric;
  v_customer uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_change numeric; v_remaining numeric;
begin
  if not public.has_permission('pos','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_shift from public.shifts where user_id = v_uid and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  select * into v_prof from public.profiles where id = v_uid;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_CART'; end if;
  if v_header_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;

  insert into public.sales_invoices (branch_id, shift_id, customer_id, sold_by)
  values (v_shift.branch_id, v_shift.id, v_customer, v_prof.employee_id)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND: %', it ->> 'product_id'; end if;

    v_qty   := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_disc  := coalesce((it ->> 'discount')::numeric, 0);
    v_rate  := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net   := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    v_tax   := round(v_net * v_rate / 100, 2);

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total)
    values (v_inv, v_prod.id, v_qty, v_price, v_bal.avg_cost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_bal.avg_cost, 'sales_invoices', v_inv);

    v_subtotal := v_subtotal + v_qty * v_price;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := v_subtotal - v_discount + v_taxtotal;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;

  for pay in select * from jsonb_array_elements(coalesce(p -> 'payments', '[]'::jsonb)) loop
    v_amt  := (pay ->> 'amount')::numeric;
    v_recv := coalesce((pay ->> 'received_amount')::numeric, v_amt);
    if v_amt is null or v_amt <= 0 then raise exception 'INVALID_PAYMENT'; end if;
    insert into public.sales_payments (invoice_id, payment_method_id, amount, received_amount)
    values (v_inv, (pay ->> 'payment_method_id')::uuid, v_amt, v_recv);
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_shift.branch_id, v_shift.id, (pay ->> 'payment_method_id')::uuid, 'sale', 'in', v_amt, 'sales_invoices', v_inv);
    v_paid := v_paid + v_amt;
    v_received := v_received + v_recv;
  end loop;

  if v_paid > v_total then raise exception 'OVERPAID'; end if;
  v_remaining := v_total - v_paid;
  if v_remaining > 0 and v_customer is null then raise exception 'CUSTOMER_REQUIRED_FOR_CREDIT'; end if;
  v_change := greatest(v_received - v_paid, 0);

  update public.sales_invoices
     set subtotal = v_subtotal, discount = v_discount, tax_amount = v_taxtotal, total = v_total,
         paid_amount = v_paid, change_amount = v_change, remaining = v_remaining
   where id = v_inv;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'change', v_change, 'remaining', v_remaining);
end $$;

-- ===== ترحيل فاتورة شراء (إنشاء + ترحيل) =====
-- p = { supplier_id, branch_id, invoice_date?, discount?, extra_costs?, note?,
--       paid_amount?, payment_method_id?,
--       items: [{product_id, qty, unit_cost, discount?, tax_rate?}] }
create or replace function public.fn_post_purchase(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := (p ->> 'branch_id')::uuid;
  v_supplier uuid := (p ->> 'supplier_id')::uuid;
  v_inv uuid; v_inv_no text; it jsonb;
  v_hdisc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_extra numeric := coalesce((p ->> 'extra_costs')::numeric, 0);
  v_paid  numeric := coalesce((p ->> 'paid_amount')::numeric, 0);
  v_qty numeric; v_cost numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sum_net numeric := 0; v_subtotal numeric := 0; v_ldisc numeric := 0; v_taxtotal numeric := 0;
  v_alloc numeric; v_landed numeric; v_total numeric;
begin
  if not public.has_permission('purchases','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_INVOICE'; end if;

  -- تمريرة أولى: مجموع صافي البنود لتوزيع التكاليف الإضافية
  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_sum_net := v_sum_net + (it ->> 'qty')::numeric * (it ->> 'unit_cost')::numeric
                 - coalesce((it ->> 'discount')::numeric, 0);
  end loop;
  v_alloc := v_extra - v_hdisc;

  insert into public.purchase_invoices (supplier_id, branch_id, invoice_date, note, status)
  values (v_supplier, v_branch, coalesce((p ->> 'invoice_date')::date, current_date), p ->> 'note', 'posted')
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty  := (it ->> 'qty')::numeric;
    v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := coalesce((it ->> 'discount')::numeric, 0);
    v_rate := coalesce((it ->> 'tax_rate')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    v_net := v_qty * v_cost - v_disc;
    v_tax := round(v_net * v_rate / 100, 2);
    v_landed := case when v_sum_net > 0
                     then (v_net + v_alloc * v_net / v_sum_net) / v_qty
                     else v_cost end;
    v_landed := greatest(v_landed, 0);

    insert into public.purchase_invoice_items (invoice_id, product_id, qty, unit_cost, discount, tax_rate, line_total)
    values (v_inv, (it ->> 'product_id')::uuid, v_qty, v_cost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
    values (v_branch, (it ->> 'product_id')::uuid, 'purchase', v_qty, v_landed, 'purchase_invoices', v_inv);

    update public.products set cost_price = round(v_landed, 2) where id = (it ->> 'product_id')::uuid;

    v_subtotal := v_subtotal + v_qty * v_cost;
    v_ldisc := v_ldisc + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_ldisc := v_ldisc + v_hdisc;
  v_total := v_subtotal - v_ldisc + v_taxtotal + v_extra;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  if v_paid < 0 or v_paid > v_total then raise exception 'INVALID_PAID_AMOUNT'; end if;

  update public.purchase_invoices
     set subtotal = v_subtotal, discount = v_ldisc, tax_amount = v_taxtotal, extra_costs = v_extra,
         total = v_total, paid_amount = 0, remaining = v_total, payment_status = 'unpaid'
   where id = v_inv;

  if v_paid > 0 then   -- الـ trigger يحدّث المدفوع والمتبقي
    insert into public.supplier_payments (supplier_id, invoice_id, amount, payment_method_id)
    values (v_supplier, v_inv, v_paid, nullif(p ->> 'payment_method_id', '')::uuid);
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'remaining', v_total - v_paid);
end $$;

-- ===== اعتماد طلب بضاعة =====
-- p_items = [{item_id, qty_approved}]  (اتركه null لاعتماد كل الكميات المطلوبة)
create or replace function public.fn_approve_request(p_request uuid, p_items jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  r public.stock_requests%rowtype; i public.stock_request_items%rowtype;
  v_qty numeric; v_tot_req numeric := 0; v_tot_app numeric := 0; v_status request_status;
begin
  if not public.has_permission('requests','approve') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.stock_requests where id = p_request for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if r.status not in ('new','under_review') then raise exception 'INVALID_STATUS: %', r.status; end if;

  for i in select * from public.stock_request_items where request_id = p_request loop
    if p_items is null then
      v_qty := i.qty_requested;
    else
      v_qty := coalesce((select (e ->> 'qty_approved')::numeric
                           from jsonb_array_elements(p_items) e
                          where (e ->> 'item_id')::uuid = i.id limit 1), 0);
    end if;
    if v_qty < 0 or v_qty > i.qty_requested then raise exception 'INVALID_APPROVED_QTY'; end if;
    update public.stock_request_items set qty_approved = v_qty where id = i.id;
    v_tot_req := v_tot_req + i.qty_requested;
    v_tot_app := v_tot_app + v_qty;
  end loop;

  v_status := case when v_tot_app = 0 then 'rejected'
                   when v_tot_app < v_tot_req then 'partially_approved'
                   else 'approved' end;
  update public.stock_requests
     set status = v_status, approved_by = auth.uid(), approved_at = now(),
         reviewed_by = coalesce(reviewed_by, auth.uid())
   where id = p_request;
  return v_status::text;
end $$;

-- ===== إنشاء تحويل (حجز الكميات) =====
-- p = { from_branch_id, to_branch_id, request_id?, note?, items: [{product_id, qty}] }
create or replace function public.fn_create_transfer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_from uuid := (p ->> 'from_branch_id')::uuid; v_to uuid := (p ->> 'to_branch_id')::uuid;
  v_id uuid; v_no text; it jsonb; v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_total numeric := 0;
begin
  if not public.has_permission('transfers','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_from) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_from = v_to then raise exception 'SAME_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_TRANSFER'; end if;

  insert into public.stock_transfers (request_id, from_branch_id, to_branch_id, note, status)
  values (nullif(p ->> 'request_id', '')::uuid, v_from, v_to, p ->> 'note', 'created')
  returning id, transfer_no into v_id, v_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    select * into v_bal from public.stock_balances where branch_id = v_from and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;
    update public.stock_balances set qty_reserved = qty_reserved + v_qty, updated_at = now()
     where branch_id = v_from and product_id = v_prod.id;
    insert into public.stock_transfer_items (transfer_id, product_id, qty_sent, wholesale_price, unit_cost)
    values (v_id, v_prod.id, v_qty, v_prod.wholesale_price, v_bal.avg_cost);
    v_total := v_total + v_qty * v_prod.wholesale_price;
  end loop;

  update public.stock_transfers set total_wholesale_value = v_total where id = v_id;
  return jsonb_build_object('id', v_id, 'transfer_no', v_no, 'total_wholesale_value', v_total);
end $$;

-- ===== صرف التحويل (خصم من المخزن الرئيسي) =====
create or replace function public.fn_issue_transfer(p_transfer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers%rowtype; i public.stock_transfer_items%rowtype;
begin
  if not public.has_permission('transfers','approve') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.stock_transfers where id = p_transfer for update;
  if not found then raise exception 'TRANSFER_NOT_FOUND'; end if;
  if t.status <> 'created' then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.from_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  for i in select * from public.stock_transfer_items where transfer_id = t.id loop
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (t.from_branch_id, i.product_id, 'transfer_out', i.qty_sent, i.unit_cost, 'stock_transfers', t.id);
    update public.stock_balances set qty_reserved = greatest(qty_reserved - i.qty_sent, 0), updated_at = now()
     where branch_id = t.from_branch_id and product_id = i.product_id;
  end loop;

  update public.stock_transfers set status = 'issued', issued_by = auth.uid() where id = t.id;
  if t.request_id is not null then
    update public.stock_requests set status = 'issued'
     where id = t.request_id and status in ('approved','partially_approved');
  end if;
  perform public.internal_notify('transfer_arriving', 'تحويل بضاعة في الطريق إليكم',
    'تحويل رقم ' || t.transfer_no, 'stock_transfers', t.id, t.to_branch_id, array['branch_manager']);
end $$;

-- ===== تحويل قيد النقل =====
create or replace function public.fn_set_transfer_in_transit(p_transfer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers%rowtype;
begin
  if not public.has_permission('transfers','update') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.stock_transfers where id = p_transfer for update;
  if not found or t.status <> 'issued' then raise exception 'INVALID_STATUS'; end if;
  if not public.can_access_branch(t.from_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  update public.stock_transfers set status = 'in_transit' where id = t.id;
  if t.request_id is not null then
    update public.stock_requests set status = 'in_transit' where id = t.request_id and status = 'issued';
  end if;
end $$;

-- ===== استلام التحويل (الفرع يؤكد الكميات الفعلية) =====
-- p_items = [{item_id, qty_received, diff_note?}]  (null = استلام كامل)
create or replace function public.fn_receive_transfer(p_transfer uuid, p_items jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  t public.stock_transfers%rowtype; i public.stock_transfer_items%rowtype;
  v_rec numeric; v_note text; v_goods numeric := 0; v_has_diff boolean := false; v_status transfer_status;
begin
  if not public.has_permission('transfers','update') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.stock_transfers where id = p_transfer for update;
  if not found then raise exception 'TRANSFER_NOT_FOUND'; end if;
  if t.status not in ('issued','in_transit') then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.to_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  for i in select * from public.stock_transfer_items where transfer_id = t.id loop
    v_rec := i.qty_sent; v_note := null;
    if p_items is not null then
      select (e ->> 'qty_received')::numeric, e ->> 'diff_note' into v_rec, v_note
        from jsonb_array_elements(p_items) e where (e ->> 'item_id')::uuid = i.id limit 1;
      v_rec := coalesce(v_rec, i.qty_sent);
    end if;
    if v_rec < 0 or v_rec > i.qty_sent then raise exception 'INVALID_RECEIVED_QTY'; end if;
    if v_rec <> i.qty_sent then v_has_diff := true; end if;

    update public.stock_transfer_items set qty_received = v_rec, diff_note = v_note where id = i.id;
    if v_rec > 0 then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (t.to_branch_id, i.product_id, 'transfer_in', v_rec, i.unit_cost, 'stock_transfers', t.id);
    end if;
    v_goods := v_goods + v_rec * i.wholesale_price;
  end loop;

  if v_goods > 0 then
    insert into public.branch_ledger (branch_id, entry_type, debit, ref_type, ref_id)
    values (t.to_branch_id, 'goods_received', v_goods, 'stock_transfers', t.id);
  end if;

  v_status := case when v_has_diff then 'has_difference' else 'received' end;
  update public.stock_transfers set status = v_status, received_by = auth.uid(), received_at = now() where id = t.id;
  if t.request_id is not null then
    update public.stock_requests set status = 'received'
     where id = t.request_id and status in ('issued','in_transit');
  end if;
  if v_has_diff then
    perform public.internal_notify('receive_difference', 'اختلاف في استلام تحويل ' || t.transfer_no,
      'الكميات المستلمة تختلف عن المرسلة', 'stock_transfers', t.id, t.to_branch_id,
      array['warehouse_manager','head_office']);
  end if;
  return v_status::text;
end $$;

-- ===== مرتجع مبيعات =====
-- p = { invoice_id, refund_method_id, reason?, items: [{invoice_item_id, qty, condition?, reason?}] }
create or replace function public.fn_post_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ret uuid; v_ret_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_qty numeric; v_prev numeric; v_amt numeric; v_total numeric := 0; v_cond item_condition;
  v_method uuid := nullif(p ->> 'refund_method_id', '')::uuid; v_all boolean;
begin
  if not public.has_permission('returns','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.sales_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_shift from public.shifts where user_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_RETURN'; end if;

  insert into public.sales_returns (invoice_id, branch_id, customer_id, shift_id, refund_method_id, reason, status, approved_by)
  values (v_inv.id, v_inv.branch_id, v_inv.customer_id, v_shift.id, v_method, p ->> 'reason', 'posted', auth.uid())
  returning id, return_no into v_ret, v_ret_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into ii from public.sales_invoice_items
     where id = (it ->> 'invoice_item_id')::uuid and invoice_id = v_inv.id;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;

    select coalesce(sum(sri.qty), 0) into v_prev
      from public.sales_return_items sri join public.sales_returns sr on sr.id = sri.return_id
     where sri.invoice_item_id = ii.id and sr.status = 'posted';
    if v_prev + v_qty > ii.qty then raise exception 'RETURN_EXCEEDS_SOLD'; end if;

    v_amt  := round(ii.line_total / ii.qty * v_qty, 2);
    v_cond := coalesce(nullif(it ->> 'condition', ''), 'resalable')::item_condition;

    insert into public.sales_return_items (return_id, invoice_item_id, product_id, qty, reason, condition, refund_amount)
    values (v_ret, ii.id, ii.product_id, v_qty, it ->> 'reason', v_cond, v_amt);

    if v_cond = 'resalable' then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (v_inv.branch_id, ii.product_id, 'sale_return', v_qty, ii.unit_cost, 'sales_returns', v_ret);
    else
      insert into public.damaged_items (branch_id, product_id, qty, unit_cost, reason, source_type, source_id)
      values (v_inv.branch_id, ii.product_id, v_qty, ii.unit_cost, coalesce(it ->> 'reason', p ->> 'reason'), 'sales_return', v_ret);
    end if;
    v_total := v_total + v_amt;
  end loop;

  update public.sales_returns set refund_amount = v_total where id = v_ret;

  if v_total > 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'refund', 'out', v_total, 'sales_returns', v_ret);
  end if;

  select not exists (
    select 1 from public.sales_invoice_items sii
     where sii.invoice_id = v_inv.id
       and sii.qty > coalesce((select sum(sri.qty)
                                 from public.sales_return_items sri
                                 join public.sales_returns sr on sr.id = sri.return_id
                                where sri.invoice_item_id = sii.id and sr.status = 'posted'), 0))
    into v_all;
  update public.sales_invoices
     set status = (case when v_all then 'returned' else 'partially_returned' end)::sale_status
   where id = v_inv.id;

  return jsonb_build_object('id', v_ret, 'return_no', v_ret_no, 'refund_amount', v_total);
end $$;

-- ===== بدء جرد (يعبّئ الكميات المسجلة بالنظام) =====
create or replace function public.fn_start_stock_count(p_branch uuid, p_note text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.has_permission('stock_counts','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(p_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  insert into public.stock_counts (branch_id, status, started_at, note)
  values (p_branch, 'in_progress', now(), p_note) returning id into v_id;
  insert into public.stock_count_items (count_id, product_id, system_qty)
  select v_id, product_id, qty_on_hand from public.stock_balances where branch_id = p_branch;
  return v_id;
end $$;

-- ===== اعتماد الجرد (توليد حركات التسوية) =====
create or replace function public.fn_approve_stock_count(p_count uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.stock_counts%rowtype; i public.stock_count_items%rowtype;
  v_cost numeric; v_net_value numeric := 0; v_n int := 0; v_sys numeric;
begin
  if not public.has_permission('stock_counts','approve') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.stock_counts where id = p_count for update;
  if not found then raise exception 'COUNT_NOT_FOUND'; end if;
  if c.status <> 'in_progress' then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if exists (select 1 from public.stock_count_items where count_id = c.id and actual_qty is null) then
    raise exception 'COUNT_INCOMPLETE';
  end if;

  for i in select * from public.stock_count_items where count_id = c.id loop
    select qty_on_hand, avg_cost into v_sys, v_cost from public.stock_balances
     where branch_id = c.branch_id and product_id = i.product_id;
    v_cost := coalesce(v_cost, 0);
    -- الفرق الفعلي مقابل الرصيد الحالي (قد يكون تغيّر أثناء الجرد)
    if i.actual_qty <> coalesce(v_sys, 0) then
      if i.actual_qty > coalesce(v_sys, 0) then
        insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id, note)
        values (c.branch_id, i.product_id, 'count_adjustment', i.actual_qty - coalesce(v_sys, 0), v_cost, 'stock_counts', c.id, i.reason);
      else
        insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id, note)
        values (c.branch_id, i.product_id, 'count_adjustment', coalesce(v_sys, 0) - i.actual_qty, v_cost, 'stock_counts', c.id, i.reason);
      end if;
      v_n := v_n + 1;
    end if;
    update public.stock_count_items set diff_value = round((i.actual_qty - i.system_qty) * v_cost, 2) where id = i.id;
    v_net_value := v_net_value + (i.actual_qty - i.system_qty) * v_cost;
  end loop;

  update public.stock_counts set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = c.id;
  return jsonb_build_object('count_id', c.id, 'adjusted_items', v_n, 'net_diff_value', round(v_net_value, 2));
end $$;

-- ───────────────────────── 5) RLS (الأمان) ─────────────────────────
do $$
declare r record;
begin
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', r.tablename);
  end loop;
end $$;

-- دالة مساعدة لإنشاء السياسات (تُحذف في نهاية هذا القسم)
create or replace function public._pol(p_table text, p_name text, p_cmd text,
                                       p_using text default null, p_check text default null)
returns void language plpgsql as $$
begin
  execute format('create policy %I on public.%I for %s to authenticated %s %s',
    p_name, p_table, p_cmd,
    case when p_using is not null then 'using (' || p_using || ')' else '' end,
    case when p_check is not null then 'with check (' || p_check || ')' else '' end);
end $$;

-- A) جداول مرجعية: قراءة لكل مستخدم مسجل، كتابة حسب صلاحية القسم
do $do$
declare r record;
begin
  for r in select * from (values
      ('categories','categories'), ('units','settings'), ('tax_rates','taxes'), ('products','products'),
      ('payment_methods','cashbox'), ('expense_categories','expenses'), ('income_types','income'),
      ('branches','branches'), ('roles','roles'), ('permissions','roles'), ('role_permissions','roles'),
      ('settings','settings'), ('company_profile','settings')
    ) as t(tbl, m)
  loop
    perform public._pol(r.tbl, 'sel', 'select', 'true');
    perform public._pol(r.tbl, 'ins', 'insert', null, format('public.has_permission(%L,%L)', r.m, 'create'));
    perform public._pol(r.tbl, 'upd', 'update', format('public.has_permission(%L,%L)', r.m, 'update'),
                                                  format('public.has_permission(%L,%L)', r.m, 'update'));
    perform public._pol(r.tbl, 'del', 'delete', format('public.has_permission(%L,%L)', r.m, 'delete'));
  end loop;
end $do$;

-- B) جداول محدودة بالفرع: القراءة حسب (الفرع + الصلاحية)
do $do$
declare r record;
begin
  for r in select * from (values
    ('stock_balances',     'branch_id', $e$public.has_permission('inventory','view') or public.has_permission('pos','view')$e$),
    ('stock_movements',    'branch_id', $e$public.has_permission('inventory','view')$e$),
    ('stock_counts',       'branch_id', $e$public.has_permission('stock_counts','view')$e$),
    ('damaged_items',      'branch_id', $e$public.has_permission('damaged','view')$e$),
    ('purchase_invoices',  'branch_id', $e$public.has_permission('purchases','view')$e$),
    ('purchase_returns',   'branch_id', $e$public.has_permission('purchases','view')$e$),
    ('stock_requests',     'branch_id', $e$public.has_permission('requests','view')$e$),
    ('shifts',             'branch_id', $e$public.has_permission('shifts','view') or user_id = auth.uid()$e$),
    ('sales_invoices',     'branch_id', $e$public.has_permission('sales','view') or public.has_permission('pos','view')$e$),
    ('customer_payments',  'branch_id', $e$public.has_permission('customers','view')$e$),
    ('sales_returns',      'branch_id', $e$public.has_permission('returns','view')$e$),
    ('exchanges',          'branch_id', $e$public.has_permission('exchanges','view')$e$),
    ('expenses',           'branch_id', $e$public.has_permission('expenses','view')$e$),
    ('other_incomes',      'branch_id', $e$public.has_permission('income','view')$e$),
    ('cash_transactions',  'branch_id', $e$public.has_permission('cashbox','view')$e$),
    ('branch_settlements', 'branch_id', $e$public.has_permission('branch_accounts','view')$e$),
    ('branch_ledger',      'branch_id', $e$public.has_permission('branch_accounts','view')$e$),
    ('payrolls',           'branch_id', $e$public.has_permission('payroll','view')$e$),
    ('commissions',        'branch_id', $e$public.has_permission('commissions','view')$e$),
    ('employees',          'branch_id', $e$public.has_permission('employees','view')
                                         or id = (select employee_id from public.profiles where id = auth.uid())$e$)
  ) as t(tbl, col, expr)
  loop
    perform public._pol(r.tbl, 'sel', 'select', format('public.can_access_branch(%I) and (%s)', r.col, r.expr));
  end loop;
end $do$;

-- التحويلات: يراها الفرع المرسل والمستلم
select public._pol('stock_transfers', 'sel', 'select',
  $e$(public.can_access_branch(from_branch_id) or public.can_access_branch(to_branch_id))
     and public.has_permission('transfers','view')$e$);

-- C) الجداول التابعة: تُقرأ إذا كان السجل الأب مرئياً (RLS الأب يُطبَّق تلقائياً)
do $do$
declare r record;
begin
  for r in select * from (values
    ('purchase_invoice_items','invoice_id','purchase_invoices'), ('purchase_return_items','return_id','purchase_returns'),
    ('stock_request_items','request_id','stock_requests'), ('stock_request_status_log','request_id','stock_requests'),
    ('stock_transfer_items','transfer_id','stock_transfers'), ('stock_count_items','count_id','stock_counts'),
    ('sales_invoice_items','invoice_id','sales_invoices'), ('sales_payments','invoice_id','sales_invoices'),
    ('sales_return_items','return_id','sales_returns'), ('exchange_items','exchange_id','exchanges')
  ) as t(child, fk, parent)
  loop
    perform public._pol(r.child, 'sel', 'select',
      format('exists (select 1 from public.%I p where p.id = %I)', r.parent, r.fk));
  end loop;
end $do$;

-- D) كتابة مباشرة مسموحة (باقي العمليات الحرجة تمر عبر دوال fn_* فقط)
-- المصروفات والإيرادات
select public._pol('expenses', 'ins', 'insert', null,
  $e$public.has_permission('expenses','create') and public.can_access_branch(branch_id)$e$);
select public._pol('expenses', 'upd', 'update',
  $e$public.has_permission('expenses','update') and public.can_access_branch(branch_id)$e$,
  $e$public.has_permission('expenses','update') and public.can_access_branch(branch_id)$e$);
select public._pol('other_incomes', 'ins', 'insert', null,
  $e$public.has_permission('income','create') and public.can_access_branch(branch_id)$e$);
select public._pol('other_incomes', 'upd', 'update',
  $e$public.has_permission('income','update') and public.can_access_branch(branch_id)$e$,
  $e$public.has_permission('income','update') and public.can_access_branch(branch_id)$e$);

-- تسويات الفروع (الاعتماد يتحقق منه الـ trigger بصلاحية approve)
select public._pol('branch_settlements', 'ins', 'insert', null,
  $e$public.has_permission('branch_accounts','create') and public.can_access_branch(branch_id)$e$);
select public._pol('branch_settlements', 'upd', 'update',
  $e$public.has_permission('branch_accounts','update') and public.can_access_branch(branch_id) and status = 'pending'$e$,
  $e$public.has_permission('branch_accounts','update') and public.can_access_branch(branch_id)$e$);

-- التالف اليدوي وتحصيل العملاء
select public._pol('damaged_items', 'ins', 'insert', null,
  $e$public.has_permission('damaged','create') and public.can_access_branch(branch_id) and source_type = 'manual'$e$);
select public._pol('customer_payments', 'ins', 'insert', null,
  $e$public.has_permission('customers','update') and public.can_access_branch(branch_id)$e$);

-- طلبات البضاعة: الفرع ينشئ ويعدّل طالما الحالة "جديد"
select public._pol('stock_requests', 'ins', 'insert', null,
  $e$public.has_permission('requests','create') and public.can_access_branch(branch_id) and status = 'new'$e$);
select public._pol('stock_requests', 'upd', 'update',
  $e$public.has_permission('requests','update') and public.can_access_branch(branch_id) and status = 'new'$e$,
  $e$public.has_permission('requests','update') and public.can_access_branch(branch_id) and status = 'new'$e$);
select public._pol('stock_request_items', 'ins', 'insert', null,
  $e$public.has_permission('requests','create')
     and exists (select 1 from public.stock_requests r where r.id = request_id and r.status = 'new')$e$);
select public._pol('stock_request_items', 'upd', 'update',
  $e$public.has_permission('requests','update')
     and exists (select 1 from public.stock_requests r where r.id = request_id and r.status = 'new')$e$,
  $e$exists (select 1 from public.stock_requests r where r.id = request_id and r.status = 'new')$e$);
select public._pol('stock_request_items', 'del', 'delete',
  $e$public.has_permission('requests','update')
     and exists (select 1 from public.stock_requests r where r.id = request_id and r.status = 'new')$e$);

-- الجرد: تعديل الكميات الفعلية أثناء الجرد فقط
select public._pol('stock_count_items', 'upd', 'update',
  $e$public.has_permission('stock_counts','update')
     and exists (select 1 from public.stock_counts c where c.id = count_id and c.status = 'in_progress')$e$,
  $e$exists (select 1 from public.stock_counts c where c.id = count_id and c.status = 'in_progress')$e$);

-- الموردون والعملاء
select public._pol('suppliers', 'sel', 'select', $e$public.has_permission('suppliers','view') or public.has_permission('purchases','view')$e$);
select public._pol('suppliers', 'ins', 'insert', null, $e$public.has_permission('suppliers','create')$e$);
select public._pol('suppliers', 'upd', 'update', $e$public.has_permission('suppliers','update')$e$, $e$public.has_permission('suppliers','update')$e$);
select public._pol('customers', 'sel', 'select', $e$public.has_permission('customers','view') or public.has_permission('pos','create')$e$);
select public._pol('customers', 'ins', 'insert', null, $e$public.has_permission('customers','create') or public.has_permission('pos','create')$e$);
select public._pol('customers', 'upd', 'update', $e$public.has_permission('customers','update')$e$, $e$public.has_permission('customers','update')$e$);
select public._pol('supplier_payments', 'sel', 'select', $e$public.has_permission('suppliers','view') or public.has_permission('purchases','view')$e$);
select public._pol('supplier_payments', 'ins', 'insert', null, $e$public.has_permission('purchases','update')$e$);

-- مرتجعات المشتريات (مسودات فقط؛ ترحيلها بدالة لاحقة)
select public._pol('purchase_returns', 'ins', 'insert', null,
  $e$public.has_permission('purchases','create') and public.can_access_branch(branch_id) and status = 'draft'$e$);
select public._pol('purchase_returns', 'upd', 'update',
  $e$public.has_permission('purchases','update') and public.can_access_branch(branch_id) and status = 'draft'$e$,
  $e$public.can_access_branch(branch_id) and status = 'draft'$e$);
select public._pol('purchase_return_items', 'ins', 'insert', null,
  $e$public.has_permission('purchases','create')
     and exists (select 1 from public.purchase_returns r where r.id = return_id and r.status = 'draft')$e$);

-- الموظفون والرواتب
select public._pol('employees', 'ins', 'insert', null,
  $e$public.has_permission('employees','create') and public.can_access_branch(branch_id)$e$);
select public._pol('employees', 'upd', 'update',
  $e$public.has_permission('employees','update') and public.can_access_branch(branch_id)$e$,
  $e$public.has_permission('employees','update') and public.can_access_branch(branch_id)$e$);
select public._pol('payroll_periods', 'sel', 'select', $e$public.has_permission('payroll','view')$e$);
select public._pol('payroll_periods', 'ins', 'insert', null, $e$public.has_permission('payroll','create')$e$);
select public._pol('payroll_periods', 'upd', 'update', $e$public.has_permission('payroll','update')$e$, $e$public.has_permission('payroll','update')$e$);
select public._pol('payrolls', 'ins', 'insert', null, $e$public.has_permission('payroll','create') and public.can_access_branch(branch_id)$e$);
select public._pol('payrolls', 'upd', 'update',
  $e$public.has_permission('payroll','update') and public.can_access_branch(branch_id)$e$,
  $e$public.has_permission('payroll','update') and public.can_access_branch(branch_id)$e$);
select public._pol('employee_adjustments', 'sel', 'select', $e$public.has_permission('payroll','view') or public.has_permission('employees','view')$e$);
select public._pol('employee_adjustments', 'ins', 'insert', null, $e$public.has_permission('payroll','create')$e$);
select public._pol('employee_adjustments', 'upd', 'update', $e$public.has_permission('payroll','update')$e$, $e$public.has_permission('payroll','update')$e$);
select public._pol('commissions', 'ins', 'insert', null, $e$public.has_permission('commissions','create') and public.can_access_branch(branch_id)$e$);
select public._pol('commissions', 'upd', 'update',
  $e$public.has_permission('commissions','update') and public.can_access_branch(branch_id)$e$,
  $e$public.has_permission('commissions','update') and public.can_access_branch(branch_id)$e$);

-- المستخدمون
select public._pol('profiles', 'sel', 'select', $e$id = auth.uid() or public.has_permission('users','view')$e$);
select public._pol('profiles', 'ins', 'insert', null, $e$public.has_permission('users','create')$e$);
select public._pol('profiles', 'upd', 'update', $e$public.has_permission('users','update')$e$, $e$public.has_permission('users','update')$e$);

-- سجل العمليات والإشعارات وطلبات الاعتماد
select public._pol('audit_logs', 'sel', 'select', $e$public.has_permission('audit','view')$e$);
select public._pol('notifications', 'sel', 'select',
  $e$user_id = auth.uid()
     or (role_id = (select role_id from public.profiles where id = auth.uid())
         and (branch_id is null or public.can_access_branch(branch_id)))
     or (user_id is null and role_id is null and branch_id = public.auth_branch_id())$e$);
select public._pol('notifications', 'upd', 'update',
  $e$user_id = auth.uid()
     or (role_id = (select role_id from public.profiles where id = auth.uid())
         and (branch_id is null or public.can_access_branch(branch_id)))$e$,
  $e$true$e$);
select public._pol('approval_requests', 'sel', 'select', $e$requested_by = auth.uid() or public.has_permission('settings','approve')$e$);
select public._pol('approval_requests', 'ins', 'insert', null, $e$requested_by = auth.uid()$e$);
select public._pol('approval_requests', 'upd', 'update', $e$public.has_permission('settings','approve')$e$, $e$public.has_permission('settings','approve')$e$);

drop function public._pol(text, text, text, text, text);
-- ملاحظة: document_sequences بلا سياسات عمداً (لا وصول إلا من الدوال).
-- ملاحظة: sales_*، stock_movements، cash_transactions، branch_ledger لا تقبل كتابة مباشرة، فقط عبر fn_*.

-- ───────────────────────── 6) Views للتقارير ولوحة التحكم ─────────────────────────
-- security_invoker: تُطبَّق سياسات RLS الخاصة بالمستخدم الذي يستعلم من الـ View.

create view public.v_stock_status with (security_invoker = true) as
select sb.branch_id, b.name as branch_name, sb.product_id, p.name as product_name, p.barcode, p.sku,
       p.category_id, sb.qty_on_hand, sb.qty_reserved, sb.qty_on_hand - sb.qty_reserved as qty_available,
       sb.avg_cost, round(sb.qty_on_hand * sb.avg_cost, 2) as stock_value,
       p.min_stock, (p.min_stock > 0 and sb.qty_on_hand <= p.min_stock) as is_low, (sb.qty_on_hand = 0) as is_out
from public.stock_balances sb
join public.products p on p.id = sb.product_id
join public.branches b on b.id = sb.branch_id;

create view public.v_low_stock with (security_invoker = true) as
select * from public.v_stock_status where is_low or is_out;

create view public.v_sales_daily with (security_invoker = true) as
select branch_id, invoice_date::date as day, count(*) as invoices_count,
       sum(subtotal) as subtotal, sum(discount) as discount, sum(tax_amount) as tax, sum(total) as total
from public.sales_invoices where status <> 'cancelled'
group by branch_id, invoice_date::date;

create view public.v_top_products with (security_invoker = true) as
select si.branch_id, sii.product_id, p.name as product_name,
       sum(sii.qty) as qty_sold, sum(sii.line_total) as revenue,
       sum(sii.line_total - sii.qty * sii.unit_cost) as gross_margin
from public.sales_invoice_items sii
join public.sales_invoices si on si.id = sii.invoice_id and si.status <> 'cancelled'
join public.products p on p.id = sii.product_id
group by si.branch_id, sii.product_id, p.name;

create view public.v_sales_by_employee with (security_invoker = true) as
select si.branch_id, si.sold_by as employee_id, e.full_name,
       date_trunc('month', si.invoice_date)::date as month,
       count(*) as invoices_count, sum(si.total) as total_sales
from public.sales_invoices si
left join public.employees e on e.id = si.sold_by
where si.status <> 'cancelled'
group by si.branch_id, si.sold_by, e.full_name, date_trunc('month', si.invoice_date);

create view public.v_supplier_balance with (security_invoker = true) as
select t.*, t.opening_balance + t.total_purchases - t.total_paid - t.total_returns as balance
from (
  select s.id as supplier_id, s.name, s.phone, s.opening_balance,
    coalesce((select sum(total) from public.purchase_invoices pi where pi.supplier_id = s.id and pi.status = 'posted'), 0) as total_purchases,
    coalesce((select sum(amount) from public.supplier_payments sp where sp.supplier_id = s.id), 0) as total_paid,
    coalesce((select sum(total) from public.purchase_returns pr where pr.supplier_id = s.id and pr.status = 'posted'), 0) as total_returns
  from public.suppliers s) t;

create view public.v_customer_balance with (security_invoker = true) as
select c.id as customer_id, c.name, c.phone, c.opening_balance,
  coalesce(x.total_sales, 0) as total_sales, coalesce(x.total_paid, 0) as total_paid,
  c.opening_balance + coalesce(x.due, 0) as balance_due
from public.customers c
left join (
  select customer_id, sum(total) as total_sales, sum(paid_amount) as total_paid, sum(remaining) as due
  from public.sales_invoices where status <> 'cancelled' and customer_id is not null group by customer_id) x
  on x.customer_id = c.id;

-- رصيد الفرع مع الإدارة: موجب = على الفرع للإدارة
create view public.v_branch_balance with (security_invoker = true) as
select b.id as branch_id, b.name as branch_name,
       coalesce(sum(l.debit), 0) as goods_received, coalesce(sum(l.credit), 0) as settled,
       coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0) as balance
from public.branches b
left join public.branch_ledger l on l.branch_id = b.id
where b.type = 'branch'
group by b.id, b.name;

-- الأرباح والخسائر لكل فرع وشهر
-- ملاحظات: المرتجعات بقيمة المبلغ المسترد (شاملة الضريبة)، والتكلفة = متوسط التكلفة وقت البيع.
create view public.v_branch_pnl with (security_invoker = true) as
select t.*,
       t.gross_sales - t.discounts - t.returns_value as net_sales,
       (t.gross_sales - t.discounts - t.returns_value) - t.cogs as gross_profit,
       (t.gross_sales - t.discounts - t.returns_value) - t.cogs - t.total_expenses + t.other_income as net_profit
from (
  with sales as (
    select branch_id, date_trunc('month', invoice_date)::date as month,
           sum(subtotal) as gross_sales, sum(discount) as discounts, sum(tax_amount) as sales_tax
    from public.sales_invoices where status <> 'cancelled' group by 1, 2),
  cogs as (
    select si.branch_id, date_trunc('month', si.invoice_date)::date as month, sum(sii.qty * sii.unit_cost) as cogs
    from public.sales_invoice_items sii join public.sales_invoices si on si.id = sii.invoice_id
    where si.status <> 'cancelled' group by 1, 2),
  rets as (
    select branch_id, date_trunc('month', return_date)::date as month, sum(refund_amount) as returns_value
    from public.sales_returns where status = 'posted' group by 1, 2),
  retcost as (
    select sr.branch_id, date_trunc('month', sr.return_date)::date as month, sum(sri.qty * sii.unit_cost) as returned_cost
    from public.sales_return_items sri
    join public.sales_returns sr on sr.id = sri.return_id
    join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
    where sr.status = 'posted' and sri.condition = 'resalable' group by 1, 2),
  exp as (
    select e.branch_id, date_trunc('month', e.expense_date)::date as month,
           sum(e.amount) filter (where c.kind = 'salary')      as salaries,
           sum(e.amount) filter (where c.kind = 'commission')  as commissions,
           sum(e.amount) filter (where c.kind = 'rent')        as rent,
           sum(e.amount) filter (where c.kind = 'electricity') as electricity,
           sum(e.amount) filter (where c.kind = 'water')       as water,
           sum(e.amount) filter (where c.kind = 'internet')    as internet,
           sum(e.amount) filter (where c.kind = 'other')       as other_expenses,
           sum(e.amount) as total_expenses
    from public.expenses e join public.expense_categories c on c.id = e.category_id
    where e.status = 'posted' group by 1, 2),
  inc as (
    select branch_id, date_trunc('month', income_date)::date as month, sum(amount) as other_income
    from public.other_incomes group by 1, 2),
  keys as (
    select branch_id, month from sales union select branch_id, month from rets
    union select branch_id, month from exp union select branch_id, month from inc)
  select k.branch_id, k.month,
         coalesce(s.gross_sales, 0) as gross_sales, coalesce(s.discounts, 0) as discounts,
         coalesce(s.sales_tax, 0) as sales_tax, coalesce(r.returns_value, 0) as returns_value,
         coalesce(c.cogs, 0) - coalesce(rc.returned_cost, 0) as cogs,
         coalesce(x.salaries, 0) as salaries, coalesce(x.commissions, 0) as commissions,
         coalesce(x.rent, 0) as rent, coalesce(x.electricity, 0) as electricity, coalesce(x.water, 0) as water,
         coalesce(x.internet, 0) as internet, coalesce(x.other_expenses, 0) as other_expenses,
         coalesce(x.total_expenses, 0) as total_expenses, coalesce(i.other_income, 0) as other_income
  from keys k
  left join sales s   on s.branch_id = k.branch_id and s.month = k.month
  left join cogs c    on c.branch_id = k.branch_id and c.month = k.month
  left join rets r    on r.branch_id = k.branch_id and r.month = k.month
  left join retcost rc on rc.branch_id = k.branch_id and rc.month = k.month
  left join exp x     on x.branch_id = k.branch_id and x.month = k.month
  left join inc i     on i.branch_id = k.branch_id and i.month = k.month
) t;

-- مؤشرات لوحة التحكم لكل فرع
-- ملاحظة: "اليوم/الشهر" حسب منطقة توقيت قاعدة البيانات (UTC افتراضياً في Supabase).
-- لضبطها: alter database postgres set timezone to 'Asia/Riyadh';  (غيّرها لمنطقتكم)
create view public.v_dashboard_kpis with (security_invoker = true) as
select b.id as branch_id, b.name as branch_name, b.type,
  coalesce((select sum(total) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled'
            and s.invoice_date >= date_trunc('day', now())), 0) as sales_today,
  coalesce((select sum(total) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled'
            and s.invoice_date >= date_trunc('month', now())), 0) as sales_month,
  coalesce((select sum(total) from public.purchase_invoices pi where pi.branch_id = b.id and pi.status = 'posted'
            and pi.invoice_date >= date_trunc('month', now())::date), 0) as purchases_month,
  coalesce((select sum(amount) from public.expenses e where e.branch_id = b.id and e.status = 'posted'
            and e.expense_date >= date_trunc('month', now())::date), 0) as expenses_month,
  coalesce((select sum(qty_on_hand * avg_cost) from public.stock_balances sb where sb.branch_id = b.id), 0) as stock_value,
  coalesce((select sum(remaining) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled'), 0) as customers_due,
  coalesce((select sum(debit - credit) from public.branch_ledger l where l.branch_id = b.id), 0) as branch_balance
from public.branches b
where b.is_active;

-- ───────────────────────── 7) Storage + Realtime + الصلاحيات التنفيذية ─────────────────────────
insert into storage.buckets (id, name, public) values
  ('product-images', 'product-images', true),
  ('attachments',    'attachments',    false)
on conflict (id) do nothing;

create policy "product_images_read"   on storage.objects for select to authenticated
  using (bucket_id = 'product-images');
create policy "product_images_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'product-images' and public.has_permission('products','update'));
create policy "product_images_update" on storage.objects for update to authenticated
  using (bucket_id = 'product-images' and public.has_permission('products','update'));
create policy "product_images_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'product-images' and public.has_permission('products','update'));
create policy "attachments_all" on storage.objects for all to authenticated
  using (bucket_id = 'attachments') with check (bucket_id = 'attachments');

do $$
begin
  alter publication supabase_realtime add table
    public.stock_balances, public.stock_requests, public.stock_transfers, public.notifications;
exception when others then
  raise notice 'تعذّر تفعيل Realtime تلقائياً (%). فعّله من Database > Replication.', sqlerrm;
end $$;

-- صلاحيات تنفيذ الدوال: الدوال الداخلية مغلقة، ودوال fn_* للمستخدمين المسجلين فقط
revoke all on function public.internal_next_doc_no(text, uuid) from public, anon, authenticated;
revoke all on function public.internal_notify(text, text, text, text, uuid, uuid, text[]) from public, anon, authenticated;

do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and (p.proname like 'fn\_%' or p.proname in ('auth_branch_id','is_super_admin','sees_all_branches','can_access_branch','has_permission'))
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;

-- ───────────────────────── البيانات الأولية (Seed) ─────────────────────────
-- الأدوار
insert into public.roles (code, name, description, is_system, all_branches) values
  ('super_admin',       'مدير النظام',     'صلاحيات كاملة',                         true,  true),
  ('head_office',       'الإدارة الرئيسية', 'إدارة كل الفروع والمخزن',                true,  true),
  ('accountant',        'المحاسب',         'الحسابات والمالية والتقارير',            true,  true),
  ('warehouse_manager', 'مدير المخزن',     'المخزن الرئيسي والطلبات والتحويلات',     true,  true),
  ('branch_manager',    'مدير الفرع',      'إدارة فرع واحد',                         true,  false),
  ('sales_staff',       'موظف المبيعات',   'نقطة البيع والوردية',                    true,  false)
on conflict (code) do nothing;

-- كتالوج الصلاحيات: الأقسام × الإجراءات
insert into public.permissions (module, action)
select m, a
from unnest(array['dashboard','products','categories','inventory','requests','transfers','stock_counts','damaged',
                  'suppliers','purchases','pos','sales','customers','returns','exchanges','shifts',
                  'expenses','income','cashbox','branch_accounts','taxes','profit_loss',
                  'employees','payroll','commissions','reports','branches','users','roles','audit','settings']) as m
cross join unnest(array['view','create','update','delete','print','export','approve','cancel']) as a
on conflict do nothing;

-- مدير النظام والإدارة الرئيسية: كل الصلاحيات
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r cross join public.permissions p
where r.code in ('super_admin','head_office')
on conflict do nothing;

-- المحاسب
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on (
     (p.module in ('dashboard','products','inventory','requests','transfers','stock_counts','damaged','sales',
                   'customers','returns','exchanges','shifts','branches','employees','reports')
        and p.action in ('view','print','export'))
  or (p.module in ('expenses','income','cashbox','branch_accounts','taxes','profit_loss','payroll',
                   'commissions','purchases','suppliers')
        and p.action in ('view','create','update','print','export','approve','cancel')))
where r.code = 'accountant'
on conflict do nothing;

-- مدير المخزن
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on (
     (p.module in ('products','categories','inventory','requests','transfers','stock_counts','damaged','suppliers','purchases')
        and p.action in ('view','create','update','print','export','approve'))
  or (p.module in ('dashboard','reports','branches','branch_accounts') and p.action in ('view','print','export')))
where r.code = 'warehouse_manager'
on conflict do nothing;

-- مدير الفرع
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on (
     (p.module in ('dashboard','products','inventory','sales','reports','cashbox','branch_accounts','profit_loss',
                   'employees','commissions') and p.action in ('view','print','export'))
  or (p.module in ('pos','customers','returns','exchanges','shifts','requests','damaged','stock_counts','expenses','income')
        and p.action in ('view','create','update','print'))
  or (p.module = 'returns' and p.action = 'approve')
  or (p.module = 'shifts'  and p.action = 'approve')
  or (p.module = 'transfers' and p.action in ('view','update')))
where r.code = 'branch_manager'
on conflict do nothing;

-- موظف المبيعات
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r
join (values ('products','view'), ('pos','view'), ('pos','create'), ('sales','view'), ('sales','print'),
             ('customers','view'), ('customers','create'), ('returns','view'), ('returns','create'),
             ('shifts','view'), ('shifts','create')) v(m, a) on true
join public.permissions p on p.module = v.m and p.action = v.a
where r.code = 'sales_staff'
on conflict do nothing;

-- المخزن الرئيسي (موقع المخزون المركزي)
insert into public.branches (code, name, type) values ('MAIN', 'المخزن الرئيسي', 'main_warehouse')
on conflict (code) do nothing;

insert into public.company_profile (name, invoice_footer)
select 'هاشم للطيب والعطور', 'شكراً لتسوقكم معنا'
where not exists (select 1 from public.company_profile);

insert into public.units (name, abbreviation) values ('قطعة','قطعة'), ('علبة','علبة'), ('مل','مل'), ('جرام','جم')
on conflict (name) do nothing;

insert into public.categories (name, sort_order) values ('العطور',1), ('البخور',2), ('المرشات',3), ('البكسات',4)
on conflict (name) do nothing;

insert into public.payment_methods (name, type, is_cash)
select * from (values ('نقدي','cash'::payment_method_type,true),
                      ('تحويل','transfer'::payment_method_type,false),
                      ('حساب بنكي','bank'::payment_method_type,false)) v(name,type,is_cash)
where not exists (select 1 from public.payment_methods);

insert into public.tax_rates (name, rate, applies_to)
select 'بدون ضريبة', 0, 'both' where not exists (select 1 from public.tax_rates);
-- أضف نسبة الضريبة الفعلية من شاشة الضرائب ثم اربطها بالمنتجات.

insert into public.expense_categories (name, kind) values
  ('رواتب','salary'), ('إيجارات','rent'), ('كهرباء','electricity'), ('ماء','water'),
  ('إنترنت','internet'), ('عمولات الموظفين','commission'), ('مصروفات تشغيلية أخرى','other')
on conflict (name) do nothing;

insert into public.income_types (name) values ('إيرادات أخرى') on conflict (name) do nothing;

insert into public.settings (key, value) values
  ('commission.mode',     '{"basis":"net_sales","type":"flat"}'),
  ('invoice.print',       '{"paper":"80mm"}'),
  ('sales.allow_credit',  '{"value":true}'),
  ('inventory.allow_negative', '{"value":false}')
on conflict do nothing;

-- ===================================================================
--  إنشاء أول مدير للنظام (نفّذ يدوياً بعد إنشاء مستخدم من Authentication > Users):
--
--  insert into public.profiles (id, branch_id, role_id, username, full_name)
--  select '<ضع هنا UUID المستخدم>', b.id, r.id, 'admin', 'مدير النظام'
--  from public.branches b, public.roles r
--  where b.type = 'main_warehouse' and r.code = 'super_admin';
--
--  تسجيل الدخول باسم المستخدم أو الهاتف: Supabase Auth يعتمد البريد، لذا أنشئ لكل
--  مستخدم بريداً داخلياً مثل  username@hashim.local  وحوّل اسم المستخدم إليه في الواجهة.
-- ===================================================================


-- ###################### 2) 20260101000100_patch_01.sql ######################
-- تصحيح مطلوب للواجهات: علاقة created_by في طلبات البضاعة (تُستخدم لعرض "من أنشأ الطلب")
-- شغّله مرة واحدة بعد ملف hashim_erp_schema.sql
alter table public.stock_requests
  add constraint fk_requests_created_by
  foreign key (created_by) references public.profiles(id) on delete set null;


-- ###################### 3) 20260101000200_patch_02.sql ######################
-- =====================================================================
--  تصحيح 02: الدوال الناقصة لإكمال الصفحات
--  شغّله بعد hashim_erp_schema.sql و supabase_patch_01.sql
--  يضيف: الاستبدال، مرتجع الشراء، العمولات، الرواتب (حساب/اعتماد/صرف)
-- =====================================================================

-- ───────── 1) تتبّع بند الفاتورة في الاستبدال + منع تجاوز الكمية المباعة ─────────
alter table public.exchange_items
  add column if not exists invoice_item_id uuid references public.sales_invoice_items(id);

-- مجموع ما أُرجع من بند فاتورة عبر المرتجعات والاستبدالات لا يتجاوز المباع
create or replace function public.trg_check_returned_qty() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_sold numeric; v_prev numeric;
begin
  if new.invoice_item_id is null then return new; end if;
  if tg_table_name = 'exchange_items' then
    if new.direction <> 'returned' then return new; end if;
  end if;

  select qty into v_sold from public.sales_invoice_items where id = new.invoice_item_id;
  select
    coalesce((select sum(sri.qty) from public.sales_return_items sri
                join public.sales_returns sr on sr.id = sri.return_id
               where sri.invoice_item_id = new.invoice_item_id and sr.status = 'posted'), 0)
  + coalesce((select sum(ei.qty) from public.exchange_items ei
                join public.exchanges ex on ex.id = ei.exchange_id
               where ei.invoice_item_id = new.invoice_item_id and ei.direction = 'returned' and ex.status = 'posted'), 0)
  into v_prev;

  -- في جدول sales_return_items الصف الجديد غير محسوب بعد (BEFORE INSERT)
  if v_prev + new.qty > v_sold then raise exception 'RETURN_EXCEEDS_SOLD'; end if;
  return new;
end $$;

drop trigger if exists check_returned_qty on public.exchange_items;
create trigger check_returned_qty before insert on public.exchange_items
  for each row execute function public.trg_check_returned_qty();
drop trigger if exists check_returned_qty on public.sales_return_items;
create trigger check_returned_qty before insert on public.sales_return_items
  for each row execute function public.trg_check_returned_qty();

-- ───────── 2) الاستبدال ─────────
-- p = { invoice_id, settlement_method_id?, note?,
--       returned: [{invoice_item_id, qty, condition?}],
--       given:    [{product_id, qty, unit_price?}] }
-- difference > 0 : على العميل يدفعه | < 0 : يُرد للعميل
create or replace function public.fn_post_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ex uuid; v_ex_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_rate numeric; v_line numeric; v_cond item_condition;
  v_ret_total numeric := 0; v_new_total numeric := 0; v_diff numeric;
  v_method uuid := nullif(p ->> 'settlement_method_id', '')::uuid;
begin
  if not public.has_permission('exchanges','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.sales_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_shift from public.shifts where user_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  if jsonb_array_length(coalesce(p -> 'returned', '[]'::jsonb)) = 0
     or jsonb_array_length(coalesce(p -> 'given', '[]'::jsonb)) = 0 then
    raise exception 'EXCHANGE_NEEDS_BOTH_SIDES';
  end if;

  insert into public.exchanges (original_invoice_id, branch_id, customer_id, shift_id, settlement_method_id, status)
  values (v_inv.id, v_inv.branch_id, v_inv.customer_id, v_shift.id, v_method, 'posted')
  returning id, exchange_no into v_ex, v_ex_no;

  -- المنتجات المُرجَعة
  for it in select * from jsonb_array_elements(p -> 'returned') loop
    select * into ii from public.sales_invoice_items
     where id = (it ->> 'invoice_item_id')::uuid and invoice_id = v_inv.id;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_cond := coalesce(nullif(it ->> 'condition', ''), 'resalable')::item_condition;
    v_line := round(ii.line_total / ii.qty * v_qty, 2);

    insert into public.exchange_items (exchange_id, direction, product_id, qty, unit_price, condition, invoice_item_id)
    values (v_ex, 'returned', ii.product_id, v_qty, round(ii.line_total / ii.qty, 2), v_cond, ii.id);

    if v_cond = 'resalable' then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (v_inv.branch_id, ii.product_id, 'exchange_in', v_qty, ii.unit_cost, 'exchanges', v_ex);
    else
      insert into public.damaged_items (branch_id, product_id, qty, unit_cost, reason, source_type, source_id)
      values (v_inv.branch_id, ii.product_id, v_qty, ii.unit_cost, 'استبدال - تالف', 'sales_return', v_ex);
    end if;
    v_ret_total := v_ret_total + v_line;
  end loop;

  -- المنتجات البديلة
  for it in select * from jsonb_array_elements(p -> 'given') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_rate := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);

    select * into v_bal from public.stock_balances
     where branch_id = v_inv.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    insert into public.exchange_items (exchange_id, direction, product_id, qty, unit_price, condition)
    values (v_ex, 'given', v_prod.id, v_qty, v_price, 'resalable');
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_inv.branch_id, v_prod.id, 'exchange_out', v_qty, v_bal.avg_cost, 'exchanges', v_ex);

    v_new_total := v_new_total + v_qty * v_price + round(v_qty * v_price * v_rate / 100, 2);
  end loop;

  v_ret_total := round(v_ret_total, 2); v_new_total := round(v_new_total, 2);
  v_diff := v_new_total - v_ret_total;

  update public.exchanges set returned_total = v_ret_total, new_total = v_new_total, difference = v_diff where id = v_ex;

  if v_diff > 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'sale', 'in', v_diff, 'exchanges', v_ex);
  elsif v_diff < 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'refund', 'out', abs(v_diff), 'exchanges', v_ex);
  end if;

  update public.sales_invoices set status = 'partially_returned' where id = v_inv.id and status = 'completed';

  return jsonb_build_object('id', v_ex, 'exchange_no', v_ex_no, 'returned_total', v_ret_total,
                            'new_total', v_new_total, 'difference', v_diff);
end $$;

-- ───────── 3) مرتجع مشتريات (ترحيل مباشر) ─────────
-- p = { invoice_id, reason?, items: [{product_id, qty}] }
create or replace function public.fn_post_purchase_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.purchase_invoices%rowtype; v_ret uuid; v_no text; it jsonb;
  v_pi public.purchase_invoice_items%rowtype; v_qty numeric; v_prev numeric; v_cost numeric;
  v_total numeric := 0;
begin
  if not public.has_permission('purchases','update') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.purchase_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_RETURN'; end if;

  insert into public.purchase_returns (invoice_id, supplier_id, branch_id, reason, status)
  values (v_inv.id, v_inv.supplier_id, v_inv.branch_id, p ->> 'reason', 'posted')
  returning id, return_no into v_ret, v_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_pi from public.purchase_invoice_items
     where invoice_id = v_inv.id and product_id = (it ->> 'product_id')::uuid;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;

    select coalesce(sum(pri.qty), 0) into v_prev
      from public.purchase_return_items pri join public.purchase_returns pr on pr.id = pri.return_id
     where pr.invoice_id = v_inv.id and pri.product_id = v_pi.product_id and pr.status = 'posted';
    if v_prev + v_qty > v_pi.qty then raise exception 'RETURN_EXCEEDS_SOLD'; end if;

    v_cost := round(v_pi.line_total / v_pi.qty, 4);   -- شاملاً الضريبة والخصم
    insert into public.purchase_return_items (return_id, product_id, qty, unit_cost, line_total)
    values (v_ret, v_pi.product_id, v_qty, v_cost, round(v_cost * v_qty, 2));

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_inv.branch_id, v_pi.product_id, 'purchase_return', v_qty, v_cost, 'purchase_returns', v_ret);
    v_total := v_total + round(v_cost * v_qty, 2);
  end loop;

  update public.purchase_returns set total = v_total where id = v_ret;
  return jsonb_build_object('id', v_ret, 'return_no', v_no, 'total', v_total);
end $$;

-- ───────── 4) العمولات ─────────
-- العمولة = (مبيعات الموظف الصافية بعد المرتجعات) × نسبة عمولته
-- الأساس يُضبط من settings: commission.mode => {"basis":"net_sales"} أو {"basis":"total"}
create or replace function public.fn_calculate_commissions(p_period uuid) returns int
language plpgsql security definer set search_path = public as $$
declare
  per public.payroll_periods%rowtype; v_from date; v_to date; v_basis text; e record; v_n int := 0;
  v_total numeric; v_net numeric; v_ret numeric; v_elig numeric;
begin
  if not public.has_permission('commissions','create') then raise exception 'FORBIDDEN'; end if;
  select * into per from public.payroll_periods where id = p_period;
  if not found then raise exception 'PERIOD_NOT_FOUND'; end if;
  v_from := make_date(per.year, per.month, 1);
  v_to := (v_from + interval '1 month')::date;
  select coalesce(value ->> 'basis', 'net_sales') into v_basis from public.settings where key = 'commission.mode' limit 1;
  v_basis := coalesce(v_basis, 'net_sales');

  for e in select * from public.employees where status = 'active' and commission_rate > 0 loop
    select coalesce(sum(total), 0), coalesce(sum(subtotal - discount), 0) into v_total, v_net
      from public.sales_invoices
     where sold_by = e.id and status <> 'cancelled' and invoice_date >= v_from and invoice_date < v_to;
    select coalesce(sum(sr.refund_amount), 0) into v_ret
      from public.sales_returns sr join public.sales_invoices si on si.id = sr.invoice_id
     where si.sold_by = e.id and sr.status = 'posted' and sr.return_date >= v_from and sr.return_date < v_to;

    v_elig := greatest((case when v_basis = 'total' then v_total else v_net end) - v_ret, 0);

    insert into public.commissions (employee_id, branch_id, period_id, total_sales, eligible_sales, rate, amount)
    values (e.id, e.branch_id, p_period, v_total, v_elig, e.commission_rate, round(v_elig * e.commission_rate / 100, 2))
    on conflict (period_id, employee_id) do update
      set total_sales = excluded.total_sales, eligible_sales = excluded.eligible_sales,
          rate = excluded.rate, amount = excluded.amount, branch_id = excluded.branch_id
      where public.commissions.status = 'pending';
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- ───────── 5) حساب الرواتب ─────────
create or replace function public.fn_calculate_payroll(p_period uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  per public.payroll_periods%rowtype; v_from date; v_to date; e record; v_pid uuid;
  v_comm numeric; v_bonus numeric; v_ded numeric; v_adv numeric; v_n int := 0;
begin
  if not public.has_permission('payroll','create') then raise exception 'FORBIDDEN'; end if;
  select * into per from public.payroll_periods where id = p_period for update;
  if not found then raise exception 'PERIOD_NOT_FOUND'; end if;
  if per.status not in ('open','calculated') then raise exception 'INVALID_STATUS: %', per.status; end if;
  v_from := make_date(per.year, per.month, 1);
  v_to := (v_from + interval '1 month')::date;

  perform public.fn_calculate_commissions(p_period);

  for e in select * from public.employees where status = 'active' loop
    select coalesce(sum(amount), 0) into v_comm from public.commissions where period_id = p_period and employee_id = e.id;

    -- الحركات غير المرتبطة بكشف (أو المرتبطة بكشف هذا الموظف في هذه الفترة) حتى نهاية الشهر
    select
      coalesce(sum(amount) filter (where adj_type = 'bonus'), 0),
      coalesce(sum(amount) filter (where adj_type = 'deduction'), 0),
      coalesce(sum(amount) filter (where adj_type = 'advance'), 0)
    into v_bonus, v_ded, v_adv
    from public.employee_adjustments a
    where a.employee_id = e.id and a.adj_date < v_to
      and (a.payroll_id is null or a.payroll_id in (select id from public.payrolls where period_id = p_period and employee_id = e.id));

    insert into public.payrolls (period_id, employee_id, branch_id, base_salary, commission_amount, bonuses, deductions, advances)
    values (p_period, e.id, e.branch_id, e.base_salary, v_comm, v_bonus, v_ded, v_adv)
    on conflict (period_id, employee_id) do update
      set base_salary = excluded.base_salary, commission_amount = excluded.commission_amount,
          bonuses = excluded.bonuses, deductions = excluded.deductions, advances = excluded.advances
      where public.payrolls.status = 'draft'
    returning id into v_pid;

    if v_pid is not null then
      update public.employee_adjustments a set payroll_id = v_pid
       where a.employee_id = e.id and a.adj_date < v_to
         and (a.payroll_id is null or a.payroll_id = v_pid);
      update public.commissions set payroll_id = v_pid where period_id = p_period and employee_id = e.id and status = 'pending';
      v_n := v_n + 1;
    end if;
    v_pid := null;
  end loop;

  update public.payroll_periods set status = 'calculated' where id = p_period;
  return jsonb_build_object('period_id', p_period, 'employees', v_n);
end $$;

-- ───────── 6) اعتماد الرواتب ─────────
create or replace function public.fn_approve_payroll(p_period uuid) returns int
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.has_permission('payroll','approve') then raise exception 'FORBIDDEN'; end if;
  if not exists (select 1 from public.payroll_periods where id = p_period and status = 'calculated') then
    raise exception 'INVALID_STATUS';
  end if;
  update public.payrolls set status = 'approved', approved_by = auth.uid() where period_id = p_period and status = 'draft';
  get diagnostics v_n = row_count;
  update public.commissions set status = 'approved' where period_id = p_period and status = 'pending';
  update public.payroll_periods set status = 'approved' where id = p_period;
  return v_n;
end $$;

-- ───────── 7) صرف راتب موظف (يُسجَّل كمصروف) ─────────
-- التكلفة المسجلة = الأساسي + المكافآت − الخصومات (الراتب) + العمولة (مصروف عمولات منفصل).
-- السلف تُخصم من المدفوع للموظف فقط ولا تُسجَّل كمصروف مرة ثانية.
create or replace function public.fn_pay_payroll(p_payroll uuid, p_method uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare
  pr public.payrolls%rowtype; v_sal_cat uuid; v_com_cat uuid; v_emp text; v_salary numeric;
  v_done int;
begin
  if not public.has_permission('payroll','approve') then raise exception 'FORBIDDEN'; end if;
  select * into pr from public.payrolls where id = p_payroll for update;
  if not found then raise exception 'PAYROLL_NOT_FOUND'; end if;
  if pr.status <> 'approved' then raise exception 'INVALID_STATUS: %', pr.status; end if;
  if not public.can_access_branch(pr.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  select full_name into v_emp from public.employees where id = pr.employee_id;
  select id into v_sal_cat from public.expense_categories where kind = 'salary' and is_active order by created_at limit 1;
  select id into v_com_cat from public.expense_categories where kind = 'commission' and is_active order by created_at limit 1;
  v_salary := pr.base_salary + pr.bonuses - pr.deductions;

  if v_salary > 0 and v_sal_cat is not null then
    insert into public.expenses (branch_id, category_id, amount, payment_method_id, responsible_employee_id, description)
    values (pr.branch_id, v_sal_cat, v_salary, p_method, pr.employee_id, 'راتب ' || v_emp);
  end if;
  if pr.commission_amount > 0 and v_com_cat is not null then
    insert into public.expenses (branch_id, category_id, amount, payment_method_id, responsible_employee_id, description)
    values (pr.branch_id, v_com_cat, pr.commission_amount, p_method, pr.employee_id, 'عمولة ' || v_emp);
  end if;

  update public.payrolls set status = 'paid', paid_at = now(), payment_method_id = p_method where id = pr.id;
  update public.commissions set status = 'paid' where payroll_id = pr.id;

  select count(*) into v_done from public.payrolls where period_id = pr.period_id and status <> 'paid';
  if v_done = 0 then update public.payroll_periods set status = 'paid' where id = pr.period_id; end if;
end $$;

-- ───────── صلاحيات التنفيذ ─────────
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'fn\_%'
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;


-- ###################### 4) 20260101000300_patch_03.sql ######################
-- =====================================================================
--  تصحيح 03: دعم الإعداد الأول (First-run setup)
--  شغّله بعد supabase_patch_02.sql
-- =====================================================================

-- هل النظام بحاجة لإنشاء أول مدير؟ (true فقط عندما لا يوجد أي مستخدم)
-- تُستدعى من شاشة الدخول قبل تسجيل الدخول، لذلك تُمنح لـ anon
-- ولا تكشف إلا قيمة منطقية واحدة.
create or replace function public.fn_needs_setup() returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (select 1 from public.profiles)
$$;

revoke all on function public.fn_needs_setup() from public;
grant execute on function public.fn_needs_setup() to anon, authenticated, service_role;


-- ###################### 5) 20260101000400_patch_04.sql ######################
-- =====================================================================
--  تصحيح 04: التسعيرة — تقسيم المخزون إلى دفعات حسب سعر الشراء
--  شغّله بعد supabase_patch_03.sql
--
--  الفكرة: كل توريد لنفس المنتج بسعر شراء مختلف يُنشئ "دفعة سعر" مستقلة
--  (stock_layers) في نفس الفرع/المخزن، وتتبع كل دفعة كميتها وتكلفتها وسعر بيعها.
--  البيع والتحويل والتالف تُخصم من الدفعات بترتيب FIFO (الأقدم أولاً) أو LIFO
--  حسب الإعداد inventory.lot_order. أرصدة stock_balances تبقى المرجع الكلي.
-- =====================================================================

-- ───────── 1) الجداول والأعمدة ─────────
create table if not exists public.stock_layers (
  id               uuid primary key default gen_random_uuid(),
  branch_id        uuid not null references public.branches(id),
  product_id       uuid not null references public.products(id),
  purchase_price   numeric(14,2) not null check (purchase_price >= 0),   -- سعر الشراء للوحدة (بعد خصم البند)
  unit_cost        numeric(14,4) not null default 0,                     -- التكلفة الفعلية (شاملة توزيع التكاليف الإضافية)
  qty_on_hand      numeric(14,3) not null default 0 check (qty_on_hand >= 0),
  qty_reserved     numeric(14,3) not null default 0 check (qty_reserved >= 0),
  qty_received     numeric(14,3) not null default 0,                     -- إجمالي ما دخل على الدفعة
  retail_price     numeric(14,2) check (retail_price >= 0),              -- سعر بيع خاص بالدفعة (فارغ = سعر المنتج)
  wholesale_price  numeric(14,2) check (wholesale_price >= 0),           -- سعر جملة خاص بالدفعة
  first_received_at timestamptz not null default now(),
  last_received_at  timestamptz not null default now(),
  is_legacy        boolean not null default false,                       -- رصيد سابق قبل تفعيل التسعيرة
  note             text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid default auth.uid()
);
create unique index if not exists uq_layers_price on public.stock_layers (branch_id, product_id, purchase_price);
create index if not exists idx_layers_lookup on public.stock_layers (branch_id, product_id, first_received_at);
drop trigger if exists set_updated_at on public.stock_layers;
create trigger set_updated_at before update on public.stock_layers for each row execute function public.trg_set_updated_at();

create table if not exists public.stock_layer_moves (
  id          bigint generated always as identity primary key,
  layer_id    uuid not null references public.stock_layers(id) on delete cascade,
  movement_id bigint references public.stock_movements(id),
  qty_delta   numeric(14,3) not null,
  created_at  timestamptz not null default now()
);
create index if not exists idx_layer_moves_layer on public.stock_layer_moves (layer_id, created_at desc);

alter table public.stock_movements       add column if not exists layer_id uuid;
alter table public.stock_movements       add column if not exists lot_price numeric(14,2);
alter table public.stock_transfer_items  add column if not exists layer_id uuid;
alter table public.stock_transfer_items  add column if not exists lot_price numeric(14,2);

-- ───────── 2) دوال داخلية ─────────
create or replace function public.internal_lot_order() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select value ->> 'value' from public.settings
                    where key = 'inventory.lot_order' and branch_id is null limit 1), 'fifo')
$$;

-- متوسط تكلفة الكمية التي ستُصرف فعلياً من الدفعات (بدون خصمها)
create or replace function public.internal_lot_cost(p_branch uuid, p_product uuid, p_qty numeric, p_fallback numeric)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare rec record; v_rem numeric := p_qty; v_cost numeric := 0; v_take numeric; v_order text := public.internal_lot_order();
begin
  if p_qty is null or p_qty <= 0 then return coalesce(p_fallback, 0); end if;
  for rec in
    select unit_cost, (qty_on_hand - qty_reserved) as avail from public.stock_layers
     where branch_id = p_branch and product_id = p_product and (qty_on_hand - qty_reserved) > 0
     order by case when v_order = 'lifo' then -extract(epoch from first_received_at) else extract(epoch from first_received_at) end, created_at
  loop
    exit when v_rem <= 0;
    v_take := least(v_rem, rec.avail);
    v_cost := v_cost + v_take * rec.unit_cost;
    v_rem := v_rem - v_take;
  end loop;
  if v_rem > 0 then v_cost := v_cost + v_rem * coalesce(p_fallback, 0); end if;
  return round(v_cost / p_qty, 4);
end $$;

-- تطبيق حركة مخزون على الدفعات: الوارد يدخل دفعة بسعره، والصادر يُخصم FIFO/LIFO أو من دفعة محددة
create or replace function public.internal_apply_layers(p_mv public.stock_movements) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_layer_id uuid; v_key numeric; v_remaining numeric; v_take numeric; v_order text; rec record;
begin
  -- ===== وارد =====
  if p_mv.qty_in > 0 then
    if p_mv.layer_id is not null then
      select id into v_layer_id from public.stock_layers
       where id = p_mv.layer_id and branch_id = p_mv.branch_id and product_id = p_mv.product_id;
    end if;

    if v_layer_id is null then
      v_key := round(coalesce(p_mv.lot_price, p_mv.unit_cost, 0), 2);
      if p_mv.lot_price is null then
        -- حركات غير الشراء: اربطها بدفعة لها نفس السعر أو نفس التكلفة الفعلية
        select id into v_layer_id from public.stock_layers
         where branch_id = p_mv.branch_id and product_id = p_mv.product_id
           and (purchase_price = v_key or round(unit_cost, 2) = v_key)
         order by (purchase_price = v_key) desc, first_received_at
         limit 1;
      end if;
    end if;

    if v_layer_id is null then
      insert into public.stock_layers (branch_id, product_id, purchase_price, unit_cost)
      values (p_mv.branch_id, p_mv.product_id, v_key, coalesce(p_mv.unit_cost, 0))
      on conflict (branch_id, product_id, purchase_price) do update set updated_at = now()
      returning id into v_layer_id;
    end if;

    update public.stock_layers
       set unit_cost = case when p_mv.unit_cost > 0 and (qty_received + p_mv.qty_in) > 0
                            then (unit_cost * qty_received + p_mv.unit_cost * p_mv.qty_in) / (qty_received + p_mv.qty_in)
                            else unit_cost end,
           qty_on_hand = qty_on_hand + p_mv.qty_in,
           qty_received = qty_received + p_mv.qty_in,
           last_received_at = now()
     where id = v_layer_id;
    insert into public.stock_layer_moves (layer_id, movement_id, qty_delta) values (v_layer_id, p_mv.id, p_mv.qty_in);
  end if;

  -- ===== صادر =====
  if p_mv.qty_out > 0 then
    v_remaining := p_mv.qty_out;

    -- دفعة محددة (تحويل صادر، مرتجع شراء...)
    if p_mv.layer_id is not null then
      for rec in
        select id, qty_on_hand from public.stock_layers
         where id = p_mv.layer_id and branch_id = p_mv.branch_id and product_id = p_mv.product_id for update
      loop
        v_take := least(v_remaining, rec.qty_on_hand);
        if v_take > 0 then
          update public.stock_layers set qty_on_hand = qty_on_hand - v_take where id = rec.id;
          insert into public.stock_layer_moves (layer_id, movement_id, qty_delta) values (rec.id, p_mv.id, -v_take);
          v_remaining := v_remaining - v_take;
        end if;
      end loop;
    end if;

    -- الباقي حسب ترتيب البيع (المتاح غير المحجوز أولاً)
    if v_remaining > 0 then
      v_order := public.internal_lot_order();
      for rec in
        select id, (qty_on_hand - qty_reserved) as avail from public.stock_layers
         where branch_id = p_mv.branch_id and product_id = p_mv.product_id and (qty_on_hand - qty_reserved) > 0
         order by case when v_order = 'lifo' then -extract(epoch from first_received_at) else extract(epoch from first_received_at) end, created_at
         for update
      loop
        exit when v_remaining <= 0;
        v_take := least(v_remaining, rec.avail);
        update public.stock_layers set qty_on_hand = qty_on_hand - v_take where id = rec.id;
        insert into public.stock_layer_moves (layer_id, movement_id, qty_delta) values (rec.id, p_mv.id, -v_take);
        v_remaining := v_remaining - v_take;
      end loop;
    end if;

    -- حالة نادرة: لا يكفي المتاح فنأخذ من المحجوز (مثل تحويلات قديمة بلا دفعة)
    if v_remaining > 0 then
      v_order := public.internal_lot_order();
      for rec in
        select id, qty_on_hand from public.stock_layers
         where branch_id = p_mv.branch_id and product_id = p_mv.product_id and qty_on_hand > 0
         order by case when v_order = 'lifo' then -extract(epoch from first_received_at) else extract(epoch from first_received_at) end, created_at
         for update
      loop
        exit when v_remaining <= 0;
        v_take := least(v_remaining, rec.qty_on_hand);
        update public.stock_layers
           set qty_on_hand = qty_on_hand - v_take, qty_reserved = least(qty_reserved, qty_on_hand - v_take)
         where id = rec.id;
        insert into public.stock_layer_moves (layer_id, movement_id, qty_delta) values (rec.id, p_mv.id, -v_take);
        v_remaining := v_remaining - v_take;
      end loop;
    end if;
  end if;
end $$;

-- ───────── 3) تعديل دوال الحركة لتعمل مع الدفعات ─────────
create or replace function public.trg_stock_movement_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_old_qty numeric; v_old_avg numeric; v_new_avg numeric; v_new_qty numeric;
  v_min numeric; v_name text;
begin
  insert into public.stock_balances (branch_id, product_id) values (new.branch_id, new.product_id)
  on conflict do nothing;

  select qty_on_hand, avg_cost into v_old_qty, v_old_avg
  from public.stock_balances where branch_id = new.branch_id and product_id = new.product_id for update;

  v_new_qty := v_old_qty + new.qty_in - new.qty_out;
  if v_new_qty < 0 then
    raise exception 'INSUFFICIENT_STOCK: product %, branch %', new.product_id, new.branch_id;
  end if;

  v_new_avg := v_old_avg;
  if new.qty_in > 0 and new.movement_type in ('purchase','transfer_in','opening') and new.unit_cost > 0 then
    v_new_avg := ((v_old_qty * v_old_avg) + (new.qty_in * new.unit_cost)) / (v_old_qty + new.qty_in);
  end if;

  update public.stock_balances
     set qty_on_hand = v_new_qty, avg_cost = v_new_avg, updated_at = now()
   where branch_id = new.branch_id and product_id = new.product_id;

  -- تنبيه انخفاض المخزون عند عبور الحد الأدنى
  if new.qty_out > 0 then
    select min_stock, name into v_min, v_name from public.products where id = new.product_id;
    if v_min > 0 and v_old_qty > v_min and v_new_qty <= v_min then
      perform public.internal_notify('low_stock', 'انخفاض مخزون: ' || v_name,
        'الكمية الحالية ' || v_new_qty || ' (الحد الأدنى ' || v_min || ')',
        'products', new.product_id, new.branch_id, array['warehouse_manager','head_office','branch_manager']);
    end if;
  end if;
  -- تقسيم الحركة على دفعات الأسعار (التسعيرة)
  perform public.internal_apply_layers(new);
  return new;
end $$;

create or replace function public.fn_create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_shift public.shifts%rowtype;
  v_prof public.profiles%rowtype;
  v_inv uuid; v_inv_no text;
  it jsonb; pay jsonb;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_subtotal numeric := 0; v_discount numeric := 0; v_taxtotal numeric := 0;
  v_header_disc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_total numeric; v_paid numeric := 0; v_received numeric := 0; v_amt numeric; v_recv numeric;
  v_customer uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_change numeric; v_remaining numeric; v_lotcost numeric;
begin
  if not public.has_permission('pos','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_shift from public.shifts where user_id = v_uid and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  select * into v_prof from public.profiles where id = v_uid;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_CART'; end if;
  if v_header_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;

  insert into public.sales_invoices (branch_id, shift_id, customer_id, sold_by)
  values (v_shift.branch_id, v_shift.id, v_customer, v_prof.employee_id)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND: %', it ->> 'product_id'; end if;

    v_qty   := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_disc  := coalesce((it ->> 'discount')::numeric, 0);
    v_rate  := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net   := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    v_tax   := round(v_net * v_rate / 100, 2);

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_lotcost := public.internal_lot_cost(v_shift.branch_id, v_prod.id, v_qty, v_bal.avg_cost);
    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total)
    values (v_inv, v_prod.id, v_qty, v_price, v_lotcost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_lotcost, 'sales_invoices', v_inv);

    v_subtotal := v_subtotal + v_qty * v_price;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := v_subtotal - v_discount + v_taxtotal;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;

  for pay in select * from jsonb_array_elements(coalesce(p -> 'payments', '[]'::jsonb)) loop
    v_amt  := (pay ->> 'amount')::numeric;
    v_recv := coalesce((pay ->> 'received_amount')::numeric, v_amt);
    if v_amt is null or v_amt <= 0 then raise exception 'INVALID_PAYMENT'; end if;
    insert into public.sales_payments (invoice_id, payment_method_id, amount, received_amount)
    values (v_inv, (pay ->> 'payment_method_id')::uuid, v_amt, v_recv);
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_shift.branch_id, v_shift.id, (pay ->> 'payment_method_id')::uuid, 'sale', 'in', v_amt, 'sales_invoices', v_inv);
    v_paid := v_paid + v_amt;
    v_received := v_received + v_recv;
  end loop;

  if v_paid > v_total then raise exception 'OVERPAID'; end if;
  v_remaining := v_total - v_paid;
  if v_remaining > 0 and v_customer is null then raise exception 'CUSTOMER_REQUIRED_FOR_CREDIT'; end if;
  v_change := greatest(v_received - v_paid, 0);

  update public.sales_invoices
     set subtotal = v_subtotal, discount = v_discount, tax_amount = v_taxtotal, total = v_total,
         paid_amount = v_paid, change_amount = v_change, remaining = v_remaining
   where id = v_inv;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'change', v_change, 'remaining', v_remaining);
end $$;

create or replace function public.fn_post_purchase(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := (p ->> 'branch_id')::uuid;
  v_supplier uuid := (p ->> 'supplier_id')::uuid;
  v_inv uuid; v_inv_no text; it jsonb;
  v_hdisc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_extra numeric := coalesce((p ->> 'extra_costs')::numeric, 0);
  v_paid  numeric := coalesce((p ->> 'paid_amount')::numeric, 0);
  v_qty numeric; v_cost numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sum_net numeric := 0; v_subtotal numeric := 0; v_ldisc numeric := 0; v_taxtotal numeric := 0;
  v_alloc numeric; v_landed numeric; v_total numeric;
begin
  if not public.has_permission('purchases','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_INVOICE'; end if;

  -- تمريرة أولى: مجموع صافي البنود لتوزيع التكاليف الإضافية
  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_sum_net := v_sum_net + (it ->> 'qty')::numeric * (it ->> 'unit_cost')::numeric
                 - coalesce((it ->> 'discount')::numeric, 0);
  end loop;
  v_alloc := v_extra - v_hdisc;

  insert into public.purchase_invoices (supplier_id, branch_id, invoice_date, note, status)
  values (v_supplier, v_branch, coalesce((p ->> 'invoice_date')::date, current_date), p ->> 'note', 'posted')
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty  := (it ->> 'qty')::numeric;
    v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := coalesce((it ->> 'discount')::numeric, 0);
    v_rate := coalesce((it ->> 'tax_rate')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    v_net := v_qty * v_cost - v_disc;
    v_tax := round(v_net * v_rate / 100, 2);
    v_landed := case when v_sum_net > 0
                     then (v_net + v_alloc * v_net / v_sum_net) / v_qty
                     else v_cost end;
    v_landed := greatest(v_landed, 0);

    insert into public.purchase_invoice_items (invoice_id, product_id, qty, unit_cost, discount, tax_rate, line_total)
    values (v_inv, (it ->> 'product_id')::uuid, v_qty, v_cost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, lot_price, ref_type, ref_id)
    values (v_branch, (it ->> 'product_id')::uuid, 'purchase', v_qty, v_landed, round(v_net / v_qty, 2), 'purchase_invoices', v_inv);

    update public.products set cost_price = round(v_landed, 2) where id = (it ->> 'product_id')::uuid;

    v_subtotal := v_subtotal + v_qty * v_cost;
    v_ldisc := v_ldisc + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_ldisc := v_ldisc + v_hdisc;
  v_total := v_subtotal - v_ldisc + v_taxtotal + v_extra;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  if v_paid < 0 or v_paid > v_total then raise exception 'INVALID_PAID_AMOUNT'; end if;

  update public.purchase_invoices
     set subtotal = v_subtotal, discount = v_ldisc, tax_amount = v_taxtotal, extra_costs = v_extra,
         total = v_total, paid_amount = 0, remaining = v_total, payment_status = 'unpaid'
   where id = v_inv;

  if v_paid > 0 then   -- الـ trigger يحدّث المدفوع والمتبقي
    insert into public.supplier_payments (supplier_id, invoice_id, amount, payment_method_id)
    values (v_supplier, v_inv, v_paid, nullif(p ->> 'payment_method_id', '')::uuid);
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'remaining', v_total - v_paid);
end $$;


create or replace function public.fn_create_transfer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_from uuid := (p ->> 'from_branch_id')::uuid; v_to uuid := (p ->> 'to_branch_id')::uuid;
  v_id uuid; v_no text; it jsonb; v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_total numeric := 0; v_rem numeric; v_take numeric; v_wh numeric;
  v_order text := public.internal_lot_order(); rec record;
begin
  if not public.has_permission('transfers','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_from) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_from = v_to then raise exception 'SAME_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_TRANSFER'; end if;

  insert into public.stock_transfers (request_id, from_branch_id, to_branch_id, note, status)
  values (nullif(p ->> 'request_id', '')::uuid, v_from, v_to, p ->> 'note', 'created')
  returning id, transfer_no into v_id, v_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    select * into v_bal from public.stock_balances where branch_id = v_from and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    -- توزيع الكمية على الدفعات بترتيب البيع، سطر تحويل لكل دفعة (يحمل سعرها إلى الوجهة)
    v_rem := v_qty;
    for rec in
      select id, purchase_price, unit_cost, wholesale_price, (qty_on_hand - qty_reserved) as avail
        from public.stock_layers
       where branch_id = v_from and product_id = v_prod.id and (qty_on_hand - qty_reserved) > 0
       order by case when v_order = 'lifo' then -extract(epoch from first_received_at) else extract(epoch from first_received_at) end, created_at
       for update
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, rec.avail);
      v_wh := coalesce(rec.wholesale_price, v_prod.wholesale_price);
      update public.stock_layers set qty_reserved = qty_reserved + v_take where id = rec.id;
      insert into public.stock_transfer_items (transfer_id, product_id, qty_sent, wholesale_price, unit_cost, layer_id, lot_price)
      values (v_id, v_prod.id, v_take, v_wh, rec.unit_cost, rec.id, rec.purchase_price);
      v_total := v_total + v_take * v_wh;
      v_rem := v_rem - v_take;
    end loop;

    if v_rem > 0 then   -- مخزون بلا دفعات (نادر)
      insert into public.stock_transfer_items (transfer_id, product_id, qty_sent, wholesale_price, unit_cost)
      values (v_id, v_prod.id, v_rem, v_prod.wholesale_price, v_bal.avg_cost);
      v_total := v_total + v_rem * v_prod.wholesale_price;
    end if;

    update public.stock_balances set qty_reserved = qty_reserved + v_qty, updated_at = now()
     where branch_id = v_from and product_id = v_prod.id;
  end loop;

  update public.stock_transfers set total_wholesale_value = v_total where id = v_id;
  return jsonb_build_object('id', v_id, 'transfer_no', v_no, 'total_wholesale_value', v_total);
end $$;

create or replace function public.fn_issue_transfer(p_transfer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers%rowtype; i public.stock_transfer_items%rowtype;
begin
  if not public.has_permission('transfers','approve') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.stock_transfers where id = p_transfer for update;
  if not found then raise exception 'TRANSFER_NOT_FOUND'; end if;
  if t.status <> 'created' then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.from_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  for i in select * from public.stock_transfer_items where transfer_id = t.id loop
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, layer_id, ref_type, ref_id)
    values (t.from_branch_id, i.product_id, 'transfer_out', i.qty_sent, i.unit_cost, i.layer_id, 'stock_transfers', t.id);
    if i.layer_id is not null then
      update public.stock_layers set qty_reserved = greatest(qty_reserved - i.qty_sent, 0) where id = i.layer_id;
    end if;
    update public.stock_balances set qty_reserved = greatest(qty_reserved - i.qty_sent, 0), updated_at = now()
     where branch_id = t.from_branch_id and product_id = i.product_id;
  end loop;

  update public.stock_transfers set status = 'issued', issued_by = auth.uid() where id = t.id;
  if t.request_id is not null then
    update public.stock_requests set status = 'issued'
     where id = t.request_id and status in ('approved','partially_approved');
  end if;
  perform public.internal_notify('transfer_arriving', 'تحويل بضاعة في الطريق إليكم',
    'تحويل رقم ' || t.transfer_no, 'stock_transfers', t.id, t.to_branch_id, array['branch_manager']);
end $$;

create or replace function public.fn_receive_transfer(p_transfer uuid, p_items jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  t public.stock_transfers%rowtype; i public.stock_transfer_items%rowtype;
  v_rec numeric; v_note text; v_goods numeric := 0; v_has_diff boolean := false; v_status transfer_status;
begin
  if not public.has_permission('transfers','update') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.stock_transfers where id = p_transfer for update;
  if not found then raise exception 'TRANSFER_NOT_FOUND'; end if;
  if t.status not in ('issued','in_transit') then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.to_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  for i in select * from public.stock_transfer_items where transfer_id = t.id loop
    v_rec := i.qty_sent; v_note := null;
    if p_items is not null then
      select (e ->> 'qty_received')::numeric, e ->> 'diff_note' into v_rec, v_note
        from jsonb_array_elements(p_items) e where (e ->> 'item_id')::uuid = i.id limit 1;
      v_rec := coalesce(v_rec, i.qty_sent);
    end if;
    if v_rec < 0 or v_rec > i.qty_sent then raise exception 'INVALID_RECEIVED_QTY'; end if;
    if v_rec <> i.qty_sent then v_has_diff := true; end if;

    update public.stock_transfer_items set qty_received = v_rec, diff_note = v_note where id = i.id;
    if v_rec > 0 then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, lot_price, ref_type, ref_id)
      values (t.to_branch_id, i.product_id, 'transfer_in', v_rec, i.unit_cost, i.lot_price, 'stock_transfers', t.id);
    end if;
    v_goods := v_goods + v_rec * i.wholesale_price;
  end loop;

  if v_goods > 0 then
    insert into public.branch_ledger (branch_id, entry_type, debit, ref_type, ref_id)
    values (t.to_branch_id, 'goods_received', v_goods, 'stock_transfers', t.id);
  end if;

  v_status := case when v_has_diff then 'has_difference' else 'received' end;
  update public.stock_transfers set status = v_status, received_by = auth.uid(), received_at = now() where id = t.id;
  if t.request_id is not null then
    update public.stock_requests set status = 'received'
     where id = t.request_id and status in ('issued','in_transit');
  end if;
  if v_has_diff then
    perform public.internal_notify('receive_difference', 'اختلاف في استلام تحويل ' || t.transfer_no,
      'الكميات المستلمة تختلف عن المرسلة', 'stock_transfers', t.id, t.to_branch_id,
      array['warehouse_manager','head_office']);
  end if;
  return v_status::text;
end $$;

create or replace function public.fn_post_purchase_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.purchase_invoices%rowtype; v_ret uuid; v_no text; it jsonb;
  v_pi public.purchase_invoice_items%rowtype; v_qty numeric; v_prev numeric; v_cost numeric;
  v_total numeric := 0; v_layer uuid;
begin
  if not public.has_permission('purchases','update') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.purchase_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_RETURN'; end if;

  insert into public.purchase_returns (invoice_id, supplier_id, branch_id, reason, status)
  values (v_inv.id, v_inv.supplier_id, v_inv.branch_id, p ->> 'reason', 'posted')
  returning id, return_no into v_ret, v_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_pi from public.purchase_invoice_items
     where invoice_id = v_inv.id and product_id = (it ->> 'product_id')::uuid;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;

    select coalesce(sum(pri.qty), 0) into v_prev
      from public.purchase_return_items pri join public.purchase_returns pr on pr.id = pri.return_id
     where pr.invoice_id = v_inv.id and pri.product_id = v_pi.product_id and pr.status = 'posted';
    if v_prev + v_qty > v_pi.qty then raise exception 'RETURN_EXCEEDS_SOLD'; end if;

    v_cost := round(v_pi.line_total / v_pi.qty, 4);   -- شاملاً الضريبة والخصم
    insert into public.purchase_return_items (return_id, product_id, qty, unit_cost, line_total)
    values (v_ret, v_pi.product_id, v_qty, v_cost, round(v_cost * v_qty, 2));

    v_layer := null;
    select id into v_layer from public.stock_layers
     where branch_id = v_inv.branch_id and product_id = v_pi.product_id
       and purchase_price = round((v_pi.qty * v_pi.unit_cost - v_pi.discount) / v_pi.qty, 2)
       and (qty_on_hand - qty_reserved) >= v_qty
     limit 1;
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, layer_id, ref_type, ref_id)
    values (v_inv.branch_id, v_pi.product_id, 'purchase_return', v_qty, v_cost, v_layer, 'purchase_returns', v_ret);
    v_total := v_total + round(v_cost * v_qty, 2);
  end loop;

  update public.purchase_returns set total = v_total where id = v_ret;
  return jsonb_build_object('id', v_ret, 'return_no', v_no, 'total', v_total);
end $$;

-- ───────── 4) دوال التسعيرة (تعديل أسعار الدفعات) ─────────
-- p_retail / p_wholesale = null  ⇒  يعود للسعر الافتراضي للمنتج
create or replace function public.fn_set_lot_price(p_layer uuid, p_retail numeric, p_wholesale numeric, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare l public.stock_layers%rowtype;
begin
  if not public.has_permission('pricing','update') then raise exception 'FORBIDDEN'; end if;
  select * into l from public.stock_layers where id = p_layer for update;
  if not found then raise exception 'LAYER_NOT_FOUND'; end if;
  if not public.can_access_branch(l.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if (p_retail is not null and p_retail < 0) or (p_wholesale is not null and p_wholesale < 0) then raise exception 'INVALID_PRICE'; end if;
  update public.stock_layers set retail_price = p_retail, wholesale_price = p_wholesale, note = p_note where id = p_layer;
end $$;

-- تطبيق نفس سعر البيع/الجملة على كل دفعات منتج في فرع
create or replace function public.fn_set_product_lots_price(p_branch uuid, p_product uuid, p_retail numeric, p_wholesale numeric)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.has_permission('pricing','update') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(p_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if (p_retail is not null and p_retail < 0) or (p_wholesale is not null and p_wholesale < 0) then raise exception 'INVALID_PRICE'; end if;
  update public.stock_layers set retail_price = p_retail, wholesale_price = p_wholesale
   where branch_id = p_branch and product_id = p_product;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ───────── 5) سعر البيع الحالي (للـ POS): سعر الدفعة التي ستُباع أولاً ─────────
-- يعمل بصلاحيات مالك الـ View (ليقرأه كاشير بدون صلاحية التسعيرة) ويقتصر على فروع المستخدم، ولا يكشف التكلفة.
create or replace view public.v_current_sell_price as
select distinct on (l.branch_id, l.product_id)
       l.branch_id, l.product_id, l.id as layer_id, l.retail_price as sell_price
  from public.stock_layers l
 where (l.qty_on_hand - l.qty_reserved) > 0 and public.can_access_branch(l.branch_id)
 order by l.branch_id, l.product_id,
          case when public.internal_lot_order() = 'lifo' then -extract(epoch from l.first_received_at) else extract(epoch from l.first_received_at) end,
          l.created_at;
revoke all on public.v_current_sell_price from anon;
grant select on public.v_current_sell_price to authenticated;

-- ───────── 6) الأمان (RLS) والصلاحيات ─────────
alter table public.stock_layers enable row level security;
alter table public.stock_layer_moves enable row level security;

drop policy if exists layers_sel on public.stock_layers;
create policy layers_sel on public.stock_layers for select to authenticated
  using (public.can_access_branch(branch_id) and public.has_permission('pricing','view'));
drop policy if exists layer_moves_sel on public.stock_layer_moves;
create policy layer_moves_sel on public.stock_layer_moves for select to authenticated
  using (exists (select 1 from public.stock_layers l where l.id = layer_id));
-- لا كتابة مباشرة: التعديل فقط عبر fn_set_lot_price / الحركات

-- تدقيق تغيير أسعار الدفعات فقط (وليس كل حركة كمية)
drop trigger if exists audit_prices on public.stock_layers;
create trigger audit_prices after update of retail_price, wholesale_price on public.stock_layers
  for each row execute function public.trg_audit('pricing');

-- قسم جديد في الصلاحيات
insert into public.permissions (module, action)
select 'pricing', a from unnest(array['view','create','update','delete','print','export','approve','cancel']) as a
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'pricing'
where r.code in ('super_admin','head_office')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'pricing'
where r.code in ('accountant','warehouse_manager') and p.action in ('view','update','print','export')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'pricing'
where r.code = 'branch_manager' and p.action in ('view','print')
on conflict do nothing;

-- إعداد ترتيب صرف الدفعات: fifo (الأقدم أولاً) | lifo (الأحدث أولاً)
insert into public.settings (key, value) values ('inventory.lot_order', '{"value":"fifo"}') on conflict do nothing;

-- ───────── 7) ترحيل الرصيد الحالي إلى دفعات (مرة واحدة) ─────────
insert into public.stock_layers (branch_id, product_id, purchase_price, unit_cost, qty_on_hand, qty_reserved, qty_received, is_legacy, note)
select sb.branch_id, sb.product_id, round(sb.avg_cost, 2), sb.avg_cost, sb.qty_on_hand,
       least(sb.qty_reserved, sb.qty_on_hand), sb.qty_on_hand, true, 'رصيد سابق قبل تفعيل التسعيرة'
  from public.stock_balances sb
 where sb.qty_on_hand > 0
   and not exists (select 1 from public.stock_layers l where l.branch_id = sb.branch_id and l.product_id = sb.product_id)
on conflict do nothing;

-- ───────── 8) صلاحيات التنفيذ ─────────
revoke all on function public.internal_lot_order() from public, anon, authenticated;
revoke all on function public.internal_lot_cost(uuid, uuid, numeric, numeric) from public, anon, authenticated;
revoke all on function public.internal_apply_layers(public.stock_movements) from public, anon, authenticated;

do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'fn\_%' and p.proname <> 'fn_needs_setup'
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;


-- ###################### 6) 20260101000500_patch_05.sql ######################
-- =====================================================================
--  تصحيح 05: دور «كشك / نقطة بيع» + هوية الشركة في شاشة الدخول
--  شغّله بعد patch_04 (آمن للتكرار)
--
--  الكشك = سجل في جدول branches بعلامة is_kiosk ويرتبط بفرع أب (parent_branch_id).
--  لذلك يعمل له كل ما يعمله الفرع: مخزون، ورديات، فواتير، صندوق، طلبات بضاعة.
--  مستخدم الكشك يرى بيانات كشكه فقط، ومدير الفرع الأب يرى فرعه وأكشاكه.
-- =====================================================================

-- 1) الأعمدة
alter table public.branches add column if not exists is_kiosk boolean not null default false;
alter table public.branches add column if not exists parent_branch_id uuid references public.branches(id) on delete restrict;
alter table public.branches add column if not exists location_note text;   -- مكان الكشك: مهرجان / مول ...

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'chk_kiosk_parent') then
    alter table public.branches add constraint chk_kiosk_parent
      check ((not is_kiosk or parent_branch_id is not null) and (parent_branch_id is null or parent_branch_id <> id));
  end if;
end $$;
create index if not exists idx_branches_parent on public.branches(parent_branch_id);

-- 2) الوصول: مدير الفرع الأب يصل إلى أكشاك فرعه
create or replace function public.can_access_branch(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_branch is not null and (
    public.sees_all_branches()
    or p_branch = public.auth_branch_id()
    or exists (select 1 from public.branches k
               where k.id = p_branch and k.is_kiosk and k.parent_branch_id = public.auth_branch_id()))
$$;

-- 3) الدور
insert into public.roles (code, name, description, is_system, all_branches) values
  ('kiosk', 'كشك / نقطة بيع', 'بيع العطور في المهرجانات والمولات لكشك تابع لفرع', true, false)
on conflict (code) do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r
join (values ('products','view'), ('pos','view'), ('pos','create'), ('sales','view'), ('sales','print'),
             ('customers','view'), ('customers','create'), ('returns','view'), ('returns','create'),
             ('exchanges','view'), ('exchanges','create'), ('shifts','view'), ('shifts','create'),
             ('inventory','view'), ('requests','view'), ('requests','create')) v(m, a) on true
join public.permissions p on p.module = v.m and p.action = v.a
where r.code = 'kiosk'
on conflict do nothing;

-- 4) هوية الشركة لشاشة الدخول (تُقرأ قبل تسجيل الدخول → تُمنح لـ anon، وتعيد الاسم والشعار فقط)
create or replace function public.fn_public_branding() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select jsonb_build_object('name', name, 'logo_url', logo_url)
                   from public.company_profile order by created_at limit 1), '{}'::jsonb)
$$;
revoke all on function public.fn_public_branding() from public;
grant execute on function public.fn_public_branding() to anon, authenticated, service_role;

-- الشعار يُرفع إلى bucket عام (product-images) لذا رابطه يعمل بدون تسجيل دخول
update storage.buckets set public = true where id = 'product-images';


-- ###################### 7) 20260101000600_patch_06.sql ######################
-- =====================================================================
--  تصحيح 06: نقل العمليات الحرجة إلى دوال fn_* (ذرّية + بصلاحيات) + سلامة الأكشاك
--  شغّله بعد patch_05 (آمن للتكرار)
-- =====================================================================

-- 1) إنشاء طلب بضاعة + بنوده في عملية واحدة (بدل إدخالين منفصلين قد يتركان طلباً فارغاً)
create or replace function public.fn_create_stock_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_branch uuid; v_id uuid; v_no text; it jsonb; v_qty numeric;
begin
  if not public.has_permission('requests','create') then raise exception 'FORBIDDEN'; end if;
  v_branch := coalesce(nullif(p->>'branch_id','')::uuid, public.auth_branch_id());
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'EMPTY_REQUEST';
  end if;

  insert into public.stock_requests (branch_id, note)
  values (v_branch, nullif(p->>'note',''))
  returning id, request_no into v_id, v_no;

  for it in select * from jsonb_array_elements(p->'items') loop
    v_qty := coalesce((it->>'qty')::numeric, 0);
    if v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    insert into public.stock_request_items (request_id, product_id, qty_requested, note)
    values (v_id, (it->>'product_id')::uuid, v_qty, nullif(it->>'note',''));
  end loop;

  return jsonb_build_object('id', v_id, 'request_no', v_no);
end $$;

-- 2) تسجيل آخر دخول (كان تحديثاً مباشراً على profiles يفشل بصمت لمن لا يملك صلاحية المستخدمين)
create or replace function public.fn_touch_login() returns void
language sql security definer set search_path = public as $$
  update public.profiles set last_login_at = now() where id = auth.uid()
$$;

-- 3) الإشعارات: كل ما يُرسل لمدير الفرع يصل أيضاً لمستخدمي الأكشاك
create or replace function public.internal_notify(
  p_type text, p_title text, p_body text, p_ref_table text, p_ref_id uuid, p_branch uuid, p_roles text[])
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.notifications (type, title, body, ref_table, ref_id, branch_id, role_id)
  select p_type, p_title, p_body, p_ref_table, p_ref_id, p_branch, r.id
  from public.roles r
  where r.code = any (p_roles)
     or (r.code = 'kiosk' and 'branch_manager' = any (p_roles));
end $$;

-- 4) سلامة بيانات الأكشاك
-- 4-أ) مستخدم بدور «كشك» لا يُربط إلا بكشك
create or replace function public.trg_profile_kiosk_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.roles r where r.id = new.role_id and r.code = 'kiosk')
     and not exists (select 1 from public.branches b where b.id = new.branch_id and b.is_kiosk) then
    raise exception 'KIOSK_ROLE_NEEDS_KIOSK_BRANCH';
  end if;
  return new;
end $$;
drop trigger if exists profile_kiosk_check on public.profiles;
create trigger profile_kiosk_check before insert or update of role_id, branch_id on public.profiles
  for each row execute function public.trg_profile_kiosk_check();

-- 4-ب) الفرع الأب للكشك يجب أن يكون فرعاً حقيقياً (ليس مخزناً رئيسياً ولا كشكاً آخر)
create or replace function public.trg_branch_kiosk_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.is_kiosk then
    if new.type <> 'branch' then raise exception 'KIOSK_PARENT_INVALID'; end if;
    if not exists (select 1 from public.branches p
                   where p.id = new.parent_branch_id and p.type = 'branch' and not p.is_kiosk) then
      raise exception 'KIOSK_PARENT_INVALID';
    end if;
  end if;
  -- لا يُحوَّل فرع له أكشاك إلى كشك
  if new.is_kiosk and exists (select 1 from public.branches k where k.parent_branch_id = new.id) then
    raise exception 'KIOSK_PARENT_INVALID';
  end if;
  return new;
end $$;
drop trigger if exists branch_kiosk_check on public.branches;
create trigger branch_kiosk_check before insert or update of is_kiosk, parent_branch_id, type on public.branches
  for each row execute function public.trg_branch_kiosk_check();

-- 5) الصلاحيات التنفيذية
revoke all on function public.fn_create_stock_request(jsonb) from public, anon;
revoke all on function public.fn_touch_login() from public, anon;
grant execute on function public.fn_create_stock_request(jsonb) to authenticated, service_role;
grant execute on function public.fn_touch_login() to authenticated, service_role;
revoke all on function public.internal_notify(text, text, text, text, uuid, uuid, text[]) from public, anon, authenticated;


-- ###################### 8) 20260101000700_accounting.sql ######################
-- =====================================================================
--  تصحيح 07: النظام المحاسبي المتكامل
--  الدليل المحاسبي (شجرة الحسابات) + القيود اليومية + الرواتب والأجور محاسبياً
--  + الميزانية العمومية + قائمة الدخل + ميزان المراجعة + دفتر الأستاذ
--
--  المبدأ: كل عملية تشغيلية (بيع/شراء/مرتجع/مصروف/راتب/تحويل/جرد/تسوية...)
--  تولّد قيداً مزدوجاً تلقائياً عبر Triggers على جداولها، دون المساس بدوال RPC القائمة.
--  القيد يحمل (source_type, source_id, source_event) فيُمنع تكراره ويمكن تتبّعه للمستند الأصلي.
--  القيود غير قابلة للتعديل أو الحذف؛ التصحيح يتم بقيد عكسي فقط.
--
--  الملف مكتوب ليُنفَّذ مرة واحدة بعد patch_06 (وهو آمن عند إعادة التشغيل قدر الإمكان).
-- =====================================================================

-- ───────────────────────── 1) الأنواع ─────────────────────────
do $$ begin
  if not exists (select 1 from pg_type where typname = 'account_type') then
    create type public.account_type as enum ('asset','liability','equity','revenue','expense');
  end if;
end $$;

-- ───────────────────────── 2) الجداول ─────────────────────────
-- شجرة الحسابات: حساب رئيسي (is_group) لا يُرحَّل إليه، والفرعي (ورقة) هو الذي تُسجَّل عليه القيود
create table if not exists public.accounts (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,
  name         text not null,
  account_type public.account_type not null,
  parent_id    uuid references public.accounts(id),
  is_group     boolean not null default false,
  is_system    boolean not null default false,   -- حسابات أساسية لا تُحذف
  is_active    boolean not null default true,
  note         text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_accounts_parent on public.accounts (parent_id);

-- ربط الأدوار المحاسبية (مفتاح منطقي) بحسابات فعلية: تغيير الحساب لا يتطلب تعديل أي كود
create table if not exists public.account_mappings (
  key        text primary key,
  label      text not null,
  account_id uuid not null references public.accounts(id),
  updated_at timestamptz not null default now()
);

create table if not exists public.journal_entries (
  id           uuid primary key default gen_random_uuid(),
  entry_no     text not null unique,
  entry_date   date not null default current_date,
  branch_id    uuid not null references public.branches(id),   -- فرع القيد (للترقيم والعرض)، ولكل سطر فرعه
  description  text,
  source_type  text,        -- اسم الجدول المصدر (null = قيد يدوي)
  source_id    text,
  source_event text,
  status       text not null default 'posted' check (status in ('posted','reversed')),
  reversal_of  uuid references public.journal_entries(id),
  reversed_by  uuid references public.journal_entries(id),
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_je_date on public.journal_entries (entry_date desc);
create index if not exists idx_je_source on public.journal_entries (source_type, source_id);
-- قيد واحد فعّال لكل (مصدر، حدث): يمنع تكرار الترحيل
create unique index if not exists uq_je_source_active on public.journal_entries (source_type, source_id, source_event)
  where source_type is not null and reversal_of is null and status = 'posted';

create table if not exists public.journal_lines (
  id         bigint generated always as identity primary key,
  entry_id   uuid not null references public.journal_entries(id),
  line_no    int not null,
  account_id uuid not null references public.accounts(id),
  branch_id  uuid not null references public.branches(id),
  debit      numeric(16,2) not null default 0 check (debit >= 0),
  credit     numeric(16,2) not null default 0 check (credit >= 0),
  memo       text,
  party_type text check (party_type in ('customer','supplier','employee')),
  party_id   uuid,
  check ((debit > 0) <> (credit > 0))
);
create index if not exists idx_jl_entry   on public.journal_lines (entry_id);
create index if not exists idx_jl_account on public.journal_lines (account_id, branch_id);
create index if not exists idx_jl_party   on public.journal_lines (party_type, party_id);

-- أعمدة الربط في الجداول التشغيلية (ليس فيها منطق، فقط مرجع حساب)
alter table public.payment_methods    add column if not exists account_id uuid references public.accounts(id);
alter table public.expense_categories add column if not exists account_id uuid references public.accounts(id);
alter table public.income_types       add column if not exists account_id uuid references public.accounts(id);
-- مصروف مُولَّد من صرف راتب: لا يُرحَّل كمصروف عادي (قيد الراتب يغطيه)
alter table public.expenses           add column if not exists payroll_id uuid references public.payrolls(id);
-- طريقة صرف السلفة (فارغ = أول طريقة دفع نقدية)
alter table public.employee_adjustments add column if not exists payment_method_id uuid references public.payment_methods(id);

drop trigger if exists set_updated_at on public.accounts;
create trigger set_updated_at before update on public.accounts for each row execute function public.trg_set_updated_at();
drop trigger if exists set_updated_at on public.account_mappings;
create trigger set_updated_at before update on public.account_mappings for each row execute function public.trg_set_updated_at();
drop trigger if exists doc_no on public.journal_entries;
create trigger doc_no before insert on public.journal_entries
  for each row execute function public.trg_set_doc_no('je', 'entry_no');

-- ───────────────────────── 3) حراس السلامة ─────────────────────────
-- الحساب: الأب مجموعة ومن نفس النوع، ولا يتحول لمجموعة/نوع آخر إن كانت عليه حركات
create or replace function public.trg_account_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare p public.accounts%rowtype;
begin
  if tg_op = 'DELETE' then
    if old.is_system then raise exception 'ACCOUNT_SYSTEM: لا يمكن حذف حساب أساسي'; end if;
    if exists (select 1 from public.journal_lines where account_id = old.id) then
      raise exception 'ACCOUNT_HAS_ENTRIES: عليه قيود'; end if;
    if exists (select 1 from public.accounts where parent_id = old.id) then
      raise exception 'ACCOUNT_HAS_CHILDREN: له حسابات فرعية'; end if;
    if exists (select 1 from public.account_mappings where account_id = old.id) then
      raise exception 'ACCOUNT_IN_USE: مربوط بإعدادات الترحيل'; end if;
    return old;
  end if;

  if new.parent_id is not null then
    select * into p from public.accounts where id = new.parent_id;
    if not found or not p.is_group then raise exception 'ACCOUNT_PARENT_INVALID: الأب يجب أن يكون حساباً رئيسياً'; end if;
    if p.account_type <> new.account_type then raise exception 'ACCOUNT_TYPE_MISMATCH: نوع الحساب يخالف نوع أبيه'; end if;
    if new.id = new.parent_id then raise exception 'ACCOUNT_PARENT_INVALID'; end if;
  end if;

  if tg_op = 'UPDATE' then
    if (new.is_group is distinct from old.is_group or new.account_type is distinct from old.account_type)
       and exists (select 1 from public.journal_lines where account_id = old.id) then
      raise exception 'ACCOUNT_HAS_ENTRIES: لا يمكن تغيير نوع حساب عليه قيود';
    end if;
    if new.is_group and not old.is_group and exists (select 1 from public.account_mappings where account_id = old.id) then
      raise exception 'ACCOUNT_IN_USE: مربوط بإعدادات الترحيل';
    end if;
    if old.is_system and (new.code is distinct from old.code or new.account_type is distinct from old.account_type
                          or new.is_group is distinct from old.is_group) then
      raise exception 'ACCOUNT_SYSTEM: لا يمكن تغيير رمز/نوع حساب أساسي';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists account_guard on public.accounts;
create trigger account_guard before insert or update or delete on public.accounts
  for each row execute function public.trg_account_guard();

-- القيد: لا حذف، والتعديل الوحيد المسموح هو وسم "معكوس"
create or replace function public.trg_je_guard() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'IMMUTABLE_LEDGER: delete on journal_entries is not allowed'; end if;
  if (to_jsonb(new) - 'status' - 'reversed_by') is distinct from (to_jsonb(old) - 'status' - 'reversed_by') then
    raise exception 'IMMUTABLE_LEDGER: update on journal_entries is not allowed';
  end if;
  if old.status = 'reversed' and new.status <> 'reversed' then
    raise exception 'IMMUTABLE_LEDGER: reversed entry cannot be reopened';
  end if;
  return new;
end $$;
drop trigger if exists je_guard on public.journal_entries;
create trigger je_guard before update or delete on public.journal_entries
  for each row execute function public.trg_je_guard();

drop trigger if exists immutable on public.journal_lines;
create trigger immutable before update or delete on public.journal_lines
  for each row execute function public.trg_immutable();

-- إقفال الفترة: القيود اليدوية لا تُقبل بتاريخ ≤ تاريخ الإقفال (القيود التلقائية لا تتأثر حتى لا تتعطل العمليات)
create or replace function public.trg_je_lock() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_lock date;
begin
  if new.source_type is null then
    select nullif(value ->> 'value', '')::date into v_lock
      from public.settings where key = 'accounting.lock_date' and branch_id is null;
    if v_lock is not null and new.entry_date <= v_lock then
      raise exception 'PERIOD_LOCKED: %', v_lock;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists je_lock on public.journal_entries;
create trigger je_lock before insert on public.journal_entries
  for each row execute function public.trg_je_lock();

-- توازن القيد (مدين = دائن) يُفحص عند إتمام المعاملة
create or replace function public.trg_je_balanced() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_d numeric; v_c numeric;
begin
  select coalesce(sum(debit), 0), coalesce(sum(credit), 0) into v_d, v_c
    from public.journal_lines where entry_id = new.entry_id;
  if v_d <> v_c then
    raise exception 'JE_UNBALANCED: قيد % (مدين % / دائن %)', new.entry_id, v_d, v_c;
  end if;
  return null;
end $$;
drop trigger if exists je_balanced on public.journal_lines;
create constraint trigger je_balanced after insert on public.journal_lines
  deferrable initially deferred for each row execute function public.trg_je_balanced();

-- الترحيل فقط إلى حسابات فرعية فعّالة
create or replace function public.trg_jl_account_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare a public.accounts%rowtype;
begin
  select * into a from public.accounts where id = new.account_id;
  if not found or a.is_group then raise exception 'ACCOUNT_IS_GROUP: لا يُرحَّل إلى حساب رئيسي (%)', coalesce(a.code, '?'); end if;
  if not a.is_active then raise exception 'ACCOUNT_INACTIVE: الحساب % موقوف', a.code; end if;
  return new;
end $$;
drop trigger if exists jl_account_check on public.journal_lines;
create trigger jl_account_check before insert on public.journal_lines
  for each row execute function public.trg_jl_account_check();

-- ───────────────────────── 4) الأمان (RLS) ─────────────────────────
alter table public.accounts         enable row level security;
alter table public.account_mappings enable row level security;
alter table public.journal_entries  enable row level security;
alter table public.journal_lines    enable row level security;

drop policy if exists sel on public.accounts;
drop policy if exists ins on public.accounts;
drop policy if exists upd on public.accounts;
drop policy if exists del on public.accounts;
create policy sel on public.accounts for select to authenticated using (true);
create policy ins on public.accounts for insert to authenticated with check (public.has_permission('accounting', 'create'));
create policy upd on public.accounts for update to authenticated
  using (public.has_permission('accounting', 'update')) with check (public.has_permission('accounting', 'update'));
create policy del on public.accounts for delete to authenticated using (public.has_permission('accounting', 'delete'));

drop policy if exists sel on public.account_mappings;
drop policy if exists upd on public.account_mappings;
create policy sel on public.account_mappings for select to authenticated using (true);
create policy upd on public.account_mappings for update to authenticated
  using (public.has_permission('accounting', 'approve')) with check (public.has_permission('accounting', 'approve'));

-- القيود: قراءة فقط حسب الفرع والصلاحية؛ الكتابة عبر الدوال فقط
drop policy if exists sel on public.journal_entries;
drop policy if exists sel on public.journal_lines;
create policy sel on public.journal_entries for select to authenticated
  using (public.has_permission('accounting', 'view') and public.can_access_branch(branch_id));
create policy sel on public.journal_lines for select to authenticated
  using (public.has_permission('accounting', 'view') and public.can_access_branch(branch_id));

-- تدقيق تعديلات الدليل وإعدادات الربط
drop trigger if exists audit on public.accounts;
create trigger audit after insert or update or delete on public.accounts
  for each row execute function public.trg_audit('accounting');
drop trigger if exists audit on public.account_mappings;
create trigger audit after insert or update or delete on public.account_mappings
  for each row execute function public.trg_audit('accounting');

-- ───────────────────────── 5) الصلاحيات ─────────────────────────
insert into public.permissions (module, action)
select 'accounting', a from unnest(array['view','create','update','delete','print','export','approve','cancel']) as a
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'accounting'
where r.code in ('super_admin','head_office')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'accounting'
where r.code = 'accountant' and p.action in ('view','create','update','print','export','approve','cancel')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.module = 'accounting'
where r.code = 'branch_manager' and p.action in ('view','print','export')
on conflict do nothing;

-- ───────────────────────── 6) الدليل المحاسبي الافتراضي ─────────────────────────
-- (الرمز، الاسم، النوع، رمز الأب، مجموعة؟)
do $$
declare r record;
begin
  for r in select * from (values
    ('1',    'الأصول',                         'asset',     null,  true),
    ('11',   'الأصول المتداولة',               'asset',     '1',   true),
    ('1101', 'النقدية بالصناديق',              'asset',     '11',  false),
    ('1102', 'الحسابات البنكية',               'asset',     '11',  false),
    ('1103', 'المحافظ والتحويلات الإلكترونية', 'asset',     '11',  false),
    ('1110', 'العملاء (ذمم مدينة)',            'asset',     '11',  false),
    ('1120', 'المخزون',                        'asset',     '11',  false),
    ('1130', 'بضاعة في الطريق',                'asset',     '11',  false),
    ('1140', 'ضريبة القيمة المضافة - مدخلات',  'asset',     '11',  false),
    ('1150', 'سلف الموظفين',                   'asset',     '11',  false),
    ('1160', 'حسابات ما بين الفروع',           'asset',     '11',  false),
    ('12',   'الأصول الثابتة',                 'asset',     '1',   true),
    ('1201', 'الأثاث والتجهيزات',              'asset',     '12',  false),
    ('1202', 'المعدات والأجهزة',               'asset',     '12',  false),
    ('1203', 'مجمع الإهلاك',                   'asset',     '12',  false),
    ('2',    'الخصوم',                         'liability', null,  true),
    ('21',   'الخصوم المتداولة',               'liability', '2',   true),
    ('2101', 'الموردون (ذمم دائنة)',           'liability', '21',  false),
    ('2102', 'رواتب وأجور مستحقة',             'liability', '21',  false),
    ('2103', 'ضريبة القيمة المضافة - مخرجات',  'liability', '21',  false),
    ('2104', 'مصروفات مستحقة',                 'liability', '21',  false),
    ('22',   'الخصوم طويلة الأجل',             'liability', '2',   true),
    ('2201', 'قروض طويلة الأجل',               'liability', '22',  false),
    ('3',    'حقوق الملكية',                   'equity',    null,  true),
    ('3101', 'رأس المال',                      'equity',    '3',   false),
    ('3102', 'جاري الشركاء',                   'equity',    '3',   false),
    ('3103', 'الأرباح المبقاة',                'equity',    '3',   false),
    ('3104', 'أرصدة افتتاحية',                 'equity',    '3',   false),
    ('4',    'الإيرادات',                      'revenue',   null,  true),
    ('41',   'إيرادات المبيعات',               'revenue',   '4',   true),
    ('4101', 'المبيعات',                       'revenue',   '41',  false),
    ('4102', 'مردودات المبيعات',               'revenue',   '41',  false),
    ('4103', 'خصومات المبيعات',                'revenue',   '41',  false),
    ('42',   'إيرادات أخرى',                   'revenue',   '4',   true),
    ('4201', 'إيرادات أخرى',                   'revenue',   '42',  false),
    ('5',    'تكلفة المبيعات',                 'expense',   null,  true),
    ('5101', 'تكلفة البضاعة المباعة',          'expense',   '5',   false),
    ('5102', 'فروقات الجرد',                   'expense',   '5',   false),
    ('5103', 'تالف وهالك',                     'expense',   '5',   false),
    ('5104', 'فروقات استلام التحويلات',        'expense',   '5',   false),
    ('6',    'المصروفات التشغيلية',            'expense',   null,  true),
    ('61',   'الرواتب والأجور',                'expense',   '6',   true),
    ('6101', 'الرواتب الأساسية',               'expense',   '61',  false),
    ('6102', 'المكافآت والحوافز',              'expense',   '61',  false),
    ('6103', 'خصومات وجزاءات الموظفين',        'expense',   '61',  false),
    ('6104', 'عمولات المبيعات',                'expense',   '61',  false),
    ('62',   'مصروفات التشغيل',                'expense',   '6',   true),
    ('6201', 'إيجارات',                        'expense',   '62',  false),
    ('6202', 'كهرباء',                         'expense',   '62',  false),
    ('6203', 'مياه',                           'expense',   '62',  false),
    ('6204', 'إنترنت واتصالات',                'expense',   '62',  false),
    ('6290', 'عجز وزيادة الصندوق',             'expense',   '62',  false),
    ('6299', 'مصروفات أخرى',                   'expense',   '62',  false)
  ) as t(code, name, atype, parent, grp)
  loop
    insert into public.accounts (code, name, account_type, parent_id, is_group, is_system)
    values (r.code, r.name, r.atype::public.account_type,
            (select id from public.accounts where code = r.parent), r.grp, true)
    on conflict (code) do nothing;
  end loop;
end $$;

-- أدوار الترحيل (المفتاح المنطقي ← الحساب الافتراضي)
insert into public.account_mappings (key, label, account_id)
select m.key, m.label, a.id
from (values
  ('cash_default',        'الصندوق الافتراضي (عند غياب طريقة الدفع)', '1101'),
  ('receivables',         'العملاء (ذمم مدينة)',                      '1110'),
  ('inventory',           'المخزون',                                  '1120'),
  ('inventory_transit',   'بضاعة في الطريق',                          '1130'),
  ('vat_input',           'ضريبة المشتريات (مدخلات)',                 '1140'),
  ('employee_advances',   'سلف الموظفين',                             '1150'),
  ('inter_branch',        'حسابات ما بين الفروع',                     '1160'),
  ('payables',            'الموردون (ذمم دائنة)',                     '2101'),
  ('payroll_payable',     'رواتب وأجور مستحقة',                       '2102'),
  ('vat_output',          'ضريبة المبيعات (مخرجات)',                  '2103'),
  ('opening_equity',      'أرصدة افتتاحية',                           '3104'),
  ('sales_revenue',       'المبيعات',                                 '4101'),
  ('sales_returns',       'مردودات المبيعات',                         '4102'),
  ('sales_discount',      'خصومات المبيعات',                          '4103'),
  ('other_income_default','إيرادات أخرى (افتراضي)',                   '4201'),
  ('cogs',                'تكلفة البضاعة المباعة',                    '5101'),
  ('stock_count_diff',    'فروقات الجرد',                             '5102'),
  ('damaged_loss',        'تالف وهالك',                               '5103'),
  ('transfer_loss',       'فروقات استلام التحويلات',                  '5104'),
  ('payroll_base',        'الرواتب الأساسية',                         '6101'),
  ('payroll_bonus',       'المكافآت والحوافز',                        '6102'),
  ('payroll_deduction',   'خصومات وجزاءات الموظفين',                  '6103'),
  ('payroll_commission',  'عمولات المبيعات',                          '6104'),
  ('cash_difference',     'عجز وزيادة الصندوق',                       '6290'),
  ('expense_default',     'مصروفات أخرى (افتراضي)',                   '6299')
) as m(key, label, code)
join public.accounts a on a.code = m.code
on conflict (key) do nothing;

-- ───────────────────────── 7) ربط الجداول المرجعية بالحسابات ─────────────────────────
-- حساب طريقة الدفع حسب نوعها (قابل للتغيير لكل طريقة من شاشة طرق الدفع)
create or replace function public.trg_method_default_account() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.account_id is null then
    select id into new.account_id from public.accounts
     where code = case new.type::text when 'cash' then '1101' when 'bank' then '1102'
                                      when 'transfer' then '1102' else '1103' end;
  end if;
  return new;
end $$;
drop trigger if exists default_account on public.payment_methods;
create trigger default_account before insert on public.payment_methods
  for each row execute function public.trg_method_default_account();

create or replace function public.trg_expense_cat_default_account() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.account_id is null then
    select id into new.account_id from public.accounts
     where code = case new.kind::text when 'salary' then '6101' when 'commission' then '6104'
                                      when 'rent' then '6201' when 'electricity' then '6202'
                                      when 'water' then '6203' when 'internet' then '6204' else '6299' end;
  end if;
  return new;
end $$;
drop trigger if exists default_account on public.expense_categories;
create trigger default_account before insert on public.expense_categories
  for each row execute function public.trg_expense_cat_default_account();

create or replace function public.trg_income_type_default_account() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.account_id is null then
    select id into new.account_id from public.accounts where code = '4201';
  end if;
  return new;
end $$;
drop trigger if exists default_account on public.income_types;
create trigger default_account before insert on public.income_types
  for each row execute function public.trg_income_type_default_account();

-- تعبئة السجلات القائمة
update public.payment_methods pm set account_id = (select id from public.accounts
   where code = case pm.type::text when 'cash' then '1101' when 'bank' then '1102' when 'transfer' then '1102' else '1103' end)
 where pm.account_id is null;
update public.expense_categories ec set account_id = (select id from public.accounts
   where code = case ec.kind::text when 'salary' then '6101' when 'commission' then '6104' when 'rent' then '6201'
                                   when 'electricity' then '6202' when 'water' then '6203' when 'internet' then '6204' else '6299' end)
 where ec.account_id is null;
update public.income_types set account_id = (select id from public.accounts where code = '4201') where account_id is null;

-- ───────────────────────── 8) محرك الترحيل ─────────────────────────
create or replace function public.internal_acc(p_key text) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  select account_id into v from public.account_mappings where key = p_key;
  if v is null then raise exception 'ACCOUNT_MAPPING_MISSING: %', p_key; end if;
  return v;
end $$;

-- حساب طريقة الدفع (وإلا الصندوق الافتراضي)
create or replace function public.internal_method_acc(p_method uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce((select account_id from public.payment_methods where id = p_method), public.internal_acc('cash_default'))
$$;

create or replace function public.internal_main_branch() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.branches where type = 'main_warehouse' limit 1
$$;

-- سطر قيد بصيغة JSON (القيم الفارغة تُحذف)
create or replace function public.internal_line(p_account uuid, p_debit numeric, p_credit numeric,
  p_branch uuid default null, p_memo text default null, p_party_type text default null, p_party uuid default null)
returns jsonb language sql immutable as $$
  select jsonb_strip_nulls(jsonb_build_object('account_id', p_account, 'debit', p_debit, 'credit', p_credit,
    'branch_id', p_branch, 'memo', p_memo, 'party_type', p_party_type, 'party_id', p_party))
$$;

-- عكس قيد: قيد جديد بالأطراف معكوسة، ويُوسم الأصلي «معكوس»
create or replace function public.internal_reverse_je(p_entry uuid, p_date date default current_date, p_reason text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype; v_id uuid;
begin
  select * into e from public.journal_entries where id = p_entry for update;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if e.status <> 'posted' or e.reversal_of is not null then raise exception 'ENTRY_NOT_REVERSIBLE'; end if;
  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event, reversal_of)
  values (coalesce(p_date, current_date), e.branch_id,
          'عكس القيد ' || e.entry_no || coalesce(' — ' || p_reason, ''), e.source_type, e.source_id, e.source_event, e.id)
  returning id into v_id;
  insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id)
  select v_id, line_no, account_id, branch_id, credit, debit, memo, party_type, party_id
    from public.journal_lines where entry_id = e.id;
  update public.journal_entries set status = 'reversed', reversed_by = v_id where id = e.id;
  return v_id;
end $$;

-- ترحيل قيد: p_lines = [{account_id, debit?, credit?, branch_id?, memo?, party_type?, party_id?}]
-- idempotent حسب (المصدر، الحدث). p_replace = true يعكس القيد الفعّال ويُنشئ بديلاً (للأرصدة الافتتاحية).
create or replace function public.internal_post_je(
  p_source_type text, p_source_id text, p_event text, p_date date, p_branch uuid,
  p_desc text, p_lines jsonb, p_replace boolean default false) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_old uuid; l jsonb; v_n int := 0; v_net numeric;
begin
  if p_source_type is not null then
    select id into v_old from public.journal_entries
     where source_type = p_source_type and source_id = p_source_id and source_event = p_event
       and reversal_of is null and status = 'posted';
    if v_old is not null then
      if not p_replace then return v_old; end if;
      perform public.internal_reverse_je(v_old, p_date, 'تحديث المصدر');
    end if;
  end if;

  if not exists (
    select 1 from jsonb_array_elements(p_lines) e
     where round(coalesce((e ->> 'debit')::numeric, 0) - coalesce((e ->> 'credit')::numeric, 0), 2) <> 0
  ) then return null; end if;

  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event)
  values (coalesce(p_date, current_date), p_branch, p_desc, p_source_type, p_source_id, p_event)
  returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_net := round(coalesce((l ->> 'debit')::numeric, 0) - coalesce((l ->> 'credit')::numeric, 0), 2);
    continue when v_net = 0;
    v_n := v_n + 1;
    insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id)
    values (v_id, v_n, (l ->> 'account_id')::uuid, coalesce(nullif(l ->> 'branch_id', '')::uuid, p_branch),
            greatest(v_net, 0), greatest(-v_net, 0), l ->> 'memo', l ->> 'party_type', nullif(l ->> 'party_id', '')::uuid);
  end loop;
  return v_id;
end $$;

-- Trigger عام: يستدعي دالة الترحيل المسمّاة في أول وسيط ويمرّر لها id السجل
create or replace function public.trg_acc_post() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  execute format('select public.%I($1)', tg_argv[0]) using new.id;
  return null;
end $$;

-- ───────────────────────── 9) دوال الترحيل لكل مستند ─────────────────────────
-- ===== فاتورة بيع: النقد/البنك/العملاء ← المبيعات + الضريبة، وتكلفة المبيعات ← المخزون =====
create or replace function public.internal_post_sale(p_inv uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  i public.sales_invoices%rowtype; r record; v_lines jsonb := '[]'::jsonb; v_paid numeric := 0; v_cogs numeric;
begin
  select * into i from public.sales_invoices where id = p_inv;
  if not found or i.status = 'cancelled' then return; end if;

  for r in select public.internal_method_acc(sp.payment_method_id) as acc, sum(sp.amount) as amt
             from public.sales_payments sp where sp.invoice_id = p_inv group by 1
  loop
    v_lines := v_lines || public.internal_line(r.acc, r.amt, 0, i.branch_id, 'تحصيل نقطة البيع');
    v_paid := v_paid + r.amt;
  end loop;
  v_lines := v_lines
    || public.internal_line(public.internal_acc('receivables'), i.total - v_paid, 0, i.branch_id, 'بيع آجل', 'customer', i.customer_id)
    || public.internal_line(public.internal_acc('sales_revenue'), 0, i.subtotal, i.branch_id)
    || public.internal_line(public.internal_acc('sales_discount'), i.discount, 0, i.branch_id)
    || public.internal_line(public.internal_acc('vat_output'), 0, i.tax_amount, i.branch_id);

  select round(coalesce(sum(qty * unit_cost), 0), 2) into v_cogs from public.sales_invoice_items where invoice_id = p_inv;
  v_lines := v_lines
    || public.internal_line(public.internal_acc('cogs'), v_cogs, 0, i.branch_id)
    || public.internal_line(public.internal_acc('inventory'), 0, v_cogs, i.branch_id);

  perform public.internal_post_je('sales_invoices', p_inv::text, 'sale', i.invoice_date::date, i.branch_id,
                                  'فاتورة بيع ' || i.invoice_no, v_lines);
end $$;

-- ===== تحصيل من عميل =====
create or replace function public.internal_post_customer_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.customer_payments%rowtype;
begin
  select * into c from public.customer_payments where id = p_pay;
  if not found then return; end if;
  perform public.internal_post_je('customer_payments', p_pay::text, 'collect', c.paid_at, c.branch_id, 'تحصيل من عميل',
    jsonb_build_array(
      public.internal_line(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id),
      public.internal_line(public.internal_acc('receivables'), 0, c.amount, c.branch_id, null, 'customer', c.customer_id)));
end $$;

-- ===== مرتجع مبيعات: مردودات + ضريبة ← رد القيمة، وإعادة السلعة السليمة للمخزون بتكلفتها =====
create or replace function public.internal_post_sales_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.sales_returns%rowtype; v_gross numeric; v_tax numeric; v_cost numeric; v_net numeric;
begin
  select * into s from public.sales_returns where id = p_ret;
  if not found or s.status <> 'posted' then return; end if;

  select coalesce(sum(sri.refund_amount), 0),
         coalesce(sum(case when sii.line_total > 0
                      then sri.refund_amount * (sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.line_total
                      else 0 end), 0),
         coalesce(sum(case when sri.condition = 'resalable' then sri.qty * sii.unit_cost else 0 end), 0)
    into v_gross, v_tax, v_cost
    from public.sales_return_items sri
    join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
   where sri.return_id = p_ret;
  v_tax := round(v_tax, 2); v_cost := round(v_cost, 2); v_net := v_gross - v_tax;

  perform public.internal_post_je('sales_returns', p_ret::text, 'return', s.return_date::date, s.branch_id,
    'مرتجع مبيعات ' || s.return_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('sales_returns'), v_net, 0, s.branch_id),
      public.internal_line(public.internal_acc('vat_output'), v_tax, 0, s.branch_id),
      public.internal_line(public.internal_method_acc(s.refund_method_id), 0, v_gross, s.branch_id, 'رد قيمة المرتجع'),
      public.internal_line(public.internal_acc('inventory'), v_cost, 0, s.branch_id),
      public.internal_line(public.internal_acc('cogs'), 0, v_cost, s.branch_id)));
end $$;

-- ===== استبدال: مرتجع الأصناف القديمة + بيع الجديدة + تسوية الفرق =====
create or replace function public.internal_post_exchange(p_ex uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  x public.exchanges%rowtype; v_rg numeric; v_rt numeric; v_ret_cost numeric; v_ret_tax numeric; v_ret_net numeric;
  v_given_net numeric; v_given_tax numeric; v_given_cost numeric; v_diff numeric; v_lines jsonb;
begin
  select * into x from public.exchanges where id = p_ex;
  if not found or x.status <> 'posted' then return; end if;

  select coalesce(sum(ei.qty * sii.line_total / sii.qty), 0),
         coalesce(sum(ei.qty * (sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.qty), 0),
         coalesce(sum(case when ei.condition = 'resalable' then ei.qty * sii.unit_cost else 0 end), 0)
    into v_rg, v_rt, v_ret_cost
    from public.exchange_items ei join public.sales_invoice_items sii on sii.id = ei.invoice_item_id
   where ei.exchange_id = p_ex and ei.direction = 'returned';
  v_ret_tax := case when v_rg > 0 then round(x.returned_total * v_rt / v_rg, 2) else 0 end;
  v_ret_net := x.returned_total - v_ret_tax;
  v_ret_cost := round(v_ret_cost, 2);

  select coalesce(sum(qty * unit_price), 0) into v_given_net
    from public.exchange_items where exchange_id = p_ex and direction = 'given';
  v_given_net := round(v_given_net, 2);
  v_given_tax := x.new_total - v_given_net;

  select round(coalesce(sum(qty_out * unit_cost), 0), 2) into v_given_cost
    from public.stock_movements where ref_type = 'exchanges' and ref_id = p_ex and movement_type = 'exchange_out';

  v_diff := x.new_total - x.returned_total;
  v_lines := jsonb_build_array(
    public.internal_line(public.internal_acc('sales_returns'), v_ret_net, 0, x.branch_id),
    public.internal_line(public.internal_acc('vat_output'), v_ret_tax, 0, x.branch_id),
    public.internal_line(public.internal_acc('sales_revenue'), 0, v_given_net, x.branch_id),
    public.internal_line(public.internal_acc('vat_output'), 0, v_given_tax, x.branch_id),
    public.internal_line(public.internal_method_acc(x.settlement_method_id), greatest(v_diff, 0), greatest(-v_diff, 0), x.branch_id, 'تسوية فرق الاستبدال'),
    public.internal_line(public.internal_acc('inventory'), v_ret_cost, 0, x.branch_id),
    public.internal_line(public.internal_acc('cogs'), 0, v_ret_cost, x.branch_id),
    public.internal_line(public.internal_acc('cogs'), v_given_cost, 0, x.branch_id),
    public.internal_line(public.internal_acc('inventory'), 0, v_given_cost, x.branch_id));

  perform public.internal_post_je('exchanges', p_ex::text, 'exchange', x.created_at::date, x.branch_id,
                                  'استبدال ' || x.exchange_no, v_lines);
end $$;

-- ===== فاتورة شراء: المخزون + ضريبة المدخلات ← الموردون =====
create or replace function public.internal_post_purchase(p_inv uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i public.purchase_invoices%rowtype;
begin
  select * into i from public.purchase_invoices where id = p_inv;
  if not found or i.status <> 'posted' then return; end if;
  perform public.internal_post_je('purchase_invoices', p_inv::text, 'purchase', i.invoice_date, i.branch_id,
    'فاتورة شراء ' || i.invoice_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory'), i.total - i.tax_amount, 0, i.branch_id),
      public.internal_line(public.internal_acc('vat_input'), i.tax_amount, 0, i.branch_id),
      public.internal_line(public.internal_acc('payables'), 0, i.total, i.branch_id, null, 'supplier', i.supplier_id)));
end $$;

-- ===== دفعة لمورد =====
create or replace function public.internal_post_supplier_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare p public.supplier_payments%rowtype; v_branch uuid;
begin
  select * into p from public.supplier_payments where id = p_pay;
  if not found then return; end if;
  select branch_id into v_branch from public.purchase_invoices where id = p.invoice_id;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  perform public.internal_post_je('supplier_payments', p_pay::text, 'pay', p.paid_at, v_branch, 'دفعة لمورد',
    jsonb_build_array(
      public.internal_line(public.internal_acc('payables'), p.amount, 0, v_branch, null, 'supplier', p.supplier_id),
      public.internal_line(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch)));
end $$;

-- ===== مرتجع مشتريات =====
create or replace function public.internal_post_purchase_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_r public.purchase_returns%rowtype; v_tax numeric;
begin
  select * into v_r from public.purchase_returns where id = p_ret;
  if not found or v_r.status <> 'posted' then return; end if;
  select round(coalesce(sum(case when ii.line_total > 0
                           then pri.line_total * (ii.line_total - (ii.qty * ii.unit_cost - ii.discount)) / ii.line_total
                           else 0 end), 0), 2)
    into v_tax
    from public.purchase_return_items pri
    left join lateral (select x.* from public.purchase_invoice_items x
                        where x.invoice_id = v_r.invoice_id and x.product_id = pri.product_id limit 1) ii on true
   where pri.return_id = p_ret;
  perform public.internal_post_je('purchase_returns', p_ret::text, 'return', v_r.return_date, v_r.branch_id,
    'مرتجع مشتريات ' || v_r.return_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('payables'), v_r.total, 0, v_r.branch_id, null, 'supplier', v_r.supplier_id),
      public.internal_line(public.internal_acc('inventory'), 0, v_r.total - v_tax, v_r.branch_id),
      public.internal_line(public.internal_acc('vat_input'), 0, v_tax, v_r.branch_id)));
end $$;

-- ===== مصروف (باستثناء مصروفات الرواتب فقيدها من كشف الراتب) =====
create or replace function public.internal_post_expense(p_exp uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.expenses%rowtype; v_acc uuid; v_cat text;
begin
  select * into e from public.expenses where id = p_exp;
  if not found or e.status <> 'posted' or e.payroll_id is not null then return; end if;
  select coalesce(account_id, public.internal_acc('expense_default')), name into v_acc, v_cat
    from public.expense_categories where id = e.category_id;
  perform public.internal_post_je('expenses', p_exp::text, 'post', e.expense_date, e.branch_id,
    'مصروف: ' || coalesce(v_cat, '') || coalesce(' — ' || e.description, ''),
    jsonb_build_array(
      public.internal_line(v_acc, e.amount, 0, e.branch_id),
      public.internal_line(public.internal_method_acc(e.payment_method_id), 0, e.amount, e.branch_id)));
end $$;

-- إلغاء مصروف: عكس القيد + عكس حركة الصندوق (دفتر الصندوق لا يُحذف منه شيء)
create or replace function public.trg_acc_expense_cancel() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_je uuid;
begin
  if new.payroll_id is not null then raise exception 'PAYROLL_EXPENSE_LOCKED: مصروف مرتبط بكشف راتب'; end if;
  select id into v_je from public.journal_entries
   where source_type = 'expenses' and source_id = new.id::text and source_event = 'post'
     and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء المصروف'); end if;
  insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (new.branch_id, new.shift_id, new.payment_method_id, 'expense', 'in', new.amount, 'expenses', new.id);
  return new;
end $$;

-- ===== إيراد آخر =====
create or replace function public.internal_post_other_income(p_inc uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i public.other_incomes%rowtype; v_acc uuid; v_type text;
begin
  select * into i from public.other_incomes where id = p_inc;
  if not found then return; end if;
  select coalesce(account_id, public.internal_acc('other_income_default')), name into v_acc, v_type
    from public.income_types where id = i.income_type_id;
  perform public.internal_post_je('other_incomes', p_inc::text, 'post', i.income_date, i.branch_id,
    'إيراد: ' || coalesce(v_type, '') || coalesce(' — ' || i.description, ''),
    jsonb_build_array(
      public.internal_line(public.internal_method_acc(i.payment_method_id), i.amount, 0, i.branch_id),
      public.internal_line(coalesce(v_acc, public.internal_acc('other_income_default')), 0, i.amount, i.branch_id)));
end $$;

-- ===== تالف يدوي: خسارة التالف ← المخزون (تالف المرتجعات يظهر أصلاً ضمن تكلفة المبيعات) =====
create or replace function public.internal_post_damage(p_dmg uuid) returns void
language plpgsql security definer set search_path = public as $$
declare d public.damaged_items%rowtype;
begin
  select * into d from public.damaged_items where id = p_dmg;
  if not found or d.source_type <> 'manual' then return; end if;
  perform public.internal_post_je('damaged_items', p_dmg::text, 'damage', d.damaged_at, d.branch_id, 'تالف مخزون',
    jsonb_build_array(
      public.internal_line(public.internal_acc('damaged_loss'), d.total_value, 0, d.branch_id),
      public.internal_line(public.internal_acc('inventory'), 0, d.total_value, d.branch_id)));
end $$;

-- ===== اعتماد جرد: فروقات الجرد (زيادة/عجز) مقابل المخزون =====
create or replace function public.internal_post_stock_count(p_count uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.stock_counts%rowtype; v_gain numeric; v_loss numeric;
begin
  select * into c from public.stock_counts where id = p_count;
  if not found or c.status <> 'approved' then return; end if;
  select round(coalesce(sum(qty_in * unit_cost), 0), 2), round(coalesce(sum(qty_out * unit_cost), 0), 2)
    into v_gain, v_loss
    from public.stock_movements
   where ref_type = 'stock_counts' and ref_id = p_count and movement_type = 'count_adjustment';
  perform public.internal_post_je('stock_counts', p_count::text, 'approve', coalesce(c.approved_at::date, current_date),
    c.branch_id, 'فروقات جرد ' || c.count_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory'), v_gain, 0, c.branch_id),
      public.internal_line(public.internal_acc('stock_count_diff'), 0, v_gain, c.branch_id, 'زيادة جرد'),
      public.internal_line(public.internal_acc('stock_count_diff'), v_loss, 0, c.branch_id, 'عجز جرد'),
      public.internal_line(public.internal_acc('inventory'), 0, v_loss, c.branch_id)));
end $$;

-- ===== تحويل بضاعة: الصرف (بضاعة في الطريق) ثم الاستلام (المخزون + فرق الاستلام) =====
-- الحسابات بين الفروع تجعل ميزانية كل فرع متوازنة، وتتلاشى عند توحيد الشركة
create or replace function public.internal_post_transfer_issue(p_trf uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers%rowtype; v_sent numeric;
begin
  select * into t from public.stock_transfers where id = p_trf;
  if not found then return; end if;
  select round(coalesce(sum(qty_sent * unit_cost), 0), 2) into v_sent from public.stock_transfer_items where transfer_id = p_trf;
  perform public.internal_post_je('stock_transfers', p_trf::text, 'issue', t.transfer_date, t.from_branch_id,
    'صرف تحويل ' || t.transfer_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory_transit'), v_sent, 0, t.from_branch_id),
      public.internal_line(public.internal_acc('inventory'), 0, v_sent, t.from_branch_id)));
end $$;

create or replace function public.internal_post_transfer_receive(p_trf uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers%rowtype; v_sent numeric; v_recv numeric;
begin
  select * into t from public.stock_transfers where id = p_trf;
  if not found then return; end if;
  select round(coalesce(sum(qty_sent * unit_cost), 0), 2),
         round(coalesce(sum(coalesce(qty_received, qty_sent) * unit_cost), 0), 2)
    into v_sent, v_recv from public.stock_transfer_items where transfer_id = p_trf;
  perform public.internal_post_je('stock_transfers', p_trf::text, 'receive', coalesce(t.received_at::date, current_date),
    t.to_branch_id, 'استلام تحويل ' || t.transfer_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inter_branch'), v_sent, 0, t.from_branch_id),
      public.internal_line(public.internal_acc('inventory_transit'), 0, v_sent, t.from_branch_id),
      public.internal_line(public.internal_acc('inventory'), v_recv, 0, t.to_branch_id),
      public.internal_line(public.internal_acc('transfer_loss'), v_sent - v_recv, 0, t.to_branch_id, 'فرق الاستلام'),
      public.internal_line(public.internal_acc('inter_branch'), 0, v_sent, t.to_branch_id)));
end $$;

-- ===== إغلاق وردية بفرق نقدي (عجز/زيادة) =====
create or replace function public.internal_post_shift_difference(p_shift uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.shifts%rowtype; v_d numeric;
begin
  select * into s from public.shifts where id = p_shift;
  if not found or s.status <> 'closed' or coalesce(s.difference, 0) = 0 then return; end if;
  v_d := s.difference;   -- موجب = زيادة في الصندوق، سالب = عجز
  perform public.internal_post_je('shifts', p_shift::text, 'close', coalesce(s.closed_at::date, current_date), s.branch_id,
    case when v_d > 0 then 'زيادة صندوق وردية' else 'عجز صندوق وردية' end,
    jsonb_build_array(
      public.internal_line(public.internal_acc('cash_default'), greatest(v_d, 0), greatest(-v_d, 0), s.branch_id),
      public.internal_line(public.internal_acc('cash_difference'), greatest(-v_d, 0), greatest(v_d, 0), s.branch_id)));
end $$;

-- ===== تسوية فرع معتمدة: سداد الفرع للإدارة (قيد + حركة في دفتر الصندوق) =====
create or replace function public.internal_post_settlement(p_set uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.branch_settlements%rowtype; v_main uuid := public.internal_main_branch(); v_acc uuid; v_done uuid;
begin
  select * into s from public.branch_settlements where id = p_set;
  if not found or s.status <> 'approved' then return; end if;
  select id into v_done from public.journal_entries
   where source_type = 'branch_settlements' and source_id = p_set::text and source_event = 'approve'
     and reversal_of is null and status = 'posted';
  if v_done is not null then return; end if;

  v_acc := public.internal_method_acc(s.payment_method_id);
  perform public.internal_post_je('branch_settlements', p_set::text, 'approve', s.settlement_date, s.branch_id,
    'تسوية فرع' || coalesce(' — ' || s.ref_no, ''),
    jsonb_build_array(
      public.internal_line(public.internal_acc('inter_branch'), s.amount, 0, s.branch_id),
      public.internal_line(v_acc, 0, s.amount, s.branch_id),
      public.internal_line(v_acc, s.amount, 0, v_main),
      public.internal_line(public.internal_acc('inter_branch'), 0, s.amount, v_main)));

  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (s.branch_id, s.payment_method_id, 'settlement', 'out', s.amount, 'branch_settlements', s.id);
  if v_main is not null and v_main <> s.branch_id then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_main, s.payment_method_id, 'settlement', 'in', s.amount, 'branch_settlements', s.id);
  end if;
end $$;

-- ===== الرواتب والأجور =====
-- (أ) عند اعتماد الكشف: المصروفات (أساسي + مكافآت − خصومات + عمولة) ← رواتب مستحقة، وتسديد السلف
create or replace function public.internal_post_payroll_accrual(p_pr uuid) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.payrolls%rowtype; v_emp text; v_y int; v_m int;
begin
  select * into pr from public.payrolls where id = p_pr;
  if not found or pr.status not in ('approved','paid') then return; end if;
  select e.full_name, per.year, per.month into v_emp, v_y, v_m
    from public.employees e, public.payroll_periods per where e.id = pr.employee_id and per.id = pr.period_id;
  perform public.internal_post_je('payrolls', p_pr::text, 'accrual', (make_date(v_y, v_m, 1) + interval '1 month' - interval '1 day')::date,
    pr.branch_id, 'استحقاق راتب ' || coalesce(v_emp, '') || ' — ' || v_y || '/' || v_m,
    jsonb_build_array(
      public.internal_line(public.internal_acc('payroll_base'), pr.base_salary, 0, pr.branch_id, null, 'employee', pr.employee_id),
      public.internal_line(public.internal_acc('payroll_bonus'), pr.bonuses, 0, pr.branch_id, null, 'employee', pr.employee_id),
      public.internal_line(public.internal_acc('payroll_commission'), pr.commission_amount, 0, pr.branch_id, null, 'employee', pr.employee_id),
      public.internal_line(public.internal_acc('payroll_deduction'), 0, pr.deductions, pr.branch_id, null, 'employee', pr.employee_id),
      public.internal_line(public.internal_acc('employee_advances'), 0, pr.advances, pr.branch_id, 'تسديد سلف', 'employee', pr.employee_id),
      public.internal_line(public.internal_acc('payroll_payable'), 0, pr.net_salary, pr.branch_id, null, 'employee', pr.employee_id)));
end $$;

-- (ب) عند الصرف: الرواتب المستحقة ← النقد/البنك
create or replace function public.internal_post_payroll_payment(p_pr uuid) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.payrolls%rowtype; v_emp text;
begin
  select * into pr from public.payrolls where id = p_pr;
  if not found or pr.status <> 'paid' then return; end if;
  select full_name into v_emp from public.employees where id = pr.employee_id;
  perform public.internal_post_je('payrolls', p_pr::text, 'payment', coalesce(pr.paid_at::date, current_date), pr.branch_id,
    'صرف راتب ' || coalesce(v_emp, ''),
    jsonb_build_array(
      public.internal_line(public.internal_acc('payroll_payable'), pr.net_salary, 0, pr.branch_id, null, 'employee', pr.employee_id),
      public.internal_line(public.internal_method_acc(pr.payment_method_id), 0, pr.net_salary, pr.branch_id)));
end $$;

-- (ج) سلفة موظف: سلف الموظفين ← النقد (p_cash = false للتعبئة التاريخية دون المساس بدفتر الصندوق)
create or replace function public.internal_post_advance(p_adj uuid, p_cash boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare a public.employee_adjustments%rowtype; v_branch uuid; v_method uuid;
begin
  select * into a from public.employee_adjustments where id = p_adj;
  if not found or a.adj_type <> 'advance' then return; end if;
  select branch_id into v_branch from public.employees where id = a.employee_id;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  v_method := coalesce(a.payment_method_id,
                       (select id from public.payment_methods where is_cash and is_active order by created_at limit 1));
  perform public.internal_post_je('employee_adjustments', p_adj::text, 'advance', a.adj_date, v_branch,
    'سلفة موظف' || coalesce(' — ' || a.reason, ''),
    jsonb_build_array(
      public.internal_line(public.internal_acc('employee_advances'), a.amount, 0, v_branch, null, 'employee', a.employee_id),
      public.internal_line(public.internal_method_acc(v_method), 0, a.amount, v_branch)));
  if p_cash then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'salary', 'out', a.amount, 'employee_adjustments', a.id);
  end if;
end $$;

-- ===== الأرصدة الافتتاحية (عملاء/موردون/مخزون أول المدة) =====
create or replace function public.internal_post_customer_opening(p_cust uuid, p_replace boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare c public.customers%rowtype; v_main uuid := public.internal_main_branch();
begin
  select * into c from public.customers where id = p_cust;
  if not found then return; end if;
  perform public.internal_post_je('customers', p_cust::text, 'opening', c.created_at::date, v_main,
    'رصيد افتتاحي للعميل ' || c.name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('receivables'), c.opening_balance, 0, v_main, null, 'customer', p_cust),
      public.internal_line(public.internal_acc('opening_equity'), 0, c.opening_balance, v_main)), p_replace);
end $$;

create or replace function public.internal_post_supplier_opening(p_sup uuid, p_replace boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare s public.suppliers%rowtype; v_main uuid := public.internal_main_branch();
begin
  select * into s from public.suppliers where id = p_sup;
  if not found then return; end if;
  perform public.internal_post_je('suppliers', p_sup::text, 'opening', s.created_at::date, v_main,
    'رصيد افتتاحي للمورد ' || s.name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('opening_equity'), s.opening_balance, 0, v_main),
      public.internal_line(public.internal_acc('payables'), 0, s.opening_balance, v_main, null, 'supplier', p_sup)), p_replace);
end $$;

create or replace function public.internal_post_opening_stock(p_mv bigint) returns void
language plpgsql security definer set search_path = public as $$
declare m public.stock_movements%rowtype; v_val numeric;
begin
  select * into m from public.stock_movements where id = p_mv;
  if not found or m.movement_type <> 'opening' then return; end if;
  v_val := round(m.qty_in * m.unit_cost, 2);
  perform public.internal_post_je('stock_movements', p_mv::text, 'opening', m.created_at::date, m.branch_id, 'مخزون أول المدة',
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory'), v_val, 0, m.branch_id),
      public.internal_line(public.internal_acc('opening_equity'), 0, v_val, m.branch_id)));
end $$;

create or replace function public.trg_acc_opening_stock() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.internal_post_opening_stock(new.id);
  return null;
end $$;

-- ───────────────────────── 10) الربط بالجداول التشغيلية (Triggers) ─────────────────────────
-- المستندات التي تُنشأ رأسها أولاً ثم تُحدَّث مجاميعها داخل نفس الدالة: الترحيل مؤجَّل لآخر المعاملة
drop trigger if exists acc_post on public.sales_invoices;
create constraint trigger acc_post after insert on public.sales_invoices
  deferrable initially deferred for each row when (new.status <> 'cancelled')
  execute function public.trg_acc_post('internal_post_sale');

drop trigger if exists acc_post on public.sales_returns;
create constraint trigger acc_post after insert on public.sales_returns
  deferrable initially deferred for each row when (new.status = 'posted')
  execute function public.trg_acc_post('internal_post_sales_return');

drop trigger if exists acc_post on public.exchanges;
create constraint trigger acc_post after insert on public.exchanges
  deferrable initially deferred for each row when (new.status = 'posted')
  execute function public.trg_acc_post('internal_post_exchange');

drop trigger if exists acc_post on public.purchase_invoices;
create constraint trigger acc_post after insert on public.purchase_invoices
  deferrable initially deferred for each row when (new.status = 'posted')
  execute function public.trg_acc_post('internal_post_purchase');

drop trigger if exists acc_post on public.purchase_returns;
create constraint trigger acc_post after insert on public.purchase_returns
  deferrable initially deferred for each row when (new.status = 'posted')
  execute function public.trg_acc_post('internal_post_purchase_return');

-- مستندات كاملة عند الإدخال
drop trigger if exists acc_post on public.customer_payments;
create trigger acc_post after insert on public.customer_payments
  for each row execute function public.trg_acc_post('internal_post_customer_payment');

drop trigger if exists acc_post on public.supplier_payments;
create trigger acc_post after insert on public.supplier_payments
  for each row execute function public.trg_acc_post('internal_post_supplier_payment');

drop trigger if exists acc_post on public.expenses;
create trigger acc_post after insert on public.expenses
  for each row when (new.status = 'posted' and new.payroll_id is null)
  execute function public.trg_acc_post('internal_post_expense');

drop trigger if exists acc_cancel on public.expenses;
create trigger acc_cancel after update of status on public.expenses
  for each row when (old.status = 'posted' and new.status = 'cancelled')
  execute function public.trg_acc_expense_cancel();

drop trigger if exists acc_post on public.other_incomes;
create trigger acc_post after insert on public.other_incomes
  for each row execute function public.trg_acc_post('internal_post_other_income');

drop trigger if exists acc_post on public.damaged_items;
create trigger acc_post after insert on public.damaged_items
  for each row when (new.source_type = 'manual')
  execute function public.trg_acc_post('internal_post_damage');

-- تغيّر الحالة
drop trigger if exists acc_post on public.stock_counts;
create trigger acc_post after update of status on public.stock_counts
  for each row when (old.status is distinct from 'approved' and new.status = 'approved')
  execute function public.trg_acc_post('internal_post_stock_count');

drop trigger if exists acc_issue on public.stock_transfers;
create trigger acc_issue after update of status on public.stock_transfers
  for each row when (old.status = 'created' and new.status = 'issued')
  execute function public.trg_acc_post('internal_post_transfer_issue');

drop trigger if exists acc_receive on public.stock_transfers;
create trigger acc_receive after update of status on public.stock_transfers
  for each row when (old.status in ('issued','in_transit') and new.status in ('received','has_difference'))
  execute function public.trg_acc_post('internal_post_transfer_receive');

drop trigger if exists acc_post on public.shifts;
create trigger acc_post after update of status on public.shifts
  for each row when (old.status = 'open' and new.status = 'closed' and coalesce(new.difference, 0) <> 0)
  execute function public.trg_acc_post('internal_post_shift_difference');

drop trigger if exists acc_post_ins on public.branch_settlements;
create trigger acc_post_ins after insert on public.branch_settlements
  for each row when (new.status = 'approved')
  execute function public.trg_acc_post('internal_post_settlement');
drop trigger if exists acc_post_upd on public.branch_settlements;
create trigger acc_post_upd after update of status on public.branch_settlements
  for each row when (old.status is distinct from 'approved' and new.status = 'approved')
  execute function public.trg_acc_post('internal_post_settlement');

drop trigger if exists acc_accrual on public.payrolls;
create trigger acc_accrual after update of status on public.payrolls
  for each row when (old.status = 'draft' and new.status = 'approved')
  execute function public.trg_acc_post('internal_post_payroll_accrual');

drop trigger if exists acc_payment on public.payrolls;
create trigger acc_payment after update of status on public.payrolls
  for each row when (old.status = 'approved' and new.status = 'paid')
  execute function public.trg_acc_post('internal_post_payroll_payment');

drop trigger if exists acc_post on public.employee_adjustments;
create trigger acc_post after insert on public.employee_adjustments
  for each row when (new.adj_type = 'advance')
  execute function public.trg_acc_post('internal_post_advance');

-- الأرصدة الافتتاحية
drop trigger if exists acc_open_ins on public.customers;
create trigger acc_open_ins after insert on public.customers
  for each row when (new.opening_balance <> 0)
  execute function public.trg_acc_post('internal_post_customer_opening');
drop trigger if exists acc_open_upd on public.customers;
create trigger acc_open_upd after update of opening_balance on public.customers
  for each row when (old.opening_balance is distinct from new.opening_balance)
  execute function public.trg_acc_post('internal_post_customer_opening');

drop trigger if exists acc_open_ins on public.suppliers;
create trigger acc_open_ins after insert on public.suppliers
  for each row when (new.opening_balance <> 0)
  execute function public.trg_acc_post('internal_post_supplier_opening');
drop trigger if exists acc_open_upd on public.suppliers;
create trigger acc_open_upd after update of opening_balance on public.suppliers
  for each row when (old.opening_balance is distinct from new.opening_balance)
  execute function public.trg_acc_post('internal_post_supplier_opening');

drop trigger if exists acc_opening on public.stock_movements;
create trigger acc_opening after insert on public.stock_movements
  for each row when (new.movement_type = 'opening')
  execute function public.trg_acc_opening_stock();

-- ───────────────────────── 11) صرف الرواتب (تحديث الدالة القائمة) ─────────────────────────
-- التغييرات عن النسخة السابقة فقط: (1) ربط مصروفي الراتب والعمولة بالكشف عبر payroll_id حتى لا يُرحَّلا مرتين،
-- (2) السلف المخصومة لم تخرج نقداً وقت الصرف (خرجت وقت منحها) فتُعاد في دفتر الصندوق ليبقى الخارج = الصافي.
create or replace function public.fn_pay_payroll(p_payroll uuid, p_method uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare
  pr public.payrolls%rowtype; v_sal_cat uuid; v_com_cat uuid; v_emp text; v_salary numeric;
  v_done int; v_recorded numeric := 0;
begin
  if not public.has_permission('payroll','approve') then raise exception 'FORBIDDEN'; end if;
  select * into pr from public.payrolls where id = p_payroll for update;
  if not found then raise exception 'PAYROLL_NOT_FOUND'; end if;
  if pr.status <> 'approved' then raise exception 'INVALID_STATUS: %', pr.status; end if;
  if not public.can_access_branch(pr.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;

  select full_name into v_emp from public.employees where id = pr.employee_id;
  select id into v_sal_cat from public.expense_categories where kind = 'salary' and is_active order by created_at limit 1;
  select id into v_com_cat from public.expense_categories where kind = 'commission' and is_active order by created_at limit 1;
  v_salary := pr.base_salary + pr.bonuses - pr.deductions;

  if v_salary > 0 and v_sal_cat is not null then
    insert into public.expenses (branch_id, category_id, amount, payment_method_id, responsible_employee_id, description, payroll_id)
    values (pr.branch_id, v_sal_cat, v_salary, p_method, pr.employee_id, 'راتب ' || v_emp, pr.id);
    v_recorded := v_recorded + v_salary;
  end if;
  if pr.commission_amount > 0 and v_com_cat is not null then
    insert into public.expenses (branch_id, category_id, amount, payment_method_id, responsible_employee_id, description, payroll_id)
    values (pr.branch_id, v_com_cat, pr.commission_amount, p_method, pr.employee_id, 'عمولة ' || v_emp, pr.id);
    v_recorded := v_recorded + pr.commission_amount;
  end if;
  if pr.advances > 0 and v_recorded > 0 then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (pr.branch_id, p_method, 'salary', 'in', least(pr.advances, v_recorded), 'payrolls', pr.id);
  end if;

  update public.payrolls set status = 'paid', paid_at = now(), payment_method_id = p_method where id = pr.id;
  update public.commissions set status = 'paid' where payroll_id = pr.id;

  select count(*) into v_done from public.payrolls where period_id = pr.period_id and status <> 'paid';
  if v_done = 0 then update public.payroll_periods set status = 'paid' where id = pr.period_id; end if;
end $$;

-- ───────────────────────── 12) دوال الواجهة (RPC) ─────────────────────────
-- قيد يومية يدوي: p = { entry_date, branch_id?, description, lines:[{account_id, debit?, credit?, branch_id?, memo?, party_type?, party_id?}] }
create or replace function public.fn_post_manual_journal(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  l jsonb; v_d numeric := 0; v_c numeric := 0;
begin
  if not public.has_permission('accounting', 'create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) < 2 then raise exception 'JE_NEEDS_TWO_LINES'; end if;
  for l in select * from jsonb_array_elements(p -> 'lines') loop
    if not public.can_access_branch(coalesce(nullif(l ->> 'branch_id', '')::uuid, v_branch)) then
      raise exception 'FORBIDDEN_BRANCH';
    end if;
    v_d := v_d + coalesce((l ->> 'debit')::numeric, 0);
    v_c := v_c + coalesce((l ->> 'credit')::numeric, 0);
  end loop;
  if v_d = 0 or round(v_d, 2) <> round(v_c, 2) then raise exception 'JE_UNBALANCED'; end if;
  return public.internal_post_je(null, null, null, coalesce(nullif(p ->> 'entry_date', '')::date, current_date),
                                 v_branch, nullif(p ->> 'description', ''), p -> 'lines');
end $$;

-- عكس قيد يدوي (قيود المستندات تُصحَّح من المستند نفسه)
create or replace function public.fn_reverse_journal_entry(p_entry uuid, p_reason text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype;
begin
  if not public.has_permission('accounting', 'cancel') then raise exception 'FORBIDDEN'; end if;
  select * into e from public.journal_entries where id = p_entry;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if not public.can_access_branch(e.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if e.source_type is not null then raise exception 'ENTRY_IS_AUTOMATIC: قيد مولَّد من مستند'; end if;
  return public.internal_reverse_je(p_entry, current_date, p_reason);
end $$;

-- إقفال الفترة المحاسبية (يمنع القيود اليدوية حتى هذا التاريخ)
create or replace function public.fn_set_accounting_lock(p_date date) returns void
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  select id into v_id from public.settings where key = 'accounting.lock_date' and branch_id is null;
  if v_id is null then
    insert into public.settings (key, value) values ('accounting.lock_date', jsonb_build_object('value', p_date));
  else
    update public.settings set value = jsonb_build_object('value', p_date) where id = v_id;
  end if;
end $$;

-- ───────────────────────── 13) التقارير المالية (من الأستاذ العام فقط) ─────────────────────────
-- ميزان المراجعة: رصيد أول المدة (مدين − دائن) + حركة الفترة + الرصيد الختامي
create or replace function public.fn_trial_balance(p_from date, p_to date, p_branch uuid default null)
returns table (account_id uuid, account_code text, account_name text, account_type public.account_type,
               parent_id uuid, is_group boolean, opening numeric, period_debit numeric, period_credit numeric, closing numeric)
language sql stable security invoker set search_path = public as $$
  select a.id, a.code, a.name, a.account_type, a.parent_id, a.is_group,
         coalesce(sum(x.debit - x.credit) filter (where x.entry_date < p_from), 0),
         coalesce(sum(x.debit)  filter (where x.entry_date between p_from and p_to), 0),
         coalesce(sum(x.credit) filter (where x.entry_date between p_from and p_to), 0),
         coalesce(sum(x.debit - x.credit) filter (where x.entry_date <= p_to), 0)
    from public.accounts a
    left join (select l.account_id, l.debit, l.credit, e.entry_date
                 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                where p_branch is null or l.branch_id = p_branch) x on x.account_id = a.id
   group by a.id
   order by a.code
$$;

-- قائمة الدخل: الإيرادات (دائن − مدين) والمصروفات (مدين − دائن) خلال الفترة
create or replace function public.fn_income_statement(p_from date, p_to date, p_branch uuid default null)
returns table (account_id uuid, account_code text, account_name text, account_type public.account_type,
               parent_id uuid, amount numeric)
language sql stable security invoker set search_path = public as $$
  select a.id, a.code, a.name, a.account_type, a.parent_id,
         coalesce(sum(case when a.account_type = 'revenue' then x.credit - x.debit else x.debit - x.credit end), 0)
    from public.accounts a
    left join (select l.account_id, l.debit, l.credit
                 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                where e.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)) x
           on x.account_id = a.id
   where a.account_type in ('revenue', 'expense') and not a.is_group
   group by a.id
   order by a.code
$$;

-- الميزانية العمومية في تاريخ معيّن + سطر «صافي الربح غير المقفل» (حساب افتراضي رمزه 3999)
create or replace function public.fn_balance_sheet(p_as_of date, p_branch uuid default null)
returns table (account_id uuid, account_code text, account_name text, account_type public.account_type,
               parent_id uuid, amount numeric)
language sql stable security invoker set search_path = public as $$
  with x as (
    select l.account_id, l.debit, l.credit
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where e.entry_date <= p_as_of and (p_branch is null or l.branch_id = p_branch)
  )
  select a.id, a.code, a.name, a.account_type, a.parent_id,
         coalesce(sum(case when a.account_type = 'asset' then x.debit - x.credit else x.credit - x.debit end), 0)
    from public.accounts a left join x on x.account_id = a.id
   where a.account_type in ('asset', 'liability', 'equity') and not a.is_group
   group by a.id
  union all
  select null::uuid, '3999', 'صافي الربح (الخسارة) المرحّل غير المقفل', 'equity'::public.account_type,
         (select id from public.accounts where code = '3'),
         coalesce((select sum(x.credit - x.debit) from x join public.accounts a on a.id = x.account_id
                    where a.account_type in ('revenue', 'expense')), 0)
  order by 2
$$;

-- كشف حساب (دفتر الأستاذ) مع الرصيد الجاري
create or replace function public.fn_account_ledger(p_account uuid, p_from date, p_to date, p_branch uuid default null)
returns table (line_id bigint, entry_id uuid, entry_no text, entry_date date, description text, memo text,
               branch_id uuid, debit numeric, credit numeric, balance numeric)
language sql stable security invoker set search_path = public as $$
  with opening as (
    select coalesce(sum(l.debit - l.credit), 0) as amt
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.account_id = p_account and e.entry_date < p_from and (p_branch is null or l.branch_id = p_branch)
  ), ln as (
    select l.id as lid, l.entry_id as eid, e.entry_no as eno, e.entry_date as edate, e.description as edesc,
           l.memo as lmemo, l.branch_id as lbranch, l.debit as ldebit, l.credit as lcredit
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.account_id = p_account and e.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)
  )
  select null::bigint, null::uuid, null::text, p_from, 'رصيد افتتاحي'::text, null::text, null::uuid,
         0::numeric, 0::numeric, (select amt from opening)
  union all
  select r.lid, r.eid, r.eno, r.edate, r.edesc, r.lmemo, r.lbranch, r.ldebit, r.lcredit,
         (select amt from opening) + sum(r.ldebit - r.lcredit) over (order by r.edate, r.lid)
    from ln r
  order by 4, 1 nulls first
$$;

-- مطابقة الأستاذ العام مع الدفاتر المساعدة: الفرق يجب أن يكون صفراً
create or replace view public.v_accounting_reconciliation with (security_invoker = true) as
select 'receivables'::text as code, 'العملاء'::text as label,
       coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.account_mappings m
                  on m.account_id = l.account_id and m.key = 'receivables'), 0) as ledger_balance,
       coalesce((select sum(balance_due) from public.v_customer_balance), 0) as subledger_balance
union all
select 'payables', 'الموردون',
       coalesce((select sum(l.credit - l.debit) from public.journal_lines l join public.account_mappings m
                  on m.account_id = l.account_id and m.key = 'payables'), 0),
       coalesce((select sum(balance) from public.v_supplier_balance), 0)
union all
select 'inventory', 'المخزون (بالتكلفة الفعلية للدفعات)',
       coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.account_mappings m
                  on m.account_id = l.account_id and m.key = 'inventory'), 0),
       coalesce((select sum(qty_on_hand * unit_cost) from public.stock_layers), 0)
union all
select 'payroll', 'رواتب مستحقة غير مصروفة',
       coalesce((select sum(l.credit - l.debit) from public.journal_lines l join public.account_mappings m
                  on m.account_id = l.account_id and m.key = 'payroll_payable'), 0),
       coalesce((select sum(net_salary) from public.payrolls where status = 'approved'), 0);

-- قائمة الدخل القديمة كانت تقديرية (مرتجعات شاملة الضريبة ومبيعات بدونها)؛ حلّت محلها fn_income_statement
drop view if exists public.v_branch_pnl;

-- ───────────────────────── 14) التعبئة التاريخية للبيانات القائمة ─────────────────────────
-- يرحّل المستندات الموجودة قبل هذا التصحيح (آمن عند التكرار: القيد الفعّال لا يتكرر)
do $$
declare r record; v_has_main boolean;
begin
  select exists (select 1 from public.branches where type = 'main_warehouse') into v_has_main;
  if not v_has_main then return; end if;

  -- مصروفات الرواتب القديمة تُوسم بكشفها لتُستثنى من الترحيل العادي
  update public.expenses x set payroll_id = pr.id
    from public.payrolls pr
   where x.payroll_id is null and pr.status = 'paid' and x.responsible_employee_id = pr.employee_id
     and x.branch_id = pr.branch_id and pr.paid_at is not null
     and x.created_at between pr.paid_at - interval '2 minutes' and pr.paid_at + interval '2 minutes'
     and x.category_id in (select id from public.expense_categories where kind in ('salary', 'commission'));

  for r in select id from public.customers where opening_balance <> 0 loop perform public.internal_post_customer_opening(r.id, false); end loop;
  for r in select id from public.suppliers where opening_balance <> 0 loop perform public.internal_post_supplier_opening(r.id, false); end loop;
  for r in select id from public.stock_movements where movement_type = 'opening' order by id loop perform public.internal_post_opening_stock(r.id); end loop;

  for r in select id from public.purchase_invoices where status = 'posted' order by invoice_date loop perform public.internal_post_purchase(r.id); end loop;
  for r in select id from public.supplier_payments order by paid_at loop perform public.internal_post_supplier_payment(r.id); end loop;
  for r in select id from public.purchase_returns where status = 'posted' loop perform public.internal_post_purchase_return(r.id); end loop;

  for r in select id from public.sales_invoices where status <> 'cancelled' order by invoice_date loop perform public.internal_post_sale(r.id); end loop;
  for r in select id from public.customer_payments order by paid_at loop perform public.internal_post_customer_payment(r.id); end loop;
  for r in select id from public.sales_returns where status = 'posted' loop perform public.internal_post_sales_return(r.id); end loop;
  for r in select id from public.exchanges where status = 'posted' loop perform public.internal_post_exchange(r.id); end loop;

  for r in select id from public.expenses where status = 'posted' and payroll_id is null order by expense_date loop perform public.internal_post_expense(r.id); end loop;
  for r in select id from public.other_incomes order by income_date loop perform public.internal_post_other_income(r.id); end loop;
  for r in select id from public.damaged_items where source_type = 'manual' loop perform public.internal_post_damage(r.id); end loop;
  for r in select id from public.stock_counts where status = 'approved' loop perform public.internal_post_stock_count(r.id); end loop;

  for r in select id, status from public.stock_transfers where status <> 'created' loop
    perform public.internal_post_transfer_issue(r.id);
    if r.status in ('received', 'has_difference') then perform public.internal_post_transfer_receive(r.id); end if;
  end loop;

  for r in select id from public.shifts where status = 'closed' and coalesce(difference, 0) <> 0 loop perform public.internal_post_shift_difference(r.id); end loop;
  for r in select id from public.branch_settlements where status = 'approved' loop
    -- القيد فقط: حركات الصندوق التاريخية لا تُنشأ بأثر رجعي
    perform public.internal_post_je('branch_settlements', r.id::text, 'approve',
      (select settlement_date from public.branch_settlements where id = r.id),
      (select branch_id from public.branch_settlements where id = r.id), 'تسوية فرع',
      jsonb_build_array(
        public.internal_line(public.internal_acc('inter_branch'), (select amount from public.branch_settlements where id = r.id), 0,
                             (select branch_id from public.branch_settlements where id = r.id)),
        public.internal_line(public.internal_method_acc((select payment_method_id from public.branch_settlements where id = r.id)), 0,
                             (select amount from public.branch_settlements where id = r.id), (select branch_id from public.branch_settlements where id = r.id)),
        public.internal_line(public.internal_method_acc((select payment_method_id from public.branch_settlements where id = r.id)),
                             (select amount from public.branch_settlements where id = r.id), 0, public.internal_main_branch()),
        public.internal_line(public.internal_acc('inter_branch'), 0, (select amount from public.branch_settlements where id = r.id), public.internal_main_branch())));
  end loop;

  for r in select id from public.employee_adjustments where adj_type = 'advance' order by adj_date loop perform public.internal_post_advance(r.id, false); end loop;
  for r in select id from public.payrolls where status in ('approved', 'paid') loop perform public.internal_post_payroll_accrual(r.id); end loop;
  for r in select id from public.payrolls where status = 'paid' loop perform public.internal_post_payroll_payment(r.id); end loop;
end $$;

-- ───────────────────────── 15) صلاحيات التنفيذ ─────────────────────────
-- دوال الترحيل الداخلية لا تُستدعى من الواجهة إطلاقاً (وإلا أمكن تزوير قيود)
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and (p.proname like 'internal\_post\_%' or p.proname in ('internal_acc','internal_line','internal_method_acc',
            'internal_main_branch','internal_reverse_je') or p.proname like 'trg\_acc\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('fn_post_manual_journal','fn_reverse_journal_entry','fn_set_accounting_lock',
            'fn_trial_balance','fn_income_statement','fn_balance_sheet','fn_account_ledger')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;


-- ###################### 9) 20260101000800_accounting_complete.sql ######################
-- =====================================================================
--  تصحيح 08: استكمال النظام المحاسبي
--  مراكز التكلفة · السنوات المالية والإقفال · القيد الافتتاحي · مسودات القيود (إعداد ← اعتماد)
--  القيود الدورية المتكررة · سندات القبض والصرف · الشيكات الواردة والصادرة · التسوية البنكية
--  الأصول الثابتة والإهلاك · الموازنات (المخطط مقابل الفعلي) · أعمار الديون · قائمة التدفقات النقدية
--  تقرير مراكز التكلفة · كشف حساب الأطراف · تسويات المخزون وأرصدة أول المدة · صلاحيات الأقسام الجديدة
--
--  يُنفَّذ بعد patch_07 (20260101000700_accounting.sql). إضافي بالكامل: لا يحذف جدولاً ولا عموداً،
--  ويستبدل فقط دوال قائمة بنسخ متوافقة (نفس التوقيع) لإضافة مركز التكلفة واستثناء قيد الإقفال من قائمة الدخل.
-- =====================================================================

-- ───────────────────────── 1) أنواع جديدة لدفتر الصندوق ─────────────────────────
alter type public.cash_tx_type add value if not exists 'voucher';
alter type public.cash_tx_type add value if not exists 'cheque';
alter type public.cash_tx_type add value if not exists 'asset';

-- ───────────────────────── 2) حسابات وأدوار ترحيل إضافية ─────────────────────────
do $$
declare r record;
begin
  for r in select * from (values
    ('1104', 'شيكات تحت التحصيل',            'asset',     '11', false),
    ('1170', 'مصروفات مدفوعة مقدماً',         'asset',     '11', false),
    ('1204', 'المباني',                       'asset',     '12', false),
    ('1205', 'السيارات ووسائل النقل',         'asset',     '12', false),
    ('1206', 'أجهزة الحاسب والبرمجيات',       'asset',     '12', false),
    ('2105', 'شيكات مستحقة الدفع',            'liability', '21', false),
    ('2106', 'إيرادات مقبوضة مقدماً',         'liability', '21', false),
    ('4202', 'أرباح بيع أصول ثابتة',          'revenue',   '42', false),
    ('63',   'مصروفات أخرى وإهلاكات',         'expense',   '6',  true),
    ('6301', 'مصروف الإهلاك',                 'expense',   '63', false),
    ('6302', 'خسائر بيع واستبعاد أصول',       'expense',   '63', false),
    ('6303', 'مصروفات وعمولات بنكية',         'expense',   '63', false)
  ) as t(code, name, atype, parent, grp)
  loop
    -- يُضاف فقط إن كان الأب موجوداً ومن نفس النوع ومجموعة (حتى لا يتعارض مع دليل عدّله العميل)
    if exists (select 1 from public.accounts p where p.code = r.parent and p.is_group and p.account_type::text = r.atype) then
      insert into public.accounts (code, name, account_type, parent_id, is_group, is_system)
      values (r.code, r.name, r.atype::public.account_type, (select id from public.accounts where code = r.parent), r.grp, true)
      on conflict (code) do nothing;
    end if;
  end loop;
end $$;

insert into public.account_mappings (key, label, account_id)
select m.key, m.label, a.id
from (values
  ('cheques_receivable',       'شيكات تحت التحصيل',              '1104'),
  ('cheques_payable',          'شيكات مستحقة الدفع',             '2105'),
  ('fixed_assets_default',     'الأصول الثابتة (افتراضي)',        '1202'),
  ('accumulated_depreciation', 'مجمع الإهلاك',                    '1203'),
  ('depreciation_expense',     'مصروف الإهلاك',                   '6301'),
  ('asset_disposal_gain',      'أرباح بيع أصول ثابتة',            '4202'),
  ('asset_disposal_loss',      'خسائر بيع واستبعاد أصول',         '6302'),
  ('retained_earnings',        'الأرباح المبقاة (قيد الإقفال)',    '3103'),
  ('stock_adjustment',         'تسويات المخزون اليدوية',          '5102')
) as m(key, label, code)
join public.accounts a on a.code = m.code and not a.is_group
on conflict (key) do nothing;

-- ───────────────────────── 3) مراكز التكلفة ─────────────────────────
create table if not exists public.cost_centers (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  parent_id  uuid references public.cost_centers(id),
  is_group   boolean not null default false,
  is_active  boolean not null default true,
  note       text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_cost_centers_parent on public.cost_centers (parent_id);

alter table public.journal_lines add column if not exists cost_center_id uuid references public.cost_centers(id);
alter table public.expenses      add column if not exists cost_center_id uuid references public.cost_centers(id);
create index if not exists idx_jl_cost_center on public.journal_lines (cost_center_id) where cost_center_id is not null;

create or replace function public.trg_cost_center_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if exists (select 1 from public.journal_lines where cost_center_id = old.id) then
      raise exception 'COST_CENTER_HAS_ENTRIES: عليه قيود'; end if;
    if exists (select 1 from public.cost_centers where parent_id = old.id) then
      raise exception 'COST_CENTER_HAS_CHILDREN: له مراكز فرعية'; end if;
    return old;
  end if;
  if new.parent_id is not null then
    if new.parent_id = new.id or not exists (select 1 from public.cost_centers where id = new.parent_id and is_group) then
      raise exception 'COST_CENTER_PARENT_INVALID: الأب يجب أن يكون مركزاً رئيسياً'; end if;
  end if;
  if tg_op = 'UPDATE' and new.is_group and not old.is_group
     and exists (select 1 from public.journal_lines where cost_center_id = old.id) then
    raise exception 'COST_CENTER_HAS_ENTRIES: لا يتحول لمركز رئيسي وعليه قيود';
  end if;
  return new;
end $$;
drop trigger if exists cost_center_guard on public.cost_centers;
create trigger cost_center_guard before insert or update or delete on public.cost_centers
  for each row execute function public.trg_cost_center_guard();
drop trigger if exists set_updated_at on public.cost_centers;
create trigger set_updated_at before update on public.cost_centers for each row execute function public.trg_set_updated_at();

-- سطر القيد لا يُحمَّل على مركز رئيسي أو موقوف
create or replace function public.trg_jl_cost_center_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare c public.cost_centers%rowtype;
begin
  if new.cost_center_id is null then return new; end if;
  select * into c from public.cost_centers where id = new.cost_center_id;
  if not found or c.is_group then raise exception 'COST_CENTER_IS_GROUP: لا يُحمَّل على مركز رئيسي'; end if;
  if not c.is_active then raise exception 'COST_CENTER_INACTIVE: مركز التكلفة موقوف'; end if;
  return new;
end $$;
drop trigger if exists jl_cost_center_check on public.journal_lines;
create trigger jl_cost_center_check before insert on public.journal_lines
  for each row execute function public.trg_jl_cost_center_check();

-- سطر قيد مع مركز تكلفة
create or replace function public.internal_line_cc(p_account uuid, p_debit numeric, p_credit numeric,
  p_branch uuid default null, p_memo text default null, p_party_type text default null, p_party uuid default null,
  p_cost_center uuid default null)
returns jsonb language sql immutable as $$
  select public.internal_line(p_account, p_debit, p_credit, p_branch, p_memo, p_party_type, p_party)
         || jsonb_strip_nulls(jsonb_build_object('cost_center_id', p_cost_center))
$$;

-- محرك الترحيل: نفس النسخة السابقة + حمل مركز التكلفة من السطر
create or replace function public.internal_post_je(
  p_source_type text, p_source_id text, p_event text, p_date date, p_branch uuid,
  p_desc text, p_lines jsonb, p_replace boolean default false) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_old uuid; l jsonb; v_n int := 0; v_net numeric;
begin
  if p_source_type is not null then
    select id into v_old from public.journal_entries
     where source_type = p_source_type and source_id = p_source_id and source_event = p_event
       and reversal_of is null and status = 'posted';
    if v_old is not null then
      if not p_replace then return v_old; end if;
      perform public.internal_reverse_je(v_old, p_date, 'تحديث المصدر');
    end if;
  end if;

  if not exists (
    select 1 from jsonb_array_elements(p_lines) e
     where round(coalesce((e ->> 'debit')::numeric, 0) - coalesce((e ->> 'credit')::numeric, 0), 2) <> 0
  ) then return null; end if;

  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event)
  values (coalesce(p_date, current_date), p_branch, p_desc, p_source_type, p_source_id, p_event)
  returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_net := round(coalesce((l ->> 'debit')::numeric, 0) - coalesce((l ->> 'credit')::numeric, 0), 2);
    continue when v_net = 0;
    v_n := v_n + 1;
    insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id, cost_center_id)
    values (v_id, v_n, (l ->> 'account_id')::uuid, coalesce(nullif(l ->> 'branch_id', '')::uuid, p_branch),
            greatest(v_net, 0), greatest(-v_net, 0), l ->> 'memo', l ->> 'party_type', nullif(l ->> 'party_id', '')::uuid,
            nullif(l ->> 'cost_center_id', '')::uuid);
  end loop;
  return v_id;
end $$;

-- عكس القيد: نفس النسخة السابقة + نسخ مركز التكلفة (وإلا بقي أثر القيد المعكوس في تقرير مراكز التكلفة)
create or replace function public.internal_reverse_je(p_entry uuid, p_date date default current_date, p_reason text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype; v_id uuid;
begin
  select * into e from public.journal_entries where id = p_entry for update;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if e.status <> 'posted' or e.reversal_of is not null then raise exception 'ENTRY_NOT_REVERSIBLE'; end if;
  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event, reversal_of)
  values (coalesce(p_date, current_date), e.branch_id,
          'عكس القيد ' || e.entry_no || coalesce(' — ' || p_reason, ''), e.source_type, e.source_id, e.source_event, e.id)
  returning id into v_id;
  insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id, cost_center_id)
  select v_id, line_no, account_id, branch_id, credit, debit, memo, party_type, party_id, cost_center_id
    from public.journal_lines where entry_id = e.id;
  update public.journal_entries set status = 'reversed', reversed_by = v_id where id = e.id;
  return v_id;
end $$;

-- المصروف: نفس النسخة السابقة + مركز التكلفة على سطر المصروف
create or replace function public.internal_post_expense(p_exp uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.expenses%rowtype; v_acc uuid; v_cat text;
begin
  select * into e from public.expenses where id = p_exp;
  if not found or e.status <> 'posted' or e.payroll_id is not null then return; end if;
  select coalesce(account_id, public.internal_acc('expense_default')), name into v_acc, v_cat
    from public.expense_categories where id = e.category_id;
  perform public.internal_post_je('expenses', p_exp::text, 'post', e.expense_date, e.branch_id,
    'مصروف: ' || coalesce(v_cat, '') || coalesce(' — ' || e.description, ''),
    jsonb_build_array(
      public.internal_line_cc(v_acc, e.amount, 0, e.branch_id, null, null, null, e.cost_center_id),
      public.internal_line(public.internal_method_acc(e.payment_method_id), 0, e.amount, e.branch_id)));
end $$;

-- ───────────────────────── 4) إقفال الفترة: دوال مساعدة ─────────────────────────
create or replace function public.internal_lock_date() returns date
language sql stable security definer set search_path = public as $$
  select nullif(value ->> 'value', '')::date from public.settings where key = 'accounting.lock_date' and branch_id is null limit 1
$$;

-- يمنع أي مستند جديد (من الأقسام الجديدة) بتاريخ داخل فترة مقفلة
create or replace function public.internal_assert_open(p_date date) returns void
language plpgsql stable security definer set search_path = public as $$
declare v_lock date := public.internal_lock_date();
begin
  if v_lock is not null and coalesce(p_date, current_date) <= v_lock then
    raise exception 'PERIOD_LOCKED: %', v_lock;
  end if;
end $$;

create or replace function public.internal_set_lock(p_date date) returns void
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  select id into v_id from public.settings where key = 'accounting.lock_date' and branch_id is null;
  if v_id is null then
    insert into public.settings (key, value) values ('accounting.lock_date', jsonb_build_object('value', p_date));
  else
    update public.settings set value = jsonb_build_object('value', p_date) where id = v_id;
  end if;
end $$;

-- ───────────────────────── 5) القيد اليدوي (مشترك بين القيد المباشر والمسودات) ─────────────────────────
create or replace function public.internal_post_manual(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  l jsonb; v_d numeric := 0; v_c numeric := 0;
begin
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) < 2 then raise exception 'JE_NEEDS_TWO_LINES'; end if;
  for l in select * from jsonb_array_elements(p -> 'lines') loop
    if not public.can_access_branch(coalesce(nullif(l ->> 'branch_id', '')::uuid, v_branch)) then
      raise exception 'FORBIDDEN_BRANCH';
    end if;
    if coalesce((l ->> 'debit')::numeric, 0) < 0 or coalesce((l ->> 'credit')::numeric, 0) < 0 then
      raise exception 'JE_NEGATIVE_AMOUNT';
    end if;
    v_d := v_d + coalesce((l ->> 'debit')::numeric, 0);
    v_c := v_c + coalesce((l ->> 'credit')::numeric, 0);
  end loop;
  if v_d = 0 or round(v_d, 2) <> round(v_c, 2) then raise exception 'JE_UNBALANCED'; end if;
  return public.internal_post_je(null, null, null, coalesce(nullif(p ->> 'entry_date', '')::date, current_date),
                                 v_branch, nullif(p ->> 'description', ''), p -> 'lines');
end $$;

create or replace function public.fn_post_manual_journal(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
begin
  if not public.has_permission('accounting', 'create') then raise exception 'FORBIDDEN'; end if;
  return public.internal_post_manual(p);
end $$;

-- عكس قيد: اليدوي والدوري (قيود المستندات تُصحَّح من المستند نفسه)
create or replace function public.fn_reverse_journal_entry(p_entry uuid, p_reason text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype;
begin
  if not public.has_permission('accounting', 'cancel') then raise exception 'FORBIDDEN'; end if;
  select * into e from public.journal_entries where id = p_entry;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if not public.can_access_branch(e.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if e.source_type is not null and e.source_type <> 'recurring_entries' then
    raise exception 'ENTRY_IS_AUTOMATIC: قيد مولَّد من مستند';
  end if;
  perform public.internal_assert_open(current_date);
  return public.internal_reverse_je(p_entry, current_date, p_reason);
end $$;

-- ───────────────────────── 6) القيد الافتتاحي (أرصدة أول المدة للحسابات) ─────────────────────────
-- p = { entry_date, branch_id?, lines:[{account_id, debit?, credit?, cost_center_id?, party_type?, party_id?, memo?}] }
-- الفرق يُرحَّل تلقائياً إلى «أرصدة افتتاحية». إعادة الحفظ تعكس القيد السابق لنفس الفرع وتنشئ بديلاً.
create or replace function public.fn_post_opening_entry(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  v_date date := coalesce(nullif(p ->> 'entry_date', '')::date, current_date);
  v_lines jsonb := '[]'::jsonb; l jsonb; v_net numeric := 0;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(v_date);
  for l in select * from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    if coalesce((l ->> 'debit')::numeric, 0) < 0 or coalesce((l ->> 'credit')::numeric, 0) < 0 then
      raise exception 'JE_NEGATIVE_AMOUNT';
    end if;
    v_lines := v_lines || ((l - 'branch_id') || jsonb_build_object('branch_id', v_branch));
    v_net := v_net + coalesce((l ->> 'debit')::numeric, 0) - coalesce((l ->> 'credit')::numeric, 0);
  end loop;
  if jsonb_array_length(v_lines) = 0 then raise exception 'JE_NEEDS_TWO_LINES'; end if;
  v_lines := v_lines || public.internal_line(public.internal_acc('opening_equity'), greatest(-v_net, 0), greatest(v_net, 0),
                                             v_branch, 'فرق القيد الافتتاحي');
  return public.internal_post_je('opening_entry', v_branch::text, 'opening', v_date, v_branch, 'القيد الافتتاحي', v_lines, true);
end $$;

-- ───────────────────────── 7) السنوات المالية والإقفال ─────────────────────────
create table if not exists public.fiscal_years (
  id               uuid primary key default gen_random_uuid(),
  name             text not null unique,
  start_date       date not null,
  end_date         date not null,
  status           text not null default 'open' check (status in ('open','closed')),
  closing_entry_id uuid references public.journal_entries(id),
  closed_at        timestamptz,
  closed_by        uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (end_date > start_date)
);

create or replace function public.trg_fiscal_year_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'open' then raise exception 'FY_CLOSED: لا تُحذف سنة مقفلة'; end if;
    return old;
  end if;
  if exists (select 1 from public.fiscal_years f where f.id <> new.id
              and daterange(f.start_date, f.end_date, '[]') && daterange(new.start_date, new.end_date, '[]')) then
    raise exception 'FY_OVERLAP: الفترة تتداخل مع سنة مالية أخرى';
  end if;
  if tg_op = 'UPDATE' and old.status = 'closed' and current_setting('app.fy_internal', true) is distinct from 'on' then
    raise exception 'FY_CLOSED: أعد فتح السنة أولاً';
  end if;
  return new;
end $$;
drop trigger if exists fiscal_year_guard on public.fiscal_years;
create trigger fiscal_year_guard before insert or update or delete on public.fiscal_years
  for each row execute function public.trg_fiscal_year_guard();
drop trigger if exists set_updated_at on public.fiscal_years;
create trigger set_updated_at before update on public.fiscal_years for each row execute function public.trg_set_updated_at();

-- إقفال سنة: تصفير الإيرادات والمصروفات (لكل حساب وفرع) وترحيل الصافي إلى الأرباح المبقاة، ثم قفل الفترة
create or replace function public.fn_close_fiscal_year(p_id uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare fy public.fiscal_years%rowtype; r record; v_lines jsonb := '[]'::jsonb; v_id uuid;
        v_re uuid := public.internal_acc('retained_earnings'); v_lock date;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  if not public.sees_all_branches() then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into fy from public.fiscal_years where id = p_id for update;
  if not found then raise exception 'FY_NOT_FOUND'; end if;
  if fy.status <> 'open' then raise exception 'FY_NOT_OPEN'; end if;
  if exists (select 1 from public.fiscal_years where status = 'open' and end_date < fy.start_date) then
    raise exception 'FY_PREVIOUS_OPEN: أقفل السنة السابقة أولاً';
  end if;
  if exists (select 1 from public.journal_drafts where status = 'draft' and entry_date between fy.start_date and fy.end_date) then
    raise exception 'FY_HAS_DRAFTS: توجد مسودات قيود غير معتمدة داخل السنة';
  end if;

  for r in
    select l.account_id, l.branch_id, sum(l.debit - l.credit) as net
      from public.journal_lines l
      join public.journal_entries e on e.id = l.entry_id
      join public.accounts a on a.id = l.account_id
     where a.account_type in ('revenue','expense') and e.entry_date between fy.start_date and fy.end_date
       and coalesce(e.source_type, '') <> 'fiscal_years'
     group by l.account_id, l.branch_id
    having sum(l.debit - l.credit) <> 0
  loop
    v_lines := v_lines || public.internal_line(r.account_id, greatest(-r.net, 0), greatest(r.net, 0), r.branch_id, 'إقفال');
  end loop;

  for r in
    select l.branch_id, sum(l.debit - l.credit) as net
      from public.journal_lines l
      join public.journal_entries e on e.id = l.entry_id
      join public.accounts a on a.id = l.account_id
     where a.account_type in ('revenue','expense') and e.entry_date between fy.start_date and fy.end_date
       and coalesce(e.source_type, '') <> 'fiscal_years'
     group by l.branch_id
    having sum(l.debit - l.credit) <> 0
  loop
    v_lines := v_lines || public.internal_line(v_re, greatest(r.net, 0), greatest(-r.net, 0), r.branch_id,
                                               case when r.net > 0 then 'صافي خسارة السنة' else 'صافي ربح السنة' end);
  end loop;

  v_id := public.internal_post_je('fiscal_years', fy.id::text, 'close', fy.end_date, public.internal_main_branch(),
                                  'قيد إقفال السنة المالية ' || fy.name, v_lines);

  perform set_config('app.fy_internal', 'on', true);
  update public.fiscal_years set status = 'closed', closing_entry_id = v_id, closed_at = now(), closed_by = auth.uid() where id = fy.id;
  perform set_config('app.fy_internal', 'off', true);

  v_lock := public.internal_lock_date();
  if v_lock is null or v_lock < fy.end_date then perform public.internal_set_lock(fy.end_date); end if;
  return v_id;
end $$;

create or replace function public.fn_reopen_fiscal_year(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare fy public.fiscal_years%rowtype; v_lock date;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  if not public.sees_all_branches() then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into fy from public.fiscal_years where id = p_id for update;
  if not found then raise exception 'FY_NOT_FOUND'; end if;
  if fy.status <> 'closed' then raise exception 'FY_NOT_CLOSED'; end if;
  if exists (select 1 from public.fiscal_years where status = 'closed' and start_date > fy.end_date) then
    raise exception 'FY_LATER_CLOSED: أعد فتح السنة اللاحقة أولاً';
  end if;
  if fy.closing_entry_id is not null then
    perform public.internal_reverse_je(fy.closing_entry_id, fy.end_date, 'إعادة فتح السنة ' || fy.name);
  end if;
  perform set_config('app.fy_internal', 'on', true);
  update public.fiscal_years set status = 'open', closing_entry_id = null, closed_at = null, closed_by = null where id = fy.id;
  perform set_config('app.fy_internal', 'off', true);
  v_lock := public.internal_lock_date();
  if v_lock is not null and v_lock >= fy.start_date then perform public.internal_set_lock(fy.start_date - 1); end if;
end $$;

-- قائمة الدخل: نفس النسخة السابقة مع استثناء قيود الإقفال (وإلا ظهرت أرباح السنة المقفلة صفراً)
create or replace function public.fn_income_statement(p_from date, p_to date, p_branch uuid default null)
returns table (account_id uuid, account_code text, account_name text, account_type public.account_type,
               parent_id uuid, amount numeric)
language sql stable security invoker set search_path = public as $$
  select a.id, a.code, a.name, a.account_type, a.parent_id,
         coalesce(sum(case when a.account_type = 'revenue' then x.credit - x.debit else x.debit - x.credit end), 0)
    from public.accounts a
    left join (select l.account_id, l.debit, l.credit
                 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                where e.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)
                  and coalesce(e.source_type, '') <> 'fiscal_years') x
           on x.account_id = a.id
   where a.account_type in ('revenue', 'expense') and not a.is_group
   group by a.id
   order by a.code
$$;

-- ───────────────────────── 8) مسودات القيود (إعداد ← اعتماد) ─────────────────────────
create table if not exists public.journal_drafts (
  id              uuid primary key default gen_random_uuid(),
  draft_no        text unique,
  entry_date      date not null default current_date,
  branch_id       uuid not null references public.branches(id),
  description     text,
  lines           jsonb not null default '[]'::jsonb,
  status          text not null default 'draft' check (status in ('draft','posted','rejected')),
  posted_entry_id uuid references public.journal_entries(id),
  reviewed_by     uuid,
  reviewed_at     timestamptz,
  review_note     text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_journal_drafts_status on public.journal_drafts (status, entry_date desc);
drop trigger if exists doc_no on public.journal_drafts;
create trigger doc_no before insert on public.journal_drafts for each row execute function public.trg_set_doc_no('jdraft', 'draft_no');
drop trigger if exists set_updated_at on public.journal_drafts;
create trigger set_updated_at before update on public.journal_drafts for each row execute function public.trg_set_updated_at();

create or replace function public.fn_post_journal_draft(p_id uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare d public.journal_drafts%rowtype; v_id uuid;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  select * into d from public.journal_drafts where id = p_id for update;
  if not found then raise exception 'DRAFT_NOT_FOUND'; end if;
  if d.status <> 'draft' then raise exception 'INVALID_STATUS: %', d.status; end if;
  v_id := public.internal_post_manual(jsonb_build_object(
    'entry_date', d.entry_date, 'branch_id', d.branch_id,
    'description', coalesce(d.description, 'قيد') || ' (مسودة ' || coalesce(d.draft_no, '') || ')', 'lines', d.lines));
  update public.journal_drafts set status = 'posted', posted_entry_id = v_id, reviewed_by = auth.uid(), reviewed_at = now() where id = d.id;
  return v_id;
end $$;

create or replace function public.fn_reject_journal_draft(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare d public.journal_drafts%rowtype;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  select * into d from public.journal_drafts where id = p_id for update;
  if not found then raise exception 'DRAFT_NOT_FOUND'; end if;
  if d.status <> 'draft' then raise exception 'INVALID_STATUS: %', d.status; end if;
  if not public.can_access_branch(d.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  update public.journal_drafts set status = 'rejected', review_note = p_note, reviewed_by = auth.uid(), reviewed_at = now() where id = d.id;
end $$;

-- ───────────────────────── 9) القيود الدورية المتكررة ─────────────────────────
create table if not exists public.recurring_entries (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  frequency     text not null default 'monthly' check (frequency in ('monthly','quarterly','yearly')),
  next_date     date not null,
  end_date      date,
  branch_id     uuid not null references public.branches(id),
  description   text,
  lines         jsonb not null,
  is_active     boolean not null default true,
  last_run_date date,
  runs_count    int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
drop trigger if exists set_updated_at on public.recurring_entries;
create trigger set_updated_at before update on public.recurring_entries for each row execute function public.trg_set_updated_at();

-- التحقق من توازن نموذج القيد الدوري عند الحفظ
create or replace function public.trg_recurring_validate() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_d numeric; v_c numeric; v_n int;
begin
  select count(*), coalesce(sum(coalesce((e ->> 'debit')::numeric, 0)), 0), coalesce(sum(coalesce((e ->> 'credit')::numeric, 0)), 0)
    into v_n, v_d, v_c from jsonb_array_elements(coalesce(new.lines, '[]'::jsonb)) e;
  if v_n < 2 then raise exception 'JE_NEEDS_TWO_LINES'; end if;
  if v_d = 0 or round(v_d, 2) <> round(v_c, 2) then raise exception 'JE_UNBALANCED'; end if;
  if new.end_date is not null and new.end_date < new.next_date and (tg_op = 'INSERT' or new.end_date is distinct from old.end_date) then
    raise exception 'INVALID_DATES';
  end if;
  return new;
end $$;
drop trigger if exists validate on public.recurring_entries;
create trigger validate before insert or update of lines, next_date, end_date on public.recurring_entries
  for each row execute function public.trg_recurring_validate();

create or replace function public.fn_run_recurring_entries(p_upto date default current_date) returns int
language plpgsql security definer set search_path = public as $$
declare r public.recurring_entries%rowtype; d date; v_step interval; v_n int := 0; v_guard int;
begin
  if not public.has_permission('accounting', 'create') then raise exception 'FORBIDDEN'; end if;
  for r in
    select * from public.recurring_entries
     where is_active and next_date <= p_upto and (end_date is null or next_date <= end_date)
     order by next_date for update
  loop
    continue when not public.can_access_branch(r.branch_id);
    v_step := case r.frequency when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 month' end;
    d := r.next_date; v_guard := 0;
    while d <= p_upto and (r.end_date is null or d <= r.end_date) and v_guard < 120 loop
      perform public.internal_assert_open(d);
      perform public.internal_post_je('recurring_entries', r.id::text, 'run-' || to_char(d, 'YYYY-MM-DD'), d, r.branch_id,
                                      coalesce(r.description, r.name) || ' — ' || to_char(d, 'YYYY-MM'), r.lines);
      v_n := v_n + 1; v_guard := v_guard + 1;
      d := (d + v_step)::date;
    end loop;
    update public.recurring_entries
       set next_date = d, last_run_date = (d - v_step)::date, runs_count = runs_count + v_guard,
           is_active = case when r.end_date is not null and d > r.end_date then false else is_active end
     where id = r.id;
  end loop;
  return v_n;
end $$;

-- ───────────────────────── 10) سندات القبض والصرف ─────────────────────────
create table if not exists public.vouchers (
  id                  uuid primary key default gen_random_uuid(),
  voucher_no          text unique,
  voucher_type        text not null check (voucher_type in ('receipt','payment')),
  voucher_date        date not null default current_date,
  branch_id           uuid not null references public.branches(id),
  payment_method_id   uuid not null references public.payment_methods(id),
  amount              numeric(14,2) not null check (amount > 0),
  party_type          text not null check (party_type in ('customer','supplier','employee','account')),
  customer_id         uuid references public.customers(id),
  supplier_id         uuid references public.suppliers(id),
  employee_id         uuid references public.employees(id),
  counter_account_id  uuid references public.accounts(id),
  cost_center_id      uuid references public.cost_centers(id),
  sales_invoice_id    uuid references public.sales_invoices(id),
  purchase_invoice_id uuid references public.purchase_invoices(id),
  ref_no              text,
  description         text,
  status              text not null default 'posted' check (status in ('posted','cancelled')),
  linked_table        text,
  linked_id           uuid,
  cancelled_at        timestamptz,
  cancelled_by        uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_vouchers_branch_date on public.vouchers (branch_id, voucher_date desc);
drop trigger if exists set_updated_at on public.vouchers;
create trigger set_updated_at before update on public.vouchers for each row execute function public.trg_set_updated_at();

-- p = { voucher_type, voucher_date?, branch_id, payment_method_id, amount, party_type,
--       customer_id?, supplier_id?, employee_id?, counter_account_id?, cost_center_id?,
--       sales_invoice_id?, purchase_invoice_id?, ref_no?, description? }
create or replace function public.fn_create_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_type text := p ->> 'voucher_type';
  v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid;
  v_amount numeric := round(coalesce((p ->> 'amount')::numeric, 0), 2);
  v_date date := coalesce(nullif(p ->> 'voucher_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid;
  v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid;
  v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_sinv uuid := nullif(p ->> 'sales_invoice_id', '')::uuid;
  v_pinv uuid := nullif(p ->> 'purchase_invoice_id', '')::uuid;
  v_desc text := nullif(p ->> 'description', '');
  v_id uuid; v_no text; v_link uuid; v_ltable text; v_macc uuid; v_other jsonb;
begin
  if not public.has_permission('vouchers', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_type not in ('receipt','payment') then raise exception 'INVALID_VOUCHER_TYPE'; end if;
  if v_party not in ('customer','supplier','employee','account') then raise exception 'INVALID_PARTY'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amount <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if not exists (select 1 from public.payment_methods where id = v_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);

  if v_party = 'customer' and v_cust is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'supplier' and v_sup is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'employee' and v_emp is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'account' then
    if v_counter is null then raise exception 'ACCOUNT_REQUIRED'; end if;
    if exists (select 1 from public.account_mappings m where m.account_id = v_counter
                and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable')) then
      raise exception 'ACCOUNT_IS_CONTROL: استخدم نوع الطرف المناسب (عميل/مورد/موظف) لهذا الحساب';
    end if;
  end if;
  if v_party = 'employee' and v_type = 'receipt' then
    raise exception 'EMPLOYEE_RECEIPT_NOT_ALLOWED: استرداد السلف يتم بالخصم من الراتب';
  end if;
  if v_sinv is not null and (v_party <> 'customer' or v_type <> 'receipt'
     or not exists (select 1 from public.sales_invoices where id = v_sinv and customer_id = v_cust)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_pinv is not null and (v_party <> 'supplier' or v_type <> 'payment'
     or not exists (select 1 from public.purchase_invoices where id = v_pinv and supplier_id = v_sup)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;

  v_no := public.internal_next_doc_no(case v_type when 'receipt' then 'rcpt' else 'pymt' end, v_branch);
  insert into public.vouchers (voucher_no, voucher_type, voucher_date, branch_id, payment_method_id, amount, party_type,
                               customer_id, supplier_id, employee_id, counter_account_id, cost_center_id,
                               sales_invoice_id, purchase_invoice_id, ref_no, description)
  values (v_no, v_type, v_date, v_branch, v_method, v_amount, v_party,
          case when v_party = 'customer' then v_cust end, case when v_party = 'supplier' then v_sup end,
          case when v_party = 'employee' then v_emp end, case when v_party = 'account' then v_counter end, v_cc,
          v_sinv, v_pinv, nullif(p ->> 'ref_no', ''), v_desc)
  returning id into v_id;

  -- المستندات المرتبطة بدفاتر قائمة: تُنشأ عبر جداولها حتى تبقى الأرصدة والدفاتر المساعدة متطابقة
  if v_party = 'customer' and v_type = 'receipt' then
    insert into public.customer_payments (customer_id, invoice_id, branch_id, amount, payment_method_id, paid_at)
    values (v_cust, v_sinv, v_branch, v_amount, v_method, v_date) returning id into v_link;
    v_ltable := 'customer_payments';
  elsif v_party = 'supplier' and v_type = 'payment' then
    insert into public.supplier_payments (supplier_id, invoice_id, amount, payment_method_id, paid_at, ref_no, note)
    values (v_sup, v_pinv, v_amount, v_method, v_date, coalesce(nullif(p ->> 'ref_no', ''), v_no), v_desc) returning id into v_link;
    v_ltable := 'supplier_payments';
  elsif v_party = 'employee' then
    insert into public.employee_adjustments (employee_id, adj_type, amount, adj_date, reason, payment_method_id)
    values (v_emp, 'advance', v_amount, v_date, coalesce(v_desc, 'سند صرف ' || v_no), v_method) returning id into v_link;
    v_ltable := 'employee_adjustments';
  else
    -- قيد مباشر: حساب عام، أو رد مبلغ لعميل، أو استرداد مبلغ من مورد
    v_macc := public.internal_method_acc(v_method);
    v_other := case v_party
      when 'customer' then public.internal_line(public.internal_acc('receivables'), 0, 0, v_branch, v_no, 'customer', v_cust)
      when 'supplier' then public.internal_line(public.internal_acc('payables'), 0, 0, v_branch, v_no, 'supplier', v_sup)
      else public.internal_line_cc(v_counter, 0, 0, v_branch, v_no, null, null, v_cc) end;
    v_other := v_other || case when v_type = 'receipt' then jsonb_build_object('debit', 0, 'credit', v_amount)
                               else jsonb_build_object('debit', v_amount, 'credit', 0) end;
    perform public.internal_post_je('vouchers', v_id::text, 'post', v_date, v_branch,
      case v_type when 'receipt' then 'سند قبض ' else 'سند صرف ' end || v_no || coalesce(' — ' || v_desc, ''),
      jsonb_build_array(
        public.internal_line(v_macc, case when v_type = 'receipt' then v_amount else 0 end,
                             case when v_type = 'payment' then v_amount else 0 end, v_branch),
        v_other));
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'voucher', (case when v_type = 'receipt' then 'in' else 'out' end)::public.flow_direction,
            v_amount, 'vouchers', v_id);
  end if;

  update public.vouchers set linked_table = v_ltable, linked_id = v_link where id = v_id;
  return jsonb_build_object('id', v_id, 'voucher_no', v_no);
end $$;

-- إلغاء سند: يُعكس قيده وحركة صندوقه (السندات المرتبطة بتحصيل/دفعة/سلفة تُصحَّح بسند معاكس)
create or replace function public.fn_cancel_voucher(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v public.vouchers%rowtype; v_je uuid;
begin
  if not public.has_permission('vouchers', 'cancel') then raise exception 'FORBIDDEN'; end if;
  select * into v from public.vouchers where id = p_id for update;
  if not found then raise exception 'VOUCHER_NOT_FOUND'; end if;
  if v.status <> 'posted' then raise exception 'INVALID_STATUS: %', v.status; end if;
  if not public.can_access_branch(v.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v.linked_table is not null then
    raise exception 'VOUCHER_LINKED: السند مرتبط بـ % — صحّحه بسند معاكس', v.linked_table;
  end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'vouchers' and source_id = v.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء السند')); end if;
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (v.branch_id, v.payment_method_id, 'voucher',
          (case when v.voucher_type = 'receipt' then 'out' else 'in' end)::public.flow_direction, v.amount, 'vouchers', v.id);
  update public.vouchers set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = v.id;
end $$;

-- ───────────────────────── 11) الشيكات الواردة والصادرة ─────────────────────────
create table if not exists public.cheques (
  id                 uuid primary key default gen_random_uuid(),
  cheque_no          text not null,
  direction          text not null check (direction in ('in','out')),
  bank_name          text,
  cheque_date        date not null default current_date,
  due_date           date not null,
  amount             numeric(14,2) not null check (amount > 0),
  branch_id          uuid not null references public.branches(id),
  party_type         text not null check (party_type in ('customer','supplier','account')),
  customer_id        uuid references public.customers(id),
  supplier_id        uuid references public.suppliers(id),
  counter_account_id uuid references public.accounts(id),
  cost_center_id     uuid references public.cost_centers(id),
  status             text not null default 'pending' check (status in ('pending','collected','bounced','cancelled')),
  bank_method_id     uuid references public.payment_methods(id),
  settled_at         date,
  note               text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_cheques_due on public.cheques (status, due_date);
drop trigger if exists set_updated_at on public.cheques;
create trigger set_updated_at before update on public.cheques for each row execute function public.trg_set_updated_at();

-- تسجيل شيك: الوارد يخفّض ذمة العميل إلى «شيكات تحت التحصيل»، والصادر يخفّض ذمة المورد إلى «شيكات مستحقة الدفع»
create or replace function public.fn_register_cheque(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_dir text := p ->> 'direction'; v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_amount numeric := round(coalesce((p ->> 'amount')::numeric, 0), 2);
  v_date date := coalesce(nullif(p ->> 'cheque_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid; v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_id uuid; v_party_line jsonb; v_no text := nullif(trim(p ->> 'cheque_no'), '');
begin
  if not public.has_permission('cheques', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_dir not in ('in','out') then raise exception 'INVALID_DIRECTION'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amount <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_no is null or nullif(p ->> 'due_date', '') is null then raise exception 'CHEQUE_DATA_REQUIRED'; end if;
  if (v_dir = 'in' and v_party not in ('customer','account')) or (v_dir = 'out' and v_party not in ('supplier','account')) then
    raise exception 'INVALID_PARTY';
  end if;
  if (v_party = 'customer' and v_cust is null) or (v_party = 'supplier' and v_sup is null) or (v_party = 'account' and v_counter is null) then
    raise exception 'PARTY_REQUIRED';
  end if;
  perform public.internal_assert_open(v_date);

  insert into public.cheques (cheque_no, direction, bank_name, cheque_date, due_date, amount, branch_id, party_type,
                              customer_id, supplier_id, counter_account_id, cost_center_id, note)
  values (v_no, v_dir, nullif(p ->> 'bank_name', ''), v_date, (p ->> 'due_date')::date, v_amount, v_branch, v_party,
          case when v_party = 'customer' then v_cust end, case when v_party = 'supplier' then v_sup end,
          case when v_party = 'account' then v_counter end, v_cc, nullif(p ->> 'note', ''))
  returning id into v_id;

  v_party_line := case v_party
    when 'customer' then public.internal_line(public.internal_acc('receivables'), 0, v_amount, v_branch, 'شيك ' || v_no, 'customer', v_cust)
    when 'supplier' then public.internal_line(public.internal_acc('payables'), v_amount, 0, v_branch, 'شيك ' || v_no, 'supplier', v_sup)
    else public.internal_line_cc(v_counter, case when v_dir = 'out' then v_amount else 0 end,
                                 case when v_dir = 'in' then v_amount else 0 end, v_branch, 'شيك ' || v_no, null, null, v_cc) end;
  perform public.internal_post_je('cheques', v_id::text, 'register', v_date, v_branch,
    case v_dir when 'in' then 'شيك وارد ' else 'شيك صادر ' end || v_no,
    jsonb_build_array(
      case v_dir when 'in' then public.internal_line(public.internal_acc('cheques_receivable'), v_amount, 0, v_branch, 'شيك ' || v_no)
                 else public.internal_line(public.internal_acc('cheques_payable'), 0, v_amount, v_branch, 'شيك ' || v_no) end,
      v_party_line));
  return v_id;
end $$;

-- تحصيل/صرف الشيك (يدخل البنك) أو ارتداده/إلغاؤه (يعود الطرف مديناً/دائناً كما كان)
create or replace function public.fn_settle_cheque(p_id uuid, p_status text, p_method uuid default null, p_date date default current_date)
returns void language plpgsql security definer set search_path = public as $$
declare c public.cheques%rowtype; v_je uuid; v_macc uuid; v_date date := coalesce(p_date, current_date);
begin
  if not public.has_permission('cheques', 'approve') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.cheques where id = p_id for update;
  if not found then raise exception 'CHEQUE_NOT_FOUND'; end if;
  if c.status <> 'pending' then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if p_status not in ('collected','bounced','cancelled') then raise exception 'INVALID_STATUS: %', p_status; end if;
  perform public.internal_assert_open(v_date);

  if p_status = 'collected' then
    if p_method is null or not exists (select 1 from public.payment_methods where id = p_method and is_active) then
      raise exception 'INVALID_PAYMENT_METHOD';
    end if;
    v_macc := public.internal_method_acc(p_method);
    perform public.internal_post_je('cheques', c.id::text, 'settle', v_date, c.branch_id,
      case c.direction when 'in' then 'تحصيل شيك ' else 'صرف شيك ' end || c.cheque_no,
      case c.direction
        when 'in' then jsonb_build_array(
          public.internal_line(v_macc, c.amount, 0, c.branch_id),
          public.internal_line(public.internal_acc('cheques_receivable'), 0, c.amount, c.branch_id, 'شيك ' || c.cheque_no))
        else jsonb_build_array(
          public.internal_line(public.internal_acc('cheques_payable'), c.amount, 0, c.branch_id, 'شيك ' || c.cheque_no),
          public.internal_line(v_macc, 0, c.amount, c.branch_id)) end);
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (c.branch_id, p_method, 'cheque', (case when c.direction = 'in' then 'in' else 'out' end)::public.flow_direction,
            c.amount, 'cheques', c.id);
  else
    select id into v_je from public.journal_entries
     where source_type = 'cheques' and source_id = c.id::text and source_event = 'register' and reversal_of is null and status = 'posted';
    if v_je is not null then
      perform public.internal_reverse_je(v_je, v_date, case p_status when 'bounced' then 'ارتداد الشيك' else 'إلغاء الشيك' end);
    end if;
  end if;
  update public.cheques set status = p_status, settled_at = v_date, bank_method_id = coalesce(p_method, bank_method_id) where id = c.id;
end $$;

-- ───────────────────────── 12) أرصدة العملاء والموردين (تشمل السندات والشيكات والتحصيل غير المخصص) ─────────────────────────
-- تصحيح: التحصيل من العميل بدون فاتورة كان لا يُنقص الرصيد المستحق في هذا العرض (رغم ترحيله في الأستاذ)
create or replace view public.v_customer_balance with (security_invoker = true) as
select c.id as customer_id, c.name, c.phone, c.opening_balance,
  coalesce(x.total_sales, 0) as total_sales, coalesce(x.total_paid, 0) as total_paid,
  c.opening_balance + coalesce(x.due, 0)
    - coalesce((select sum(cp.amount) from public.customer_payments cp where cp.customer_id = c.id and cp.invoice_id is null), 0)
    - coalesce((select sum(ch.amount) from public.cheques ch where ch.customer_id = c.id and ch.direction = 'in'
                 and ch.status in ('pending','collected')), 0)
    + coalesce((select sum(v.amount) from public.vouchers v where v.customer_id = c.id and v.voucher_type = 'payment'
                 and v.status = 'posted'), 0) as balance_due
from public.customers c
left join (
  select customer_id, sum(total) as total_sales, sum(paid_amount) as total_paid, sum(remaining) as due
  from public.sales_invoices where status <> 'cancelled' and customer_id is not null group by customer_id) x
  on x.customer_id = c.id;

create or replace view public.v_supplier_balance with (security_invoker = true) as
select t.*, t.opening_balance + t.total_purchases - t.total_paid - t.total_returns
         - coalesce((select sum(ch.amount) from public.cheques ch where ch.supplier_id = t.supplier_id and ch.direction = 'out'
                      and ch.status in ('pending','collected')), 0)
         + coalesce((select sum(v.amount) from public.vouchers v where v.supplier_id = t.supplier_id and v.voucher_type = 'receipt'
                      and v.status = 'posted'), 0) as balance
from (
  select s.id as supplier_id, s.name, s.phone, s.opening_balance,
    coalesce((select sum(total) from public.purchase_invoices pi where pi.supplier_id = s.id and pi.status = 'posted'), 0) as total_purchases,
    coalesce((select sum(amount) from public.supplier_payments sp where sp.supplier_id = s.id), 0) as total_paid,
    coalesce((select sum(total) from public.purchase_returns pr where pr.supplier_id = s.id and pr.status = 'posted'), 0) as total_returns
  from public.suppliers s) t;

-- دفعات الموردين تُسجَّل في دفتر الصندوق (كانت تُرحَّل محاسبياً فقط ولا تظهر في الصندوق)
create or replace function public.trg_supplier_payment_cash() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_branch uuid;
begin
  select branch_id into v_branch from public.purchase_invoices where id = new.invoice_id;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  if v_branch is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, new.payment_method_id, 'supplier_payment', 'out', new.amount, 'supplier_payments', new.id);
  end if;
  return new;
end $$;
drop trigger if exists cash_entry on public.supplier_payments;
create trigger cash_entry after insert on public.supplier_payments
  for each row execute function public.trg_supplier_payment_cash();

-- ───────────────────────── 13) التسوية البنكية ─────────────────────────
create table if not exists public.bank_reconciliations (
  id                uuid primary key default gen_random_uuid(),
  account_id        uuid not null references public.accounts(id),
  statement_date    date not null,
  statement_balance numeric(16,2) not null,
  book_balance      numeric(16,2) not null default 0,
  cleared_balance   numeric(16,2) not null default 0,
  difference        numeric(16,2) not null default 0,
  note              text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.bank_recon_lines (
  line_id  bigint primary key references public.journal_lines(id),
  recon_id uuid not null references public.bank_reconciliations(id) on delete cascade
);
create index if not exists idx_bank_recon_lines_recon on public.bank_recon_lines (recon_id);

create or replace function public.fn_bank_unreconciled(p_account uuid, p_as_of date)
returns table (line_id bigint, entry_id uuid, entry_no text, entry_date date, description text, memo text, debit numeric, credit numeric)
language sql stable security invoker set search_path = public as $$
  select l.id, e.id, e.entry_no, e.entry_date, e.description, l.memo, l.debit, l.credit
    from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
   where l.account_id = p_account and e.entry_date <= p_as_of
     and not exists (select 1 from public.bank_recon_lines r where r.line_id = l.id)
   order by e.entry_date, l.id
$$;

-- p = { account_id, statement_date, statement_balance, line_ids:[...], note? }
create or replace function public.fn_save_bank_reconciliation(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_acc uuid := (p ->> 'account_id')::uuid; v_date date := (p ->> 'statement_date')::date;
  v_stmt numeric := round(coalesce((p ->> 'statement_balance')::numeric, 0), 2);
  v_id uuid; v_book numeric; v_cleared numeric;
begin
  if not public.has_permission('accounting', 'approve') then raise exception 'FORBIDDEN'; end if;
  if not public.sees_all_branches() then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_acc is null or v_date is null then raise exception 'INVALID_INPUT'; end if;
  if exists (select 1 from public.accounts where id = v_acc and is_group) then raise exception 'ACCOUNT_IS_GROUP'; end if;
  if exists (select 1 from jsonb_array_elements_text(coalesce(p -> 'line_ids', '[]'::jsonb)) x
              where not exists (select 1 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                                 where l.id = x::bigint and l.account_id = v_acc and e.entry_date <= v_date)) then
    raise exception 'RECON_LINE_INVALID: سطر لا يخص الحساب أو بعد تاريخ الكشف';
  end if;

  insert into public.bank_reconciliations (account_id, statement_date, statement_balance, note)
  values (v_acc, v_date, v_stmt, nullif(p ->> 'note', '')) returning id into v_id;
  insert into public.bank_recon_lines (line_id, recon_id)
  select x::bigint, v_id from jsonb_array_elements_text(coalesce(p -> 'line_ids', '[]'::jsonb)) x
  on conflict (line_id) do nothing;

  select coalesce(sum(l.debit - l.credit), 0) into v_book
    from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
   where l.account_id = v_acc and e.entry_date <= v_date;
  select coalesce(sum(l.debit - l.credit), 0) into v_cleared
    from public.journal_lines l join public.bank_recon_lines r on r.line_id = l.id
   where l.account_id = v_acc;
  update public.bank_reconciliations
     set book_balance = v_book, cleared_balance = v_cleared, difference = v_stmt - v_cleared
   where id = v_id;
  return v_id;
end $$;

-- ───────────────────────── 14) الأصول الثابتة والإهلاك ─────────────────────────
create table if not exists public.asset_categories (
  id                  uuid primary key default gen_random_uuid(),
  name                text not null unique,
  asset_account_id    uuid references public.accounts(id),
  accum_account_id    uuid references public.accounts(id),
  expense_account_id  uuid references public.accounts(id),
  default_life_months int not null default 60 check (default_life_months > 0),
  default_method      text not null default 'straight_line' check (default_method in ('straight_line','declining')),
  is_active           boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
drop trigger if exists set_updated_at on public.asset_categories;
create trigger set_updated_at before update on public.asset_categories for each row execute function public.trg_set_updated_at();

create table if not exists public.fixed_assets (
  id                  uuid primary key default gen_random_uuid(),
  asset_no            text unique,
  name                text not null,
  category_id         uuid references public.asset_categories(id),
  branch_id           uuid not null references public.branches(id),
  cost_center_id      uuid references public.cost_centers(id),
  acquisition_date    date not null default current_date,
  depreciation_start  date not null default current_date,
  cost                numeric(16,2) not null check (cost > 0),
  salvage_value       numeric(16,2) not null default 0 check (salvage_value >= 0),
  useful_life_months  int not null check (useful_life_months > 0),
  method              text not null default 'straight_line' check (method in ('straight_line','declining')),
  opening_accumulated numeric(16,2) not null default 0 check (opening_accumulated >= 0),
  opening_months      int not null default 0 check (opening_months >= 0),
  funding             text not null default 'method' check (funding in ('method','opening','account')),
  payment_method_id   uuid references public.payment_methods(id),
  funding_account_id  uuid references public.accounts(id),
  status              text not null default 'active' check (status in ('active','fully_depreciated','disposed')),
  disposed_at         date,
  disposal_amount     numeric(16,2),
  serial_no           text,
  location            text,
  note                text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (salvage_value < cost),
  check (opening_accumulated <= cost - salvage_value),
  check (opening_months < useful_life_months)
);
create index if not exists idx_fixed_assets_branch on public.fixed_assets (branch_id, status);
drop trigger if exists set_updated_at on public.fixed_assets;
create trigger set_updated_at before update on public.fixed_assets for each row execute function public.trg_set_updated_at();

create table if not exists public.asset_depreciation (
  id         bigint generated always as identity primary key,
  asset_id   uuid not null references public.fixed_assets(id),
  period     date not null,
  amount     numeric(16,2) not null check (amount > 0),
  entry_id   uuid references public.journal_entries(id),
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (asset_id, period)
);

-- البيانات المالية للأصل تتغير من الدوال فقط؛ الاسم والموقع والملاحظات قابلة للتعديل
create or replace function public.trg_fixed_asset_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.asset_internal', true) = 'on' then return new; end if;
  if (to_jsonb(new) - array['name','serial_no','location','note','cost_center_id','updated_at'])
     is distinct from (to_jsonb(old) - array['name','serial_no','location','note','cost_center_id','updated_at']) then
    raise exception 'ASSET_FINANCIALS_LOCKED: البيانات المالية للأصل لا تُعدَّل بعد تسجيله';
  end if;
  return new;
end $$;
drop trigger if exists asset_guard on public.fixed_assets;
create trigger asset_guard before update on public.fixed_assets for each row execute function public.trg_fixed_asset_guard();

create or replace function public.internal_asset_acc(p_asset uuid, p_kind text) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  select case p_kind when 'asset' then c.asset_account_id when 'accum' then c.accum_account_id else c.expense_account_id end
    into v from public.fixed_assets a left join public.asset_categories c on c.id = a.category_id where a.id = p_asset;
  return coalesce(v, public.internal_acc(case p_kind when 'asset' then 'fixed_assets_default'
                                                     when 'accum' then 'accumulated_depreciation' else 'depreciation_expense' end));
end $$;

-- مجمع إهلاك الأصل حتى الآن (الافتتاحي + المرحّل)
create or replace function public.internal_asset_accumulated(p_asset uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select opening_accumulated from public.fixed_assets where id = p_asset), 0)
       + coalesce((select sum(amount) from public.asset_depreciation where asset_id = p_asset), 0)
$$;

-- قسط الشهر التالي: قسط ثابت على الأشهر المتبقية، أو متناقص مضاعف (يتحول للثابت حين يصبح أكبر)
create or replace function public.internal_asset_monthly(p_asset uuid) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare a public.fixed_assets%rowtype; v_rem numeric; v_left int; v_book numeric; v_sl numeric; v_db numeric;
begin
  select * into a from public.fixed_assets where id = p_asset;
  v_rem := a.cost - a.salvage_value - public.internal_asset_accumulated(p_asset);
  if v_rem <= 0 then return 0; end if;
  v_left := a.useful_life_months - a.opening_months - (select count(*) from public.asset_depreciation where asset_id = p_asset);
  if v_left <= 1 then return round(v_rem, 2); end if;
  v_sl := round(v_rem / v_left, 2);
  if a.method = 'declining' then
    v_book := a.cost - public.internal_asset_accumulated(p_asset);
    v_db := round(v_book * 2 / a.useful_life_months, 2);
    return least(greatest(v_db, v_sl), round(v_rem, 2));
  end if;
  return least(v_sl, round(v_rem, 2));
end $$;

-- p = { name, category_id?, branch_id, cost_center_id?, acquisition_date?, depreciation_start?, cost, salvage_value?,
--       useful_life_months?, method?, funding: method|opening|account, payment_method_id?, funding_account_id?,
--       opening_accumulated?, opening_months?, serial_no?, location?, note? }
create or replace function public.fn_create_fixed_asset(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_cat public.asset_categories%rowtype;
  v_funding text := coalesce(nullif(p ->> 'funding', ''), 'method');
  v_cost numeric := round(coalesce((p ->> 'cost')::numeric, 0), 2);
  v_open numeric := round(coalesce((p ->> 'opening_accumulated')::numeric, 0), 2);
  v_date date := coalesce(nullif(p ->> 'acquisition_date', '')::date, current_date);
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid; v_facc uuid := nullif(p ->> 'funding_account_id', '')::uuid;
  v_id uuid; v_counter uuid; v_name text := nullif(trim(p ->> 'name'), '');
begin
  if not public.has_permission('fixed_assets', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_name is null then raise exception 'NAME_REQUIRED'; end if;
  if v_cost <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  perform public.internal_assert_open(v_date);
  if nullif(p ->> 'category_id', '') is not null then
    select * into v_cat from public.asset_categories where id = (p ->> 'category_id')::uuid;
  end if;
  if v_funding = 'method' then
    if v_open > 0 then raise exception 'OPENING_ONLY_FOR_EXISTING_ASSETS'; end if;
    if v_method is null or not exists (select 1 from public.payment_methods where id = v_method and is_active) then
      raise exception 'INVALID_PAYMENT_METHOD';
    end if;
  elsif v_funding = 'account' then
    if v_facc is null then raise exception 'ACCOUNT_REQUIRED'; end if;
  elsif v_funding <> 'opening' then
    raise exception 'INVALID_FUNDING';
  end if;

  insert into public.fixed_assets (asset_no, name, category_id, branch_id, cost_center_id, acquisition_date, depreciation_start,
       cost, salvage_value, useful_life_months, method, opening_accumulated, opening_months, funding, payment_method_id,
       funding_account_id, serial_no, location, note)
  values (public.internal_next_doc_no('fxasset', v_branch), v_name, v_cat.id, v_branch, nullif(p ->> 'cost_center_id', '')::uuid,
          v_date, coalesce(nullif(p ->> 'depreciation_start', '')::date, v_date), v_cost,
          round(coalesce((p ->> 'salvage_value')::numeric, 0), 2),
          coalesce(nullif(p ->> 'useful_life_months', '')::int, v_cat.default_life_months, 60),
          coalesce(nullif(p ->> 'method', ''), v_cat.default_method, 'straight_line'),
          v_open, coalesce(nullif(p ->> 'opening_months', '')::int, 0), v_funding,
          case when v_funding = 'method' then v_method end, case when v_funding = 'account' then v_facc end,
          nullif(p ->> 'serial_no', ''), nullif(p ->> 'location', ''), nullif(p ->> 'note', ''))
  returning id into v_id;

  v_counter := case v_funding when 'method' then public.internal_method_acc(v_method)
                              when 'opening' then public.internal_acc('opening_equity') else v_facc end;
  perform public.internal_post_je('fixed_assets', v_id::text, 'acquire', v_date, v_branch, 'اقتناء أصل: ' || v_name,
    jsonb_build_array(
      public.internal_line(public.internal_asset_acc(v_id, 'asset'), v_cost, 0, v_branch),
      public.internal_line(public.internal_asset_acc(v_id, 'accum'), 0, v_open, v_branch, 'مجمع إهلاك سابق'),
      public.internal_line(v_counter, 0, v_cost - v_open, v_branch)));
  if v_funding = 'method' then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'asset', 'out', v_cost, 'fixed_assets', v_id);
  end if;
  return v_id;
end $$;

-- ترحيل إهلاك شهر لكل الأصول الفعّالة (قيد لكل أصل، لا يتكرر لنفس الشهر)
create or replace function public.fn_run_depreciation(p_month date default current_date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_end date := (date_trunc('month', coalesce(p_month, current_date)) + interval '1 month - 1 day')::date;
  a public.fixed_assets%rowtype; v_amt numeric; v_je uuid; v_n int := 0; v_total numeric := 0;
begin
  if not public.has_permission('fixed_assets', 'approve') then raise exception 'FORBIDDEN'; end if;
  perform public.internal_assert_open(v_end);
  for a in
    select * from public.fixed_assets f
     where f.status = 'active' and f.depreciation_start <= v_end
       and not exists (select 1 from public.asset_depreciation d where d.asset_id = f.id and d.period >= v_end)
     order by f.asset_no for update
  loop
    continue when not public.can_access_branch(a.branch_id);
    v_amt := public.internal_asset_monthly(a.id);
    if v_amt > 0 then
      v_je := public.internal_post_je('fixed_assets', a.id::text, 'dep-' || to_char(v_end, 'YYYY-MM'), v_end, a.branch_id,
        'إهلاك ' || a.name || ' — ' || to_char(v_end, 'YYYY-MM'),
        jsonb_build_array(
          public.internal_line_cc(public.internal_asset_acc(a.id, 'expense'), v_amt, 0, a.branch_id, null, null, null, a.cost_center_id),
          public.internal_line(public.internal_asset_acc(a.id, 'accum'), 0, v_amt, a.branch_id)));
      insert into public.asset_depreciation (asset_id, period, amount, entry_id) values (a.id, v_end, v_amt, v_je);
      v_n := v_n + 1; v_total := v_total + v_amt;
    end if;
    if a.cost - a.salvage_value - public.internal_asset_accumulated(a.id) <= 0 then
      perform set_config('app.asset_internal', 'on', true);
      update public.fixed_assets set status = 'fully_depreciated' where id = a.id;
      perform set_config('app.asset_internal', 'off', true);
    end if;
  end loop;
  return jsonb_build_object('count', v_n, 'total', v_total, 'period', v_end);
end $$;

-- بيع/استبعاد أصل: إقفال التكلفة ومجمع الإهلاك، والفرق ربح أو خسارة
create or replace function public.fn_dispose_fixed_asset(p_id uuid, p_date date, p_amount numeric default 0, p_method uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare a public.fixed_assets%rowtype; v_acc numeric; v_book numeric; v_gain numeric; v_amt numeric := round(coalesce(p_amount, 0), 2);
        v_date date := coalesce(p_date, current_date);
begin
  if not public.has_permission('fixed_assets', 'approve') then raise exception 'FORBIDDEN'; end if;
  select * into a from public.fixed_assets where id = p_id for update;
  if not found then raise exception 'ASSET_NOT_FOUND'; end if;
  if a.status = 'disposed' then raise exception 'INVALID_STATUS: disposed'; end if;
  if not public.can_access_branch(a.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amt < 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_amt > 0 and (p_method is null or not exists (select 1 from public.payment_methods where id = p_method and is_active)) then
    raise exception 'INVALID_PAYMENT_METHOD';
  end if;
  perform public.internal_assert_open(v_date);
  v_acc := public.internal_asset_accumulated(a.id);
  v_book := a.cost - v_acc;
  v_gain := v_amt - v_book;
  perform public.internal_post_je('fixed_assets', a.id::text, 'dispose', v_date, a.branch_id,
    'استبعاد أصل: ' || a.name,
    jsonb_build_array(
      public.internal_line(public.internal_asset_acc(a.id, 'accum'), v_acc, 0, a.branch_id),
      public.internal_line(case when v_amt > 0 then public.internal_method_acc(p_method) else public.internal_acc('cash_default') end,
                           v_amt, 0, a.branch_id, 'متحصلات البيع'),
      public.internal_line(public.internal_asset_acc(a.id, 'asset'), 0, a.cost, a.branch_id),
      public.internal_line(public.internal_acc('asset_disposal_gain'), 0, greatest(v_gain, 0), a.branch_id),
      public.internal_line(public.internal_acc('asset_disposal_loss'), greatest(-v_gain, 0), 0, a.branch_id)));
  if v_amt > 0 then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (a.branch_id, p_method, 'asset', 'in', v_amt, 'fixed_assets', a.id);
  end if;
  perform set_config('app.asset_internal', 'on', true);
  update public.fixed_assets set status = 'disposed', disposed_at = v_date, disposal_amount = v_amt where id = a.id;
  perform set_config('app.asset_internal', 'off', true);
end $$;

-- عرض الأصول مع مجمع الإهلاك والقيمة الدفترية
create or replace view public.v_fixed_assets with (security_invoker = true) as
select f.*, c.name as category_name, b.name as branch_name, cc.name as cost_center_name,
       f.opening_accumulated + coalesce(d.dep, 0) as accumulated,
       f.cost - f.opening_accumulated - coalesce(d.dep, 0) as book_value,
       d.last_period
from public.fixed_assets f
left join public.asset_categories c on c.id = f.category_id
left join public.branches b on b.id = f.branch_id
left join public.cost_centers cc on cc.id = f.cost_center_id
left join (select asset_id, sum(amount) as dep, max(period) as last_period from public.asset_depreciation group by asset_id) d
  on d.asset_id = f.id;

-- ───────────────────────── 15) الموازنات التقديرية ─────────────────────────
create table if not exists public.budgets (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  year        int not null check (year between 2000 and 2100),
  branch_id   uuid references public.branches(id),
  status      text not null default 'draft' check (status in ('draft','approved')),
  note        text,
  approved_by uuid,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
drop trigger if exists set_updated_at on public.budgets;
create trigger set_updated_at before update on public.budgets for each row execute function public.trg_set_updated_at();

create table if not exists public.budget_lines (
  id             uuid primary key default gen_random_uuid(),
  budget_id      uuid not null references public.budgets(id) on delete cascade,
  account_id     uuid not null references public.accounts(id),
  cost_center_id uuid references public.cost_centers(id),
  m01 numeric(16,2) not null default 0, m02 numeric(16,2) not null default 0, m03 numeric(16,2) not null default 0,
  m04 numeric(16,2) not null default 0, m05 numeric(16,2) not null default 0, m06 numeric(16,2) not null default 0,
  m07 numeric(16,2) not null default 0, m08 numeric(16,2) not null default 0, m09 numeric(16,2) not null default 0,
  m10 numeric(16,2) not null default 0, m11 numeric(16,2) not null default 0, m12 numeric(16,2) not null default 0,
  note           text
);
create unique index if not exists uq_budget_line on public.budget_lines
  (budget_id, account_id, coalesce(cost_center_id, '00000000-0000-0000-0000-000000000000'::uuid));

create or replace function public.trg_budget_line_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_status text; v_bid uuid := coalesce(new.budget_id, old.budget_id);
begin
  select status into v_status from public.budgets where id = v_bid;
  if v_status = 'approved' then raise exception 'BUDGET_APPROVED: أعد الموازنة لمسودة أولاً'; end if;
  if tg_op <> 'DELETE' and exists (select 1 from public.accounts where id = new.account_id and is_group) then
    raise exception 'ACCOUNT_IS_GROUP';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;
drop trigger if exists budget_line_guard on public.budget_lines;
create trigger budget_line_guard before insert or update or delete on public.budget_lines
  for each row execute function public.trg_budget_line_guard();

create or replace function public.fn_set_budget_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare b public.budgets%rowtype;
begin
  if not public.has_permission('budgets', 'approve') then raise exception 'FORBIDDEN'; end if;
  if p_status not in ('draft','approved') then raise exception 'INVALID_STATUS: %', p_status; end if;
  select * into b from public.budgets where id = p_id for update;
  if not found then raise exception 'BUDGET_NOT_FOUND'; end if;
  if b.branch_id is not null and not public.can_access_branch(b.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  update public.budgets
     set status = p_status,
         approved_by = case when p_status = 'approved' then auth.uid() end,
         approved_at = case when p_status = 'approved' then now() end
   where id = p_id;
end $$;

-- المخطط مقابل الفعلي لأشهر محددة من سنة الموازنة
create or replace function public.fn_budget_vs_actual(p_budget uuid, p_from_month int default 1, p_to_month int default 12)
returns table (line_id uuid, account_id uuid, account_code text, account_name text, account_type public.account_type,
               cost_center_id uuid, cost_center_name text, budget numeric, actual numeric, variance numeric)
language sql stable security invoker set search_path = public as $$
  with b as (select * from public.budgets where id = p_budget),
  rng as (select make_date((select year from b), greatest(1, least(12, p_from_month)), 1) as d1,
                 (make_date((select year from b), greatest(1, least(12, p_to_month)), 1) + interval '1 month - 1 day')::date as d2)
  select bl.id, a.id, a.code, a.name, a.account_type, bl.cost_center_id, cc.name,
         (select coalesce(sum(v), 0) from unnest(
            (array[bl.m01, bl.m02, bl.m03, bl.m04, bl.m05, bl.m06, bl.m07, bl.m08, bl.m09, bl.m10, bl.m11, bl.m12])
            [greatest(1, least(12, p_from_month)):greatest(1, least(12, p_to_month))]) v) as budget,
         coalesce(act.amt, 0) as actual,
         coalesce(act.amt, 0) - (select coalesce(sum(v), 0) from unnest(
            (array[bl.m01, bl.m02, bl.m03, bl.m04, bl.m05, bl.m06, bl.m07, bl.m08, bl.m09, bl.m10, bl.m11, bl.m12])
            [greatest(1, least(12, p_from_month)):greatest(1, least(12, p_to_month))]) v) as variance
    from public.budget_lines bl
    join public.accounts a on a.id = bl.account_id
    left join public.cost_centers cc on cc.id = bl.cost_center_id
    left join lateral (
      select sum(case when a.account_type in ('revenue','liability','equity') then l.credit - l.debit else l.debit - l.credit end) as amt
        from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
       where l.account_id = bl.account_id
         and e.entry_date between (select d1 from rng) and (select d2 from rng)
         and coalesce(e.source_type, '') <> 'fiscal_years'
         and ((select branch_id from b) is null or l.branch_id = (select branch_id from b))
         and (bl.cost_center_id is null or l.cost_center_id = bl.cost_center_id)
    ) act on true
   where bl.budget_id = p_budget
   order by a.code, cc.name nulls first
$$;

-- ───────────────────────── 16) تقارير: أعمار الديون، التدفقات النقدية، مراكز التكلفة، كشف حساب طرف ─────────────────────────
create or replace function public.fn_ar_aging(p_as_of date default current_date, p_branch uuid default null)
returns table (customer_id uuid, customer_name text, phone text, b0_30 numeric, b31_60 numeric, b61_90 numeric,
               b90_plus numeric, credits numeric, total numeric)
language sql stable security invoker set search_path = public as $$
  with inv as (
    select i.customer_id, (p_as_of - i.invoice_date::date) as age, i.remaining
      from public.sales_invoices i
     where i.status <> 'cancelled' and i.customer_id is not null and i.remaining > 0
       and i.invoice_date::date <= p_as_of and (p_branch is null or i.branch_id = p_branch)
  ), cr as (
    select c.id as customer_id,
      - coalesce((select sum(cp.amount) from public.customer_payments cp where cp.customer_id = c.id and cp.invoice_id is null
                   and cp.paid_at <= p_as_of and (p_branch is null or cp.branch_id = p_branch)), 0)
      - coalesce((select sum(ch.amount) from public.cheques ch where ch.customer_id = c.id and ch.direction = 'in'
                   and ch.status in ('pending','collected') and ch.cheque_date <= p_as_of and (p_branch is null or ch.branch_id = p_branch)), 0)
      + coalesce((select sum(v.amount) from public.vouchers v where v.customer_id = c.id and v.voucher_type = 'payment'
                   and v.status = 'posted' and v.voucher_date <= p_as_of and (p_branch is null or v.branch_id = p_branch)), 0) as credits
      from public.customers c
  )
  select c.id, c.name, c.phone,
         coalesce(sum(inv.remaining) filter (where inv.age <= 30), 0),
         coalesce(sum(inv.remaining) filter (where inv.age between 31 and 60), 0),
         coalesce(sum(inv.remaining) filter (where inv.age between 61 and 90), 0),
         coalesce(sum(inv.remaining) filter (where inv.age > 90), 0) + case when p_branch is null then greatest(c.opening_balance, 0) else 0 end,
         cr.credits + case when p_branch is null then least(c.opening_balance, 0) else 0 end,
         coalesce(sum(inv.remaining), 0) + cr.credits + case when p_branch is null then c.opening_balance else 0 end
    from public.customers c
    join cr on cr.customer_id = c.id
    left join inv on inv.customer_id = c.id
   group by c.id, c.name, c.phone, c.opening_balance, cr.credits
  having coalesce(sum(inv.remaining), 0) <> 0 or cr.credits <> 0 or (p_branch is null and c.opening_balance <> 0)
   order by 9 desc
$$;

create or replace function public.fn_ap_aging(p_as_of date default current_date)
returns table (supplier_id uuid, supplier_name text, phone text, b0_30 numeric, b31_60 numeric, b61_90 numeric,
               b90_plus numeric, credits numeric, total numeric)
language sql stable security invoker set search_path = public as $$
  with inv as (
    select i.supplier_id, (p_as_of - i.invoice_date) as age, i.remaining
      from public.purchase_invoices i
     where i.status = 'posted' and i.remaining > 0 and i.invoice_date <= p_as_of
  ), ret as (
    select r.supplier_id, sum(r.total) as amt from public.purchase_returns r
     where r.status = 'posted' and r.return_date <= p_as_of group by r.supplier_id
  ), cr as (
    select s.id as supplier_id,
      - coalesce((select sum(sp.amount) from public.supplier_payments sp where sp.supplier_id = s.id and sp.invoice_id is null
                   and sp.paid_at <= p_as_of), 0)
      - coalesce((select amt from ret where ret.supplier_id = s.id), 0)
      - coalesce((select sum(ch.amount) from public.cheques ch where ch.supplier_id = s.id and ch.direction = 'out'
                   and ch.status in ('pending','collected') and ch.cheque_date <= p_as_of), 0)
      + coalesce((select sum(v.amount) from public.vouchers v where v.supplier_id = s.id and v.voucher_type = 'receipt'
                   and v.status = 'posted' and v.voucher_date <= p_as_of), 0) as credits
      from public.suppliers s
  )
  select s.id, s.name, s.phone,
         coalesce(sum(inv.remaining) filter (where inv.age <= 30), 0),
         coalesce(sum(inv.remaining) filter (where inv.age between 31 and 60), 0),
         coalesce(sum(inv.remaining) filter (where inv.age between 61 and 90), 0),
         coalesce(sum(inv.remaining) filter (where inv.age > 90), 0) + greatest(s.opening_balance, 0),
         cr.credits + least(s.opening_balance, 0),
         coalesce(sum(inv.remaining), 0) + cr.credits + s.opening_balance
    from public.suppliers s
    join cr on cr.supplier_id = s.id
    left join inv on inv.supplier_id = s.id
   group by s.id, s.name, s.phone, s.opening_balance, cr.credits
  having coalesce(sum(inv.remaining), 0) <> 0 or cr.credits <> 0 or s.opening_balance <> 0
   order by 9 desc
$$;

-- التدفقات النقدية (الطريقة المباشرة من القيود): لكل قيد مسّ حساب نقدية، يُنسب صافي النقد للحسابات المقابلة
-- الأقسام: استثمارية (الأصول الثابتة 12*)، تمويلية (حقوق الملكية والخصوم طويلة الأجل 22*)، وتشغيلية لما عداها
create or replace function public.fn_cash_flow(p_from date, p_to date, p_branch uuid default null)
returns table (section text, account_id uuid, account_code text, account_name text, amount numeric)
language sql stable security invoker set search_path = public as $$
  with cash_acc as (
    select pm.account_id as id from public.payment_methods pm where pm.account_id is not null
    union select m.account_id from public.account_mappings m where m.key = 'cash_default'
  ), ent as (
    select distinct l.entry_id
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where e.entry_date between p_from and p_to and l.account_id in (select id from cash_acc)
       and (p_branch is null or l.branch_id = p_branch)
  ), contrib as (
    select l.account_id, sum(l.credit - l.debit) as amt
      from public.journal_lines l
     where l.entry_id in (select entry_id from ent) and l.account_id not in (select id from cash_acc)
       and (p_branch is null or l.branch_id = p_branch)
     group by l.account_id
  )
  select case when a.code like '12%' then 'investing'
              when a.account_type = 'equity' or a.code like '22%' then 'financing'
              else 'operating' end,
         a.id, a.code, a.name, c.amt
    from contrib c join public.accounts a on a.id = c.account_id
   where c.amt <> 0
  union all
  select 'opening', null, null, 'رصيد النقدية أول الفترة',
         coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                    where e.entry_date < p_from and l.account_id in (select id from cash_acc)
                      and (p_branch is null or l.branch_id = p_branch)), 0)
  union all
  select 'closing', null, null, 'رصيد النقدية آخر الفترة',
         coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                    where e.entry_date <= p_to and l.account_id in (select id from cash_acc)
                      and (p_branch is null or l.branch_id = p_branch)), 0)
$$;

create or replace function public.fn_cost_center_report(p_from date, p_to date, p_branch uuid default null)
returns table (cost_center_id uuid, cost_center_code text, cost_center_name text, revenue numeric, expense numeric, net numeric)
language sql stable security invoker set search_path = public as $$
  select l.cost_center_id, cc.code, coalesce(cc.name, 'بدون مركز تكلفة'),
         coalesce(sum(l.credit - l.debit) filter (where a.account_type = 'revenue'), 0),
         coalesce(sum(l.debit - l.credit) filter (where a.account_type = 'expense'), 0),
         coalesce(sum(l.credit - l.debit) filter (where a.account_type = 'revenue'), 0)
           - coalesce(sum(l.debit - l.credit) filter (where a.account_type = 'expense'), 0)
    from public.journal_lines l
    join public.journal_entries e on e.id = l.entry_id
    join public.accounts a on a.id = l.account_id
    left join public.cost_centers cc on cc.id = l.cost_center_id
   where a.account_type in ('revenue','expense') and e.entry_date between p_from and p_to
     and coalesce(e.source_type, '') <> 'fiscal_years' and (p_branch is null or l.branch_id = p_branch)
   group by l.cost_center_id, cc.code, cc.name
   order by cc.code nulls last
$$;

-- كشف حساب طرف (عميل/مورد/موظف) من الأستاذ العام مع الرصيد الجاري
create or replace function public.fn_party_statement(p_party_type text, p_party uuid, p_from date, p_to date)
returns table (line_id bigint, entry_id uuid, entry_no text, entry_date date, description text, account_name text,
               debit numeric, credit numeric, balance numeric)
language sql stable security invoker set search_path = public as $$
  with opening as (
    select coalesce(sum(l.debit - l.credit), 0) as amt
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.party_type = p_party_type and l.party_id = p_party and e.entry_date < p_from
  ), ln as (
    select l.id as lid, e.id as eid, e.entry_no as eno, e.entry_date as edate, e.description as edesc,
           a.name as aname, l.debit as ld, l.credit as lc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join public.accounts a on a.id = l.account_id
     where l.party_type = p_party_type and l.party_id = p_party and e.entry_date between p_from and p_to
  )
  select null::bigint, null::uuid, null::text, p_from, 'رصيد افتتاحي'::text, null::text, 0::numeric, 0::numeric, (select amt from opening)
  union all
  select r.lid, r.eid, r.eno, r.edate, r.edesc, r.aname, r.ld, r.lc,
         (select amt from opening) + sum(r.ld - r.lc) over (order by r.edate, r.lid)
    from ln r
  order by 4, 1 nulls first
$$;

-- ───────────────────────── 17) تسويات المخزون وأرصدة أول المدة ─────────────────────────
create table if not exists public.stock_adjustments (
  id          uuid primary key default gen_random_uuid(),
  adj_no      text unique,
  branch_id   uuid not null references public.branches(id),
  adj_date    date not null default current_date,
  kind        text not null check (kind in ('opening','increase','decrease')),
  reason      text,
  account_id  uuid references public.accounts(id),
  total_value numeric(16,2) not null default 0,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.stock_adjustment_items (
  id            bigint generated always as identity primary key,
  adjustment_id uuid not null references public.stock_adjustments(id) on delete cascade,
  product_id    uuid not null references public.products(id),
  qty           numeric(14,3) not null check (qty > 0),
  unit_cost     numeric(14,4) not null default 0 check (unit_cost >= 0),
  line_value    numeric(16,2) not null default 0
);
create index if not exists idx_stock_adj_items on public.stock_adjustment_items (adjustment_id);
-- رأس التسوية لا يُكتب من الواجهة (لا سياسة تعديل)، والبنود غير قابلة للتعديل أو الحذف
drop trigger if exists immutable on public.stock_adjustment_items;
create trigger immutable before update or delete on public.stock_adjustment_items for each row execute function public.trg_immutable();

-- p = { branch_id, adj_date?, kind: opening|increase|decrease, reason?, account_id?, items:[{product_id, qty, unit_cost?}] }
-- أول المدة: يُرحَّل تلقائياً (المخزون ← أرصدة افتتاحية) لكل حركة. الزيادة/العجز: قيد واحد مقابل الحساب المختار.
create or replace function public.fn_post_stock_adjustment(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_kind text := p ->> 'kind';
  v_date date := coalesce(nullif(p ->> 'adj_date', '')::date, current_date);
  v_acc uuid := nullif(p ->> 'account_id', '')::uuid;
  v_id uuid; v_no text; it jsonb; v_qty numeric; v_cost numeric; v_avg numeric; v_total numeric := 0; v_val numeric;
begin
  if not public.has_permission('stock_adjustments', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_kind not in ('opening','increase','decrease') then raise exception 'INVALID_KIND'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;
  perform public.internal_assert_open(v_date);
  if v_kind <> 'opening' then
    v_acc := coalesce(v_acc, public.internal_acc('stock_adjustment'));
    if exists (select 1 from public.accounts where id = v_acc and is_group) then raise exception 'ACCOUNT_IS_GROUP'; end if;
  else
    v_acc := public.internal_acc('opening_equity');
  end if;

  v_no := public.internal_next_doc_no('adjust', v_branch);
  insert into public.stock_adjustments (adj_no, branch_id, adj_date, kind, reason, account_id)
  values (v_no, v_branch, v_date, v_kind, nullif(p ->> 'reason', ''), v_acc) returning id into v_id;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty := coalesce((it ->> 'qty')::numeric, 0);
    if v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    if not exists (select 1 from public.products where id = (it ->> 'product_id')::uuid) then raise exception 'PRODUCT_NOT_FOUND'; end if;
    select avg_cost into v_avg from public.stock_balances where branch_id = v_branch and product_id = (it ->> 'product_id')::uuid;
    if v_kind = 'decrease' then
      v_cost := public.internal_lot_cost(v_branch, (it ->> 'product_id')::uuid, v_qty, coalesce(v_avg, 0));
    else
      v_cost := coalesce(nullif(it ->> 'unit_cost', '')::numeric, v_avg,
                         (select cost_price from public.products where id = (it ->> 'product_id')::uuid), 0);
      if v_cost < 0 then raise exception 'INVALID_COST'; end if;
    end if;
    v_val := round(v_qty * v_cost, 2);
    insert into public.stock_adjustment_items (adjustment_id, product_id, qty, unit_cost, line_value)
    values (v_id, (it ->> 'product_id')::uuid, v_qty, v_cost, v_val);
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, qty_out, unit_cost, ref_type, ref_id, note)
    values (v_branch, (it ->> 'product_id')::uuid,
            (case when v_kind = 'opening' then 'opening' else 'adjustment' end)::public.movement_type,
            case when v_kind = 'decrease' then 0 else v_qty end, case when v_kind = 'decrease' then v_qty else 0 end,
            v_cost, 'stock_adjustments', v_id, coalesce(nullif(p ->> 'reason', ''), v_no));
    v_total := v_total + v_val;
  end loop;

  update public.stock_adjustments set total_value = v_total where id = v_id;

  if v_kind <> 'opening' then
    perform public.internal_post_je('stock_adjustments', v_id::text, 'post', v_date, v_branch,
      case v_kind when 'increase' then 'تسوية مخزون بالزيادة ' else 'تسوية مخزون بالعجز ' end || v_no || coalesce(' — ' || nullif(p ->> 'reason', ''), ''),
      case v_kind when 'increase' then jsonb_build_array(
          public.internal_line(public.internal_acc('inventory'), v_total, 0, v_branch),
          public.internal_line(v_acc, 0, v_total, v_branch))
        else jsonb_build_array(
          public.internal_line(v_acc, v_total, 0, v_branch),
          public.internal_line(public.internal_acc('inventory'), 0, v_total, v_branch)) end);
  end if;
  return jsonb_build_object('id', v_id, 'adj_no', v_no, 'total', v_total);
end $$;

create or replace view public.v_stock_adjustments with (security_invoker = true) as
select s.id, s.adj_no, s.branch_id, s.adj_date, s.kind, s.reason, s.account_id, s.created_at, s.created_by,
       b.name as branch_name, a.code as account_code, a.name as account_name, s.total_value,
       (select count(*) from public.stock_adjustment_items i where i.adjustment_id = s.id) as items_count
from public.stock_adjustments s
left join public.branches b on b.id = s.branch_id
left join public.accounts a on a.id = s.account_id;

-- ───────────────────────── 18) الأمان (RLS) ─────────────────────────
alter table public.cost_centers          enable row level security;
alter table public.fiscal_years          enable row level security;
alter table public.journal_drafts        enable row level security;
alter table public.recurring_entries     enable row level security;
alter table public.vouchers              enable row level security;
alter table public.cheques               enable row level security;
alter table public.bank_reconciliations  enable row level security;
alter table public.bank_recon_lines      enable row level security;
alter table public.asset_categories      enable row level security;
alter table public.fixed_assets          enable row level security;
alter table public.asset_depreciation    enable row level security;
alter table public.budgets               enable row level security;
alter table public.budget_lines          enable row level security;
alter table public.stock_adjustments     enable row level security;
alter table public.stock_adjustment_items enable row level security;

do $do$
declare t text;
begin
  foreach t in array array['cost_centers','fiscal_years','journal_drafts','recurring_entries','vouchers','cheques',
    'bank_reconciliations','bank_recon_lines','asset_categories','fixed_assets','asset_depreciation','budgets','budget_lines',
    'stock_adjustments','stock_adjustment_items']
  loop
    execute format('drop policy if exists sel on public.%I', t);
    execute format('drop policy if exists ins on public.%I', t);
    execute format('drop policy if exists upd on public.%I', t);
    execute format('drop policy if exists del on public.%I', t);
  end loop;
end $do$;

-- مراكز التكلفة وفئات الأصول: بيانات مرجعية
create policy sel on public.cost_centers for select to authenticated using (true);
create policy ins on public.cost_centers for insert to authenticated with check (public.has_permission('accounting','create'));
create policy upd on public.cost_centers for update to authenticated
  using (public.has_permission('accounting','update')) with check (public.has_permission('accounting','update'));
create policy del on public.cost_centers for delete to authenticated using (public.has_permission('accounting','delete'));

create policy sel on public.asset_categories for select to authenticated using (true);
create policy ins on public.asset_categories for insert to authenticated with check (public.has_permission('fixed_assets','create'));
create policy upd on public.asset_categories for update to authenticated
  using (public.has_permission('fixed_assets','update')) with check (public.has_permission('fixed_assets','update'));
create policy del on public.asset_categories for delete to authenticated using (public.has_permission('fixed_assets','delete'));

-- السنوات المالية: الإنشاء والحذف بصلاحية الاعتماد، والإقفال عبر الدوال
create policy sel on public.fiscal_years for select to authenticated using (public.has_permission('accounting','view'));
create policy ins on public.fiscal_years for insert to authenticated
  with check (public.has_permission('accounting','approve') and status = 'open' and closing_entry_id is null);
create policy upd on public.fiscal_years for update to authenticated
  using (public.has_permission('accounting','approve') and status = 'open')
  with check (public.has_permission('accounting','approve') and status = 'open' and closing_entry_id is null);
create policy del on public.fiscal_years for delete to authenticated
  using (public.has_permission('accounting','approve') and status = 'open');

-- المسودات: يكتبها من يملك الإنشاء ما دامت مسودة، والاعتماد/الرفض عبر الدوال
create policy sel on public.journal_drafts for select to authenticated
  using (public.has_permission('accounting','view') and public.can_access_branch(branch_id));
create policy ins on public.journal_drafts for insert to authenticated
  with check (public.has_permission('accounting','create') and public.can_access_branch(branch_id)
              and status = 'draft' and posted_entry_id is null);
create policy upd on public.journal_drafts for update to authenticated
  using (public.has_permission('accounting','create') and public.can_access_branch(branch_id) and status = 'draft')
  with check (public.has_permission('accounting','create') and public.can_access_branch(branch_id)
              and status = 'draft' and posted_entry_id is null);
create policy del on public.journal_drafts for delete to authenticated
  using (public.has_permission('accounting','create') and public.can_access_branch(branch_id) and status = 'draft');

create policy sel on public.recurring_entries for select to authenticated
  using (public.has_permission('accounting','view') and public.can_access_branch(branch_id));
create policy ins on public.recurring_entries for insert to authenticated
  with check (public.has_permission('accounting','create') and public.can_access_branch(branch_id) and runs_count = 0);
create policy upd on public.recurring_entries for update to authenticated
  using (public.has_permission('accounting','update') and public.can_access_branch(branch_id))
  with check (public.has_permission('accounting','update') and public.can_access_branch(branch_id));
create policy del on public.recurring_entries for delete to authenticated
  using (public.has_permission('accounting','delete') and public.can_access_branch(branch_id) and runs_count = 0);

-- المستندات المالية: قراءة فقط حسب الصلاحية والفرع، والكتابة عبر الدوال
create policy sel on public.vouchers for select to authenticated
  using (public.has_permission('vouchers','view') and public.can_access_branch(branch_id));
create policy sel on public.cheques for select to authenticated
  using (public.has_permission('cheques','view') and public.can_access_branch(branch_id));
create policy sel on public.bank_reconciliations for select to authenticated using (public.has_permission('accounting','view'));
create policy sel on public.bank_recon_lines for select to authenticated using (public.has_permission('accounting','view'));
create policy sel on public.fixed_assets for select to authenticated
  using (public.has_permission('fixed_assets','view') and public.can_access_branch(branch_id));
create policy upd on public.fixed_assets for update to authenticated
  using (public.has_permission('fixed_assets','update') and public.can_access_branch(branch_id))
  with check (public.has_permission('fixed_assets','update') and public.can_access_branch(branch_id));
create policy sel on public.asset_depreciation for select to authenticated
  using (exists (select 1 from public.fixed_assets f where f.id = asset_id));
create policy sel on public.stock_adjustments for select to authenticated
  using (public.has_permission('stock_adjustments','view') and public.can_access_branch(branch_id));
create policy sel on public.stock_adjustment_items for select to authenticated
  using (exists (select 1 from public.stock_adjustments s where s.id = adjustment_id));

-- الموازنات: تُكتب ما دامت مسودة، والاعتماد عبر الدالة
create policy sel on public.budgets for select to authenticated
  using (public.has_permission('budgets','view') and (branch_id is null or public.can_access_branch(branch_id)));
create policy ins on public.budgets for insert to authenticated
  with check (public.has_permission('budgets','create') and status = 'draft'
              and (branch_id is null and public.sees_all_branches() or public.can_access_branch(branch_id)));
create policy upd on public.budgets for update to authenticated
  using (public.has_permission('budgets','update') and status = 'draft'
         and (branch_id is null and public.sees_all_branches() or public.can_access_branch(branch_id)))
  with check (public.has_permission('budgets','update') and status = 'draft'
              and (branch_id is null and public.sees_all_branches() or public.can_access_branch(branch_id)));
create policy del on public.budgets for delete to authenticated
  using (public.has_permission('budgets','delete') and status = 'draft'
         and (branch_id is null and public.sees_all_branches() or public.can_access_branch(branch_id)));
create policy sel on public.budget_lines for select to authenticated
  using (exists (select 1 from public.budgets b where b.id = budget_id));
create policy ins on public.budget_lines for insert to authenticated
  with check (public.has_permission('budgets','update') and exists (select 1 from public.budgets b where b.id = budget_id and b.status = 'draft'));
create policy upd on public.budget_lines for update to authenticated
  using (public.has_permission('budgets','update') and exists (select 1 from public.budgets b where b.id = budget_id and b.status = 'draft'))
  with check (public.has_permission('budgets','update') and exists (select 1 from public.budgets b where b.id = budget_id and b.status = 'draft'));
create policy del on public.budget_lines for delete to authenticated
  using (public.has_permission('budgets','update') and exists (select 1 from public.budgets b where b.id = budget_id and b.status = 'draft'));

-- سجل العمليات للجداول الجديدة
do $do$
declare r record;
begin
  for r in select * from (values
    ('cost_centers','accounting'), ('fiscal_years','accounting'), ('journal_drafts','accounting'), ('recurring_entries','accounting'),
    ('vouchers','vouchers'), ('cheques','cheques'), ('bank_reconciliations','accounting'), ('asset_categories','fixed_assets'),
    ('fixed_assets','fixed_assets'), ('budgets','budgets'), ('budget_lines','budgets'), ('stock_adjustments','stock_adjustments')
  ) as t(tbl, module)
  loop
    execute format('drop trigger if exists audit on public.%I', r.tbl);
    execute format('create trigger audit after insert or update or delete on public.%I for each row execute function public.trg_audit(%L)', r.tbl, r.module);
  end loop;
end $do$;

-- ───────────────────────── 19) الصلاحيات للأقسام الجديدة وتوزيعها على الأدوار ─────────────────────────
insert into public.permissions (module, action)
select m, a from unnest(array['vouchers','cheques','fixed_assets','budgets','stock_adjustments']) m,
                 unnest(array['view','create','update','delete','print','export','approve','cancel']) a
on conflict do nothing;

-- الإدارة الرئيسية: كل شيء
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module in ('vouchers','cheques','fixed_assets','budgets','stock_adjustments')
where r.code in ('super_admin','head_office')
on conflict do nothing;

-- المحاسب: كل شيء عدا الحذف، وبدون تسويات المخزون (يراها فقط)
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module in ('vouchers','cheques','fixed_assets','budgets') and p.action <> 'delete'
where r.code = 'accountant'
on conflict do nothing;
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module = 'stock_adjustments' and p.action in ('view','print','export')
where r.code = 'accountant'
on conflict do nothing;

-- مدير المخزن: تسويات المخزون وأرصدة أول المدة
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on p.module = 'stock_adjustments' and p.action in ('view','create','print','export')
where r.code = 'warehouse_manager'
on conflict do nothing;

-- مدير الفرع: سندات فرعه (عرض/إنشاء/طباعة) والشيكات والموازنات (عرض)
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p
  on (p.module = 'vouchers' and p.action in ('view','create','print'))
  or (p.module in ('cheques','budgets','fixed_assets') and p.action in ('view','print'))
  or (p.module = 'stock_adjustments' and p.action = 'view')
where r.code = 'branch_manager'
on conflict do nothing;

-- ───────────────────────── 20) صلاحيات التنفيذ ─────────────────────────
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('internal_line_cc','internal_post_je','internal_post_expense','internal_lock_date','internal_assert_open',
                         'internal_set_lock','internal_post_manual','internal_reverse_je','internal_asset_acc','internal_asset_accumulated',
                         'internal_asset_monthly','trg_cost_center_guard','trg_jl_cost_center_check','trg_fiscal_year_guard',
                         'trg_recurring_validate','trg_supplier_payment_cash','trg_fixed_asset_guard','trg_budget_line_guard')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('fn_post_manual_journal','fn_reverse_journal_entry','fn_post_opening_entry','fn_close_fiscal_year',
                         'fn_reopen_fiscal_year','fn_income_statement','fn_post_journal_draft','fn_reject_journal_draft',
                         'fn_run_recurring_entries','fn_create_voucher','fn_cancel_voucher','fn_register_cheque','fn_settle_cheque',
                         'fn_bank_unreconciled','fn_save_bank_reconciliation','fn_create_fixed_asset','fn_run_depreciation',
                         'fn_dispose_fixed_asset','fn_set_budget_status','fn_budget_vs_actual','fn_ar_aging','fn_ap_aging',
                         'fn_cash_flow','fn_cost_center_report','fn_party_statement','fn_post_stock_adjustment')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;

-- المزامنة اللحظية للمستندات الجديدة (إن كانت النشرة موجودة)
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.vouchers, public.cheques;
    exception when duplicate_object then null;
    end;
  end if;
end $$;

-- ───────────────────────── 21) تقوية أمنية (ملاحظات Supabase Security Advisor) ─────────────────────────
-- دوال الـ Trigger لا تُستدعى من الواجهة؛ سحب صلاحية التنفيذ المباشر لا يؤثر على عمل الـ Triggers
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'trg\_%' and p.prorettype = 'trigger'::regtype
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;
end $$;

-- تثبيت search_path للدوال التي لم يُحدَّد لها
alter function public.trg_set_updated_at() set search_path = public;
alter function public.trg_immutable() set search_path = public;
alter function public.trg_je_guard() set search_path = public;
alter function public.internal_line(uuid, numeric, numeric, uuid, text, text, uuid) set search_path = public;
alter function public.internal_line_cc(uuid, numeric, numeric, uuid, text, text, uuid, uuid) set search_path = public;


-- ###################### 10) 20260101000900_patch_09_pos_isolation.sql ######################
-- =====================================================================
--  patch_09: فصل نقاط البيع لكل فرع + إصلاح عرض سعر البيع
--  1) نقاط البيع (الورديات) يراها فرعها فقط (وأكشاكه)، ولا يراها أو يغلقها فرع آخر
--     ولا الأدوار التي ترى كل الفروع؛ الاستثناء الوحيد مدير النظام (super_admin).
--  2) v_current_sell_price لم يعد View بصلاحيات المالك (تنبيه Supabase: security_definer_view)؛
--     صار View بصلاحيات المستخدم يقرأ من دالة محمية تعيد سعر البيع فقط لفروع المستخدم.
-- =====================================================================

-- ───────── 1) الوصول إلى نقطة بيع فرع ─────────
-- مثل can_access_branch لكن بدون استثناء «يرى كل الفروع»: فقط الفرع نفسه، وأكشاكه، ومدير النظام.
create or replace function public.can_access_pos_branch(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_branch is not null and (
    public.is_super_admin()
    or p_branch = public.auth_branch_id()
    or exists (select 1 from public.branches k
               where k.id = p_branch and k.is_kiosk and k.parent_branch_id = public.auth_branch_id()))
$$;
revoke all on function public.can_access_pos_branch(uuid) from public, anon;
grant execute on function public.can_access_pos_branch(uuid) to authenticated;

-- ───────── 2) قراءة الورديات ─────────
-- يرى المستخدم ورديته دائماً، وورديات نقاط بيع فرعه إن كان يملك صلاحية عرض الورديات.
alter policy sel on public.shifts
  using (user_id = auth.uid()
         or (public.can_access_pos_branch(branch_id) and public.has_permission('shifts','view')));

-- ───────── 3) إغلاق الوردية ─────────
create or replace function public.fn_close_shift(p_shift uuid, p_actual_cash numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.shifts%rowtype;
  v_total numeric; v_cash_sales numeric; v_other numeric; v_returns numeric; v_net_cash numeric; v_expected numeric;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found then raise exception 'SHIFT_NOT_FOUND'; end if;
  if s.status <> 'open' then raise exception 'SHIFT_NOT_OPEN'; end if;
  -- صاحب الوردية يغلقها دائماً. غيره يحتاج صلاحية الاعتماد ويكون من نفس فرع نقطة البيع،
  -- ومدير النظام وحده يغلق ورديات أي فرع.
  if s.user_id <> auth.uid() then
    if not public.can_access_pos_branch(s.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
    if not public.has_permission('shifts','approve') then raise exception 'FORBIDDEN'; end if;
  end if;
  if p_actual_cash is null or p_actual_cash < 0 then raise exception 'INVALID_ACTUAL_CASH'; end if;

  select coalesce(sum(total), 0) into v_total
    from public.sales_invoices where shift_id = s.id and status <> 'cancelled';

  select coalesce(sum(sp.amount) filter (where pm.is_cash), 0),
         coalesce(sum(sp.amount) filter (where not pm.is_cash), 0)
    into v_cash_sales, v_other
    from public.sales_payments sp
    join public.sales_invoices si on si.id = sp.invoice_id
    join public.payment_methods pm on pm.id = sp.payment_method_id
   where si.shift_id = s.id and si.status <> 'cancelled';

  select coalesce(sum(refund_amount), 0) into v_returns
    from public.sales_returns where shift_id = s.id and status = 'posted';

  select coalesce(sum(case when ct.direction = 'in' then ct.amount else -ct.amount end), 0) into v_net_cash
    from public.cash_transactions ct
    join public.payment_methods pm on pm.id = ct.payment_method_id
   where ct.shift_id = s.id and pm.is_cash;

  v_expected := s.opening_cash + v_net_cash;

  update public.shifts
     set closed_at = now(), status = 'closed',
         total_sales = v_total, cash_sales = v_cash_sales, other_sales = v_other, returns_total = v_returns,
         expected_cash = v_expected, actual_cash = p_actual_cash, difference = p_actual_cash - v_expected
   where id = s.id;

  return jsonb_build_object('shift_id', s.id, 'total_sales', v_total, 'cash_sales', v_cash_sales,
    'other_sales', v_other, 'returns_total', v_returns, 'expected_cash', v_expected,
    'actual_cash', p_actual_cash, 'difference', p_actual_cash - v_expected);
end $$;

-- ───────── 4) سعر البيع الحالي لنقطة البيع ─────────
create or replace function public.fn_current_sell_prices()
returns table (branch_id uuid, product_id uuid, layer_id uuid, sell_price numeric(14,2))
language sql stable security definer set search_path = public as $$
  select distinct on (l.branch_id, l.product_id)
         l.branch_id, l.product_id, l.id, l.retail_price
    from public.stock_layers l
   where (l.qty_on_hand - l.qty_reserved) > 0
     and public.can_access_branch(l.branch_id)
     and (public.has_permission('pos','view') or public.has_permission('pricing','view')
          or public.has_permission('inventory','view'))
   order by l.branch_id, l.product_id,
            case when public.internal_lot_order() = 'lifo' then -extract(epoch from l.first_received_at)
                 else extract(epoch from l.first_received_at) end,
            l.created_at
$$;
revoke all on function public.fn_current_sell_prices() from public, anon;
grant execute on function public.fn_current_sell_prices() to authenticated;

-- نفس الاسم والأعمدة حتى لا تتغير الواجهة، لكن بصلاحيات المستخدم (security_invoker)
create or replace view public.v_current_sell_price with (security_invoker = true) as
  select f.branch_id, f.product_id, f.layer_id, f.sell_price::numeric(14,2) as sell_price from public.fn_current_sell_prices() f;
revoke all on public.v_current_sell_price from public, anon;
grant select on public.v_current_sell_price to authenticated;

-- ───────── 5) ملخص نقدية الورديات لشاشة الصندوق ─────────
-- الأدوار المالية التي ترى كل الفروع لم تعد ترى ورديات الفروع الأخرى، لكن شاشة الصندوق تحتاج
-- مجاميعها فقط (الرصيد الافتتاحي والفعلي والفرق). الدالة تعيد المجاميع دون أي تفاصيل لنقطة البيع.
create or replace function public.fn_shift_cash_summary(p_from date, p_to date, p_branch uuid default null)
returns table (opening_cash numeric, actual_cash numeric, difference numeric, closed_count int, open_count int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.has_permission('cashbox','view') then raise exception 'FORBIDDEN'; end if;
  if p_branch is not null and not public.can_access_branch(p_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  return query
  select coalesce(sum(s.opening_cash), 0)::numeric,
         coalesce(sum(s.actual_cash) filter (where s.status = 'closed'), 0)::numeric,
         coalesce(sum(s.difference) filter (where s.status = 'closed'), 0)::numeric,
         (count(*) filter (where s.status = 'closed'))::int,
         (count(*) filter (where s.status = 'open'))::int
    from public.shifts s
   where s.opened_at >= p_from and s.opened_at < p_to + 1
     and public.can_access_branch(s.branch_id)
     and (p_branch is null or s.branch_id = p_branch);
end $$;
revoke all on function public.fn_shift_cash_summary(date, date, uuid) from public, anon;
grant execute on function public.fn_shift_cash_summary(date, date, uuid) to authenticated;


-- ###################### 11) 20260101001000_patch_10_fixed_asset_validation.sql ######################
-- =====================================================================
--  patch_10: تسجيل الأصل الثابت برسائل تحقق واضحة
--  كان إدخال قيمة تخريدية ≥ التكلفة يُظهر للمستخدم خطأ قاعدة البيانات الخام
--  (violates check constraint "fixed_assets_check"). صار الفحص قبل الإدخال برسالة مفهومة.
-- =====================================================================
create or replace function public.fn_create_fixed_asset(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_cat public.asset_categories%rowtype;
  v_funding text := coalesce(nullif(p ->> 'funding', ''), 'method');
  v_cost numeric := round(coalesce((p ->> 'cost')::numeric, 0), 2);
  v_open numeric := round(coalesce((p ->> 'opening_accumulated')::numeric, 0), 2);
  v_date date := coalesce(nullif(p ->> 'acquisition_date', '')::date, current_date);
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid; v_facc uuid := nullif(p ->> 'funding_account_id', '')::uuid;
  v_id uuid; v_counter uuid; v_name text := nullif(trim(p ->> 'name'), '');
  v_salvage numeric := round(coalesce(nullif(p ->> 'salvage_value', '')::numeric, 0), 2);
  v_life int; v_open_months int := coalesce(nullif(p ->> 'opening_months', '')::int, 0);
begin
  if not public.has_permission('fixed_assets', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_name is null then raise exception 'NAME_REQUIRED'; end if;
  if v_cost <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  perform public.internal_assert_open(v_date);
  if nullif(p ->> 'category_id', '') is not null then
    select * into v_cat from public.asset_categories where id = (p ->> 'category_id')::uuid;
  end if;
  -- تحقق مبكر برسائل واضحة بدل أخطاء قيود الجدول
  v_life := coalesce(nullif(p ->> 'useful_life_months', '')::int, v_cat.default_life_months, 60);
  if v_salvage < 0 or v_open < 0 or v_open_months < 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_life <= 0 then raise exception 'INVALID_USEFUL_LIFE'; end if;
  if v_salvage >= v_cost then raise exception 'ASSET_SALVAGE_TOO_HIGH'; end if;
  if v_open > v_cost - v_salvage then raise exception 'ASSET_OPENING_TOO_HIGH'; end if;
  if v_open_months >= v_life then raise exception 'ASSET_OPENING_MONTHS_TOO_HIGH'; end if;
  if v_funding = 'method' then
    if v_open > 0 then raise exception 'OPENING_ONLY_FOR_EXISTING_ASSETS'; end if;
    if v_method is null or not exists (select 1 from public.payment_methods where id = v_method and is_active) then
      raise exception 'INVALID_PAYMENT_METHOD';
    end if;
  elsif v_funding = 'account' then
    if v_facc is null then raise exception 'ACCOUNT_REQUIRED'; end if;
  elsif v_funding <> 'opening' then
    raise exception 'INVALID_FUNDING';
  end if;

  insert into public.fixed_assets (asset_no, name, category_id, branch_id, cost_center_id, acquisition_date, depreciation_start,
       cost, salvage_value, useful_life_months, method, opening_accumulated, opening_months, funding, payment_method_id,
       funding_account_id, serial_no, location, note)
  values (public.internal_next_doc_no('fxasset', v_branch), v_name, v_cat.id, v_branch, nullif(p ->> 'cost_center_id', '')::uuid,
          v_date, coalesce(nullif(p ->> 'depreciation_start', '')::date, v_date), v_cost,
          v_salvage, v_life,
          coalesce(nullif(p ->> 'method', ''), v_cat.default_method, 'straight_line'),
          v_open, v_open_months, v_funding,
          case when v_funding = 'method' then v_method end, case when v_funding = 'account' then v_facc end,
          nullif(p ->> 'serial_no', ''), nullif(p ->> 'location', ''), nullif(p ->> 'note', ''))
  returning id into v_id;

  v_counter := case v_funding when 'method' then public.internal_method_acc(v_method)
                              when 'opening' then public.internal_acc('opening_equity') else v_facc end;
  perform public.internal_post_je('fixed_assets', v_id::text, 'acquire', v_date, v_branch, 'اقتناء أصل: ' || v_name,
    jsonb_build_array(
      public.internal_line(public.internal_asset_acc(v_id, 'asset'), v_cost, 0, v_branch),
      public.internal_line(public.internal_asset_acc(v_id, 'accum'), 0, v_open, v_branch, 'مجمع إهلاك سابق'),
      public.internal_line(v_counter, 0, v_cost - v_open, v_branch)));
  if v_funding = 'method' then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'asset', 'out', v_cost, 'fixed_assets', v_id);
  end if;
  return v_id;
end $$;


-- ###################### 12) 20260101001100_patch_11_posted_doc_guards.sql ######################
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


-- ###################### 13) 20260101001200_patch_12_schema.sql ######################
-- =====================================================================
--  تصحيح 12: البنية (الجداول والأعمدة) لكل الإضافات الجديدة
--  1) دقة 3 خانات عشرية لكل المبالغ (الريال العماني = 1000 بيسة)
--  2) العملات وأسعار الصرف وأعمدة العملة الأجنبية
--  3) فواتير الخدمات الآجلة · إشعارات دائن/مدين · التحويل بين الصناديق · الاستحقاق وحد الائتمان
--     الديون المعدومة · القروض · العُهد · الزكاة · إقرارات الضريبة · المصروفات/الإيرادات المقدمة · المرفقات
--  4) عروض الأسعار وأوامر البيع · أوامر الشراء · الدفعات وتواريخ الانتهاء · الحضور والإجازات · البيع بدون إنترنت
--
--  إضافي بالكامل: لا يحذف بيانات. المنطق في patch_13، والأمان في patch_14، والفهارس في patch_15.
-- =====================================================================

-- ───────────────────────── 1) رفع دقة المبالغ إلى 3 خانات ─────────────────────────
-- العروض (views) والأعمدة المحسوبة وTriggers «UPDATE OF» تمنع تغيير نوع العمود، فتُحفظ ثم تُحذف ثم يُعاد إنشاؤها.
do $prec$
declare r record; v_left int; v_pass int := 0; v_ok boolean;
begin
  create temp table _pv on commit drop as
    select c.relname, pg_get_viewdef(c.oid, true) as def, c.oid
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'v';
  create temp table _pt on commit drop as
    select t.tgname, c.relname, pg_get_triggerdef(t.oid) as def
      from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and not t.tgisinternal and (t.tgattr::text <> '' or t.tgqual is not null);

  for r in select relname from _pv loop
    execute format('drop view if exists public.%I cascade', r.relname);
  end loop;
  for r in select * from _pt loop
    execute format('drop trigger if exists %I on public.%I', r.tgname, r.relname);
  end loop;

  alter table public.payrolls drop column if exists net_salary;
  alter table public.damaged_items drop column if exists total_value;

  for r in
    select c.table_name,
           string_agg(format('alter column %I type numeric(%s,3)', c.column_name, c.numeric_precision + 1), ', ') as alters
      from information_schema.columns c
      join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name
     where c.table_schema = 'public' and t.table_type = 'BASE TABLE' and c.data_type = 'numeric' and c.numeric_scale = 2
     group by c.table_name
  loop
    execute format('alter table public.%I %s', r.table_name, r.alters);
  end loop;

  alter table public.payrolls add column net_salary numeric(15,3)
    generated always as (base_salary + commission_amount + bonuses - deductions - advances) stored;
  alter table public.damaged_items add column total_value numeric(15,3)
    generated always as (round(qty * unit_cost, 3)) stored;

  for r in select * from _pt loop execute r.def; end loop;

  -- إعادة إنشاء العروض بترتيب الاعتماديات (محاولات متكررة حتى ينشأ الكل)
  loop
    v_pass := v_pass + 1;
    for r in select * from _pv order by oid loop
      v_ok := true;
      begin
        execute format('create view public.%I with (security_invoker = true) as %s', r.relname, r.def);
      exception when others then v_ok := false;
      end;
      if v_ok then delete from _pv where relname = r.relname; end if;
    end loop;
    select count(*) into v_left from _pv;
    exit when v_left = 0;
    if v_pass > 6 then raise exception 'VIEW_RECREATE_FAILED: %', (select string_agg(relname, ',') from _pv); end if;
  end loop;
end $prec$;

-- العرض الوحيد الذي لم يكن متاحاً لـ anon
revoke all on public.v_current_sell_price from anon;

-- التقريب داخل الدوال القائمة: round(x, 2) ← round(x, 3)
-- (كل تطابقات «, 2)» في دوال النظام هي نهايات round — فُحصت؛ ودالة الترقيم مستثناة لأن «2» فيها رقم البداية)
do $rnd$
declare r record; v_def text;
begin
  for r in
    select p.oid, pg_get_functiondef(p.oid) as def
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prokind = 'f'
       and p.proname not in ('internal_next_doc_no') and p.proname not like '%trgm%'
       and pg_get_functiondef(p.oid) ~ 'round\(' and pg_get_functiondef(p.oid) ~ ',\s*2\s*\)'
  loop
    v_def := regexp_replace(r.def, ',(\s*)2(\s*)\)', ',\13\2)', 'g');
    if v_def <> r.def then execute v_def; end if;
  end loop;
end $rnd$;

-- ───────────────────────── 2) العملات وأسعار الصرف ─────────────────────────
create table if not exists public.currencies (
  code       text primary key check (code ~ '^[A-Z]{3}$'),
  name       text not null,
  symbol     text not null,
  decimals   int  not null default 2 check (decimals between 0 and 3),
  is_base    boolean not null default false,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists uq_currencies_base on public.currencies (is_base) where is_base;

insert into public.currencies (code, name, symbol, decimals, is_base) values
  ('OMR', 'ريال عماني', 'ر.ع.', 3, true),
  ('SAR', 'ريال سعودي', 'ر.س', 2, false),
  ('USD', 'دولار أمريكي', '$', 2, false)
on conflict (code) do nothing;

-- السعر = كم وحدة من العملة الأساسية تساوي وحدة واحدة من العملة الأجنبية
create table if not exists public.exchange_rates (
  id            uuid primary key default gen_random_uuid(),
  currency_code text not null references public.currencies(code),
  rate_date     date not null default current_date,
  rate          numeric(18,8) not null check (rate > 0),
  note          text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (currency_code, rate_date)
);
-- أسعار الربط الرسمية (الريال العماني والسعودي مربوطان بالدولار) — قابلة للتعديل من شاشة العملات
insert into public.exchange_rates (currency_code, rate_date, rate, note) values
  ('USD', current_date, 0.38450000, 'سعر الربط الرسمي'),
  ('SAR', current_date, 0.10253333, 'سعر الربط عبر الدولار (3.75)')
on conflict (currency_code, rate_date) do nothing;

alter table public.suppliers        add column if not exists currency_code text references public.currencies(code);
alter table public.suppliers        add column if not exists payment_terms_days int not null default 0 check (payment_terms_days >= 0);
alter table public.customers        add column if not exists currency_code text references public.currencies(code);
alter table public.customers        add column if not exists credit_limit numeric(17,3) check (credit_limit is null or credit_limit >= 0);
alter table public.customers        add column if not exists payment_terms_days int not null default 0 check (payment_terms_days >= 0);
alter table public.customers        add column if not exists tax_number text;
alter table public.accounts         add column if not exists currency_code text references public.currencies(code);
alter table public.payment_methods  add column if not exists currency_code text references public.currencies(code);

alter table public.journal_lines    add column if not exists currency_code text references public.currencies(code);
alter table public.journal_lines    add column if not exists amount_fc numeric(18,3);   -- موجب = مدين، سالب = دائن (بالعملة الأجنبية)
alter table public.journal_lines    add column if not exists fx_rate numeric(18,8);

alter table public.purchase_invoices add column if not exists currency_code text references public.currencies(code);
alter table public.purchase_invoices add column if not exists exchange_rate numeric(18,8) not null default 1;
alter table public.purchase_invoices add column if not exists total_fc numeric(17,3);
alter table public.purchase_invoices add column if not exists paid_fc numeric(17,3) not null default 0;
alter table public.purchase_invoices add column if not exists remaining_fc numeric(17,3);
alter table public.purchase_invoices add column if not exists due_date date;
alter table public.purchase_invoice_items add column if not exists unit_cost_fc numeric(16,4);
alter table public.purchase_invoice_items add column if not exists batch_no text;
alter table public.purchase_invoice_items add column if not exists expiry_date date;

alter table public.supplier_payments add column if not exists currency_code text references public.currencies(code);
alter table public.supplier_payments add column if not exists amount_fc numeric(17,3);
alter table public.supplier_payments add column if not exists exchange_rate numeric(18,8);
alter table public.customer_payments add column if not exists currency_code text references public.currencies(code);
alter table public.customer_payments add column if not exists amount_fc numeric(17,3);
alter table public.customer_payments add column if not exists exchange_rate numeric(18,8);
alter table public.vouchers          add column if not exists currency_code text references public.currencies(code);
alter table public.vouchers          add column if not exists amount_fc numeric(17,3);
alter table public.vouchers          add column if not exists exchange_rate numeric(18,8);
alter table public.sales_payments    add column if not exists currency_code text references public.currencies(code);
alter table public.sales_payments    add column if not exists amount_fc numeric(17,3);
alter table public.sales_payments    add column if not exists exchange_rate numeric(18,8);

alter table public.sales_invoices add column if not exists due_date date;
alter table public.sales_invoices add column if not exists client_ref uuid;            -- معرّف البيع دون اتصال (يمنع التكرار عند المزامنة)
alter table public.sales_invoices add column if not exists offline_created_at timestamptz;
create unique index if not exists uq_sales_client_ref on public.sales_invoices (client_ref) where client_ref is not null;

create table if not exists public.fx_revaluations (
  id                uuid primary key default gen_random_uuid(),
  reval_date        date not null,
  branch_id         uuid references public.branches(id),
  entry_id          uuid references public.journal_entries(id),
  reversal_entry_id uuid references public.journal_entries(id),
  total_gain        numeric(17,3) not null default 0,
  total_loss        numeric(17,3) not null default 0,
  details           jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ───────────────────────── 3) أنواع وحسابات وأدوار ترحيل جديدة ─────────────────────────
alter type public.cash_tx_type add value if not exists 'transfer';
alter type public.cash_tx_type add value if not exists 'loan';
alter type public.cash_tx_type add value if not exists 'custody';
alter type public.cash_tx_type add value if not exists 'bill';

do $$
declare r record;
begin
  for r in select * from (values
    ('1111', 'مخصص الديون المشكوك في تحصيلها', 'asset',     '11', false),
    ('1151', 'عُهد الموظفين',                    'asset',     '11', false),
    ('2107', 'قروض قصيرة الأجل',                 'liability', '21', false),
    ('2108', 'زكاة مستحقة',                       'liability', '21', false),
    ('2109', 'ضريبة القيمة المضافة المستحقة',     'liability', '21', false),
    ('4203', 'أرباح فروق العملة',                 'revenue',   '42', false),
    ('4204', 'خصم مكتسب من الموردين',             'revenue',   '42', false),
    ('6304', 'مصروف الديون المعدومة والمشكوك فيها','expense',   '63', false),
    ('6305', 'فوائد ومصروفات تمويلية',             'expense',   '63', false),
    ('6306', 'مصروف الزكاة',                       'expense',   '63', false),
    ('6307', 'خسائر فروق العملة',                  'expense',   '63', false)
  ) as t(code, name, atype, parent, grp)
  loop
    if exists (select 1 from public.accounts p where p.code = r.parent and p.is_group and p.account_type::text = r.atype) then
      insert into public.accounts (code, name, account_type, parent_id, is_group, is_system)
      values (r.code, r.name, r.atype::public.account_type, (select id from public.accounts where code = r.parent), r.grp, true)
      on conflict (code) do nothing;
    end if;
  end loop;
end $$;

insert into public.account_mappings (key, label, account_id)
select m.key, m.label, a.id
from (values
  ('fx_gain',             'أرباح فروق العملة',                 '4203'),
  ('fx_loss',             'خسائر فروق العملة',                 '6307'),
  ('purchase_discount',   'خصم مكتسب (إشعارات الموردين)',       '4204'),
  ('bad_debt_provision',  'مخصص الديون المشكوك فيها',           '1111'),
  ('bad_debt_expense',    'مصروف الديون المعدومة',              '6304'),
  ('employee_custody',    'عُهد الموظفين',                      '1151'),
  ('loans_payable',       'القروض (افتراضي)',                   '2201'),
  ('loan_interest',       'فوائد ومصروفات تمويلية',             '6305'),
  ('zakat_payable',       'زكاة مستحقة',                        '2108'),
  ('zakat_expense',       'مصروف الزكاة',                       '6306'),
  ('vat_payable',         'ضريبة القيمة المضافة المستحقة',      '2109'),
  ('prepaid_expenses',    'مصروفات مدفوعة مقدماً',              '1170'),
  ('deferred_revenue',    'إيرادات مقبوضة مقدماً',              '2106'),
  ('bank_charges',        'مصروفات وعمولات بنكية',              '6303')
) as m(key, label, code)
join public.accounts a on a.code = m.code and not a.is_group
on conflict (key) do nothing;

-- ───────────────────────── 4) فواتير الخدمات والمصروفات الآجلة ─────────────────────────
create table if not exists public.supplier_bills (
  id             uuid primary key default gen_random_uuid(),
  bill_no        text unique,
  supplier_id    uuid not null references public.suppliers(id),
  branch_id      uuid not null references public.branches(id),
  bill_date      date not null default current_date,
  due_date       date,
  supplier_ref   text,
  currency_code  text references public.currencies(code),
  exchange_rate  numeric(18,8) not null default 1,
  subtotal       numeric(17,3) not null default 0,
  tax_amount     numeric(17,3) not null default 0,
  total          numeric(17,3) not null default 0,
  total_fc       numeric(17,3),
  paid_amount    numeric(17,3) not null default 0,
  paid_fc        numeric(17,3) not null default 0,
  remaining      numeric(17,3) not null default 0,
  remaining_fc   numeric(17,3),
  payment_status public.pay_status not null default 'unpaid',
  status         text not null default 'posted' check (status in ('posted','cancelled')),
  note           text,
  cancelled_at   timestamptz,
  cancelled_by   uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.supplier_bill_lines (
  id             bigint generated always as identity primary key,
  bill_id        uuid not null references public.supplier_bills(id) on delete cascade,
  line_no        int not null,
  account_id     uuid not null references public.accounts(id),
  cost_center_id uuid references public.cost_centers(id),
  description    text,
  amount         numeric(17,3) not null check (amount > 0),     -- بعملة الفاتورة، قبل الضريبة
  tax_rate       numeric(6,3) not null default 0,
  tax_amount     numeric(17,3) not null default 0
);
alter table public.supplier_payments add column if not exists bill_id uuid references public.supplier_bills(id);
alter table public.vouchers          add column if not exists supplier_bill_id uuid references public.supplier_bills(id);

-- ───────────────────────── 5) إشعارات دائن ومدين ─────────────────────────
create table if not exists public.party_notes (
  id                  uuid primary key default gen_random_uuid(),
  note_no             text unique,
  note_type           text not null check (note_type in ('credit','debit')),
  party_type          text not null check (party_type in ('customer','supplier')),
  customer_id         uuid references public.customers(id),
  supplier_id         uuid references public.suppliers(id),
  branch_id           uuid not null references public.branches(id),
  note_date           date not null default current_date,
  currency_code       text references public.currencies(code),
  exchange_rate       numeric(18,8) not null default 1,
  amount              numeric(17,3) not null check (amount > 0),     -- قبل الضريبة (بالعملة الأساسية)
  tax_rate            numeric(6,3) not null default 0,
  tax_amount          numeric(17,3) not null default 0,
  total               numeric(17,3) not null,
  total_fc            numeric(17,3),
  account_id          uuid references public.accounts(id),          -- الحساب المقابل (خصم/إيراد/مصروف)
  cost_center_id      uuid references public.cost_centers(id),
  sales_invoice_id    uuid references public.sales_invoices(id),
  purchase_invoice_id uuid references public.purchase_invoices(id),
  reason              text not null,
  status              text not null default 'posted' check (status in ('posted','cancelled')),
  cancelled_at        timestamptz,
  cancelled_by        uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check ((party_type = 'customer' and customer_id is not null and supplier_id is null)
      or (party_type = 'supplier' and supplier_id is not null and customer_id is null))
);

-- ───────────────────────── 6) التحويل بين الصناديق والبنوك ─────────────────────────
create table if not exists public.fund_transfers (
  id              uuid primary key default gen_random_uuid(),
  transfer_no     text unique,
  transfer_date   date not null default current_date,
  from_branch_id  uuid not null references public.branches(id),
  to_branch_id    uuid not null references public.branches(id),
  from_method_id  uuid not null references public.payment_methods(id),
  to_method_id    uuid not null references public.payment_methods(id),
  amount_from     numeric(17,3) not null check (amount_from > 0),   -- بعملة المصدر
  amount_to       numeric(17,3) not null check (amount_to > 0),     -- بعملة الوجهة
  base_from       numeric(17,3) not null,
  base_to         numeric(17,3) not null,
  fees            numeric(17,3) not null default 0 check (fees >= 0), -- بعملة المصدر، تُخصم من المصدر
  fx_diff         numeric(17,3) not null default 0,
  ref_no          text,
  note            text,
  status          text not null default 'posted' check (status in ('posted','cancelled')),
  cancelled_at    timestamptz,
  cancelled_by    uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (from_method_id <> to_method_id or from_branch_id <> to_branch_id)
);

-- ───────────────────────── 7) الديون المعدومة ومخصصها ─────────────────────────
create table if not exists public.bad_debt_entries (
  id             uuid primary key default gen_random_uuid(),
  entry_no       text unique,
  kind           text not null check (kind in ('provision','release','write_off')),
  entry_date     date not null default current_date,
  branch_id      uuid not null references public.branches(id),
  customer_id    uuid references public.customers(id),
  amount         numeric(17,3) not null check (amount > 0),     -- بالعملة الأساسية
  amount_fc      numeric(17,3),                                 -- للشطب على عميل بعملة أجنبية
  use_provision  boolean not null default true,
  note           text,
  status         text not null default 'posted' check (status in ('posted','cancelled')),
  cancelled_at   timestamptz,
  cancelled_by   uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (kind <> 'write_off' or customer_id is not null)
);

-- ───────────────────────── 8) القروض وجدول الأقساط ─────────────────────────
create table if not exists public.loans (
  id                   uuid primary key default gen_random_uuid(),
  loan_no              text unique,
  lender               text not null,
  branch_id            uuid not null references public.branches(id),
  start_date           date not null default current_date,
  first_due_date       date not null,
  principal            numeric(17,3) not null check (principal > 0),
  annual_rate          numeric(8,4) not null default 0 check (annual_rate >= 0),
  months               int not null check (months between 1 and 600),
  method               text not null default 'annuity' check (method in ('annuity','equal_principal')),
  liability_account_id uuid not null references public.accounts(id),
  interest_account_id  uuid not null references public.accounts(id),
  receive_method_id    uuid references public.payment_methods(id),
  status               text not null default 'active' check (status in ('active','closed','cancelled')),
  note                 text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.loan_installments (
  id                uuid primary key default gen_random_uuid(),
  loan_id           uuid not null references public.loans(id) on delete cascade,
  seq               int not null,
  due_date          date not null,
  principal         numeric(17,3) not null,
  interest          numeric(17,3) not null default 0,
  total             numeric(17,3) not null,
  status            text not null default 'pending' check (status in ('pending','paid')),
  paid_at           date,
  payment_method_id uuid references public.payment_methods(id),
  created_at timestamptz not null default now(),
  unique (loan_id, seq)
);

-- ───────────────────────── 9) العُهد ─────────────────────────
create table if not exists public.custodies (
  id                uuid primary key default gen_random_uuid(),
  custody_no        text unique,
  employee_id       uuid not null references public.employees(id),
  branch_id         uuid not null references public.branches(id),
  issue_date        date not null default current_date,
  amount            numeric(17,3) not null check (amount > 0),
  payment_method_id uuid not null references public.payment_methods(id),
  purpose           text,
  settled_amount    numeric(17,3) not null default 0,
  returned_amount   numeric(17,3) not null default 0,
  status            text not null default 'open' check (status in ('open','settled','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.custody_settlements (
  id               uuid primary key default gen_random_uuid(),
  custody_id       uuid not null references public.custodies(id),
  settle_date      date not null default current_date,
  expenses_total   numeric(17,3) not null default 0,
  returned_amount  numeric(17,3) not null default 0,
  return_method_id uuid references public.payment_methods(id),
  note             text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.custody_settlement_lines (
  id             bigint generated always as identity primary key,
  settlement_id  uuid not null references public.custody_settlements(id) on delete cascade,
  account_id     uuid not null references public.accounts(id),
  cost_center_id uuid references public.cost_centers(id),
  description    text,
  amount         numeric(17,3) not null check (amount > 0)
);

-- ───────────────────────── 10) الزكاة ─────────────────────────
create table if not exists public.zakat_calculations (
  id            uuid primary key default gen_random_uuid(),
  calc_no       text unique,
  period_end    date not null,
  branch_id     uuid not null references public.branches(id),
  method        text not null check (method in ('net_assets','working_capital')),
  components    jsonb not null default '{}'::jsonb,
  zakat_base    numeric(17,3) not null,
  adjustment    numeric(17,3) not null default 0,
  rate          numeric(8,4) not null default 2.5,
  zakat_amount  numeric(17,3) not null,
  status        text not null default 'posted' check (status in ('posted','cancelled')),
  note          text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ───────────────────────── 11) إقرارات ضريبة القيمة المضافة ─────────────────────────
create table if not exists public.vat_returns (
  id           uuid primary key default gen_random_uuid(),
  return_no    text unique,
  period_from  date not null,
  period_to    date not null,
  post_date    date not null default current_date,
  branch_id    uuid not null references public.branches(id),
  output_vat   numeric(17,3) not null default 0,
  input_vat    numeric(17,3) not null default 0,
  net_vat      numeric(17,3) not null default 0,
  status       text not null default 'posted' check (status in ('posted','cancelled')),
  note         text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (period_to >= period_from)
);

-- ───────────────────────── 12) المصروفات المقدمة والإيرادات المقبوضة مقدماً ─────────────────────────
create table if not exists public.amortization_schedules (
  id                uuid primary key default gen_random_uuid(),
  sched_no          text unique,
  kind              text not null check (kind in ('prepaid_expense','deferred_revenue')),
  name              text not null,
  branch_id         uuid not null references public.branches(id),
  total_amount      numeric(17,3) not null check (total_amount > 0),
  start_month       date not null,                     -- أول يوم من شهر البداية
  months            int not null check (months between 1 and 600),
  source_account_id uuid not null references public.accounts(id),   -- 1170 أو 2106
  target_account_id uuid not null references public.accounts(id),   -- مصروف أو إيراد
  cost_center_id    uuid references public.cost_centers(id),
  fund_method_id    uuid references public.payment_methods(id),     -- إن حُدِّد يُرحَّل الدفع/القبض الأولي
  posted_months     int not null default 0,
  posted_amount     numeric(17,3) not null default 0,
  status            text not null default 'active' check (status in ('active','completed','cancelled')),
  note              text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

-- ───────────────────────── 13) مرفقات المستندات ─────────────────────────
create table if not exists public.document_attachments (
  id          uuid primary key default gen_random_uuid(),
  entity_type text not null,
  entity_id   uuid not null,
  file_path   text not null,
  file_name   text not null,
  mime_type   text,
  size_bytes  bigint,
  uploaded_by uuid default auth.uid(),
  created_at  timestamptz not null default now()
);

-- ───────────────────────── 14) عروض الأسعار وأوامر البيع ─────────────────────────
create table if not exists public.sales_orders (
  id                   uuid primary key default gen_random_uuid(),
  order_no             text unique,
  doc_kind             text not null check (doc_kind in ('quote','order')),
  branch_id            uuid not null references public.branches(id),
  customer_id          uuid references public.customers(id),
  customer_name        text,                                 -- لعميل غير مسجّل في عرض السعر
  order_date           date not null default current_date,
  valid_until          date,
  delivery_date        date,
  status               text not null default 'draft'
                       check (status in ('draft','sent','accepted','rejected','expired','converted','cancelled')),
  subtotal             numeric(17,3) not null default 0,
  discount             numeric(17,3) not null default 0,
  tax_amount           numeric(17,3) not null default 0,
  total                numeric(17,3) not null default 0,
  note                 text,
  terms                text,
  converted_from       uuid references public.sales_orders(id),
  converted_invoice_id uuid references public.sales_invoices(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.sales_order_items (
  id          bigint generated always as identity primary key,
  order_id    uuid not null references public.sales_orders(id) on delete cascade,
  product_id  uuid not null references public.products(id),
  qty         numeric(14,3) not null check (qty > 0),
  unit_price  numeric(15,3) not null check (unit_price >= 0),
  discount    numeric(15,3) not null default 0 check (discount >= 0),
  tax_rate    numeric(6,3) not null default 0,
  line_total  numeric(15,3) not null default 0
);
alter table public.sales_invoices add column if not exists sales_order_id uuid references public.sales_orders(id);

-- ───────────────────────── 15) أوامر الشراء ─────────────────────────
create table if not exists public.purchase_orders (
  id             uuid primary key default gen_random_uuid(),
  po_no          text unique,
  supplier_id    uuid not null references public.suppliers(id),
  branch_id      uuid not null references public.branches(id),
  order_date     date not null default current_date,
  expected_date  date,
  currency_code  text references public.currencies(code),
  status         text not null default 'draft'
                 check (status in ('draft','approved','partially_received','received','cancelled')),
  subtotal       numeric(17,3) not null default 0,
  discount       numeric(17,3) not null default 0,
  tax_amount     numeric(17,3) not null default 0,
  total          numeric(17,3) not null default 0,       -- بعملة الأمر
  note           text,
  approved_by    uuid,
  approved_at    timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.purchase_order_items (
  id           bigint generated always as identity primary key,
  po_id        uuid not null references public.purchase_orders(id) on delete cascade,
  product_id   uuid not null references public.products(id),
  qty          numeric(14,3) not null check (qty > 0),
  received_qty numeric(14,3) not null default 0,
  unit_cost    numeric(16,4) not null check (unit_cost >= 0),
  discount     numeric(15,3) not null default 0,
  tax_rate     numeric(6,3) not null default 0,
  line_total   numeric(15,3) not null default 0,
  unique (po_id, product_id)
);
alter table public.purchase_invoices add column if not exists purchase_order_id uuid references public.purchase_orders(id);

-- ───────────────────────── 16) الدفعات (Batches) وتواريخ الانتهاء ─────────────────────────
alter table public.products add column if not exists track_expiry boolean not null default false;
create table if not exists public.product_batches (
  id            uuid primary key default gen_random_uuid(),
  branch_id     uuid not null references public.branches(id),
  product_id    uuid not null references public.products(id),
  batch_no      text,
  expiry_date   date,
  qty_received  numeric(14,3) not null,
  qty_remaining numeric(14,3) not null check (qty_remaining >= 0),
  movement_id   bigint references public.stock_movements(id),
  source_type   text,
  source_id     uuid,
  received_at   timestamptz not null default now(),
  created_at    timestamptz not null default now()
);
create table if not exists public.batch_moves (
  id          bigint generated always as identity primary key,
  batch_id    uuid not null references public.product_batches(id),
  movement_id bigint not null references public.stock_movements(id),
  qty         numeric(14,3) not null
);

-- ───────────────────────── 17) الحضور والإجازات ─────────────────────────
create table if not exists public.leave_types (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique,
  is_paid     boolean not null default true,
  annual_days numeric(6,2) not null default 0,
  is_active   boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
insert into public.leave_types (name, is_paid, annual_days) values
  ('إجازة سنوية', true, 30), ('إجازة مرضية', true, 14), ('إجازة طارئة', true, 5), ('إجازة بدون راتب', false, 0)
on conflict (name) do nothing;

create table if not exists public.leave_requests (
  id            uuid primary key default gen_random_uuid(),
  employee_id   uuid not null references public.employees(id),
  leave_type_id uuid not null references public.leave_types(id),
  from_date     date not null,
  to_date       date not null,
  days          numeric(6,2) not null check (days > 0),
  reason        text,
  status        text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  decided_by    uuid,
  decided_at    timestamptz,
  decision_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (to_date >= from_date)
);

create table if not exists public.attendance (
  id               uuid primary key default gen_random_uuid(),
  employee_id      uuid not null references public.employees(id),
  branch_id        uuid references public.branches(id),
  work_date        date not null default current_date,
  check_in         timestamptz,
  check_out        timestamptz,
  status           text not null default 'present' check (status in ('present','absent','late','leave','holiday')),
  late_minutes     int not null default 0,
  overtime_minutes int not null default 0,
  note             text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (employee_id, work_date)
);
-- مرجع الخصم التلقائي (يمنع تكرار خصم الغياب لنفس الشهر)
alter table public.employee_adjustments add column if not exists source_ref text;
create unique index if not exists uq_emp_adj_source on public.employee_adjustments (employee_id, source_ref) where source_ref is not null;

-- إعدادات الدوام الافتراضية
insert into public.settings (key, value)
select 'hr.work_start', jsonb_build_object('value', '09:00')
where not exists (select 1 from public.settings where key = 'hr.work_start' and branch_id is null);
insert into public.settings (key, value)
select 'hr.work_hours', jsonb_build_object('value', 8)
where not exists (select 1 from public.settings where key = 'hr.work_hours' and branch_id is null);

-- ───────────────────────── 18) Triggers عامة للجداول الجديدة ─────────────────────────
do $$
declare t text;
begin
  foreach t in array array['currencies','exchange_rates','supplier_bills','party_notes','fund_transfers','bad_debt_entries',
    'loans','custodies','amortization_schedules','sales_orders','purchase_orders','leave_types','leave_requests','attendance']
  loop
    execute format('drop trigger if exists set_updated_at on public.%I', t);
    execute format('create trigger set_updated_at before update on public.%I for each row execute function public.trg_set_updated_at()', t);
  end loop;
end $$;

drop trigger if exists doc_no on public.supplier_bills;
create trigger doc_no before insert on public.supplier_bills for each row execute function public.trg_set_doc_no('bill', 'bill_no');
drop trigger if exists doc_no on public.fund_transfers;
create trigger doc_no before insert on public.fund_transfers for each row execute function public.trg_set_doc_no('ftrf', 'transfer_no');
drop trigger if exists doc_no on public.bad_debt_entries;
create trigger doc_no before insert on public.bad_debt_entries for each row execute function public.trg_set_doc_no('bdebt', 'entry_no');
drop trigger if exists doc_no on public.loans;
create trigger doc_no before insert on public.loans for each row execute function public.trg_set_doc_no('loan', 'loan_no');
drop trigger if exists doc_no on public.custodies;
create trigger doc_no before insert on public.custodies for each row execute function public.trg_set_doc_no('cust', 'custody_no');
drop trigger if exists doc_no on public.zakat_calculations;
create trigger doc_no before insert on public.zakat_calculations for each row execute function public.trg_set_doc_no('zakat', 'calc_no');
drop trigger if exists doc_no on public.vat_returns;
create trigger doc_no before insert on public.vat_returns for each row execute function public.trg_set_doc_no('vatr', 'return_no');
drop trigger if exists doc_no on public.amortization_schedules;
create trigger doc_no before insert on public.amortization_schedules for each row execute function public.trg_set_doc_no('amort', 'sched_no');
drop trigger if exists doc_no on public.purchase_orders;
create trigger doc_no before insert on public.purchase_orders for each row execute function public.trg_set_doc_no('po', 'po_no');


-- ###################### 14) 20260101001300_patch_13_logic.sql ######################
-- =====================================================================
--  تصحيح 13: المنطق (الدوال والـ Triggers والعروض) للإضافات الجديدة
--  كل مستند جديد يولّد قيداً مزدوجاً عبر محرك الترحيل نفسه، ويُرفض بتاريخ داخل فترة مقفلة.
--  العملة الأجنبية: كل سطر قيد على طرف/حساب بعملة أجنبية يحمل المبلغ بالعملة الأجنبية وسعره،
--  وفروق العملة المحققة تُرحَّل عند السداد، وغير المحققة بإعادة التقييم (مع عكس تلقائي).
-- =====================================================================

-- ═════════════════════════ A) العملات ═════════════════════════
create or replace function public.internal_base_currency() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select code from public.currencies where is_base limit 1), 'OMR')
$$;

-- سعر الصرف في تاريخ (آخر سعر قبله، وإلا أقدم سعر متاح)
create or replace function public.fn_rate(p_currency text, p_date date default current_date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric;
begin
  if p_currency is null or p_currency = public.internal_base_currency() then return 1; end if;
  select rate into v from public.exchange_rates
   where currency_code = p_currency and rate_date <= coalesce(p_date, current_date)
   order by rate_date desc limit 1;
  if v is null then
    select rate into v from public.exchange_rates where currency_code = p_currency order by rate_date limit 1;
  end if;
  if v is null then raise exception 'RATE_MISSING: %', p_currency; end if;
  return v;
end $$;

-- سطر قيد مع عملة أجنبية ومركز تكلفة (اختياريان)
create or replace function public.internal_line_fc(p_account uuid, p_debit numeric, p_credit numeric,
  p_branch uuid default null, p_memo text default null, p_party_type text default null, p_party uuid default null,
  p_currency text default null, p_amount_fc numeric default null, p_rate numeric default null, p_cost_center uuid default null)
returns jsonb language sql immutable set search_path = public as $$
  select public.internal_line(p_account, p_debit, p_credit, p_branch, p_memo, p_party_type, p_party)
      || jsonb_strip_nulls(jsonb_build_object(
           'cost_center_id', p_cost_center,
           'currency_code', p_currency,
           'amount_fc', case when p_currency is not null then p_amount_fc end,
           'fx_rate', case when p_currency is not null then p_rate end))
$$;

-- متوسط سعر الطرف الدفتري (الرصيد بالأساسية ÷ الرصيد بالأجنبية)، وإلا سعر اليوم
create or replace function public.internal_party_book_rate(p_type text, p_party uuid, p_cur text, p_date date default current_date)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select case when sum(amount_fc) <> 0 and sum(debit - credit) / sum(amount_fc) > 0
                 then sum(debit - credit) / sum(amount_fc) end
       from public.journal_lines
      where party_type = p_type and party_id = p_party and currency_code = p_cur),
    public.fn_rate(p_cur, p_date))
$$;

-- حماية العملة الأساسية بعد بدء القيود
create or replace function public.trg_currency_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.is_base then raise exception 'BASE_CURRENCY_LOCKED'; end if;
    return old;
  end if;
  if tg_op = 'UPDATE' and (new.is_base is distinct from old.is_base or new.code is distinct from old.code)
     and exists (select 1 from public.journal_entries) then
    raise exception 'BASE_CURRENCY_LOCKED';
  end if;
  if new.is_base then new.is_active := true; end if;
  return new;
end $$;
drop trigger if exists currency_guard on public.currencies;
create trigger currency_guard before update or delete on public.currencies
  for each row execute function public.trg_currency_guard();

-- عملة الطرف لا تتغير بعد وجود قيود عليه
create or replace function public.trg_party_currency_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_type text := case tg_table_name when 'customers' then 'customer' else 'supplier' end;
begin
  if new.currency_code = public.internal_base_currency() then new.currency_code := null; end if;
  if tg_op = 'UPDATE' and new.currency_code is distinct from old.currency_code
     and exists (select 1 from public.journal_lines where party_type = v_type and party_id = old.id) then
    raise exception 'PARTY_HAS_ENTRIES: لا يمكن تغيير عملة طرف عليه قيود';
  end if;
  return new;
end $$;
drop trigger if exists currency_guard on public.customers;
create trigger currency_guard before insert or update of currency_code on public.customers
  for each row execute function public.trg_party_currency_guard();
drop trigger if exists currency_guard on public.suppliers;
create trigger currency_guard before insert or update of currency_code on public.suppliers
  for each row execute function public.trg_party_currency_guard();

-- طريقة دفع بعملة أجنبية: حساب محاسبي مستقل بنفس العملة (يُنشأ تلقائياً إن لزم)
create or replace function public.trg_method_currency() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_base text := public.internal_base_currency(); v_acur text; v_parent uuid; v_code text; v_acc uuid; v_shared boolean;
begin
  if new.currency_code = v_base then new.currency_code := null; end if;
  if tg_op = 'UPDATE' and new.currency_code is distinct from old.currency_code
     and exists (select 1 from public.cash_transactions where payment_method_id = old.id) then
    raise exception 'METHOD_HAS_TRANSACTIONS: لا يمكن تغيير عملة طريقة دفع عليها حركات';
  end if;
  if new.currency_code is null then return new; end if;

  if new.account_id is not null then
    select currency_code into v_acur from public.accounts where id = new.account_id;
    v_shared := exists (select 1 from public.payment_methods m where m.account_id = new.account_id and m.id <> new.id
                         and coalesce(m.currency_code, v_base) <> new.currency_code);
    if v_acur is distinct from new.currency_code then
      if v_acur is null and not v_shared and not exists (select 1 from public.journal_lines where account_id = new.account_id) then
        update public.accounts set currency_code = new.currency_code where id = new.account_id;
      else
        new.account_id := null;
      end if;
    elsif v_shared then
      new.account_id := null;
    end if;
  end if;

  if new.account_id is null then
    select id into v_parent from public.accounts where code = '11' and is_group;
    if v_parent is null then select id into v_parent from public.accounts where code = '1' and is_group; end if;
    select s.c::text into v_code
      from (select generate_series(1105, 1109) as c union all select generate_series(1180, 1199)) s
     where not exists (select 1 from public.accounts a where a.code = s.c::text)
     order by s.c limit 1;
    if v_code is null then raise exception 'NO_FREE_ACCOUNT_CODE'; end if;
    insert into public.accounts (code, name, account_type, parent_id, is_group, currency_code)
    values (v_code, new.name || ' (' || new.currency_code || ')', 'asset', v_parent, false, new.currency_code)
    returning id into v_acc;
    new.account_id := v_acc;
  end if;
  return new;
end $$;
drop trigger if exists method_currency on public.payment_methods;
create trigger method_currency before insert or update of currency_code, account_id on public.payment_methods
  for each row execute function public.trg_method_currency();

-- ═════════════════════════ B) محرك الترحيل (مع العملة الأجنبية) ═════════════════════════
create or replace function public.internal_post_je(
  p_source_type text, p_source_id text, p_event text, p_date date, p_branch uuid,
  p_desc text, p_lines jsonb, p_replace boolean default false) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_old uuid; l jsonb; v_n int := 0; v_net numeric;
begin
  if p_source_type is not null then
    select id into v_old from public.journal_entries
     where source_type = p_source_type and source_id = p_source_id and source_event = p_event
       and reversal_of is null and status = 'posted';
    if v_old is not null then
      if not p_replace then return v_old; end if;
      perform public.internal_reverse_je(v_old, p_date, 'تحديث المصدر');
    end if;
  end if;

  if not exists (
    select 1 from jsonb_array_elements(p_lines) e
     where round(coalesce((e ->> 'debit')::numeric, 0) - coalesce((e ->> 'credit')::numeric, 0), 3) <> 0
  ) then return null; end if;

  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event)
  values (coalesce(p_date, current_date), p_branch, p_desc, p_source_type, p_source_id, p_event)
  returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_net := round(coalesce((l ->> 'debit')::numeric, 0) - coalesce((l ->> 'credit')::numeric, 0), 3);
    continue when v_net = 0;
    v_n := v_n + 1;
    insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id,
                                      cost_center_id, currency_code, amount_fc, fx_rate)
    values (v_id, v_n, (l ->> 'account_id')::uuid, coalesce(nullif(l ->> 'branch_id', '')::uuid, p_branch),
            greatest(v_net, 0), greatest(-v_net, 0), l ->> 'memo', l ->> 'party_type', nullif(l ->> 'party_id', '')::uuid,
            nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'currency_code', ''),
            round((l ->> 'amount_fc')::numeric, 3), (l ->> 'fx_rate')::numeric);
  end loop;
  return v_id;
end $$;

create or replace function public.internal_reverse_je(p_entry uuid, p_date date default current_date, p_reason text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype; v_id uuid;
begin
  select * into e from public.journal_entries where id = p_entry for update;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if e.status <> 'posted' or e.reversal_of is not null then raise exception 'ENTRY_NOT_REVERSIBLE'; end if;
  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event, reversal_of)
  values (coalesce(p_date, current_date), e.branch_id,
          'عكس القيد ' || e.entry_no || coalesce(' — ' || p_reason, ''), e.source_type, e.source_id, e.source_event, e.id)
  returning id into v_id;
  insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id,
                                    cost_center_id, currency_code, amount_fc, fx_rate)
  select v_id, line_no, account_id, branch_id, credit, debit, memo, party_type, party_id,
         cost_center_id, currency_code, -amount_fc, fx_rate
    from public.journal_lines where entry_id = e.id;
  update public.journal_entries set status = 'reversed', reversed_by = v_id where id = e.id;
  return v_id;
end $$;

-- تعبئة المبلغ بالعملة الأجنبية تلقائياً لسطر على طرف/حساب بعملة أجنبية (بسعر تاريخ القيد)
create or replace function public.trg_jl_fc() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_base text := public.internal_base_currency(); v_cur text; v_date date;
begin
  if new.currency_code = v_base then new.currency_code := null; end if;
  if new.currency_code is not null and new.amount_fc is not null then
    if new.fx_rate is null then
      new.fx_rate := case when new.amount_fc <> 0 then abs((new.debit - new.credit) / new.amount_fc) end;
    end if;
    return new;
  end if;
  if new.currency_code is null then
    if new.party_type = 'supplier' then select currency_code into v_cur from public.suppliers where id = new.party_id;
    elsif new.party_type = 'customer' then select currency_code into v_cur from public.customers where id = new.party_id; end if;
    if v_cur is null or v_cur = v_base then select currency_code into v_cur from public.accounts where id = new.account_id; end if;
    if v_cur is null or v_cur = v_base then new.amount_fc := null; new.fx_rate := null; return new; end if;
    new.currency_code := v_cur;
  end if;
  if new.fx_rate is null then
    select entry_date into v_date from public.journal_entries where id = new.entry_id;
    new.fx_rate := public.fn_rate(new.currency_code, v_date);
  end if;
  new.amount_fc := round((new.debit - new.credit) / new.fx_rate, 3);
  return new;
end $$;
drop trigger if exists jl_fc on public.journal_lines;
create trigger jl_fc before insert on public.journal_lines for each row execute function public.trg_jl_fc();

-- ═════════════════════════ C) الأرصدة الافتتاحية بعملة الطرف ═════════════════════════
create or replace function public.internal_post_customer_opening(p_cust uuid, p_replace boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare c public.customers%rowtype; v_main uuid := public.internal_main_branch(); v_cur text; v_rate numeric := 1; v_b numeric;
begin
  select * into c from public.customers where id = p_cust;
  if not found then return; end if;
  v_cur := nullif(c.currency_code, public.internal_base_currency());
  if v_cur is not null then v_rate := public.fn_rate(v_cur, c.created_at::date); end if;
  v_b := round(c.opening_balance * v_rate, 3);
  perform public.internal_post_je('customers', p_cust::text, 'opening', c.created_at::date, v_main,
    'رصيد افتتاحي للعميل ' || c.name,
    jsonb_build_array(
      public.internal_line_fc(public.internal_acc('receivables'), v_b, 0, v_main, null, 'customer', p_cust, v_cur, c.opening_balance, v_rate),
      public.internal_line(public.internal_acc('opening_equity'), 0, v_b, v_main)), p_replace);
end $$;

create or replace function public.internal_post_supplier_opening(p_sup uuid, p_replace boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare s public.suppliers%rowtype; v_main uuid := public.internal_main_branch(); v_cur text; v_rate numeric := 1; v_b numeric;
begin
  select * into s from public.suppliers where id = p_sup;
  if not found then return; end if;
  v_cur := nullif(s.currency_code, public.internal_base_currency());
  if v_cur is not null then v_rate := public.fn_rate(v_cur, s.created_at::date); end if;
  v_b := round(s.opening_balance * v_rate, 3);
  perform public.internal_post_je('suppliers', p_sup::text, 'opening', s.created_at::date, v_main,
    'رصيد افتتاحي للمورد ' || s.name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('opening_equity'), v_b, 0, v_main),
      public.internal_line_fc(public.internal_acc('payables'), 0, v_b, v_main, null, 'supplier', p_sup, v_cur, -s.opening_balance, v_rate)), p_replace);
end $$;

-- ═════════════════════════ D) المشتريات: عملة أجنبية + أمر شراء + دفعات وانتهاء + استحقاق ═════════════════════════
-- p = { supplier_id, branch_id, invoice_date?, due_date?, currency_code?, exchange_rate?, purchase_order_id?,
--       discount?, extra_costs?, paid_amount?, payment_method_id?, note?,
--       items:[{product_id, qty, unit_cost, discount?, tax_rate?, batch_no?, expiry_date?}] }  — المبالغ بعملة الفاتورة
create or replace function public.fn_post_purchase(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := (p ->> 'branch_id')::uuid;
  v_supplier uuid := (p ->> 'supplier_id')::uuid;
  v_date date := coalesce(nullif(p ->> 'invoice_date', '')::date, current_date);
  v_base text := public.internal_base_currency();
  v_sup public.suppliers%rowtype; v_cur text; v_rate numeric;
  v_po uuid := nullif(p ->> 'purchase_order_id', '')::uuid; v_po_status text; v_po_supplier uuid;
  v_inv uuid; v_inv_no text; it jsonb; v_mv bigint; v_prod uuid; v_track boolean;
  v_hdisc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_extra numeric := coalesce((p ->> 'extra_costs')::numeric, 0);
  v_paid  numeric := coalesce((p ->> 'paid_amount')::numeric, 0);
  v_qty numeric; v_cost numeric; v_disc numeric; v_trate numeric; v_net numeric; v_tax numeric;
  v_sum_net numeric := 0; v_subtotal numeric := 0; v_ldisc numeric := 0; v_taxtotal numeric := 0;
  v_alloc numeric; v_landed numeric; v_total numeric;
  b_sub numeric; b_disc numeric; b_tax numeric; b_extra numeric; b_total numeric;
  v_batch text; v_exp date;
begin
  if not public.has_permission('purchases','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_INVOICE'; end if;
  select * into v_sup from public.suppliers where id = v_supplier;
  if not found then raise exception 'PARTY_REQUIRED'; end if;

  v_cur := coalesce(nullif(p ->> 'currency_code', ''), v_sup.currency_code, v_base);
  if v_cur <> coalesce(v_sup.currency_code, v_base) then raise exception 'CURRENCY_MISMATCH'; end if;
  v_rate := case when v_cur = v_base then 1
                 else coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date)) end;
  if v_rate is null or v_rate <= 0 then raise exception 'INVALID_RATE'; end if;

  if v_po is not null then
    select status, supplier_id into v_po_status, v_po_supplier from public.purchase_orders where id = v_po for update;
    if not found then raise exception 'PO_NOT_FOUND'; end if;
    if v_po_supplier <> v_supplier then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_po_status not in ('approved','partially_received') then raise exception 'PO_NOT_APPROVED'; end if;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_sum_net := v_sum_net + (it ->> 'qty')::numeric * (it ->> 'unit_cost')::numeric
                 - coalesce((it ->> 'discount')::numeric, 0);
  end loop;
  v_alloc := v_extra - v_hdisc;

  insert into public.purchase_invoices (supplier_id, branch_id, invoice_date, note, status, currency_code, exchange_rate,
                                        due_date, purchase_order_id)
  values (v_supplier, v_branch, v_date, p ->> 'note', 'posted', nullif(v_cur, v_base), v_rate,
          coalesce(nullif(p ->> 'due_date', '')::date, v_date + coalesce(v_sup.payment_terms_days, 0)), v_po)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_prod := (it ->> 'product_id')::uuid;
    v_qty  := (it ->> 'qty')::numeric;
    v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := coalesce((it ->> 'discount')::numeric, 0);
    v_trate := coalesce((it ->> 'tax_rate')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    v_net := v_qty * v_cost - v_disc;
    v_tax := round(v_net * v_trate / 100, 3);
    v_landed := case when v_sum_net > 0 then (v_net + v_alloc * v_net / v_sum_net) / v_qty else v_cost end;
    v_landed := greatest(v_landed, 0) * v_rate;
    v_batch := nullif(trim(it ->> 'batch_no'), '');
    v_exp := nullif(it ->> 'expiry_date', '')::date;
    select track_expiry into v_track from public.products where id = v_prod;
    if coalesce(v_track, false) and v_exp is null then raise exception 'EXPIRY_REQUIRED'; end if;

    insert into public.purchase_invoice_items (invoice_id, product_id, qty, unit_cost, discount, tax_rate, line_total,
                                               unit_cost_fc, batch_no, expiry_date)
    values (v_inv, v_prod, v_qty, round(v_cost * v_rate, 4), round(v_disc * v_rate, 3), v_trate,
            round((v_net + v_tax) * v_rate, 3), case when v_cur <> v_base then v_cost end, v_batch, v_exp);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, lot_price, ref_type, ref_id)
    values (v_branch, v_prod, 'purchase', v_qty, v_landed, round(v_net / v_qty * v_rate, 3), 'purchase_invoices', v_inv)
    returning id into v_mv;

    if v_batch is not null or v_exp is not null then
      insert into public.product_batches (branch_id, product_id, batch_no, expiry_date, qty_received, qty_remaining,
                                          movement_id, source_type, source_id)
      values (v_branch, v_prod, v_batch, v_exp, v_qty, v_qty, v_mv, 'purchase_invoices', v_inv);
    end if;

    update public.products set cost_price = round(v_landed, 3) where id = v_prod;

    if v_po is not null then
      update public.purchase_order_items set received_qty = received_qty + v_qty where po_id = v_po and product_id = v_prod;
    end if;

    v_subtotal := v_subtotal + v_qty * v_cost;
    v_ldisc := v_ldisc + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_ldisc := v_ldisc + v_hdisc;
  v_total := v_subtotal - v_ldisc + v_taxtotal + v_extra;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  if v_paid < 0 or v_paid > v_total then raise exception 'INVALID_PAID_AMOUNT'; end if;

  b_sub := round(v_subtotal * v_rate, 3); b_disc := round(v_ldisc * v_rate, 3);
  b_tax := round(v_taxtotal * v_rate, 3); b_extra := round(v_extra * v_rate, 3);
  b_total := b_sub - b_disc + b_tax + b_extra;

  update public.purchase_invoices
     set subtotal = b_sub, discount = b_disc, tax_amount = b_tax, extra_costs = b_extra,
         total = b_total, paid_amount = 0, remaining = b_total, payment_status = 'unpaid',
         total_fc = case when v_cur <> v_base then round(v_total, 3) end, paid_fc = 0,
         remaining_fc = case when v_cur <> v_base then round(v_total, 3) end
   where id = v_inv;

  if v_po is not null then
    update public.purchase_orders po
       set status = case when exists (select 1 from public.purchase_order_items i where i.po_id = v_po and i.received_qty < i.qty)
                         then 'partially_received' else 'received' end
     where po.id = v_po;
  end if;

  if v_paid > 0 then
    insert into public.supplier_payments (supplier_id, invoice_id, amount, payment_method_id, paid_at, currency_code, amount_fc, exchange_rate)
    values (v_supplier, v_inv, case when v_cur <> v_base then round(v_paid * v_rate, 3) else v_paid end,
            nullif(p ->> 'payment_method_id', '')::uuid, v_date,
            nullif(v_cur, v_base), case when v_cur <> v_base then round(v_paid, 3) end, case when v_cur <> v_base then v_rate end);
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', b_total, 'total_fc', case when v_cur <> v_base then v_total end,
                            'paid', v_paid, 'remaining', v_total - v_paid);
end $$;

create or replace function public.internal_post_purchase(p_inv uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i public.purchase_invoices%rowtype; v_cur text;
begin
  select * into i from public.purchase_invoices where id = p_inv;
  if not found or i.status <> 'posted' then return; end if;
  v_cur := nullif(i.currency_code, public.internal_base_currency());
  perform public.internal_post_je('purchase_invoices', p_inv::text, 'purchase', i.invoice_date, i.branch_id,
    'فاتورة شراء ' || i.invoice_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory'), i.total - i.tax_amount, 0, i.branch_id),
      public.internal_line(public.internal_acc('vat_input'), i.tax_amount, 0, i.branch_id),
      public.internal_line_fc(public.internal_acc('payables'), 0, i.total, i.branch_id, null, 'supplier', i.supplier_id,
                              v_cur, -i.total_fc, i.exchange_rate)));
end $$;

create or replace function public.internal_post_purchase_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_r public.purchase_returns%rowtype; v_tax numeric; v_inv public.purchase_invoices%rowtype; v_cur text;
begin
  select * into v_r from public.purchase_returns where id = p_ret;
  if not found or v_r.status <> 'posted' then return; end if;
  select * into v_inv from public.purchase_invoices where id = v_r.invoice_id;
  v_cur := nullif(v_inv.currency_code, public.internal_base_currency());
  select round(coalesce(sum(case when ii.line_total > 0
                           then pri.line_total * (ii.line_total - (ii.qty * ii.unit_cost - ii.discount)) / ii.line_total
                           else 0 end), 0), 3)
    into v_tax
    from public.purchase_return_items pri
    left join lateral (select x.* from public.purchase_invoice_items x
                        where x.invoice_id = v_r.invoice_id and x.product_id = pri.product_id limit 1) ii on true
   where pri.return_id = p_ret;
  perform public.internal_post_je('purchase_returns', p_ret::text, 'return', v_r.return_date, v_r.branch_id,
    'مرتجع مشتريات ' || v_r.return_no,
    jsonb_build_array(
      public.internal_line_fc(public.internal_acc('payables'), v_r.total, 0, v_r.branch_id, null, 'supplier', v_r.supplier_id,
                              v_cur, case when v_cur is not null then round(v_r.total / v_inv.exchange_rate, 3) end, v_inv.exchange_rate),
      public.internal_line(public.internal_acc('inventory'), 0, v_r.total - v_tax, v_r.branch_id),
      public.internal_line(public.internal_acc('vat_input'), 0, v_tax, v_r.branch_id)));
end $$;

-- ═════════════════════════ E) فواتير الخدمات الآجلة ═════════════════════════
-- p = { supplier_id, branch_id, bill_date?, due_date?, supplier_ref?, currency_code?, exchange_rate?, note?,
--       lines:[{account_id, amount, tax_rate?, cost_center_id?, description?}] }  — المبالغ بعملة المورد
create or replace function public.fn_create_supplier_bill(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_sup public.suppliers%rowtype; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'bill_date', '')::date, current_date);
  v_base text := public.internal_base_currency(); v_cur text; v_rate numeric;
  v_id uuid; v_no text; l jsonb; v_n int := 0; a public.accounts%rowtype;
  v_amt numeric; v_trate numeric; v_tax numeric; v_b numeric; v_bt numeric;
  v_sub_fc numeric := 0; v_tax_fc numeric := 0; v_sub_b numeric := 0; v_tax_b numeric := 0; v_lines jsonb := '[]'::jsonb;
begin
  if not public.has_permission('supplier_bills','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_sup from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid;
  if not found then raise exception 'PARTY_REQUIRED'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(v_date);
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;
  v_cur := nullif(coalesce(nullif(p ->> 'currency_code', ''), v_sup.currency_code), v_base);
  if v_cur is distinct from nullif(v_sup.currency_code, v_base) then raise exception 'CURRENCY_MISMATCH'; end if;
  v_rate := case when v_cur is null then 1 else coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date)) end;
  if v_rate <= 0 then raise exception 'INVALID_RATE'; end if;

  insert into public.supplier_bills (supplier_id, branch_id, bill_date, due_date, supplier_ref, currency_code, exchange_rate, note)
  values (v_sup.id, v_branch, v_date, coalesce(nullif(p ->> 'due_date', '')::date, v_date + v_sup.payment_terms_days),
          nullif(p ->> 'supplier_ref', ''), v_cur, v_rate, nullif(p ->> 'note', ''))
  returning id, bill_no into v_id, v_no;

  for l in select * from jsonb_array_elements(p -> 'lines') loop
    select * into a from public.accounts where id = nullif(l ->> 'account_id', '')::uuid;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if a.account_type not in ('expense','asset') or exists (select 1 from public.account_mappings m where m.account_id = a.id
         and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody','cash_default')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
    v_amt := round(coalesce((l ->> 'amount')::numeric, 0), 3);
    if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    v_trate := coalesce(nullif(l ->> 'tax_rate', '')::numeric, 0);
    v_tax := round(v_amt * v_trate / 100, 3);
    v_n := v_n + 1;
    insert into public.supplier_bill_lines (bill_id, line_no, account_id, cost_center_id, description, amount, tax_rate, tax_amount)
    values (v_id, v_n, a.id, nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'description', ''), v_amt, v_trate, v_tax);
    v_b := round(v_amt * v_rate, 3); v_bt := round(v_tax * v_rate, 3);
    v_lines := v_lines || public.internal_line_cc(a.id, v_b, 0, v_branch, nullif(l ->> 'description', ''), null, null,
                                                  nullif(l ->> 'cost_center_id', '')::uuid);
    v_sub_fc := v_sub_fc + v_amt; v_tax_fc := v_tax_fc + v_tax; v_sub_b := v_sub_b + v_b; v_tax_b := v_tax_b + v_bt;
  end loop;

  v_lines := v_lines
    || public.internal_line(public.internal_acc('vat_input'), v_tax_b, 0, v_branch)
    || public.internal_line_fc(public.internal_acc('payables'), 0, v_sub_b + v_tax_b, v_branch, null, 'supplier', v_sup.id,
                               v_cur, -(v_sub_fc + v_tax_fc), v_rate);

  update public.supplier_bills
     set subtotal = v_sub_b, tax_amount = v_tax_b, total = v_sub_b + v_tax_b, remaining = v_sub_b + v_tax_b,
         total_fc = case when v_cur is not null then v_sub_fc + v_tax_fc end,
         remaining_fc = case when v_cur is not null then v_sub_fc + v_tax_fc end
   where id = v_id;

  perform public.internal_post_je('supplier_bills', v_id::text, 'post', v_date, v_branch,
    'فاتورة خدمات ' || v_no || ' — ' || v_sup.name || coalesce(' (' || nullif(p ->> 'supplier_ref', '') || ')', ''), v_lines);
  return jsonb_build_object('id', v_id, 'bill_no', v_no, 'total', v_sub_b + v_tax_b);
end $$;

create or replace function public.fn_cancel_supplier_bill(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare b public.supplier_bills%rowtype; v_je uuid;
begin
  if not public.has_permission('supplier_bills','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into b from public.supplier_bills where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if b.status <> 'posted' then raise exception 'INVALID_STATUS: %', b.status; end if;
  if not public.can_access_branch(b.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if b.paid_amount > 0 or b.paid_fc > 0 then raise exception 'DOC_HAS_PAYMENTS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'supplier_bills' and source_id = b.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء فاتورة الخدمات')); end if;
  update public.supplier_bills set status = 'cancelled', remaining = 0, remaining_fc = case when remaining_fc is not null then 0 end,
         cancelled_at = now(), cancelled_by = auth.uid() where id = b.id;
end $$;

-- ═════════════════════════ F) الدفعات: تخصيص بالعملة الأجنبية + فروق العملة المحققة ═════════════════════════
create or replace function public.trg_supplier_payment_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_inv public.purchase_invoices%rowtype; v_bill public.supplier_bills%rowtype; v_base text := public.internal_base_currency();
begin
  if new.invoice_id is not null and new.bill_id is not null then raise exception 'INVALID_ALLOCATION'; end if;
  if new.invoice_id is not null then
    select * into v_inv from public.purchase_invoices where id = new.invoice_id for update;
    if not found or v_inv.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
    if v_inv.supplier_id <> new.supplier_id then raise exception 'SUPPLIER_MISMATCH'; end if;
    if v_inv.currency_code is not null and v_inv.currency_code <> v_base and v_inv.total_fc is not null then
      if new.amount_fc is null or coalesce(new.currency_code, '') <> v_inv.currency_code then raise exception 'CURRENCY_MISMATCH'; end if;
      if new.amount_fc > v_inv.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set paid_fc = paid_fc + new.amount_fc,
             remaining_fc = remaining_fc - new.amount_fc,
             paid_amount = paid_amount + round(new.amount_fc * exchange_rate, 3),
             remaining = case when remaining_fc - new.amount_fc <= 0.0005 then 0
                              else greatest(remaining - round(new.amount_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - new.amount_fc <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.invoice_id;
    else
      if new.amount > v_inv.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set paid_amount = paid_amount + new.amount,
             remaining = greatest(remaining - new.amount, 0),
             payment_status = (case when remaining - new.amount <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.invoice_id;
    end if;
  elsif new.bill_id is not null then
    select * into v_bill from public.supplier_bills where id = new.bill_id for update;
    if not found or v_bill.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
    if v_bill.supplier_id <> new.supplier_id then raise exception 'SUPPLIER_MISMATCH'; end if;
    if v_bill.currency_code is not null and v_bill.total_fc is not null then
      if new.amount_fc is null or coalesce(new.currency_code, '') <> v_bill.currency_code then raise exception 'CURRENCY_MISMATCH'; end if;
      if new.amount_fc > v_bill.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.supplier_bills
         set paid_fc = paid_fc + new.amount_fc,
             remaining_fc = remaining_fc - new.amount_fc,
             paid_amount = paid_amount + round(new.amount_fc * exchange_rate, 3),
             remaining = case when remaining_fc - new.amount_fc <= 0.0005 then 0
                              else greatest(remaining - round(new.amount_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - new.amount_fc <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.bill_id;
    else
      if new.amount > v_bill.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.supplier_bills
         set paid_amount = paid_amount + new.amount,
             remaining = greatest(remaining - new.amount, 0),
             payment_status = (case when remaining - new.amount <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.bill_id;
    end if;
  end if;
  return new;
end $$;

create or replace function public.trg_supplier_payment_cash() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_branch uuid;
begin
  select branch_id into v_branch from public.purchase_invoices where id = new.invoice_id;
  if v_branch is null then select branch_id into v_branch from public.supplier_bills where id = new.bill_id; end if;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  if v_branch is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, new.payment_method_id, 'supplier_payment', 'out', new.amount, 'supplier_payments', new.id);
  end if;
  return new;
end $$;

create or replace function public.internal_post_supplier_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  p public.supplier_payments%rowtype; v_branch uuid; v_base text := public.internal_base_currency();
  v_cur text; v_mcur text; v_book numeric; v_ap numeric; v_diff numeric; v_lines jsonb; v_date date;
begin
  select * into p from public.supplier_payments where id = p_pay;
  if not found then return; end if;
  v_date := p.paid_at::date;
  select branch_id into v_branch from public.purchase_invoices where id = p.invoice_id;
  if v_branch is null then select branch_id into v_branch from public.supplier_bills where id = p.bill_id; end if;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  v_cur := nullif(p.currency_code, v_base);

  if v_cur is null or p.amount_fc is null then
    v_lines := jsonb_build_array(
      public.internal_line(public.internal_acc('payables'), p.amount, 0, v_branch, null, 'supplier', p.supplier_id),
      public.internal_line(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch));
  else
    v_book := coalesce((select exchange_rate from public.purchase_invoices where id = p.invoice_id),
                       (select exchange_rate from public.supplier_bills where id = p.bill_id),
                       public.internal_party_book_rate('supplier', p.supplier_id, v_cur, v_date));
    v_ap := round(p.amount_fc * v_book, 3);
    v_diff := v_ap - p.amount;       -- موجب = ربح (دفعنا بالأساسية أقل من القيمة الدفترية)
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = p.payment_method_id;
    v_lines := jsonb_build_array(
      public.internal_line_fc(public.internal_acc('payables'), v_ap, 0, v_branch, null, 'supplier', p.supplier_id, v_cur, p.amount_fc, v_book),
      case when v_mcur = v_cur
        then public.internal_line_fc(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch, null, null, null,
                                     v_cur, -p.amount_fc, p.exchange_rate)
        else public.internal_line(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch) end);
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, v_branch, 'فرق عملة محقق');
    elsif v_diff < 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, v_branch, 'فرق عملة محقق');
    end if;
  end if;
  perform public.internal_post_je('supplier_payments', p_pay::text, 'pay', v_date, v_branch, 'دفعة لمورد', v_lines);
end $$;

create or replace function public.internal_post_customer_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.customer_payments%rowtype; v_base text := public.internal_base_currency();
  v_cur text; v_mcur text; v_book numeric; v_ar numeric; v_diff numeric; v_lines jsonb;
begin
  select * into c from public.customer_payments where id = p_pay;
  if not found then return; end if;
  v_cur := nullif(c.currency_code, v_base);
  if v_cur is null or c.amount_fc is null then
    v_lines := jsonb_build_array(
      public.internal_line(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id),
      public.internal_line(public.internal_acc('receivables'), 0, c.amount, c.branch_id, null, 'customer', c.customer_id));
  else
    v_book := public.internal_party_book_rate('customer', c.customer_id, v_cur, c.paid_at::date);
    v_ar := round(c.amount_fc * v_book, 3);
    v_diff := c.amount - v_ar;       -- موجب = ربح (قبضنا بالأساسية أكثر من القيمة الدفترية)
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = c.payment_method_id;
    v_lines := jsonb_build_array(
      case when v_mcur = v_cur
        then public.internal_line_fc(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id, null, null, null,
                                     v_cur, c.amount_fc, c.exchange_rate)
        else public.internal_line(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id) end,
      public.internal_line_fc(public.internal_acc('receivables'), 0, v_ar, c.branch_id, null, 'customer', c.customer_id, v_cur, -c.amount_fc, v_book));
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, c.branch_id, 'فرق عملة محقق');
    elsif v_diff < 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, c.branch_id, 'فرق عملة محقق');
    end if;
  end if;
  perform public.internal_post_je('customer_payments', p_pay::text, 'collect', c.paid_at::date, c.branch_id, 'تحصيل من عميل', v_lines);
end $$;

-- ═════════════════════════ G) سندات القبض والصرف (عملة أجنبية + تخصيص على فاتورة خدمات) ═════════════════════════
create or replace function public.fn_create_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_type text := p ->> 'voucher_type';
  v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid;
  v_amount numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  v_date date := coalesce(nullif(p ->> 'voucher_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid;
  v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid;
  v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_sinv uuid := nullif(p ->> 'sales_invoice_id', '')::uuid;
  v_pinv uuid := nullif(p ->> 'purchase_invoice_id', '')::uuid;
  v_bill uuid := nullif(p ->> 'supplier_bill_id', '')::uuid;
  v_desc text := nullif(p ->> 'description', '');
  v_base text := public.internal_base_currency();
  v_cur text := nullif(nullif(p ->> 'currency_code', ''), public.internal_base_currency());
  v_fc numeric := round(nullif(p ->> 'amount_fc', '')::numeric, 3);
  v_rate numeric; v_pcur text; v_mcur text;
  v_id uuid; v_no text; v_link uuid; v_ltable text; v_macc uuid; v_other jsonb; v_sign numeric;
begin
  if not public.has_permission('vouchers', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_type not in ('receipt','payment') then raise exception 'INVALID_VOUCHER_TYPE'; end if;
  if v_party not in ('customer','supplier','employee','account') then raise exception 'INVALID_PARTY'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if not exists (select 1 from public.payment_methods where id = v_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);

  if v_cur is not null then
    if v_fc is null or v_fc <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date));
    if v_rate <= 0 then raise exception 'INVALID_RATE'; end if;
    v_amount := round(v_fc * v_rate, 3);
  else
    v_fc := null; v_rate := null;
  end if;
  if v_amount <= 0 then raise exception 'INVALID_AMOUNT'; end if;

  if v_party = 'customer' and v_cust is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'supplier' and v_sup is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'employee' and v_emp is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'account' then
    if v_counter is null then raise exception 'ACCOUNT_REQUIRED'; end if;
    if exists (select 1 from public.account_mappings m where m.account_id = v_counter
                and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL: استخدم نوع الطرف المناسب (عميل/مورد/موظف) لهذا الحساب';
    end if;
  end if;
  if v_party = 'employee' and v_type = 'receipt' then
    raise exception 'EMPLOYEE_RECEIPT_NOT_ALLOWED: استرداد السلف يتم بالخصم من الراتب';
  end if;
  if v_party = 'employee' and v_cur is not null then raise exception 'CURRENCY_MISMATCH'; end if;

  -- العملة: عملة الطرف = عملة السند، وطريقة الدفع بالعملة الأساسية أو بنفس العملة
  v_pcur := nullif(case v_party when 'customer' then (select currency_code from public.customers where id = v_cust)
                                when 'supplier' then (select currency_code from public.suppliers where id = v_sup) end, v_base);
  if v_party in ('customer','supplier') and v_pcur is distinct from v_cur then raise exception 'CURRENCY_MISMATCH'; end if;
  select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = v_method;
  if v_mcur is not null and v_mcur is distinct from v_cur then raise exception 'CURRENCY_MISMATCH'; end if;

  if v_sinv is not null and (v_party <> 'customer' or v_type <> 'receipt'
     or not exists (select 1 from public.sales_invoices where id = v_sinv and customer_id = v_cust)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_pinv is not null and v_bill is not null then raise exception 'INVALID_ALLOCATION'; end if;
  if v_pinv is not null and (v_party <> 'supplier' or v_type <> 'payment'
     or not exists (select 1 from public.purchase_invoices where id = v_pinv and supplier_id = v_sup)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_bill is not null and (v_party <> 'supplier' or v_type <> 'payment'
     or not exists (select 1 from public.supplier_bills where id = v_bill and supplier_id = v_sup and status = 'posted')) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;

  v_no := public.internal_next_doc_no(case v_type when 'receipt' then 'rcpt' else 'pymt' end, v_branch);
  insert into public.vouchers (voucher_no, voucher_type, voucher_date, branch_id, payment_method_id, amount, party_type,
                               customer_id, supplier_id, employee_id, counter_account_id, cost_center_id,
                               sales_invoice_id, purchase_invoice_id, supplier_bill_id, ref_no, description,
                               currency_code, amount_fc, exchange_rate)
  values (v_no, v_type, v_date, v_branch, v_method, v_amount, v_party,
          case when v_party = 'customer' then v_cust end, case when v_party = 'supplier' then v_sup end,
          case when v_party = 'employee' then v_emp end, case when v_party = 'account' then v_counter end, v_cc,
          v_sinv, v_pinv, v_bill, nullif(p ->> 'ref_no', ''), v_desc, v_cur, v_fc, v_rate)
  returning id into v_id;

  if v_party = 'customer' and v_type = 'receipt' then
    insert into public.customer_payments (customer_id, invoice_id, branch_id, amount, payment_method_id, paid_at,
                                          currency_code, amount_fc, exchange_rate)
    values (v_cust, v_sinv, v_branch, v_amount, v_method, v_date, v_cur, v_fc, v_rate) returning id into v_link;
    v_ltable := 'customer_payments';
  elsif v_party = 'supplier' and v_type = 'payment' then
    insert into public.supplier_payments (supplier_id, invoice_id, bill_id, amount, payment_method_id, paid_at, ref_no, note,
                                          currency_code, amount_fc, exchange_rate)
    values (v_sup, v_pinv, v_bill, v_amount, v_method, v_date, coalesce(nullif(p ->> 'ref_no', ''), v_no), v_desc,
            v_cur, v_fc, v_rate) returning id into v_link;
    v_ltable := 'supplier_payments';
  elsif v_party = 'employee' then
    insert into public.employee_adjustments (employee_id, adj_type, amount, adj_date, reason, payment_method_id)
    values (v_emp, 'advance', v_amount, v_date, coalesce(v_desc, 'سند صرف ' || v_no), v_method) returning id into v_link;
    v_ltable := 'employee_adjustments';
  else
    -- قيد مباشر: حساب عام، أو رد مبلغ لعميل، أو استرداد مبلغ من مورد
    v_macc := public.internal_method_acc(v_method);
    v_sign := case when v_type = 'receipt' then -1 else 1 end;  -- إشارة السطر المقابل
    v_other := case v_party
      when 'customer' then public.internal_line_fc(public.internal_acc('receivables'), 0, 0, v_branch, v_no, 'customer', v_cust, v_cur, v_sign * v_fc, v_rate)
      when 'supplier' then public.internal_line_fc(public.internal_acc('payables'), 0, 0, v_branch, v_no, 'supplier', v_sup, v_cur, v_sign * v_fc, v_rate)
      else public.internal_line_cc(v_counter, 0, 0, v_branch, v_no, null, null, v_cc) end;
    v_other := v_other || case when v_type = 'receipt' then jsonb_build_object('debit', 0, 'credit', v_amount)
                               else jsonb_build_object('debit', v_amount, 'credit', 0) end;
    perform public.internal_post_je('vouchers', v_id::text, 'post', v_date, v_branch,
      case v_type when 'receipt' then 'سند قبض ' else 'سند صرف ' end || v_no || coalesce(' — ' || v_desc, ''),
      jsonb_build_array(
        public.internal_line_fc(v_macc, case when v_type = 'receipt' then v_amount else 0 end,
                                case when v_type = 'payment' then v_amount else 0 end, v_branch, null, null, null,
                                case when v_mcur is not null then v_cur end, -v_sign * v_fc, v_rate),
        v_other));
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'voucher', (case when v_type = 'receipt' then 'in' else 'out' end)::public.flow_direction,
            v_amount, 'vouchers', v_id);
  end if;

  update public.vouchers set linked_table = v_ltable, linked_id = v_link where id = v_id;
  return jsonb_build_object('id', v_id, 'voucher_no', v_no, 'amount', v_amount);
end $$;

-- ═════════════════════════ H) المبيعات: بيع بدون اتصال (منع التكرار) + أمر البيع + دفع بعملة أجنبية ═════════════════════════
-- p = { client_ref?, offline_created_at?, sales_order_id?, customer_id?, discount?, items:[...],
--       payments:[{payment_method_id, amount, received_amount?, currency_code?, amount_fc?, exchange_rate?}] }
create or replace function public.fn_create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_shift public.shifts%rowtype;
  v_prof public.profiles%rowtype;
  v_inv uuid; v_inv_no text;
  it jsonb; pay jsonb;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_subtotal numeric := 0; v_discount numeric := 0; v_taxtotal numeric := 0;
  v_header_disc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_total numeric; v_paid numeric := 0; v_received numeric := 0; v_amt numeric; v_recv numeric;
  v_customer uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_change numeric; v_remaining numeric; v_lotcost numeric;
  v_client uuid := nullif(p ->> 'client_ref', '')::uuid;
  v_offline timestamptz := nullif(p ->> 'offline_created_at', '')::timestamptz;
  v_order uuid := nullif(p ->> 'sales_order_id', '')::uuid;
  v_base text := public.internal_base_currency(); v_pcur text; v_mcur text; v_pfc numeric; v_prate numeric;
  x record;
begin
  if not public.has_permission('pos','create') then raise exception 'FORBIDDEN'; end if;

  -- مزامنة بيع تم دون اتصال: إن سبق تسجيله يُعاد نفس الرد
  if v_client is not null then
    select id, invoice_no, total, paid_amount, change_amount, remaining into x from public.sales_invoices where client_ref = v_client;
    if found then
      return jsonb_build_object('id', x.id, 'invoice_no', x.invoice_no, 'total', x.total, 'paid', x.paid_amount,
                                'change', x.change_amount, 'remaining', x.remaining, 'duplicate', true);
    end if;
  end if;

  select * into v_shift from public.shifts where user_id = v_uid and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  select * into v_prof from public.profiles where id = v_uid;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_CART'; end if;
  if v_header_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
  if v_offline is not null and (v_offline > now() + interval '5 minutes' or v_offline < now() - interval '7 days') then
    v_offline := null;
  end if;

  insert into public.sales_invoices (branch_id, shift_id, customer_id, sold_by, client_ref, offline_created_at, invoice_date, sales_order_id)
  values (v_shift.branch_id, v_shift.id, v_customer, v_prof.employee_id, v_client, v_offline, coalesce(v_offline, now()), v_order)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND: %', it ->> 'product_id'; end if;

    v_qty   := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_disc  := coalesce((it ->> 'discount')::numeric, 0);
    v_rate  := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net   := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    v_tax   := round(v_net * v_rate / 100, 3);

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_lotcost := public.internal_lot_cost(v_shift.branch_id, v_prod.id, v_qty, v_bal.avg_cost);
    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total)
    values (v_inv, v_prod.id, v_qty, v_price, v_lotcost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_lotcost, 'sales_invoices', v_inv);

    v_subtotal := v_subtotal + v_qty * v_price;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := v_subtotal - v_discount + v_taxtotal;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;

  for pay in select * from jsonb_array_elements(coalesce(p -> 'payments', '[]'::jsonb)) loop
    v_amt  := round((pay ->> 'amount')::numeric, 3);
    v_recv := coalesce((pay ->> 'received_amount')::numeric, v_amt);
    if v_amt is null or v_amt <= 0 then raise exception 'INVALID_PAYMENT'; end if;
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = (pay ->> 'payment_method_id')::uuid;
    v_pcur := nullif(nullif(pay ->> 'currency_code', ''), v_base);
    if v_mcur is distinct from v_pcur and v_pcur is not null then raise exception 'CURRENCY_MISMATCH'; end if;
    v_pcur := coalesce(v_pcur, v_mcur);
    v_prate := case when v_pcur is not null then coalesce(nullif(pay ->> 'exchange_rate', '')::numeric, public.fn_rate(v_pcur, current_date)) end;
    v_pfc := case when v_pcur is not null then coalesce(nullif(pay ->> 'amount_fc', '')::numeric, round(v_amt / v_prate, 3)) end;
    insert into public.sales_payments (invoice_id, payment_method_id, amount, received_amount, currency_code, amount_fc, exchange_rate)
    values (v_inv, (pay ->> 'payment_method_id')::uuid, v_amt, v_recv, v_pcur, v_pfc, v_prate);
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_shift.branch_id, v_shift.id, (pay ->> 'payment_method_id')::uuid, 'sale', 'in', v_amt, 'sales_invoices', v_inv);
    v_paid := v_paid + v_amt;
    v_received := v_received + v_recv;
  end loop;

  if v_paid > v_total + 0.0005 then raise exception 'OVERPAID'; end if;
  v_remaining := greatest(v_total - v_paid, 0);
  if v_remaining > 0 and v_customer is null then raise exception 'CUSTOMER_REQUIRED_FOR_CREDIT'; end if;
  v_change := greatest(v_received - v_paid, 0);

  update public.sales_invoices
     set subtotal = v_subtotal, discount = v_discount, tax_amount = v_taxtotal, total = v_total,
         paid_amount = v_paid, change_amount = v_change, remaining = v_remaining
   where id = v_inv;

  if v_order is not null then
    update public.sales_orders set status = 'converted', converted_invoice_id = v_inv
     where id = v_order and status in ('draft','sent','accepted');
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'change', v_change, 'remaining', v_remaining);
end $$;

-- الاستحقاق وحد الائتمان للعميل
create or replace function public.trg_sales_invoice_terms() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_c public.customers%rowtype; v_bal numeric;
begin
  if new.customer_id is null then return new; end if;
  select * into v_c from public.customers where id = new.customer_id;
  if new.due_date is null then
    new.due_date := (coalesce(new.invoice_date, now()))::date + coalesce(v_c.payment_terms_days, 0);
  end if;
  if tg_op = 'UPDATE' and v_c.credit_limit is not null and new.remaining > coalesce(old.remaining, 0) then
    select coalesce(sum(debit - credit), 0) into v_bal from public.journal_lines
     where party_type = 'customer' and party_id = new.customer_id;
    if v_bal + new.remaining > v_c.credit_limit and not public.has_permission('sales','approve') then
      raise exception 'CREDIT_LIMIT_EXCEEDED: %', greatest(v_c.credit_limit - v_bal, 0);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists terms on public.sales_invoices;
create trigger terms before insert or update of remaining, customer_id on public.sales_invoices
  for each row execute function public.trg_sales_invoice_terms();

-- إغلاق الوردية: النقدية بالعملة الأجنبية لا تدخل في رصيد الصندوق المتوقع (تُعدّ بعملتها)
create or replace function public.fn_close_shift(p_shift uuid, p_actual_cash numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.shifts%rowtype; v_base text := public.internal_base_currency();
  v_total numeric; v_cash_sales numeric; v_other numeric; v_returns numeric; v_net_cash numeric; v_expected numeric;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found then raise exception 'SHIFT_NOT_FOUND'; end if;
  if s.status <> 'open' then raise exception 'SHIFT_NOT_OPEN'; end if;
  if s.user_id <> auth.uid() then
    if not public.can_access_pos_branch(s.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
    if not public.has_permission('shifts','approve') then raise exception 'FORBIDDEN'; end if;
  end if;
  if p_actual_cash is null or p_actual_cash < 0 then raise exception 'INVALID_ACTUAL_CASH'; end if;

  select coalesce(sum(total), 0) into v_total
    from public.sales_invoices where shift_id = s.id and status <> 'cancelled';

  select coalesce(sum(sp.amount) filter (where pm.is_cash and coalesce(pm.currency_code, v_base) = v_base), 0),
         coalesce(sum(sp.amount) filter (where not (pm.is_cash and coalesce(pm.currency_code, v_base) = v_base)), 0)
    into v_cash_sales, v_other
    from public.sales_payments sp
    join public.sales_invoices si on si.id = sp.invoice_id
    join public.payment_methods pm on pm.id = sp.payment_method_id
   where si.shift_id = s.id and si.status <> 'cancelled';

  select coalesce(sum(refund_amount), 0) into v_returns
    from public.sales_returns where shift_id = s.id and status = 'posted';

  select coalesce(sum(case when ct.direction = 'in' then ct.amount else -ct.amount end), 0) into v_net_cash
    from public.cash_transactions ct
    join public.payment_methods pm on pm.id = ct.payment_method_id
   where ct.shift_id = s.id and pm.is_cash and coalesce(pm.currency_code, v_base) = v_base;

  v_expected := s.opening_cash + v_net_cash;

  update public.shifts
     set closed_at = now(), status = 'closed',
         total_sales = v_total, cash_sales = v_cash_sales, other_sales = v_other, returns_total = v_returns,
         expected_cash = v_expected, actual_cash = p_actual_cash, difference = p_actual_cash - v_expected
   where id = s.id;

  return jsonb_build_object('shift_id', s.id, 'total_sales', v_total, 'cash_sales', v_cash_sales,
    'other_sales', v_other, 'returns_total', v_returns, 'expected_cash', v_expected,
    'actual_cash', p_actual_cash, 'difference', p_actual_cash - v_expected);
end $$;

-- ═════════════════════════ I) مرتجع فاتورة آجلة: يُخفّض ذمة العميل بدل رد نقدي ═════════════════════════
alter table public.sales_returns add column if not exists credit_amount numeric(15,3) not null default 0;

create or replace function public.fn_post_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ret uuid; v_ret_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_qty numeric; v_prev numeric; v_amt numeric; v_total numeric := 0; v_cond public.item_condition;
  v_method uuid := nullif(p ->> 'refund_method_id', '')::uuid; v_all boolean; v_credit numeric := 0;
begin
  if not public.has_permission('returns','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.sales_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_shift from public.shifts where user_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_RETURN'; end if;

  insert into public.sales_returns (invoice_id, branch_id, customer_id, shift_id, refund_method_id, reason, status, approved_by)
  values (v_inv.id, v_inv.branch_id, v_inv.customer_id, v_shift.id, v_method, p ->> 'reason', 'posted', auth.uid())
  returning id, return_no into v_ret, v_ret_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into ii from public.sales_invoice_items
     where id = (it ->> 'invoice_item_id')::uuid and invoice_id = v_inv.id;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;

    select coalesce(sum(sri.qty), 0) into v_prev
      from public.sales_return_items sri join public.sales_returns sr on sr.id = sri.return_id
     where sri.invoice_item_id = ii.id and sr.status = 'posted';
    if v_prev + v_qty > ii.qty then raise exception 'RETURN_EXCEEDS_SOLD'; end if;

    v_amt  := round(ii.line_total / ii.qty * v_qty, 3);
    v_cond := coalesce(nullif(it ->> 'condition', ''), 'resalable')::public.item_condition;

    insert into public.sales_return_items (return_id, invoice_item_id, product_id, qty, reason, condition, refund_amount)
    values (v_ret, ii.id, ii.product_id, v_qty, it ->> 'reason', v_cond, v_amt);

    if v_cond = 'resalable' then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (v_inv.branch_id, ii.product_id, 'sale_return', v_qty, ii.unit_cost, 'sales_returns', v_ret);
    else
      insert into public.damaged_items (branch_id, product_id, qty, unit_cost, reason, source_type, source_id)
      values (v_inv.branch_id, ii.product_id, v_qty, ii.unit_cost, coalesce(it ->> 'reason', p ->> 'reason'), 'sales_return', v_ret);
    end if;
    v_total := v_total + v_amt;
  end loop;

  -- الجزء غير المسدد من فاتورة آجلة يُخصم من ذمة العميل، والباقي يُرد نقداً
  if v_inv.customer_id is not null and v_inv.remaining > 0 then
    v_credit := least(v_total, v_inv.remaining);
    update public.sales_invoices set remaining = remaining - v_credit where id = v_inv.id;
  end if;

  update public.sales_returns set refund_amount = v_total, credit_amount = v_credit where id = v_ret;

  if v_total - v_credit > 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'refund', 'out', v_total - v_credit, 'sales_returns', v_ret);
  end if;

  select not exists (
    select 1 from public.sales_invoice_items sii
     where sii.invoice_id = v_inv.id
       and sii.qty > coalesce((select sum(sri.qty)
                                 from public.sales_return_items sri
                                 join public.sales_returns sr on sr.id = sri.return_id
                                where sri.invoice_item_id = sii.id and sr.status = 'posted'), 0))
    into v_all;
  update public.sales_invoices
     set status = (case when v_all then 'returned' else 'partially_returned' end)::public.sale_status
   where id = v_inv.id;

  return jsonb_build_object('id', v_ret, 'return_no', v_ret_no, 'refund_amount', v_total - v_credit, 'credit_amount', v_credit);
end $$;

create or replace function public.internal_post_sales_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.sales_returns%rowtype; v_gross numeric; v_tax numeric; v_cost numeric; v_net numeric;
begin
  select * into s from public.sales_returns where id = p_ret;
  if not found or s.status <> 'posted' then return; end if;

  select coalesce(sum(sri.refund_amount), 0),
         coalesce(sum(case when sii.line_total > 0
                      then sri.refund_amount * (sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.line_total
                      else 0 end), 0),
         coalesce(sum(case when sri.condition = 'resalable' then sri.qty * sii.unit_cost else 0 end), 0)
    into v_gross, v_tax, v_cost
    from public.sales_return_items sri
    join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
   where sri.return_id = p_ret;
  v_tax := round(v_tax, 3); v_cost := round(v_cost, 3); v_net := v_gross - v_tax;

  perform public.internal_post_je('sales_returns', p_ret::text, 'return', s.return_date::date, s.branch_id,
    'مرتجع مبيعات ' || s.return_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('sales_returns'), v_net, 0, s.branch_id),
      public.internal_line(public.internal_acc('vat_output'), v_tax, 0, s.branch_id),
      public.internal_line(public.internal_method_acc(s.refund_method_id), 0, v_gross - s.credit_amount, s.branch_id, 'رد قيمة المرتجع'),
      public.internal_line(public.internal_acc('receivables'), 0, s.credit_amount, s.branch_id, 'خصم المرتجع من الذمة', 'customer', s.customer_id),
      public.internal_line(public.internal_acc('inventory'), v_cost, 0, s.branch_id),
      public.internal_line(public.internal_acc('cogs'), 0, v_cost, s.branch_id)));
end $$;

-- ═════════════════════════ J) الأرصدة من الأستاذ العام (مصدر واحد للحقيقة) + أعمار الديون حسب الاستحقاق ═════════════════════════
create or replace function public.fn_party_balances(p_type text)
returns table (party_id uuid, balance numeric, balance_fc numeric)
language sql stable security definer set search_path = public as $$
  select l.party_id, sum(l.debit - l.credit), sum(coalesce(l.amount_fc, 0))
    from public.journal_lines l
   where l.party_type = p_type and l.party_id is not null
     and (public.has_permission('accounting', 'view')
          or public.has_permission(case p_type when 'customer' then 'customers' when 'supplier' then 'suppliers' else 'employees' end, 'view'))
   group by l.party_id
$$;

create or replace view public.v_customer_balance with (security_invoker = true) as
select c.id as customer_id, c.name, c.phone, c.opening_balance,
  coalesce(x.total_sales, 0) as total_sales, coalesce(x.total_paid, 0) as total_paid,
  coalesce(b.balance, 0) as balance_due,
  coalesce(c.currency_code, public.internal_base_currency()) as currency_code,
  case when c.currency_code is not null then coalesce(b.balance_fc, 0) end as balance_fc,
  c.credit_limit,
  case when c.credit_limit is not null then c.credit_limit - coalesce(b.balance, 0) end as credit_available
from public.customers c
left join (
  select customer_id, sum(total) as total_sales, sum(paid_amount) as total_paid
    from public.sales_invoices where status <> 'cancelled' and customer_id is not null group by customer_id) x
  on x.customer_id = c.id
left join public.fn_party_balances('customer') b on b.party_id = c.id;

create or replace view public.v_supplier_balance with (security_invoker = true) as
select s.id as supplier_id, s.name, s.phone, s.opening_balance,
  coalesce((select sum(total) from public.purchase_invoices pi where pi.supplier_id = s.id and pi.status = 'posted'), 0)
    + coalesce((select sum(total) from public.supplier_bills sb where sb.supplier_id = s.id and sb.status = 'posted'), 0) as total_purchases,
  coalesce((select sum(amount) from public.supplier_payments sp where sp.supplier_id = s.id), 0) as total_paid,
  coalesce((select sum(total) from public.purchase_returns pr where pr.supplier_id = s.id and pr.status = 'posted'), 0) as total_returns,
  -coalesce(b.balance, 0) as balance,
  coalesce(s.currency_code, public.internal_base_currency()) as currency_code,
  case when s.currency_code is not null then -coalesce(b.balance_fc, 0) end as balance_fc
from public.suppliers s
left join public.fn_party_balances('supplier') b on b.party_id = s.id;

drop function if exists public.fn_ar_aging(date, uuid);
create function public.fn_ar_aging(p_as_of date default current_date, p_branch uuid default null)
returns table (customer_id uuid, customer_name text, phone text, not_due numeric, b0_30 numeric, b31_60 numeric,
               b61_90 numeric, b90_plus numeric, credits numeric, total numeric, currency_code text, total_fc numeric)
language sql stable security invoker set search_path = public as $$
  with led as (
    select l.party_id, sum(l.debit - l.credit) as bal, sum(coalesce(l.amount_fc, 0)) as bal_fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.party_type = 'customer' and e.entry_date <= p_as_of and (p_branch is null or l.branch_id = p_branch)
     group by l.party_id
  ), inv as (
    select i.customer_id, (p_as_of - coalesce(i.due_date, i.invoice_date::date)) as od, i.remaining
      from public.sales_invoices i
     where i.status <> 'cancelled' and i.customer_id is not null and i.remaining > 0
       and i.invoice_date::date <= p_as_of and (p_branch is null or i.branch_id = p_branch)
  ), agg as (
    select inv.customer_id,
           coalesce(sum(remaining) filter (where od < 0), 0) as nd,
           coalesce(sum(remaining) filter (where od between 0 and 30), 0) as a,
           coalesce(sum(remaining) filter (where od between 31 and 60), 0) as b,
           coalesce(sum(remaining) filter (where od between 61 and 90), 0) as c,
           coalesce(sum(remaining) filter (where od > 90), 0) as d,
           coalesce(sum(remaining), 0) as s
      from inv group by inv.customer_id
  )
  select c.id, c.name, c.phone, coalesce(g.nd, 0), coalesce(g.a, 0), coalesce(g.b, 0), coalesce(g.c, 0), coalesce(g.d, 0),
         coalesce(led.bal, 0) - coalesce(g.s, 0), coalesce(led.bal, 0),
         coalesce(c.currency_code, public.internal_base_currency()),
         case when c.currency_code is not null then led.bal_fc end
    from public.customers c
    left join led on led.party_id = c.id
    left join agg g on g.customer_id = c.id
   where coalesce(led.bal, 0) <> 0 or coalesce(g.s, 0) <> 0
   order by 10 desc
$$;

drop function if exists public.fn_ap_aging(date);
create function public.fn_ap_aging(p_as_of date default current_date)
returns table (supplier_id uuid, supplier_name text, phone text, not_due numeric, b0_30 numeric, b31_60 numeric,
               b61_90 numeric, b90_plus numeric, credits numeric, total numeric, currency_code text, total_fc numeric)
language sql stable security invoker set search_path = public as $$
  with led as (
    select l.party_id, sum(l.credit - l.debit) as bal, -sum(coalesce(l.amount_fc, 0)) as bal_fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.party_type = 'supplier' and e.entry_date <= p_as_of
     group by l.party_id
  ), inv as (
    select i.supplier_id, (p_as_of - coalesce(i.due_date, i.invoice_date)) as od, i.remaining
      from public.purchase_invoices i where i.status = 'posted' and i.remaining > 0 and i.invoice_date <= p_as_of
    union all
    select b.supplier_id, (p_as_of - coalesce(b.due_date, b.bill_date)), b.remaining
      from public.supplier_bills b where b.status = 'posted' and b.remaining > 0 and b.bill_date <= p_as_of
  ), agg as (
    select inv.supplier_id,
           coalesce(sum(remaining) filter (where od < 0), 0) as nd,
           coalesce(sum(remaining) filter (where od between 0 and 30), 0) as a,
           coalesce(sum(remaining) filter (where od between 31 and 60), 0) as b,
           coalesce(sum(remaining) filter (where od between 61 and 90), 0) as c,
           coalesce(sum(remaining) filter (where od > 90), 0) as d,
           coalesce(sum(remaining), 0) as s
      from inv group by inv.supplier_id
  )
  select s.id, s.name, s.phone, coalesce(g.nd, 0), coalesce(g.a, 0), coalesce(g.b, 0), coalesce(g.c, 0), coalesce(g.d, 0),
         coalesce(led.bal, 0) - coalesce(g.s, 0), coalesce(led.bal, 0),
         coalesce(s.currency_code, public.internal_base_currency()),
         case when s.currency_code is not null then led.bal_fc end
    from public.suppliers s
    left join led on led.party_id = s.id
    left join agg g on g.supplier_id = s.id
   where coalesce(led.bal, 0) <> 0 or coalesce(g.s, 0) <> 0
   order by 10 desc
$$;

-- ═════════════════════════ K) إعادة تقييم العملات الأجنبية (فروق غير محققة) ═════════════════════════
create or replace function public.fn_fx_revaluation(p_date date default current_date, p_auto_reverse boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := gen_random_uuid(); r record; v_rate numeric; v_target numeric; v_diff numeric;
  v_lines jsonb := '[]'::jsonb; v_det jsonb := '[]'::jsonb; v_gain numeric := 0; v_loss numeric := 0;
  v_je uuid; v_rev uuid; v_main uuid := public.internal_main_branch();
begin
  if not public.has_permission('accounting','approve') then raise exception 'FORBIDDEN'; end if;
  perform public.internal_assert_open(p_date);
  for r in
    select l.account_id, l.party_type, l.party_id, l.currency_code, l.branch_id,
           sum(l.debit - l.credit) as base, sum(coalesce(l.amount_fc, 0)) as fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.currency_code is not null and e.entry_date <= p_date
     group by l.account_id, l.party_type, l.party_id, l.currency_code, l.branch_id
  loop
    v_rate := public.fn_rate(r.currency_code, p_date);
    v_target := round(r.fc * v_rate, 3);
    v_diff := v_target - r.base;
    continue when abs(v_diff) < 0.001;
    v_lines := v_lines || public.internal_line_fc(r.account_id, greatest(v_diff, 0), greatest(-v_diff, 0), r.branch_id,
                                                  'إعادة تقييم ' || r.currency_code, r.party_type, r.party_id, r.currency_code, 0, v_rate);
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, r.branch_id, 'أرباح إعادة تقييم العملات');
      v_gain := v_gain + v_diff;
    else
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, r.branch_id, 'خسائر إعادة تقييم العملات');
      v_loss := v_loss - v_diff;
    end if;
    v_det := v_det || jsonb_build_object('account_id', r.account_id, 'party_type', r.party_type, 'party_id', r.party_id,
                                         'currency', r.currency_code, 'fc', r.fc, 'book', r.base, 'rate', v_rate,
                                         'target', v_target, 'diff', v_diff);
  end loop;
  if jsonb_array_length(v_det) = 0 then return jsonb_build_object('lines', 0, 'gain', 0, 'loss', 0); end if;

  insert into public.fx_revaluations (id, reval_date, branch_id, total_gain, total_loss, details)
  values (v_id, p_date, v_main, v_gain, v_loss, v_det);
  v_je := public.internal_post_je('fx_revaluations', v_id::text, 'reval', p_date, v_main,
                                  'إعادة تقييم العملات الأجنبية في ' || to_char(p_date, 'YYYY-MM-DD'), v_lines);
  if p_auto_reverse then
    v_rev := public.internal_reverse_je(v_je, p_date + 1, 'عكس تلقائي لإعادة التقييم');
  end if;
  update public.fx_revaluations set entry_id = v_je, reversal_entry_id = v_rev where id = v_id;
  return jsonb_build_object('id', v_id, 'gain', v_gain, 'loss', v_loss, 'lines', jsonb_array_length(v_det));
end $$;

-- ═════════════════════════ L) إشعارات دائن ومدين ═════════════════════════
-- p = { note_type: credit|debit, party_type: customer|supplier, customer_id?|supplier_id?, branch_id, note_date?,
--       amount (بعملة الطرف، قبل الضريبة), tax_rate?, account_id?, cost_center_id?, sales_invoice_id?, purchase_invoice_id?, reason, exchange_rate? }
create or replace function public.fn_create_party_note(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_type text := p ->> 'note_type'; v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'note_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_sinv uuid := nullif(p ->> 'sales_invoice_id', '')::uuid; v_pinv uuid := nullif(p ->> 'purchase_invoice_id', '')::uuid;
  v_base text := public.internal_base_currency(); v_cur text; v_rate numeric := 1;
  v_amt numeric; v_trate numeric; v_tax numeric; v_fc numeric; a_b numeric; t_b numeric; v_total numeric;
  v_acc uuid := nullif(p ->> 'account_id', '')::uuid; v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_ctrl uuid; v_vat uuid; v_reduces boolean; v_id uuid; v_no text; v_lines jsonb; a public.accounts%rowtype;
  v_si public.sales_invoices%rowtype; v_pi public.purchase_invoices%rowtype; v_pfc numeric;
begin
  if not public.has_permission('party_notes','create') then raise exception 'FORBIDDEN'; end if;
  if v_type not in ('credit','debit') then raise exception 'INVALID_KIND'; end if;
  if v_party not in ('customer','supplier') then raise exception 'INVALID_PARTY'; end if;
  if (v_party = 'customer' and v_cust is null) or (v_party = 'supplier' and v_sup is null) then raise exception 'PARTY_REQUIRED'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'reason'), '') is null then raise exception 'REASON_REQUIRED'; end if;
  perform public.internal_assert_open(v_date);

  v_cur := nullif(case v_party when 'customer' then (select currency_code from public.customers where id = v_cust)
                               else (select currency_code from public.suppliers where id = v_sup) end, v_base);
  if v_cur is not null then
    v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date));
  end if;
  v_amt := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  v_trate := coalesce(nullif(p ->> 'tax_rate', '')::numeric, 0);
  v_tax := round(v_amt * v_trate / 100, 3);
  v_fc := v_amt + v_tax;
  a_b := round(v_amt * v_rate, 3); t_b := round(v_tax * v_rate, 3); v_total := a_b + t_b;

  -- يخفّض الرصيد: إشعار دائن لعميل، أو إشعار مدين لمورد
  v_reduces := (v_party = 'customer' and v_type = 'credit') or (v_party = 'supplier' and v_type = 'debit');
  v_ctrl := public.internal_acc(case v_party when 'customer' then 'receivables' else 'payables' end);
  v_vat := public.internal_acc(case v_party when 'customer' then 'vat_output' else 'vat_input' end);
  if v_acc is null then
    v_acc := public.internal_acc(case
      when v_party = 'customer' and v_type = 'credit' then 'sales_discount'
      when v_party = 'customer' and v_type = 'debit' then 'other_income_default'
      when v_party = 'supplier' and v_type = 'debit' then 'purchase_discount'
      else 'expense_default' end);
  else
    select * into a from public.accounts where id = v_acc;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if exists (select 1 from public.account_mappings m where m.account_id = v_acc
                and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
  end if;

  -- التخصيص على فاتورة (للإشعار الذي يخفّض الرصيد فقط)
  if v_sinv is not null then
    if not (v_party = 'customer' and v_reduces) then raise exception 'INVALID_ALLOCATION'; end if;
    select * into v_si from public.sales_invoices where id = v_sinv for update;
    if not found or v_si.customer_id is distinct from v_cust or v_si.status = 'cancelled' then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_total > v_si.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
    update public.sales_invoices set remaining = greatest(remaining - v_total, 0) where id = v_sinv;
  end if;
  if v_pinv is not null then
    if not (v_party = 'supplier' and v_reduces) then raise exception 'INVALID_ALLOCATION'; end if;
    select * into v_pi from public.purchase_invoices where id = v_pinv for update;
    if not found or v_pi.supplier_id <> v_sup or v_pi.status <> 'posted' then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_pi.total_fc is not null then
      if v_fc > v_pi.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set remaining_fc = remaining_fc - v_fc,
             remaining = case when remaining_fc - v_fc <= 0.0005 then 0 else greatest(remaining - round(v_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - v_fc <= 0.0005 then 'paid' else payment_status::text end)::public.pay_status
       where id = v_pinv;
    else
      if v_total > v_pi.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set remaining = greatest(remaining - v_total, 0),
             payment_status = (case when remaining - v_total <= 0.0005 then 'paid' else payment_status::text end)::public.pay_status
       where id = v_pinv;
    end if;
  end if;

  v_no := public.internal_next_doc_no(case v_type when 'credit' then 'crnote' else 'drnote' end, v_branch);
  insert into public.party_notes (note_no, note_type, party_type, customer_id, supplier_id, branch_id, note_date, currency_code,
                                  exchange_rate, amount, tax_rate, tax_amount, total, total_fc, account_id, cost_center_id,
                                  sales_invoice_id, purchase_invoice_id, reason)
  values (v_no, v_type, v_party, v_cust, v_sup, v_branch, v_date, v_cur, v_rate, a_b, v_trate, t_b, v_total,
          case when v_cur is not null then v_fc end, v_acc, v_cc, v_sinv, v_pinv, trim(p ->> 'reason'))
  returning id into v_id;

  v_pfc := case when v_cur is not null then v_fc end;
  if v_party = 'customer' and v_type = 'credit' then
    v_lines := jsonb_build_array(
      public.internal_line_cc(v_acc, a_b, 0, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, t_b, 0, v_branch),
      public.internal_line_fc(v_ctrl, 0, v_total, v_branch, v_no, 'customer', v_cust, v_cur, -v_pfc, v_rate));
  elsif v_party = 'customer' then
    v_lines := jsonb_build_array(
      public.internal_line_fc(v_ctrl, v_total, 0, v_branch, v_no, 'customer', v_cust, v_cur, v_pfc, v_rate),
      public.internal_line_cc(v_acc, 0, a_b, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, 0, t_b, v_branch));
  elsif v_type = 'debit' then
    v_lines := jsonb_build_array(
      public.internal_line_fc(v_ctrl, v_total, 0, v_branch, v_no, 'supplier', v_sup, v_cur, v_pfc, v_rate),
      public.internal_line_cc(v_acc, 0, a_b, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, 0, t_b, v_branch));
  else
    v_lines := jsonb_build_array(
      public.internal_line_cc(v_acc, a_b, 0, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, t_b, 0, v_branch),
      public.internal_line_fc(v_ctrl, 0, v_total, v_branch, v_no, 'supplier', v_sup, v_cur, -v_pfc, v_rate));
  end if;

  perform public.internal_post_je('party_notes', v_id::text, 'post', v_date, v_branch,
    case v_type when 'credit' then 'إشعار دائن ' else 'إشعار مدين ' end || v_no || ' — ' || trim(p ->> 'reason'), v_lines);
  return jsonb_build_object('id', v_id, 'note_no', v_no, 'total', v_total);
end $$;

create or replace function public.fn_cancel_party_note(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare n public.party_notes%rowtype; v_je uuid; v_fc numeric;
begin
  if not public.has_permission('party_notes','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into n from public.party_notes where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if n.status <> 'posted' then raise exception 'INVALID_STATUS: %', n.status; end if;
  if not public.can_access_branch(n.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  if n.sales_invoice_id is not null then
    update public.sales_invoices set remaining = least(remaining + n.total, total - paid_amount) where id = n.sales_invoice_id;
  end if;
  if n.purchase_invoice_id is not null then
    v_fc := coalesce(n.total_fc, 0);
    update public.purchase_invoices
       set remaining_fc = case when total_fc is not null then least(remaining_fc + v_fc, total_fc - paid_fc) end,
           remaining = least(remaining + n.total, total - paid_amount),
           payment_status = (case when paid_amount > 0 then 'partial' else 'unpaid' end)::public.pay_status
     where id = n.purchase_invoice_id;
  end if;
  select id into v_je from public.journal_entries
   where source_type = 'party_notes' and source_id = n.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء الإشعار')); end if;
  update public.party_notes set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = n.id;
end $$;

-- ═════════════════════════ M) التحويل بين الصناديق والبنوك (وبين الفروع، وبين العملات) ═════════════════════════
-- p = { transfer_date?, from_branch_id, to_branch_id?, from_method_id, to_method_id, amount_from, amount_to?, fees?, ref_no?, note?,
--       rate_from?, rate_to? }
create or replace function public.fn_create_fund_transfer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_date date := coalesce(nullif(p ->> 'transfer_date', '')::date, current_date);
  v_fb uuid := nullif(p ->> 'from_branch_id', '')::uuid; v_tb uuid;
  fm public.payment_methods%rowtype; tm public.payment_methods%rowtype;
  v_base text := public.internal_base_currency(); v_fcur text; v_tcur text;
  a_from numeric; a_to numeric; v_fees numeric; r_from numeric; r_to numeric; b_from numeric; b_to numeric; b_fees numeric; v_diff numeric;
  v_id uuid; v_no text; v_lines jsonb; f_acc uuid; t_acc uuid;
begin
  if not public.has_permission('fund_transfers','create') then raise exception 'FORBIDDEN'; end if;
  v_tb := coalesce(nullif(p ->> 'to_branch_id', '')::uuid, v_fb);
  if v_fb is null or not public.can_access_branch(v_fb) or not public.can_access_branch(v_tb) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into fm from public.payment_methods where id = nullif(p ->> 'from_method_id', '')::uuid and is_active;
  if not found then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  select * into tm from public.payment_methods where id = nullif(p ->> 'to_method_id', '')::uuid and is_active;
  if not found then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  if fm.id = tm.id and v_fb = v_tb then raise exception 'SAME_BRANCH'; end if;
  perform public.internal_assert_open(v_date);

  v_fcur := coalesce(fm.currency_code, v_base); v_tcur := coalesce(tm.currency_code, v_base);
  a_from := round(coalesce((p ->> 'amount_from')::numeric, 0), 3);
  a_to := case when v_fcur = v_tcur then a_from else round(coalesce((p ->> 'amount_to')::numeric, 0), 3) end;
  v_fees := round(coalesce(nullif(p ->> 'fees', '')::numeric, 0), 3);
  if a_from <= 0 or a_to <= 0 or v_fees < 0 then raise exception 'INVALID_AMOUNT'; end if;
  r_from := coalesce(nullif(p ->> 'rate_from', '')::numeric, public.fn_rate(v_fcur, v_date));
  r_to := coalesce(nullif(p ->> 'rate_to', '')::numeric, public.fn_rate(v_tcur, v_date));
  b_from := round(a_from * r_from, 3); b_fees := round(v_fees * r_from, 3);
  b_to := case when v_fcur = v_tcur then b_from else round(a_to * r_to, 3) end;
  v_diff := b_to - b_from;

  insert into public.fund_transfers (transfer_date, from_branch_id, to_branch_id, from_method_id, to_method_id, amount_from, amount_to,
                                     base_from, base_to, fees, fx_diff, ref_no, note)
  values (v_date, v_fb, v_tb, fm.id, tm.id, a_from, a_to, b_from, b_to, v_fees, v_diff, nullif(p ->> 'ref_no', ''), nullif(p ->> 'note', ''))
  returning id, transfer_no into v_id, v_no;

  f_acc := public.internal_method_acc(fm.id); t_acc := public.internal_method_acc(tm.id);
  v_lines := jsonb_build_array(
    public.internal_line_fc(t_acc, b_to, 0, v_tb, 'تحويل ' || v_no, null, null, nullif(v_tcur, v_base), a_to, r_to),
    public.internal_line_fc(f_acc, 0, b_from, v_fb, 'تحويل ' || v_no, null, null, nullif(v_fcur, v_base), -a_from, r_from));
  if v_diff > 0 then
    v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, v_fb, 'فرق عملة التحويل');
  elsif v_diff < 0 then
    v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, v_fb, 'فرق عملة التحويل');
  end if;
  if v_fb <> v_tb then
    v_lines := v_lines
      || public.internal_line(public.internal_acc('inter_branch'), b_to, 0, v_fb, 'تحويل نقدية لفرع')
      || public.internal_line(public.internal_acc('inter_branch'), 0, b_to, v_tb, 'تحويل نقدية من فرع');
  end if;
  if v_fees > 0 then
    v_lines := v_lines
      || public.internal_line(public.internal_acc('bank_charges'), b_fees, 0, v_fb, 'رسوم التحويل')
      || public.internal_line_fc(f_acc, 0, b_fees, v_fb, 'رسوم التحويل', null, null, nullif(v_fcur, v_base), -v_fees, r_from);
  end if;
  perform public.internal_post_je('fund_transfers', v_id::text, 'post', v_date, v_fb,
    'تحويل بين الصناديق ' || v_no || ': ' || fm.name || ' ← ' || tm.name, v_lines);

  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (v_fb, fm.id, 'transfer', 'out', b_from + b_fees, 'fund_transfers', v_id),
         (v_tb, tm.id, 'transfer', 'in', b_to, 'fund_transfers', v_id);
  return jsonb_build_object('id', v_id, 'transfer_no', v_no, 'base_from', b_from, 'base_to', b_to, 'fx_diff', v_diff);
end $$;

create or replace function public.fn_cancel_fund_transfer(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.fund_transfers%rowtype; v_je uuid;
begin
  if not public.has_permission('fund_transfers','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.fund_transfers where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if t.status <> 'posted' then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.from_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'fund_transfers' and source_id = t.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء التحويل')); end if;
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (t.from_branch_id, t.from_method_id, 'transfer', 'in', t.base_from + round(t.fees * (t.base_from / t.amount_from), 3), 'fund_transfers', t.id),
         (t.to_branch_id, t.to_method_id, 'transfer', 'out', t.base_to, 'fund_transfers', t.id);
  update public.fund_transfers set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = t.id;
end $$;

-- ═════════════════════════ N) الديون المعدومة ومخصصها ═════════════════════════
-- p = { kind: provision|release|write_off, entry_date?, branch_id, customer_id?, amount (للشطب: بعملة العميل), use_provision?, note? }
create or replace function public.fn_create_bad_debt(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_kind text := p ->> 'kind'; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'entry_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_amt numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  v_use boolean := coalesce((p ->> 'use_provision')::boolean, true);
  v_base text := public.internal_base_currency(); v_cur text; v_book numeric := 1; v_b numeric; v_id uuid; v_no text; v_lines jsonb; v_cname text;
begin
  if not public.has_permission('bad_debts','create') then raise exception 'FORBIDDEN'; end if;
  if v_kind not in ('provision','release','write_off') then raise exception 'INVALID_KIND'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  perform public.internal_assert_open(v_date);
  v_b := v_amt;
  if v_kind = 'write_off' then
    if v_cust is null then raise exception 'PARTY_REQUIRED'; end if;
    select nullif(currency_code, v_base), name into v_cur, v_cname from public.customers where id = v_cust;
    if v_cur is not null then
      v_book := public.internal_party_book_rate('customer', v_cust, v_cur, v_date);
      v_b := round(v_amt * v_book, 3);
    end if;
  end if;

  insert into public.bad_debt_entries (kind, entry_date, branch_id, customer_id, amount, amount_fc, use_provision, note)
  values (v_kind, v_date, v_branch, case when v_kind = 'write_off' then v_cust end, v_b,
          case when v_cur is not null then v_amt end, v_use, nullif(p ->> 'note', ''))
  returning id, entry_no into v_id, v_no;

  v_lines := case v_kind
    when 'provision' then jsonb_build_array(
      public.internal_line(public.internal_acc('bad_debt_expense'), v_b, 0, v_branch),
      public.internal_line(public.internal_acc('bad_debt_provision'), 0, v_b, v_branch))
    when 'release' then jsonb_build_array(
      public.internal_line(public.internal_acc('bad_debt_provision'), v_b, 0, v_branch),
      public.internal_line(public.internal_acc('bad_debt_expense'), 0, v_b, v_branch))
    else jsonb_build_array(
      public.internal_line(public.internal_acc(case when v_use then 'bad_debt_provision' else 'bad_debt_expense' end), v_b, 0, v_branch),
      public.internal_line_fc(public.internal_acc('receivables'), 0, v_b, v_branch, v_no, 'customer', v_cust, v_cur, -v_amt, v_book)) end;
  perform public.internal_post_je('bad_debt_entries', v_id::text, 'post', v_date, v_branch,
    case v_kind when 'provision' then 'تكوين مخصص ديون مشكوك فيها ' when 'release' then 'رد مخصص ديون ' else 'شطب دين معدوم ' end
      || v_no || coalesce(' — ' || v_cname, ''), v_lines);
  return jsonb_build_object('id', v_id, 'entry_no', v_no, 'amount', v_b);
end $$;

create or replace function public.fn_cancel_bad_debt(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare b public.bad_debt_entries%rowtype; v_je uuid;
begin
  if not public.has_permission('bad_debts','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into b from public.bad_debt_entries where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if b.status <> 'posted' then raise exception 'INVALID_STATUS: %', b.status; end if;
  if not public.can_access_branch(b.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'bad_debt_entries' and source_id = b.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء')); end if;
  update public.bad_debt_entries set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = b.id;
end $$;

-- ═════════════════════════ O) القروض وجدول الأقساط ═════════════════════════
create or replace function public.fn_loan_schedule(p_principal numeric, p_annual_rate numeric, p_months int, p_method text, p_first_due date)
returns table (seq int, due_date date, principal numeric, interest numeric, total numeric)
language plpgsql immutable set search_path = public as $$
declare r numeric := coalesce(p_annual_rate, 0) / 100 / 12; v_bal numeric := p_principal; v_pmt numeric; v_int numeric; v_pr numeric; i int;
begin
  if p_method = 'annuity' and r > 0 then
    v_pmt := round(p_principal * r / (1 - power(1 + r, -p_months)), 3);
  end if;
  for i in 1..p_months loop
    v_int := round(v_bal * r, 3);
    if i = p_months then v_pr := v_bal;
    elsif p_method = 'annuity' and r > 0 then v_pr := v_pmt - v_int;
    else v_pr := round(p_principal / p_months, 3); end if;
    seq := i; due_date := (p_first_due + make_interval(months => i - 1))::date;
    principal := v_pr; interest := v_int; total := v_pr + v_int;
    v_bal := v_bal - v_pr;
    return next;
  end loop;
end $$;

-- p = { lender, branch_id, start_date?, first_due_date?, principal, annual_rate?, months, method?, liability_account_id?,
--       interest_account_id?, receive_method_id?, counter_account_id?, note? }
create or replace function public.fn_create_loan(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_start date := coalesce(nullif(p ->> 'start_date', '')::date, current_date);
  v_first date; v_prin numeric := round(coalesce((p ->> 'principal')::numeric, 0), 3);
  v_rate numeric := coalesce(nullif(p ->> 'annual_rate', '')::numeric, 0); v_months int := coalesce((p ->> 'months')::int, 0);
  v_method text := coalesce(nullif(p ->> 'method', ''), 'annuity');
  v_liab uuid := coalesce(nullif(p ->> 'liability_account_id', '')::uuid, public.internal_acc('loans_payable'));
  v_intacc uuid := coalesce(nullif(p ->> 'interest_account_id', '')::uuid, public.internal_acc('loan_interest'));
  v_recv uuid := nullif(p ->> 'receive_method_id', '')::uuid; v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid;
  v_id uuid; v_no text; v_debit_acc uuid;
begin
  if not public.has_permission('loans','create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'lender'), '') is null then raise exception 'NAME_REQUIRED'; end if;
  if v_prin <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_months < 1 or v_months > 600 then raise exception 'INVALID_MONTHS'; end if;
  if v_method not in ('annuity','equal_principal') then raise exception 'INVALID_KIND'; end if;
  if v_recv is null and v_counter is null then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_start);
  v_first := coalesce(nullif(p ->> 'first_due_date', '')::date, (v_start + interval '1 month')::date);

  insert into public.loans (lender, branch_id, start_date, first_due_date, principal, annual_rate, months, method,
                            liability_account_id, interest_account_id, receive_method_id, note)
  values (trim(p ->> 'lender'), v_branch, v_start, v_first, v_prin, v_rate, v_months, v_method, v_liab, v_intacc, v_recv, nullif(p ->> 'note', ''))
  returning id, loan_no into v_id, v_no;

  insert into public.loan_installments (loan_id, seq, due_date, principal, interest, total)
  select v_id, s.seq, s.due_date, s.principal, s.interest, s.total
    from public.fn_loan_schedule(v_prin, v_rate, v_months, v_method, v_first) s;

  v_debit_acc := coalesce(case when v_recv is not null then public.internal_method_acc(v_recv) end, v_counter);
  perform public.internal_post_je('loans', v_id::text, 'receive', v_start, v_branch, 'استلام قرض ' || v_no || ' — ' || trim(p ->> 'lender'),
    jsonb_build_array(
      public.internal_line(v_debit_acc, v_prin, 0, v_branch),
      public.internal_line(v_liab, 0, v_prin, v_branch)));
  if v_recv is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_recv, 'loan', 'in', v_prin, 'loans', v_id);
  end if;
  return jsonb_build_object('id', v_id, 'loan_no', v_no);
end $$;

create or replace function public.fn_pay_loan_installment(p_id uuid, p_method uuid, p_date date default current_date) returns void
language plpgsql security definer set search_path = public as $$
declare i public.loan_installments%rowtype; l public.loans%rowtype; v_date date := coalesce(p_date, current_date);
begin
  if not public.has_permission('loans','update') then raise exception 'FORBIDDEN'; end if;
  select * into i from public.loan_installments where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if i.status <> 'pending' then raise exception 'INVALID_STATUS: %', i.status; end if;
  select * into l from public.loans where id = i.loan_id for update;
  if l.status <> 'active' then raise exception 'INVALID_STATUS: %', l.status; end if;
  if not public.can_access_branch(l.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if not exists (select 1 from public.payment_methods where id = p_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);
  perform public.internal_post_je('loan_installments', i.id::text, 'pay', v_date, l.branch_id,
    'سداد القسط ' || i.seq || ' من القرض ' || l.loan_no,
    jsonb_build_array(
      public.internal_line(l.liability_account_id, i.principal, 0, l.branch_id, 'أصل القسط'),
      public.internal_line(l.interest_account_id, i.interest, 0, l.branch_id, 'فائدة القسط'),
      public.internal_line(public.internal_method_acc(p_method), 0, i.total, l.branch_id)));
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (l.branch_id, p_method, 'loan', 'out', i.total, 'loan_installments', i.id);
  update public.loan_installments set status = 'paid', paid_at = v_date, payment_method_id = p_method where id = i.id;
  if not exists (select 1 from public.loan_installments where loan_id = l.id and status = 'pending') then
    update public.loans set status = 'closed' where id = l.id;
  end if;
end $$;

create or replace function public.fn_cancel_loan(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.loans%rowtype; v_je uuid;
begin
  if not public.has_permission('loans','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into l from public.loans where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if l.status <> 'active' then raise exception 'INVALID_STATUS: %', l.status; end if;
  if exists (select 1 from public.loan_installments where loan_id = l.id and status = 'paid') then raise exception 'DOC_HAS_PAYMENTS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'loans' and source_id = l.id::text and source_event = 'receive' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء القرض'); end if;
  if l.receive_method_id is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (l.branch_id, l.receive_method_id, 'loan', 'out', l.principal, 'loans', l.id);
  end if;
  update public.loans set status = 'cancelled' where id = l.id;
end $$;

-- ═════════════════════════ P) العُهد: صرف ← تسوية بالمصروفات + رد الباقي ═════════════════════════
create or replace function public.fn_issue_custody(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'issue_date', '')::date, current_date);
  v_amt numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3); v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid;
  v_id uuid; v_no text; v_name text;
begin
  if not public.has_permission('custody','create') then raise exception 'FORBIDDEN'; end if;
  select full_name, coalesce(v_branch, branch_id) into v_name, v_branch from public.employees where id = v_emp;
  if v_name is null then raise exception 'PARTY_REQUIRED'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if not exists (select 1 from public.payment_methods where id = v_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);
  insert into public.custodies (employee_id, branch_id, issue_date, amount, payment_method_id, purpose)
  values (v_emp, v_branch, v_date, v_amt, v_method, nullif(p ->> 'purpose', ''))
  returning id, custody_no into v_id, v_no;
  perform public.internal_post_je('custodies', v_id::text, 'issue', v_date, v_branch, 'صرف عهدة ' || v_no || ' — ' || v_name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('employee_custody'), v_amt, 0, v_branch, null, 'employee', v_emp),
      public.internal_line(public.internal_method_acc(v_method), 0, v_amt, v_branch)));
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (v_branch, v_method, 'custody', 'out', v_amt, 'custodies', v_id);
  return jsonb_build_object('id', v_id, 'custody_no', v_no);
end $$;

-- p = { custody_id, settle_date?, lines:[{account_id, amount, cost_center_id?, description?}], returned_amount?, return_method_id?, note? }
create or replace function public.fn_settle_custody(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.custodies%rowtype; v_date date := coalesce(nullif(p ->> 'settle_date', '')::date, current_date);
  v_ret numeric := round(coalesce(nullif(p ->> 'returned_amount', '')::numeric, 0), 3);
  v_rmethod uuid := nullif(p ->> 'return_method_id', '')::uuid;
  v_sid uuid; l jsonb; a public.accounts%rowtype; v_amt numeric; v_exp numeric := 0; v_lines jsonb := '[]'::jsonb; v_left numeric;
begin
  if not public.has_permission('custody','approve') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.custodies where id = nullif(p ->> 'custody_id', '')::uuid for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(v_date);
  if v_ret < 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_ret > 0 and not exists (select 1 from public.payment_methods where id = v_rmethod and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;

  insert into public.custody_settlements (custody_id, settle_date, returned_amount, return_method_id, note)
  values (c.id, v_date, v_ret, v_rmethod, nullif(p ->> 'note', '')) returning id into v_sid;

  for l in select * from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    select * into a from public.accounts where id = nullif(l ->> 'account_id', '')::uuid;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if a.account_type not in ('expense','asset') or exists (select 1 from public.account_mappings m where m.account_id = a.id
         and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
    v_amt := round(coalesce((l ->> 'amount')::numeric, 0), 3);
    if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    insert into public.custody_settlement_lines (settlement_id, account_id, cost_center_id, description, amount)
    values (v_sid, a.id, nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'description', ''), v_amt);
    v_lines := v_lines || public.internal_line_cc(a.id, v_amt, 0, c.branch_id, nullif(l ->> 'description', ''), null, null,
                                                  nullif(l ->> 'cost_center_id', '')::uuid);
    v_exp := v_exp + v_amt;
  end loop;
  if v_exp + v_ret <= 0 then raise exception 'NO_ITEMS'; end if;
  v_left := c.amount - c.settled_amount - c.returned_amount;
  if v_exp + v_ret > v_left + 0.0005 then raise exception 'CUSTODY_EXCEEDED: %', v_left; end if;

  if v_ret > 0 then
    v_lines := v_lines || public.internal_line(public.internal_method_acc(v_rmethod), v_ret, 0, c.branch_id, 'رد باقي العهدة');
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (c.branch_id, v_rmethod, 'custody', 'in', v_ret, 'custody_settlements', v_sid);
  end if;
  v_lines := v_lines || public.internal_line(public.internal_acc('employee_custody'), 0, v_exp + v_ret, c.branch_id, null, 'employee', c.employee_id);
  update public.custody_settlements set expenses_total = v_exp where id = v_sid;
  perform public.internal_post_je('custody_settlements', v_sid::text, 'settle', v_date, c.branch_id, 'تسوية العهدة ' || c.custody_no, v_lines);

  update public.custodies
     set settled_amount = settled_amount + v_exp, returned_amount = returned_amount + v_ret,
         status = case when amount - (settled_amount + v_exp) - (returned_amount + v_ret) <= 0.0005 then 'settled' else 'open' end
   where id = c.id;
  return jsonb_build_object('settlement_id', v_sid, 'remaining', v_left - v_exp - v_ret);
end $$;

create or replace function public.fn_cancel_custody(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.custodies%rowtype; v_je uuid;
begin
  if not public.has_permission('custody','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.custodies where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' or c.settled_amount > 0 or c.returned_amount > 0 then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'custodies' and source_id = c.id::text and source_event = 'issue' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء العهدة'); end if;
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (c.branch_id, c.payment_method_id, 'custody', 'in', c.amount, 'custodies', c.id);
  update public.custodies set status = 'cancelled' where id = c.id;
end $$;

-- ═════════════════════════ Q) الزكاة ═════════════════════════
-- الوعاء بطريقتين: صافي الأصول (حقوق الملكية + ربح الفترة + الخصوم طويلة الأجل − صافي الأصول الثابتة)
-- أو رأس المال العامل (الأصول المتداولة − الخصوم المتداولة). الحسابات حسب رموز الدليل: 11/12/21/22.
create or replace function public.fn_zakat_preview(p_date date default current_date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_ca numeric; v_fa numeric; v_cl numeric; v_ll numeric; v_eq numeric; v_pr numeric;
begin
  if not (public.has_permission('zakat','view') or public.has_permission('accounting','view')) then raise exception 'FORBIDDEN'; end if;
  with b as (
    select a.code, a.account_type, sum(l.debit - l.credit) as dc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join public.accounts a on a.id = l.account_id
     where e.entry_date <= p_date
     group by a.code, a.account_type)
  select coalesce(sum(dc) filter (where account_type = 'asset' and code like '11%'), 0),
         coalesce(sum(dc) filter (where account_type = 'asset' and code like '12%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'liability' and code like '21%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'liability' and code like '22%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'equity'), 0),
         coalesce(-sum(dc) filter (where account_type in ('revenue','expense')), 0)
    into v_ca, v_fa, v_cl, v_ll, v_eq, v_pr
    from b;
  return jsonb_build_object(
    'as_of', p_date, 'current_assets', v_ca, 'fixed_assets_net', v_fa, 'current_liabilities', v_cl,
    'long_term_liabilities', v_ll, 'equity', v_eq, 'period_profit', v_pr,
    'net_assets_base', greatest(v_eq + v_pr + v_ll - v_fa, 0),
    'working_capital_base', greatest(v_ca - v_cl, 0));
end $$;

-- p = { period_end, branch_id?, method: net_assets|working_capital, rate? (افتراضي 2.5), adjustment?, note? }
create or replace function public.fn_post_zakat(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_end date := coalesce(nullif(p ->> 'period_end', '')::date, current_date);
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  v_method text := coalesce(nullif(p ->> 'method', ''), 'net_assets');
  v_rate numeric := coalesce(nullif(p ->> 'rate', '')::numeric, 2.5);
  v_adj numeric := round(coalesce(nullif(p ->> 'adjustment', '')::numeric, 0), 3);
  v_prev jsonb; v_base numeric; v_amt numeric; v_id uuid; v_no text;
begin
  if not public.has_permission('zakat','create') then raise exception 'FORBIDDEN'; end if;
  if v_method not in ('net_assets','working_capital') then raise exception 'INVALID_KIND'; end if;
  if v_rate <= 0 or v_rate > 100 then raise exception 'INVALID_RATE'; end if;
  perform public.internal_assert_open(v_end);
  v_prev := public.fn_zakat_preview(v_end);
  v_base := greatest(round((v_prev ->> (v_method || '_base'))::numeric, 3) + v_adj, 0);
  v_amt := round(v_base * v_rate / 100, 3);
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  insert into public.zakat_calculations (period_end, branch_id, method, components, zakat_base, adjustment, rate, zakat_amount, note)
  values (v_end, v_branch, v_method, v_prev, v_base, v_adj, v_rate, v_amt, nullif(p ->> 'note', ''))
  returning id, calc_no into v_id, v_no;
  perform public.internal_post_je('zakat_calculations', v_id::text, 'post', v_end, v_branch, 'مخصص الزكاة ' || v_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('zakat_expense'), v_amt, 0, v_branch),
      public.internal_line(public.internal_acc('zakat_payable'), 0, v_amt, v_branch)));
  return jsonb_build_object('id', v_id, 'calc_no', v_no, 'zakat_base', v_base, 'zakat_amount', v_amt);
end $$;

create or replace function public.fn_cancel_zakat(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare z public.zakat_calculations%rowtype; v_je uuid;
begin
  if not public.has_permission('zakat','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into z from public.zakat_calculations where id = p_id for update;
  if not found or z.status <> 'posted' then raise exception 'INVALID_STATUS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'zakat_calculations' and source_id = z.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء احتساب الزكاة'); end if;
  update public.zakat_calculations set status = 'cancelled' where id = z.id;
end $$;

-- ═════════════════════════ R) إقرار ضريبة القيمة المضافة (إقفال المدخلات والمخرجات) ═════════════════════════
create or replace function public.fn_vat_preview(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_out numeric; v_in numeric;
begin
  if not (public.has_permission('vat_returns','view') or public.has_permission('accounting','view')) then raise exception 'FORBIDDEN'; end if;
  select coalesce(sum(l.credit - l.debit) filter (where l.account_id = public.internal_acc('vat_output')), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.account_id = public.internal_acc('vat_input')), 0)
    into v_out, v_in
    from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
   where e.entry_date between p_from and p_to and coalesce(e.source_type, '') <> 'vat_returns';
  return jsonb_build_object('period_from', p_from, 'period_to', p_to, 'output_vat', v_out, 'input_vat', v_in, 'net_vat', v_out - v_in,
    'overlap', exists (select 1 from public.vat_returns r where r.status = 'posted' and r.period_from <= p_to and r.period_to >= p_from));
end $$;

-- p = { period_from, period_to, post_date?, branch_id?, note? }
create or replace function public.fn_post_vat_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_from date := (p ->> 'period_from')::date; v_to date := (p ->> 'period_to')::date;
  v_post date := coalesce(nullif(p ->> 'post_date', '')::date, current_date);
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  v_prev jsonb; v_out numeric; v_in numeric; v_net numeric; v_id uuid; v_no text;
begin
  if not public.has_permission('vat_returns','create') then raise exception 'FORBIDDEN'; end if;
  if v_from is null or v_to is null or v_to < v_from then raise exception 'INVALID_DATES'; end if;
  if exists (select 1 from public.vat_returns r where r.status = 'posted' and r.period_from <= v_to and r.period_to >= v_from) then
    raise exception 'VAT_PERIOD_OVERLAP';
  end if;
  perform public.internal_assert_open(v_post);
  v_prev := public.fn_vat_preview(v_from, v_to);
  v_out := (v_prev ->> 'output_vat')::numeric; v_in := (v_prev ->> 'input_vat')::numeric; v_net := v_out - v_in;
  insert into public.vat_returns (period_from, period_to, post_date, branch_id, output_vat, input_vat, net_vat, note)
  values (v_from, v_to, v_post, v_branch, v_out, v_in, v_net, nullif(p ->> 'note', ''))
  returning id, return_no into v_id, v_no;
  perform public.internal_post_je('vat_returns', v_id::text, 'post', v_post, v_branch,
    'إقرار ضريبة القيمة المضافة ' || v_no || ' (' || v_from || ' — ' || v_to || ')',
    jsonb_build_array(
      public.internal_line(public.internal_acc('vat_output'), v_out, 0, v_branch, 'إقفال ضريبة المخرجات'),
      public.internal_line(public.internal_acc('vat_input'), 0, v_in, v_branch, 'إقفال ضريبة المدخلات'),
      public.internal_line(public.internal_acc('vat_payable'), greatest(-v_net, 0), greatest(v_net, 0), v_branch,
                           case when v_net >= 0 then 'ضريبة مستحقة السداد' else 'ضريبة مستردة' end)));
  return jsonb_build_object('id', v_id, 'return_no', v_no, 'output_vat', v_out, 'input_vat', v_in, 'net_vat', v_net);
end $$;

create or replace function public.fn_cancel_vat_return(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r public.vat_returns%rowtype; v_je uuid;
begin
  if not public.has_permission('vat_returns','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.vat_returns where id = p_id for update;
  if not found or r.status <> 'posted' then raise exception 'INVALID_STATUS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'vat_returns' and source_id = r.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء الإقرار'); end if;
  update public.vat_returns set status = 'cancelled' where id = r.id;
end $$;

-- ═════════════════════════ S) المصروفات المقدمة والإيرادات المقبوضة مقدماً (توزيع شهري) ═════════════════════════
-- p = { kind, name, branch_id, total_amount, start_month, months, source_account_id?, target_account_id, cost_center_id?, fund_method_id?, note? }
create or replace function public.fn_create_amortization(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_kind text := p ->> 'kind'; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_total numeric := round(coalesce((p ->> 'total_amount')::numeric, 0), 3); v_months int := coalesce((p ->> 'months')::int, 0);
  v_start date := date_trunc('month', coalesce(nullif(p ->> 'start_month', '')::date, current_date))::date;
  v_src uuid; v_tgt uuid := nullif(p ->> 'target_account_id', '')::uuid; v_fund uuid := nullif(p ->> 'fund_method_id', '')::uuid;
  t public.accounts%rowtype; v_id uuid; v_no text; v_date date := coalesce(nullif(p ->> 'fund_date', '')::date, current_date);
begin
  if not public.has_permission('amortization','create') then raise exception 'FORBIDDEN'; end if;
  if v_kind not in ('prepaid_expense','deferred_revenue') then raise exception 'INVALID_KIND'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'name'), '') is null then raise exception 'NAME_REQUIRED'; end if;
  if v_total <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_months < 1 or v_months > 600 then raise exception 'INVALID_MONTHS'; end if;
  v_src := coalesce(nullif(p ->> 'source_account_id', '')::uuid,
                    public.internal_acc(case v_kind when 'prepaid_expense' then 'prepaid_expenses' else 'deferred_revenue' end));
  select * into t from public.accounts where id = v_tgt;
  if not found or t.is_group or not t.is_active
     or t.account_type::text <> (case v_kind when 'prepaid_expense' then 'expense' else 'revenue' end) then
    raise exception 'ACCOUNT_REQUIRED';
  end if;
  insert into public.amortization_schedules (kind, name, branch_id, total_amount, start_month, months, source_account_id,
                                             target_account_id, cost_center_id, fund_method_id, note)
  values (v_kind, trim(p ->> 'name'), v_branch, v_total, v_start, v_months, v_src, v_tgt, nullif(p ->> 'cost_center_id', '')::uuid,
          v_fund, nullif(p ->> 'note', ''))
  returning id, sched_no into v_id, v_no;

  if v_fund is not null then
    if not exists (select 1 from public.payment_methods where id = v_fund and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
    perform public.internal_assert_open(v_date);
    perform public.internal_post_je('amortization_schedules', v_id::text, 'fund', v_date, v_branch,
      case v_kind when 'prepaid_expense' then 'دفع مقدم ' else 'قبض مقدم ' end || v_no || ' — ' || trim(p ->> 'name'),
      case v_kind when 'prepaid_expense' then jsonb_build_array(
          public.internal_line(v_src, v_total, 0, v_branch), public.internal_line(public.internal_method_acc(v_fund), 0, v_total, v_branch))
        else jsonb_build_array(
          public.internal_line(public.internal_method_acc(v_fund), v_total, 0, v_branch), public.internal_line(v_src, 0, v_total, v_branch)) end);
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_fund, 'voucher', (case v_kind when 'prepaid_expense' then 'out' else 'in' end)::public.flow_direction,
            v_total, 'amortization_schedules', v_id);
  end if;
  return jsonb_build_object('id', v_id, 'sched_no', v_no);
end $$;

-- ترحيل الأقساط الشهرية المستحقة حتى تاريخ (قسط كل شهر بتاريخ آخر يوم فيه؛ الشهر المقفل يُرحَّل في أول يوم مفتوح)
create or replace function public.fn_run_amortization(p_upto date default current_date) returns int
language plpgsql security definer set search_path = public as $$
declare s record; v_n int := 0; v_mend date; v_amt numeric; v_lock date := public.internal_lock_date(); v_post date; k int;
begin
  if not (public.has_permission('amortization','create') or public.has_permission('accounting','create')) then raise exception 'FORBIDDEN'; end if;
  for s in select * from public.amortization_schedules where status = 'active' and public.can_access_branch(branch_id) for update loop
    k := s.posted_months;
    loop
      exit when k >= s.months;
      v_mend := ((s.start_month + make_interval(months => k + 1))::date - 1);
      exit when v_mend > p_upto;
      v_amt := case when k = s.months - 1 then s.total_amount - (select posted_amount from public.amortization_schedules where id = s.id)
                    else round(s.total_amount / s.months, 3) end;
      v_post := case when v_lock is not null and v_mend <= v_lock then v_lock + 1 else v_mend end;
      perform public.internal_post_je('amortization_schedules', s.id::text, 'm' || (k + 1), v_post, s.branch_id,
        s.name || ' — قسط ' || (k + 1) || ' من ' || s.months,
        case s.kind when 'prepaid_expense' then jsonb_build_array(
            public.internal_line_cc(s.target_account_id, v_amt, 0, s.branch_id, null, null, null, s.cost_center_id),
            public.internal_line(s.source_account_id, 0, v_amt, s.branch_id))
          else jsonb_build_array(
            public.internal_line(s.source_account_id, v_amt, 0, s.branch_id),
            public.internal_line_cc(s.target_account_id, 0, v_amt, s.branch_id, null, null, null, s.cost_center_id)) end);
      k := k + 1;
      update public.amortization_schedules
         set posted_months = k, posted_amount = posted_amount + v_amt,
             status = case when k >= months then 'completed' else 'active' end
       where id = s.id;
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end $$;

create or replace function public.fn_cancel_amortization(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.has_permission('amortization','cancel') then raise exception 'FORBIDDEN'; end if;
  update public.amortization_schedules set status = 'cancelled'
   where id = p_id and status = 'active' and public.can_access_branch(branch_id);
  if not found then raise exception 'INVALID_STATUS'; end if;
end $$;

-- ═════════════════════════ T) المرفقات: القسم المسؤول عن كل نوع مستند ═════════════════════════
create or replace function public.internal_entity_module(p_entity text) returns text
language sql immutable set search_path = public as $$
  select case p_entity
    when 'vouchers' then 'vouchers' when 'journal_entries' then 'accounting' when 'supplier_bills' then 'supplier_bills'
    when 'party_notes' then 'party_notes' when 'expenses' then 'expenses' when 'custodies' then 'custody'
    when 'fund_transfers' then 'fund_transfers' when 'purchase_invoices' then 'purchases' when 'sales_invoices' then 'sales'
    when 'loans' then 'loans' when 'purchase_orders' then 'purchase_orders' when 'sales_orders' then 'sales_orders'
    when 'cheques' then 'cheques' when 'leave_requests' then 'leaves' when 'fixed_assets' then 'fixed_assets'
    when 'bad_debt_entries' then 'bad_debts' when 'amortization_schedules' then 'amortization'
    else 'accounting' end
$$;

-- ═════════════════════════ U) عروض الأسعار وأوامر البيع ═════════════════════════
-- p = { id?, doc_kind: quote|order, branch_id?, customer_id?, customer_name?, order_date?, valid_until?, delivery_date?,
--       discount?, note?, terms?, items:[{product_id, qty, unit_price?, discount?}] }
create or replace function public.fn_save_sales_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_kind text := coalesce(p ->> 'doc_kind', 'quote');
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.auth_branch_id());
  v_no text; v_status text; it jsonb; v_prod public.products%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sub numeric := 0; v_dsum numeric := 0; v_tsum numeric := 0; v_hdisc numeric := round(coalesce(nullif(p ->> 'discount', '')::numeric, 0), 3);
begin
  if v_kind not in ('quote','order') then raise exception 'INVALID_KIND'; end if;
  if not public.has_permission('sales_orders', case when v_id is null then 'create' else 'update' end) then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;
  if v_hdisc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
  if v_kind = 'order' and nullif(p ->> 'customer_id', '') is null then raise exception 'PARTY_REQUIRED'; end if;

  if v_id is not null then
    select status, order_no into v_status, v_no from public.sales_orders where id = v_id and public.can_access_branch(branch_id) for update;
    if not found then raise exception 'NOT_FOUND'; end if;
    if v_status not in ('draft','sent') then raise exception 'INVALID_STATUS: %', v_status; end if;
    delete from public.sales_order_items where order_id = v_id;
    update public.sales_orders
       set customer_id = nullif(p ->> 'customer_id', '')::uuid, customer_name = nullif(p ->> 'customer_name', ''),
           order_date = coalesce(nullif(p ->> 'order_date', '')::date, order_date), valid_until = nullif(p ->> 'valid_until', '')::date,
           delivery_date = nullif(p ->> 'delivery_date', '')::date, note = nullif(p ->> 'note', ''), terms = nullif(p ->> 'terms', '')
     where id = v_id;
  else
    v_no := public.internal_next_doc_no(case v_kind when 'quote' then 'quote' else 'sorder' end, v_branch);
    insert into public.sales_orders (order_no, doc_kind, branch_id, customer_id, customer_name, order_date, valid_until, delivery_date, note, terms,
                                     status)
    values (v_no, v_kind, v_branch, nullif(p ->> 'customer_id', '')::uuid, nullif(p ->> 'customer_name', ''),
            coalesce(nullif(p ->> 'order_date', '')::date, current_date), nullif(p ->> 'valid_until', '')::date,
            nullif(p ->> 'delivery_date', '')::date, nullif(p ->> 'note', ''), nullif(p ->> 'terms', ''),
            case v_kind when 'order' then 'accepted' else 'draft' end)
    returning id into v_id;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := round(coalesce(nullif(it ->> 'unit_price', '')::numeric, v_prod.retail_price), 3);
    v_disc := round(coalesce(nullif(it ->> 'discount', '')::numeric, 0), 3);
    v_rate := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    v_tax := round(v_net * v_rate / 100, 3);
    insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
    values (v_id, v_prod.id, v_qty, v_price, v_disc, v_rate, v_net + v_tax);
    v_sub := v_sub + v_qty * v_price; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;

  update public.sales_orders
     set subtotal = round(v_sub, 3), discount = round(v_dsum + v_hdisc, 3), tax_amount = v_tsum,
         total = round(v_sub - v_dsum - v_hdisc + v_tsum, 3)
   where id = v_id;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

create or replace function public.fn_set_sales_order_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o public.sales_orders%rowtype;
begin
  if not public.has_permission('sales_orders','update') then raise exception 'FORBIDDEN'; end if;
  select * into o from public.sales_orders where id = p_id for update;
  if not found or not public.can_access_branch(o.branch_id) then raise exception 'NOT_FOUND'; end if;
  if not ((o.status = 'draft' and p_status in ('sent','accepted','cancelled'))
       or (o.status = 'sent' and p_status in ('accepted','rejected','expired','cancelled'))
       or (o.status = 'accepted' and p_status in ('cancelled'))) then
    raise exception 'INVALID_STATUS: %', o.status;
  end if;
  update public.sales_orders set status = p_status where id = p_id;
end $$;

create or replace function public.fn_convert_quote_to_order(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q public.sales_orders%rowtype; v_id uuid; v_no text;
begin
  if not public.has_permission('sales_orders','create') then raise exception 'FORBIDDEN'; end if;
  select * into q from public.sales_orders where id = p_id for update;
  if not found or not public.can_access_branch(q.branch_id) then raise exception 'NOT_FOUND'; end if;
  if q.doc_kind <> 'quote' or q.status not in ('draft','sent','accepted') then raise exception 'INVALID_STATUS: %', q.status; end if;
  if q.customer_id is null then raise exception 'PARTY_REQUIRED'; end if;
  v_no := public.internal_next_doc_no('sorder', q.branch_id);
  insert into public.sales_orders (order_no, doc_kind, branch_id, customer_id, order_date, delivery_date, status, subtotal, discount,
                                   tax_amount, total, note, terms, converted_from)
  values (v_no, 'order', q.branch_id, q.customer_id, current_date, q.delivery_date, 'accepted', q.subtotal, q.discount,
          q.tax_amount, q.total, q.note, q.terms, q.id)
  returning id into v_id;
  insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
  select v_id, product_id, qty, unit_price, discount, tax_rate, line_total from public.sales_order_items where order_id = q.id;
  update public.sales_orders set status = 'converted' where id = q.id;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

-- ═════════════════════════ V) أوامر الشراء ═════════════════════════
-- p = { id?, supplier_id, branch_id?, order_date?, expected_date?, discount?, note?, items:[{product_id, qty, unit_cost, discount?, tax_rate?}] }
create or replace function public.fn_save_purchase_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_sup public.suppliers%rowtype; v_status text;
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  it jsonb; v_qty numeric; v_cost numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sub numeric := 0; v_dsum numeric := 0; v_tsum numeric := 0; v_hdisc numeric := round(coalesce(nullif(p ->> 'discount', '')::numeric, 0), 3);
  v_no text;
begin
  if not public.has_permission('purchase_orders', case when v_id is null then 'create' else 'update' end) then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_sup from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid;
  if not found then raise exception 'PARTY_REQUIRED'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;

  if v_id is not null then
    select status, po_no into v_status, v_no from public.purchase_orders where id = v_id for update;
    if not found then raise exception 'NOT_FOUND'; end if;
    if v_status <> 'draft' then raise exception 'INVALID_STATUS: %', v_status; end if;
    delete from public.purchase_order_items where po_id = v_id;
    update public.purchase_orders
       set supplier_id = v_sup.id, branch_id = v_branch, currency_code = v_sup.currency_code,
           order_date = coalesce(nullif(p ->> 'order_date', '')::date, order_date),
           expected_date = nullif(p ->> 'expected_date', '')::date, note = nullif(p ->> 'note', '')
     where id = v_id;
  else
    insert into public.purchase_orders (supplier_id, branch_id, order_date, expected_date, currency_code, note)
    values (v_sup.id, v_branch, coalesce(nullif(p ->> 'order_date', '')::date, current_date), nullif(p ->> 'expected_date', '')::date,
            v_sup.currency_code, nullif(p ->> 'note', ''))
    returning id, po_no into v_id, v_no;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty := (it ->> 'qty')::numeric; v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := round(coalesce(nullif(it ->> 'discount', '')::numeric, 0), 3);
    v_rate := coalesce(nullif(it ->> 'tax_rate', '')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    if not exists (select 1 from public.products where id = (it ->> 'product_id')::uuid and is_active) then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_net := v_qty * v_cost - v_disc; v_tax := round(v_net * v_rate / 100, 3);
    insert into public.purchase_order_items (po_id, product_id, qty, unit_cost, discount, tax_rate, line_total)
    values (v_id, (it ->> 'product_id')::uuid, v_qty, v_cost, v_disc, v_rate, round(v_net + v_tax, 3))
    on conflict (po_id, product_id) do update set qty = purchase_order_items.qty + excluded.qty, line_total = purchase_order_items.line_total + excluded.line_total;
    v_sub := v_sub + v_qty * v_cost; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;
  update public.purchase_orders
     set subtotal = round(v_sub, 3), discount = round(v_dsum + v_hdisc, 3), tax_amount = v_tsum, total = round(v_sub - v_dsum - v_hdisc + v_tsum, 3)
   where id = v_id;
  return jsonb_build_object('id', v_id, 'po_no', v_no);
end $$;

create or replace function public.fn_set_purchase_order_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o public.purchase_orders%rowtype;
begin
  select * into o from public.purchase_orders where id = p_id for update;
  if not found or not public.can_access_branch(o.branch_id) then raise exception 'NOT_FOUND'; end if;
  if p_status = 'approved' then
    if not public.has_permission('purchase_orders','approve') then raise exception 'FORBIDDEN'; end if;
    if o.status <> 'draft' then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = p_id;
  elsif p_status = 'cancelled' then
    if not public.has_permission('purchase_orders','cancel') then raise exception 'FORBIDDEN'; end if;
    if o.status not in ('draft','approved','partially_received') then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'cancelled' where id = p_id;
  elsif p_status = 'received' then   -- إقفال أمر مستلم جزئياً (لن يُستلم الباقي)
    if not public.has_permission('purchase_orders','approve') then raise exception 'FORBIDDEN'; end if;
    if o.status <> 'partially_received' then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'received' where id = p_id;
  else
    raise exception 'INVALID_STATUS: %', p_status;
  end if;
end $$;

-- ═════════════════════════ W) الدفعات وتواريخ الانتهاء: صرف بالأقرب انتهاءً (FEFO) ═════════════════════════
create or replace function public.trg_stock_movement_batches() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_rem numeric; b record; v_take numeric; m record; v_inv uuid;
begin
  if new.qty_out > 0 then
    if not exists (select 1 from public.product_batches where branch_id = new.branch_id and product_id = new.product_id and qty_remaining > 0) then
      return null;
    end if;
    v_rem := new.qty_out;
    for b in select id, qty_remaining from public.product_batches
              where branch_id = new.branch_id and product_id = new.product_id and qty_remaining > 0
              order by expiry_date nulls last, received_at for update
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, b.qty_remaining);
      update public.product_batches set qty_remaining = qty_remaining - v_take where id = b.id;
      insert into public.batch_moves (batch_id, movement_id, qty) values (b.id, new.id, -v_take);
      v_rem := v_rem - v_take;
    end loop;

  elsif new.qty_in > 0 and new.movement_type = 'transfer_in' then
    -- الوجهة ترث دفعات المصدر لنفس التحويل
    v_rem := new.qty_in;
    for m in select pb.batch_no, pb.expiry_date, -bm.qty as q
               from public.batch_moves bm
               join public.product_batches pb on pb.id = bm.batch_id
               join public.stock_movements sm on sm.id = bm.movement_id
              where sm.ref_type = new.ref_type and sm.ref_id = new.ref_id and sm.movement_type = 'transfer_out'
                and sm.product_id = new.product_id and bm.qty < 0
              order by pb.expiry_date nulls last
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, m.q);
      insert into public.product_batches (branch_id, product_id, batch_no, expiry_date, qty_received, qty_remaining, movement_id, source_type, source_id)
      values (new.branch_id, new.product_id, m.batch_no, m.expiry_date, v_take, v_take, new.id, new.ref_type, new.ref_id);
      v_rem := v_rem - v_take;
    end loop;

  elsif new.qty_in > 0 and new.movement_type = 'sale_return' then
    -- المرتجع يعود لنفس الدفعات التي صُرف منها
    select invoice_id into v_inv from public.sales_returns where id = new.ref_id;
    v_rem := new.qty_in;
    for m in select bm.batch_id, -sum(bm.qty) as q
               from public.batch_moves bm join public.stock_movements sm on sm.id = bm.movement_id
              where sm.ref_type = 'sales_invoices' and sm.ref_id = v_inv and sm.product_id = new.product_id and sm.branch_id = new.branch_id
              group by bm.batch_id
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, m.q);
      if v_take > 0 then
        update public.product_batches set qty_remaining = qty_remaining + v_take where id = m.batch_id;
        insert into public.batch_moves (batch_id, movement_id, qty) values (m.batch_id, new.id, v_take);
        v_rem := v_rem - v_take;
      end if;
    end loop;
  end if;
  return null;
end $$;
drop trigger if exists batches on public.stock_movements;
create trigger batches after insert on public.stock_movements for each row execute function public.trg_stock_movement_batches();

create or replace view public.v_batch_stock with (security_invoker = true) as
select b.id, b.branch_id, br.name as branch_name, b.product_id, p.name as product_name, p.barcode, p.sku,
       b.batch_no, b.expiry_date, b.qty_received, b.qty_remaining, b.received_at,
       case when b.expiry_date is null then null else b.expiry_date - current_date end as days_to_expiry
  from public.product_batches b
  join public.products p on p.id = b.product_id
  join public.branches br on br.id = b.branch_id
 where b.qty_remaining > 0;

-- ═════════════════════════ X) الحضور والانصراف والإجازات ═════════════════════════
create or replace function public.internal_hr_tz() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select value ->> 'value' from public.settings where key = 'hr.timezone' and branch_id is null limit 1), 'Asia/Muscat')
$$;

-- تسجيل حضور/انصراف الموظف المرتبط بالمستخدم الحالي
create or replace function public.fn_attendance_punch() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid; v_branch uuid; v_tz text := public.internal_hr_tz(); v_local timestamp := now() at time zone public.internal_hr_tz();
  v_day date; v_start time; v_hours numeric; v_late int; a public.attendance%rowtype; v_worked int;
begin
  select employee_id, branch_id into v_emp, v_branch from public.profiles where id = auth.uid() and is_active;
  if v_emp is null then raise exception 'NO_EMPLOYEE_LINK'; end if;
  v_day := v_local::date;
  v_start := coalesce((select (value ->> 'value')::time from public.settings where key = 'hr.work_start' and branch_id is null), '09:00');
  v_hours := coalesce((select (value ->> 'value')::numeric from public.settings where key = 'hr.work_hours' and branch_id is null), 8);
  select * into a from public.attendance where employee_id = v_emp and work_date = v_day for update;
  if not found then
    v_late := greatest(0, floor(extract(epoch from (v_local::time - v_start)) / 60))::int;
    insert into public.attendance (employee_id, branch_id, work_date, check_in, status, late_minutes)
    values (v_emp, v_branch, v_day, now(), case when v_late > 10 then 'late' else 'present' end, case when v_late > 10 then v_late else 0 end);
    return jsonb_build_object('action', 'check_in', 'late_minutes', case when v_late > 10 then v_late else 0 end);
  elsif a.check_in is not null and a.check_out is null then
    v_worked := floor(extract(epoch from (now() - a.check_in)) / 60)::int;
    update public.attendance set check_out = now(), overtime_minutes = greatest(0, v_worked - (v_hours * 60)::int) where id = a.id;
    return jsonb_build_object('action', 'check_out', 'worked_minutes', v_worked);
  elsif a.check_in is null then
    update public.attendance set check_in = now(), status = 'present' where id = a.id;
    return jsonb_build_object('action', 'check_in', 'late_minutes', 0);
  else
    raise exception 'ALREADY_CHECKED_OUT';
  end if;
end $$;

-- إدخال/تعديل يدوي من المسؤول: p = { employee_id, work_date, status, check_in?, check_out?, late_minutes?, overtime_minutes?, note? }
create or replace function public.fn_save_attendance(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_branch uuid; v_id uuid; v_status text := coalesce(nullif(p ->> 'status', ''), 'present');
begin
  if not public.has_permission('attendance','update') then raise exception 'FORBIDDEN'; end if;
  select branch_id into v_branch from public.employees where id = v_emp;
  if v_branch is null then raise exception 'PARTY_REQUIRED'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_status not in ('present','absent','late','leave','holiday') then raise exception 'INVALID_STATUS: %', v_status; end if;
  insert into public.attendance (employee_id, branch_id, work_date, check_in, check_out, status, late_minutes, overtime_minutes, note)
  values (v_emp, v_branch, (p ->> 'work_date')::date, nullif(p ->> 'check_in', '')::timestamptz, nullif(p ->> 'check_out', '')::timestamptz,
          v_status, coalesce(nullif(p ->> 'late_minutes', '')::int, 0), coalesce(nullif(p ->> 'overtime_minutes', '')::int, 0), nullif(p ->> 'note', ''))
  on conflict (employee_id, work_date) do update
    set check_in = excluded.check_in, check_out = excluded.check_out, status = excluded.status,
        late_minutes = excluded.late_minutes, overtime_minutes = excluded.overtime_minutes, note = excluded.note
  returning id into v_id;
  return v_id;
end $$;

-- طلب إجازة (للموظف نفسه، أو لمن يملك صلاحية الإجازات)
create or replace function public.fn_request_leave(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_own uuid; v_branch uuid; v_from date := (p ->> 'from_date')::date;
  v_to date := coalesce(nullif(p ->> 'to_date', '')::date, (p ->> 'from_date')::date); v_id uuid;
begin
  select employee_id into v_own from public.profiles where id = auth.uid();
  v_emp := coalesce(v_emp, v_own);
  if v_emp is null then raise exception 'NO_EMPLOYEE_LINK'; end if;
  if v_emp is distinct from v_own then
    if not public.has_permission('leaves','create') then raise exception 'FORBIDDEN'; end if;
    select branch_id into v_branch from public.employees where id = v_emp;
    if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  end if;
  if v_from is null or v_to < v_from then raise exception 'INVALID_DATES'; end if;
  if not exists (select 1 from public.leave_types where id = nullif(p ->> 'leave_type_id', '')::uuid and is_active) then raise exception 'INVALID_KIND'; end if;
  if exists (select 1 from public.leave_requests where employee_id = v_emp and status in ('pending','approved')
              and from_date <= v_to and to_date >= v_from) then raise exception 'LEAVE_OVERLAP'; end if;
  insert into public.leave_requests (employee_id, leave_type_id, from_date, to_date, days, reason)
  values (v_emp, (p ->> 'leave_type_id')::uuid, v_from, v_to, coalesce(nullif(p ->> 'days', '')::numeric, (v_to - v_from + 1)),
          nullif(p ->> 'reason', ''))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.fn_decide_leave(p_id uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r public.leave_requests%rowtype; v_branch uuid; d date;
begin
  if not public.has_permission('leaves','approve') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.leave_requests where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if r.status <> 'pending' then raise exception 'INVALID_STATUS: %', r.status; end if;
  select branch_id into v_branch from public.employees where id = r.employee_id;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  update public.leave_requests
     set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = p_id;
  if p_approve then
    for d in select generate_series(r.from_date, r.to_date, interval '1 day')::date loop
      insert into public.attendance (employee_id, branch_id, work_date, status, note)
      values (r.employee_id, v_branch, d, 'leave', 'إجازة معتمدة')
      on conflict (employee_id, work_date) do update set status = 'leave', note = 'إجازة معتمدة'
        where public.attendance.check_in is null;
    end loop;
  end if;
end $$;

-- خصم الغياب والإجازات بدون راتب لشهر فترة الرواتب (راتب اليوم = الأساسي ÷ 30) — قابل لإعادة التشغيل قبل اعتماد الرواتب
create or replace function public.fn_attendance_deductions(p_period uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare per public.payroll_periods%rowtype; v_from date; v_to date; e record; v_abs int; v_unpaid numeric; v_days numeric; v_amt numeric;
  v_ref text; v_n int := 0;
begin
  if not public.has_permission('payroll','create') then raise exception 'FORBIDDEN'; end if;
  select * into per from public.payroll_periods where id = p_period;
  if not found then raise exception 'PERIOD_NOT_FOUND'; end if;
  if per.status not in ('open','calculated') then raise exception 'INVALID_STATUS: %', per.status; end if;
  v_from := make_date(per.year, per.month, 1);
  v_to := (v_from + interval '1 month')::date - 1;
  v_ref := 'att:' || to_char(v_from, 'YYYY-MM');
  for e in select * from public.employees where status = 'active' loop
    select count(*) into v_abs from public.attendance where employee_id = e.id and work_date between v_from and v_to and status = 'absent';
    select coalesce(sum(least(r.to_date, v_to) - greatest(r.from_date, v_from) + 1), 0) into v_unpaid
      from public.leave_requests r join public.leave_types t on t.id = r.leave_type_id
     where r.employee_id = e.id and r.status = 'approved' and not t.is_paid and r.from_date <= v_to and r.to_date >= v_from;
    v_days := v_abs + v_unpaid;
    if v_days > 0 and e.base_salary > 0 then
      v_amt := round(e.base_salary / 30 * v_days, 3);
      insert into public.employee_adjustments (employee_id, adj_type, amount, adj_date, reason, source_ref)
      values (e.id, 'deduction', v_amt, v_to, 'خصم غياب/إجازة بدون راتب (' || v_days || ' يوم) — ' || to_char(v_from, 'YYYY-MM'), v_ref)
      on conflict (employee_id, source_ref) where source_ref is not null do update
        set amount = excluded.amount, reason = excluded.reason
        where public.employee_adjustments.payroll_id is null
           or public.employee_adjustments.payroll_id in (select id from public.payrolls where status = 'draft');
      v_n := v_n + 1;
    end if;
  end loop;
  return jsonb_build_object('employees', v_n);
end $$;

create or replace view public.v_leave_balance with (security_invoker = true) as
select e.id as employee_id, e.full_name, e.branch_id, lt.id as leave_type_id, lt.name as leave_type, lt.is_paid, lt.annual_days,
       coalesce(u.used, 0) as used_days, lt.annual_days - coalesce(u.used, 0) as remaining_days
  from public.employees e
  cross join public.leave_types lt
  left join lateral (
    select sum(lr.days) as used from public.leave_requests lr
     where lr.employee_id = e.id and lr.leave_type_id = lt.id and lr.status = 'approved'
       and extract(year from lr.from_date) = extract(year from current_date)) u on true
 where e.status = 'active' and lt.is_active;


-- ###################### 15) 20260101001400_patch_14_security.sql ######################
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


-- ###################### 16) 20260101001500_patch_15_performance.sql ######################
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


-- ###################### 17) 20260101001600_patch_16_backup.sql ######################
-- ═══════════════════════════════════════════════════════════════════════════
-- patch_16: النسخ الاحتياطي والاستعادة من داخل التطبيق (لمدير النظام فقط)
--   fn_backup_export()                 → كل جداول public كـ JSON (يحفظه التطبيق في الجهاز)
--   fn_backup_restore_chunk(...)       → رفع النسخة على دفعات صغيرة (حدود حجم الطلب ومهلة 8 ثوانٍ)
--   fn_backup_restore_apply(session)   → استعادة ذرّية: كل شيء أو لا شيء
-- لا تشمل: حسابات الدخول (auth.users) وملفات Storage (الصور والمرفقات).
-- ═══════════════════════════════════════════════════════════════════════════

create table if not exists public.backup_log (
  id          bigint generated always as identity primary key,
  kind        text not null check (kind in ('export','restore')),
  tables      int,
  rows_count  bigint,
  size_bytes  bigint,
  device      text,
  note        text,
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now()
);
create table if not exists public.backup_restore_chunks (
  id          bigint generated always as identity primary key,
  session     uuid not null,
  tbl         text not null,
  seq         int not null,
  rows        jsonb not null,
  created_by  uuid not null default auth.uid(),
  created_at  timestamptz not null default now(),
  unique (session, tbl, seq)
);
create index if not exists backup_restore_chunks_session_idx on public.backup_restore_chunks (session, tbl, seq);
create index if not exists backup_log_created_idx on public.backup_log (created_at desc);

alter table public.backup_log enable row level security;
alter table public.backup_restore_chunks enable row level security;
drop policy if exists sel on public.backup_log;
create policy sel on public.backup_log for select to authenticated using ((select public.is_super_admin()));
-- backup_restore_chunks: لا سياسات (الوصول عبر الدوال فقط)

-- الجداول المشمولة مرتبة بحيث يأتي الجدول المرجعي قبل التابع (حسب المفاتيح الأجنبية الإلزامية)
create or replace function public.internal_backup_tables()
returns table (tbl text, ord int)
language plpgsql stable security definer set search_path = public as $$
declare
  v_left text[]; v_done text[] := '{}'; v_pick text[]; v_n int := 0;
begin
  select array_agg(c.relname::text order by c.relname) into v_left
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
     and c.relname not in ('backup_log','backup_restore_chunks');
  while coalesce(array_length(v_left, 1), 0) > 0 loop
    select array_agg(t order by t) into v_pick from unnest(v_left) t
     where not exists (
       select 1 from pg_constraint k
        where k.contype = 'f' and k.conrelid = ('public.' || quote_ident(t))::regclass
          and k.confrelid <> k.conrelid
          and k.confrelid::regclass::text not like 'auth.%'
          and (select bool_and(a.attnotnull) from pg_attribute a where a.attrelid = k.conrelid and a.attnum = any(k.conkey))
          and not (replace(k.confrelid::regclass::text, 'public.', '') = any(v_done)));
    if v_pick is null then raise exception 'BACKUP_FK_CYCLE: %', v_left; end if;
    foreach tbl in array v_pick loop v_n := v_n + 1; ord := v_n; return next; end loop;
    v_done := v_done || v_pick;
    select array_agg(t) into v_left from unnest(v_left) t where not (t = any(v_pick));
  end loop;
end $$;

-- ───────────────────────── التصدير ─────────────────────────
create or replace function public.fn_backup_export(p_device text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_rows jsonb; v_tables jsonb := '{}'::jsonb; v_total bigint := 0; v_n int := 0; v_out jsonb;
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  for r in select * from public.internal_backup_tables() order by ord loop
    execute format('select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from public.%I t', r.tbl) into v_rows;
    v_tables := v_tables || jsonb_build_object(r.tbl, v_rows);
    v_total := v_total + jsonb_array_length(v_rows); v_n := v_n + 1;
  end loop;
  v_out := jsonb_build_object(
    'format', 'hashim-erp-backup', 'version', 1, 'created_at', now(),
    'company', (select value from public.settings where key = 'company' and branch_id is null limit 1),
    'migrations', (select count(*) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'),
    'row_count', v_total, 'tables', v_tables);
  insert into public.backup_log (kind, tables, rows_count, size_bytes, device)
  values ('export', v_n, v_total, octet_length(v_out::text), left(p_device, 120));
  return v_out;
end $$;

-- ───────────────────────── الاستعادة ─────────────────────────
create or replace function public.fn_backup_restore_chunk(p_session uuid, p_table text, p_seq int, p_rows jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'INVALID_BACKUP'; end if;
  -- تنظيف جلسات قديمة لم تكتمل
  delete from public.backup_restore_chunks where created_at < now() - interval '1 day';
  insert into public.backup_restore_chunks (session, tbl, seq, rows) values (p_session, p_table, p_seq, p_rows)
  on conflict (session, tbl, seq) do update set rows = excluded.rows;
end $$;

create or replace function public.fn_backup_restore_cancel(p_session uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  delete from public.backup_restore_chunks where session = p_session;
end $$;

create or replace function public.internal_backup_self_attnum(p_table text)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(min(k.conkey[1]), 32767)::int from pg_constraint k
   where k.contype = 'f' and k.conrelid = ('public.' || quote_ident(p_table))::regclass
     and k.confrelid = k.conrelid and array_length(k.conkey, 1) = 1
$$;

-- المفاتيح الأجنبية الاختيارية التي يُدرج جدولها المرجعي لاحقاً (مراجع دائرية بين جدولين): تُملأ في مرحلة ثانية
create or replace function public.internal_backup_deferred(p_table text, p_order text[])
returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct a.attname::text), '{}')
    from pg_constraint k join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any(k.conkey)
   where k.contype = 'f' and k.conrelid = ('public.' || quote_ident(p_table))::regclass
     and k.confrelid::regclass::text not like 'auth.%' and not a.attnotnull and a.attgenerated = ''
     and (
       (k.confrelid <> k.conrelid
        and coalesce(array_position(p_order, replace(k.confrelid::regclass::text, 'public.', '')), 0)
            >= array_position(p_order, p_table))
       -- مراجع ذاتية إضافية: الأول يحدد ترتيب الإدراج والبقية تُملأ لاحقاً
       or (k.confrelid = k.conrelid and a.attnum > public.internal_backup_self_attnum(p_table)))
$$;

create or replace function public.fn_backup_restore_apply(p_session uuid, p_device text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  r record; ch record;
  v_tables text[]; v_cols text[]; v_def text[]; v_pk text[]; v_keys text[];
  v_sel text; v_where text; v_set text; v_on text; v_any text;
  v_n bigint; v_total bigint := 0; v_counts jsonb := '{}'::jsonb; v_role uuid; v_seq text; v_col text;
  v_self text; v_all jsonb; v_ins bigint; v_pkcol text;
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  if not exists (select 1 from public.backup_restore_chunks where session = p_session) then raise exception 'INVALID_BACKUP'; end if;

  -- حماية من قفل النظام: يجب أن يكون المستخدم الحالي مدير نظام نشطاً داخل النسخة
  select (x ->> 'role_id')::uuid into v_role
    from public.backup_restore_chunks c, jsonb_array_elements(c.rows) x
   where c.session = p_session and c.tbl = 'profiles' and x ->> 'id' = v_uid::text and coalesce((x ->> 'is_active')::boolean, true)
   limit 1;
  if v_role is null or not exists (
       select 1 from public.backup_restore_chunks c, jsonb_array_elements(c.rows) x
        where c.session = p_session and c.tbl = 'roles' and x ->> 'id' = v_role::text and x ->> 'code' = 'super_admin') then
    raise exception 'BACKUP_LOCKOUT';
  end if;

  select array_agg(tbl order by ord) into v_tables from public.internal_backup_tables();

  -- إيقاف المشغلات (الترحيل المحاسبي، المخزون، الترقيم، التدقيق، حماية المستندات) أثناء الاستعادة
  foreach v_col in array v_tables loop
    execute format('alter table public.%I disable trigger user', v_col);
  end loop;
  execute 'truncate table ' || (select string_agg(format('public.%I', t), ', ') from unnest(v_tables) t) || ' restart identity';

  foreach v_col in array v_tables loop
    -- أعمدة النسخة (مفاتيح أول صف) ∩ أعمدة الجدول الحالية غير المولّدة: العمود الغائب يأخذ قيمته الافتراضية
    select array(select jsonb_object_keys((select c.rows -> 0 from public.backup_restore_chunks c
                   where c.session = p_session and c.tbl = v_col and jsonb_array_length(c.rows) > 0 order by c.seq limit 1)))
      into v_keys;
    continue when coalesce(array_length(v_keys, 1), 0) = 0;

    select array_agg(a.attname::text order by a.attnum) into v_cols
      from pg_attribute a
     where a.attrelid = ('public.' || quote_ident(v_col))::regclass and a.attnum > 0 and not a.attisdropped
       and a.attgenerated = '' and a.attname::text = any(v_keys);
    -- مفاتيح أجنبية اختيارية: تُدرج فارغة ثم تُحدَّث بعد إدراج كل الجداول (يحل المراجع الدائرية والذاتية)
    v_def := public.internal_backup_deferred(v_col, v_tables);
    select coalesce(array_agg(d), '{}') into v_def from unnest(v_def) d where d = any(v_cols);
    v_sel := (select string_agg(case when c = any(v_def) then 'null' else format('r.%I', c) end, ', ') from unnest(v_cols) c);
    v_where := case when v_col = 'profiles' then 'where exists (select 1 from auth.users u where u.id = r.id)' else 'where true' end;

    -- مرجع ذاتي (الحساب الأب، الفرع الأم...): إدراج الآباء أولاً على جولات
    select a.attname::text into v_self
      from pg_constraint k join pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
     where k.contype = 'f' and k.conrelid = ('public.' || quote_ident(v_col))::regclass and k.confrelid = k.conrelid
       and array_length(k.conkey, 1) = 1 and a.attnum = public.internal_backup_self_attnum(v_col) and a.attname::text = any(v_cols) limit 1;

    v_n := 0;
    if v_self is null then
      for ch in select rows from public.backup_restore_chunks where session = p_session and tbl = v_col order by seq loop
        execute format('insert into public.%I (%s) overriding system value select %s from jsonb_populate_recordset(null::public.%I, $1) r %s',
                       v_col, (select string_agg(format('%I', c), ', ') from unnest(v_cols) c), v_sel, v_col, v_where)
          using ch.rows;
        get diagnostics v_ins = row_count; v_n := v_n + v_ins;
      end loop;
    else
      select a.attname::text into v_pkcol
        from pg_constraint k join pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
       where k.contype = 'p' and k.conrelid = ('public.' || quote_ident(v_col))::regclass;
      select coalesce(jsonb_agg(e order by c.seq), '[]') into v_all
        from public.backup_restore_chunks c, jsonb_array_elements(c.rows) e where c.session = p_session and c.tbl = v_col;
      loop
        execute format('insert into public.%1$I (%2$s) overriding system value select %3$s from jsonb_populate_recordset(null::public.%1$I, $1) r %4$s
                          and not exists (select 1 from public.%1$I z where z.%5$I = r.%5$I)
                          and (r.%6$I is null or exists (select 1 from public.%1$I p where p.%5$I = r.%6$I))',
                       v_col, (select string_agg(format('%I', c), ', ') from unnest(v_cols) c), v_sel, v_where, v_pkcol, v_self)
          using v_all;
        get diagnostics v_ins = row_count;
        exit when v_ins = 0;
        v_n := v_n + v_ins;
      end loop;
      if v_n < jsonb_array_length(v_all) and v_col <> 'profiles' then raise exception 'INVALID_BACKUP: %', v_col; end if;
    end if;
    v_counts := v_counts || jsonb_build_object(v_col, v_n);
    v_total := v_total + v_n;
  end loop;

  -- المرحلة الثانية: تعبئة المفاتيح الأجنبية الاختيارية
  foreach v_col in array v_tables loop
    v_def := public.internal_backup_deferred(v_col, v_tables);
    continue when coalesce(array_length(v_def, 1), 0) = 0;
    select array(select jsonb_object_keys((select c.rows -> 0 from public.backup_restore_chunks c
                   where c.session = p_session and c.tbl = v_col and jsonb_array_length(c.rows) > 0 order by c.seq limit 1)))
      into v_keys;
    select array_agg(d) into v_def from unnest(v_def) d where d = any(v_keys);
    continue when v_def is null;
    select array_agg(a.attname::text order by a.attnum) into v_pk
      from pg_constraint k join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any(k.conkey)
     where k.contype = 'p' and k.conrelid = ('public.' || quote_ident(v_col))::regclass;
    v_set := (select string_agg(format('%I = r.%I', d, d), ', ') from unnest(v_def) d);
    v_on  := (select string_agg(format('x.%I = r.%I', p, p), ' and ') from unnest(v_pk) p);
    v_any := (select string_agg(format('r.%I is not null', d), ' or ') from unnest(v_def) d);
    for ch in select rows from public.backup_restore_chunks where session = p_session and tbl = v_col order by seq loop
      execute format('update public.%I x set %s from jsonb_populate_recordset(null::public.%I, $1) r where %s and (%s)',
                     v_col, v_set, v_col, v_on, v_any) using ch.rows;
    end loop;
  end loop;

  -- مزامنة عدّادات الأعمدة التلقائية مع أكبر قيمة مستعادة
  for r in
    select c.relname::text as t, a.attname::text as col, pg_get_serial_sequence(format('public.%I', c.relname), a.attname) as seq
      from pg_class c join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
     where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname::text = any(v_tables)
       and pg_get_serial_sequence(format('public.%I', c.relname), a.attname) is not null
  loop
    execute format('select setval(%L, coalesce((select max(%I) from public.%I), 0) + 1, false)', r.seq, r.col, r.t);
  end loop;

  foreach v_col in array v_tables loop
    execute format('alter table public.%I enable trigger user', v_col);
  end loop;

  delete from public.backup_restore_chunks where session = p_session;
  insert into public.backup_log (kind, tables, rows_count, device, note)
  values ('restore', array_length(v_tables, 1), v_total, left(p_device, 120), null);
  return jsonb_build_object('rows', v_total, 'tables', v_counts);
end $$;

revoke all on function public.internal_backup_tables() from public, anon, authenticated;
revoke all on function public.internal_backup_deferred(text, text[]) from public, anon, authenticated;
revoke all on function public.internal_backup_self_attnum(text) from public, anon, authenticated;
revoke all on function public.fn_backup_export(text) from public, anon;
revoke all on function public.fn_backup_restore_chunk(uuid, text, int, jsonb) from public, anon;
revoke all on function public.fn_backup_restore_cancel(uuid) from public, anon;
revoke all on function public.fn_backup_restore_apply(uuid, text) from public, anon;
grant execute on function public.fn_backup_export(text) to authenticated;
grant execute on function public.fn_backup_restore_chunk(uuid, text, int, jsonb) to authenticated;
grant execute on function public.fn_backup_restore_cancel(uuid) to authenticated;
grant execute on function public.fn_backup_restore_apply(uuid, text) to authenticated;


-- ###################### 18) 20260101001700_patch_17_security_audit.sql ######################
-- ═══════════════════════════════════════════════════════════════════════════
-- patch_17: عزل الفروع، توثيق الفاعل، سجل تدقيق شامل مع IP، وتتبع أجهزة الدخول
-- ═══════════════════════════════════════════════════════════════════════════

-- ───────────── 1) عزل الفروع ─────────────
-- أرصدة الفروع: كل مستخدم يرى فرعه (وأكشاكه) فقط، والإدارة ترى الكل
create or replace view public.v_branch_balance with (security_invoker = true) as
select b.id as branch_id, b.name as branch_name,
       coalesce(sum(l.debit), 0) as goods_received,
       coalesce(sum(l.credit), 0) as settled,
       coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0) as balance
  from public.branches b
  left join public.branch_ledger l on l.branch_id = b.id
 where b.type = 'branch' and public.can_access_branch(b.id)
 group by b.id, b.name;

-- ───────────── 2) قراءة بيانات الطلب (IP، الجهاز، المتصفح) ─────────────
create or replace function public.internal_request_header(p_name text)
returns text language plpgsql stable set search_path = public as $$
declare h text := current_setting('request.headers', true);
begin
  if h is null or h = '' then return null; end if;
  return nullif(h::json ->> lower(p_name), '');
exception when others then return null;  -- لا يجوز أن يعطّل خطأ في الترويسة أي عملية
end $$;

create or replace function public.internal_request_ip()
returns inet language plpgsql stable set search_path = public as $$
declare v text;
begin
  v := coalesce(public.internal_request_header('cf-connecting-ip'),
                split_part(public.internal_request_header('x-forwarded-for'), ',', 1),
                public.internal_request_header('x-real-ip'));
  return nullif(trim(v), '')::inet;
exception when others then return null;
end $$;

-- ───────────── 3) الفاعل الحقيقي: لا يمكن انتحال created_by / approved_by من الواجهة ─────────────
create or replace function public.trg_force_actor()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); j jsonb := to_jsonb(new); o jsonb;
begin
  if v_uid is null then return new; end if;  -- خدمات النظام (service_role) والمهام الداخلية
  if tg_op = 'INSERT' then
    if j ? 'created_by' then new := jsonb_populate_record(new, jsonb_build_object('created_by', v_uid)); end if;
    if j ? 'approved_by' and (j ->> 'approved_by') is not null then new := jsonb_populate_record(new, jsonb_build_object('approved_by', v_uid)); end if;
  else
    o := to_jsonb(old);
    if j ? 'created_by' and (j -> 'created_by') is distinct from (o -> 'created_by') then
      new := jsonb_populate_record(new, jsonb_build_object('created_by', o -> 'created_by'));
    end if;
    if j ? 'approved_by' and (j -> 'approved_by') is distinct from (o -> 'approved_by') and (j ->> 'approved_by') is not null then
      new := jsonb_populate_record(new, jsonb_build_object('approved_by', v_uid));
    end if;
  end if;
  return new;
end $$;

do $$ declare r record;
begin
  for r in
    select distinct c.table_name from information_schema.columns c
      join pg_tables t on t.schemaname = 'public' and t.tablename = c.table_name
     where c.table_schema = 'public' and c.column_name in ('created_by', 'approved_by')
       and c.table_name not in ('backup_restore_chunks', 'audit_logs')
  loop
    execute format('drop trigger if exists force_actor on public.%I', r.table_name);
    execute format('create trigger force_actor before insert or update on public.%I for each row execute function public.trg_force_actor()', r.table_name);
  end loop;
end $$;

-- ───────────── 4) سجل التدقيق الشامل ─────────────
alter table public.audit_logs add column if not exists user_name  text;
alter table public.audit_logs add column if not exists role_code  text;
alter table public.audit_logs add column if not exists branch_id  uuid;
alter table public.audit_logs add column if not exists device_id  text;
alter table public.audit_logs add column if not exists user_agent text;
alter table public.audit_logs add column if not exists summary    text;
create index if not exists idx_audit_module_date on public.audit_logs (module, created_at desc);
create index if not exists idx_audit_branch_date on public.audit_logs (branch_id, created_at desc);
create index if not exists idx_audit_ip on public.audit_logs (ip_address) where ip_address is not null;

-- تسجيل حدث بكامل السياق (المستخدم، دوره، فرعه، IP، الجهاز)
create or replace function public.internal_audit(p_module text, p_action text, p_table text, p_record uuid,
                                                 p_old jsonb, p_new jsonb, p_summary text default null, p_branch uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_name text; v_role text; v_branch uuid;
begin
  select p.full_name, r.code, p.branch_id into v_name, v_role, v_branch
    from public.profiles p left join public.roles r on r.id = p.role_id where p.id = auth.uid();
  insert into public.audit_logs (user_id, user_name, role_code, branch_id, module, action, table_name, record_id,
                                 old_data, new_data, ip_address, device_id, user_agent, summary)
  values (auth.uid(), v_name, v_role,
          coalesce(p_branch, nullif(coalesce(p_new ->> 'branch_id', p_old ->> 'branch_id'), '')::uuid, v_branch),
          p_module, p_action, p_table, p_record, p_old, p_new, public.internal_request_ip(),
          left(public.internal_request_header('x-device-id'), 80), left(public.internal_request_header('user-agent'), 300),
          left(p_summary, 300));
end $$;

create or replace function public.trg_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end;
  v_id text;
begin
  if tg_op = 'UPDATE' and v_old - 'updated_at' = v_new - 'updated_at' then return new; end if;
  v_id := coalesce(v_new ->> 'id', v_old ->> 'id');
  perform public.internal_audit(coalesce(tg_argv[0], tg_table_name), lower(tg_op), tg_table_name,
    case when v_id ~ '^[0-9a-f-]{36}$' then v_id::uuid end,
    -- تحديث: نحفظ الحقول المتغيرة فقط في old_data لتقليل الحجم
    case when tg_op = 'UPDATE' then (select coalesce(jsonb_object_agg(k, v_old -> k), '{}') from jsonb_object_keys(v_old) k where v_old -> k is distinct from v_new -> k) else v_old end,
    v_new,
    case when v_id is not null and v_id !~ '^[0-9a-f-]{36}$' then 'id=' || v_id end);
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

-- ربط التدقيق بكل الجداول (عدا السجلات المشتقة/الضخمة التي تُسجَّل عبر مستنداتها الأصلية)
do $$ declare r record; v_mod text;
begin
  for r in
    select c.relname::text as t from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
       and c.relname not in ('audit_logs','notifications','backup_restore_chunks','document_sequences','stock_balances',
                             'stock_movements','stock_layer_moves','batch_moves','journal_lines','login_events','user_devices')
       and not exists (select 1 from pg_trigger g join pg_proc f on f.oid = g.tgfoid where g.tgrelid = c.oid and f.proname = 'trg_audit')
  loop
    v_mod := case
      when r.t like 'sales_order%' then 'sales_orders' when r.t like 'purchase_order%' then 'purchase_orders'
      when r.t like 'sales_%' or r.t in ('exchange_items') then 'sales' when r.t like 'purchase_%' or r.t like 'supplier_%' then 'purchases'
      when r.t like 'stock_%' or r.t like 'product_%' or r.t in ('categories','units') then 'inventory'
      when r.t in ('journal_entries','bank_recon_lines','asset_depreciation','tax_rates','payment_methods','expense_categories','income_types') then 'accounting'
      when r.t in ('branch_ledger','branches','company_profile') then 'branches'
      when r.t in ('cash_transactions','customer_payments') then 'cashbox'
      when r.t in ('commissions','payroll_periods') then 'payroll'
      when r.t in ('permissions','approval_requests','backup_log') then 'settings'
      else r.t end;
    execute format('create trigger audit after insert or update or delete on public.%I for each row execute function public.trg_audit(%L)', r.t, v_mod);
  end loop;
end $$;

-- ───────────── 5) أجهزة الدخول وسجل الدخول ─────────────
create table if not exists public.user_devices (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  device_id   text not null,
  label       text,
  platform    text,
  user_agent  text,
  first_ip    inet,
  last_ip     inet,
  first_seen  timestamptz not null default now(),
  last_seen   timestamptz not null default now(),
  status      text not null default 'trusted' check (status in ('trusted','pending','blocked')),
  decided_by  uuid,
  decided_at  timestamptz,
  note        text,
  unique (user_id, device_id)
);
create table if not exists public.login_events (
  id          bigint generated always as identity primary key,
  user_id     uuid references public.profiles(id) on delete set null,
  device_id   text,
  ip          inet,
  user_agent  text,
  platform    text,
  event       text not null check (event in ('login','resume','logout','pending','blocked','denied')),
  new_device  boolean not null default false,
  created_at  timestamptz not null default now()
);
create index if not exists idx_user_devices_status on public.user_devices (status, last_seen desc);
create index if not exists idx_login_events_user on public.login_events (user_id, created_at desc);
create index if not exists idx_login_events_date on public.login_events (created_at desc);

alter table public.user_devices enable row level security;
alter table public.login_events enable row level security;
drop policy if exists sel on public.user_devices;
drop policy if exists sel on public.login_events;
create policy sel on public.user_devices for select to authenticated
  using (user_id = (select auth.uid()) or ((select public.has_permission('users','view')) and (select public.sees_all_branches())));
create policy sel on public.login_events for select to authenticated
  using (user_id = (select auth.uid()) or ((select public.has_permission('audit','view')) and (select public.sees_all_branches())));

insert into public.settings (key, value, branch_id)
select 'security.new_device_policy', '{"value":"alert"}'::jsonb, null
where not exists (select 1 from public.settings where key = 'security.new_device_policy' and branch_id is null);

create or replace function public.internal_device_policy()
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select value ->> 'value' from public.settings where key = 'security.new_device_policy' and branch_id is null), 'alert')
$$;

-- هل الجهاز الحالي مسموح؟ المحظور مرفوض دائماً، وفي وضع «موافقة الإدارة» يُشترط جهاز معتمد (عدا مدير النظام)
create or replace function public.internal_device_ok()
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then true
    when exists (select 1 from public.user_devices d where d.user_id = auth.uid()
                  and d.device_id = public.internal_request_header('x-device-id') and d.status = 'blocked') then false
    when public.is_super_admin() then true
    when public.internal_device_policy() <> 'approve' then true
    else exists (select 1 from public.user_devices d where d.user_id = auth.uid()
                  and d.device_id = public.internal_request_header('x-device-id') and d.status = 'trusted')
  end
$$;

-- كل الصلاحيات تمر من هنا: جهاز محظور/غير معتمد = لا صلاحيات
create or replace function public.has_permission(p_module text, p_action text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.internal_device_ok() and (public.is_super_admin() or exists (
    select 1
    from public.profiles p
    join public.role_permissions rp on rp.role_id = p.role_id
    join public.permissions pm on pm.id = rp.permission_id
    where p.id = auth.uid() and p.is_active and pm.module = p_module and pm.action = p_action))
$$;

-- يُستدعى عند الدخول وعند فتح التطبيق: يسجل IP والجهاز وينبّه الإدارة عند جهاز جديد
create or replace function public.fn_register_session(p_device_id text, p_platform text default null, p_label text default null, p_event text default 'login')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid(); v_ip inet := public.internal_request_ip(); v_ua text := left(public.internal_request_header('user-agent'), 300);
  d public.user_devices%rowtype; v_new boolean := false; v_name text; v_branch uuid; v_bname text; v_last timestamptz; v_last_ip inet;
  v_admin boolean := public.is_super_admin(); v_policy text := public.internal_device_policy(); v_event text;
begin
  if v_uid is null then raise exception 'FORBIDDEN'; end if;
  if coalesce(trim(p_device_id), '') = '' or length(p_device_id) > 80 then raise exception 'INVALID_DEVICE'; end if;
  select p.full_name, p.branch_id, b.name into v_name, v_branch, v_bname
    from public.profiles p left join public.branches b on b.id = p.branch_id where p.id = v_uid;

  select * into d from public.user_devices where user_id = v_uid and device_id = p_device_id for update;
  if not found then
    v_new := true;
    insert into public.user_devices (user_id, device_id, label, platform, user_agent, first_ip, last_ip, status)
    values (v_uid, p_device_id, left(p_label, 120), left(p_platform, 40), v_ua, v_ip, v_ip,
            case when v_policy = 'approve' and not v_admin then 'pending' else 'trusted' end)
    returning * into d;
    -- تنبيه الإدارة العامة ومدير النظام
    insert into public.notifications (role_id, type, title, body, ref_table, ref_id)
    select r.id, 'security', 'دخول من جهاز جديد',
           format('%s (%s) سجّل الدخول من جهاز غير معروف: %s — IP %s%s', coalesce(v_name, '؟'), coalesce(v_bname, '—'),
                  coalesce(p_label, p_platform, 'غير محدد'), coalesce(host(v_ip), 'غير معروف'),
                  case when d.status = 'pending' then ' — بانتظار موافقتكم' else '' end),
           'user_devices', d.id
      from public.roles r where r.code in ('super_admin', 'head_office');
  else
    select created_at, ip into v_last, v_last_ip from public.login_events
     where user_id = v_uid and device_id = p_device_id order by created_at desc limit 1;
    update public.user_devices set last_seen = now(), last_ip = coalesce(v_ip, last_ip), user_agent = coalesce(v_ua, user_agent),
           label = coalesce(left(p_label, 120), label), platform = coalesce(left(p_platform, 40), platform)
     where id = d.id returning * into d;
  end if;

  v_event := case when d.status = 'blocked' then 'blocked' when d.status = 'pending' then 'pending'
                  when p_event in ('login','resume','logout') then p_event else 'login' end;
  -- فتح التطبيق المتكرر يُسجَّل فقط إن تغيّر IP أو مضى نصف ساعة
  if v_new or v_event <> 'resume' or v_last is null or v_last < now() - interval '30 minutes' or v_last_ip is distinct from v_ip then
    insert into public.login_events (user_id, device_id, ip, user_agent, platform, event, new_device)
    values (v_uid, p_device_id, v_ip, v_ua, left(p_platform, 40), v_event, v_new);
    perform public.internal_audit('security', v_event, 'user_devices', d.id, null,
      jsonb_build_object('device', p_label, 'platform', p_platform, 'status', d.status, 'new_device', v_new),
      case when v_new then 'جهاز جديد' end, v_branch);
  end if;
  if v_event = 'login' then update public.profiles set last_login_at = now() where id = v_uid; end if;

  return jsonb_build_object('status', d.status, 'new_device', v_new, 'ip', host(v_ip), 'device_row', d.id);
end $$;

create or replace function public.fn_set_device_status(p_id uuid, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare d public.user_devices%rowtype;
begin
  if not (public.has_permission('users', 'update') and public.sees_all_branches()) then raise exception 'FORBIDDEN'; end if;
  if p_status not in ('trusted', 'blocked', 'pending') then raise exception 'INVALID_STATUS'; end if;
  select * into d from public.user_devices where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if p_status = 'blocked' and d.user_id = auth.uid() and d.device_id = public.internal_request_header('x-device-id') then
    raise exception 'CANNOT_BLOCK_SELF';
  end if;
  update public.user_devices set status = p_status, decided_by = auth.uid(), decided_at = now(), note = coalesce(p_note, note) where id = p_id;
  perform public.internal_audit('security', 'device_' || p_status, 'user_devices', p_id,
    jsonb_build_object('status', d.status), jsonb_build_object('status', p_status, 'user_id', d.user_id, 'note', p_note));
  insert into public.notifications (user_id, type, title, body, ref_table, ref_id)
  values (d.user_id, 'security', case p_status when 'trusted' then 'تم اعتماد جهازك' when 'blocked' then 'تم حظر جهاز من حسابك' else 'جهازك بانتظار المراجعة' end,
          coalesce(d.label, d.platform, 'جهاز') || coalesce(' — ' || p_note, ''), 'user_devices', p_id);
end $$;

-- أحداث من الواجهة لا تمر عبر جدول (خروج، طباعة، تصدير، نسخ احتياطي...)
create or replace function public.fn_log_event(p_action text, p_module text default 'app', p_summary text default null, p_detail jsonb default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  if p_action not in ('logout','print','export','backup','restore','view_report','password_change','failed_action') then raise exception 'INVALID_EVENT'; end if;
  perform public.internal_audit(left(p_module, 40), p_action, null, null, null, p_detail, p_summary);
  if p_action = 'logout' then
    insert into public.login_events (user_id, device_id, ip, user_agent, event)
    values (auth.uid(), left(public.internal_request_header('x-device-id'), 80), public.internal_request_ip(),
            left(public.internal_request_header('user-agent'), 300), 'logout');
  end if;
end $$;

-- ───────────── 6) الصلاحيات التنفيذية ─────────────
revoke all on function public.internal_request_header(text) from public, anon, authenticated;
revoke all on function public.internal_request_ip() from public, anon, authenticated;
revoke all on function public.internal_audit(text, text, text, uuid, jsonb, jsonb, text, uuid) from public, anon, authenticated;
revoke all on function public.internal_device_policy() from public, anon, authenticated;
revoke all on function public.internal_device_ok() from public, anon, authenticated;
revoke all on function public.trg_force_actor() from public, anon, authenticated;
revoke all on function public.fn_register_session(text, text, text, text) from public, anon;
revoke all on function public.fn_set_device_status(uuid, text, text) from public, anon;
revoke all on function public.fn_log_event(text, text, text, jsonb) from public, anon;
grant execute on function public.fn_register_session(text, text, text, text) to authenticated;
grant execute on function public.fn_set_device_status(uuid, text, text) to authenticated;
grant execute on function public.fn_log_event(text, text, text, jsonb) to authenticated;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin alter publication supabase_realtime add table public.user_devices; exception when duplicate_object then null; end;
  end if;
end $$;


-- ###################### 19) 20260101001800_patch_18_settlement_guard.sql ######################
-- ═══════════════════════════════════════════════════════════════════════════
-- patch_18: تسويات الفروع — الاعتماد لصاحب صلاحية الاعتماد فقط (كان يمكن إدراج تسوية «معتمدة» مباشرة)
--           + دليل أسماء المستخدمين لعرض «بواسطة / اعتمدها» في الشاشات
-- ═══════════════════════════════════════════════════════════════════════════
drop policy if exists ins on public.branch_settlements;
drop policy if exists upd on public.branch_settlements;
create policy ins on public.branch_settlements for insert to authenticated
  with check ((select public.has_permission('branch_accounts','create')) and public.can_access_branch(branch_id)
              and (status = 'pending' or (select public.has_permission('branch_accounts','approve'))));
create policy upd on public.branch_settlements for update to authenticated
  using (((select public.has_permission('branch_accounts','update')) or (select public.has_permission('branch_accounts','approve')))
         and public.can_access_branch(branch_id) and status = 'pending')
  with check (public.can_access_branch(branch_id)
              and (status = 'pending' or (select public.has_permission('branch_accounts','approve'))));

-- من فعل ماذا: أسماء المستخدمين وأدوارهم فقط (بدون أي بيانات أخرى)
create or replace function public.fn_user_names()
returns table (id uuid, full_name text, role_name text)
language sql stable security definer set search_path = public as $$
  select p.id, p.full_name, r.name from public.profiles p left join public.roles r on r.id = p.role_id
   where auth.uid() is not null
$$;
revoke all on function public.fn_user_names() from public, anon;
grant execute on function public.fn_user_names() to authenticated;

-- الاعتماد يُختم تلقائياً باسم من اعتمد ووقته (approved_by / approved_at) عند تحوّل الحالة إلى معتمد
create or replace function public.trg_force_actor()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); j jsonb := to_jsonb(new); o jsonb; v_set jsonb := '{}'::jsonb;
begin
  if v_uid is null then return new; end if;
  if tg_op = 'INSERT' then
    if j ? 'created_by' then v_set := v_set || jsonb_build_object('created_by', v_uid); end if;
    if j ? 'approved_by' and ((j ->> 'approved_by') is not null or (j ->> 'status') in ('approved','posted')) then
      v_set := v_set || jsonb_build_object('approved_by', v_uid);
      if j ? 'approved_at' then v_set := v_set || jsonb_build_object('approved_at', now()); end if;
    end if;
  else
    o := to_jsonb(old);
    if j ? 'created_by' and (j -> 'created_by') is distinct from (o -> 'created_by') then
      v_set := v_set || jsonb_build_object('created_by', o -> 'created_by');
    end if;
    if j ? 'approved_by' and (
         ((j -> 'approved_by') is distinct from (o -> 'approved_by') and (j ->> 'approved_by') is not null)
         or ((j ->> 'status') in ('approved','posted') and (o ->> 'status') is distinct from (j ->> 'status'))) then
      v_set := v_set || jsonb_build_object('approved_by', v_uid);
      if j ? 'approved_at' then v_set := v_set || jsonb_build_object('approved_at', now()); end if;
    end if;
  end if;
  if v_set <> '{}'::jsonb then new := jsonb_populate_record(new, v_set); end if;
  return new;
end $$;


-- ###################### 20) 20260101001900_patch_19_user_permissions.sql ######################
-- ═══════════════════════════════════════════════════════════════════════════
-- patch_19: صلاحيات خاصة لكل مستخدم فوق صلاحيات دوره
--   grant: صلاحية إضافية لهذا المستخدم فقط   deny: سحب صلاحية يملكها دوره (المنع يغلب دائماً)
-- ═══════════════════════════════════════════════════════════════════════════
create table if not exists public.user_permissions (
  user_id       uuid not null references public.profiles(id) on delete cascade,
  permission_id uuid not null references public.permissions(id) on delete cascade,
  effect        text not null check (effect in ('grant', 'deny')),
  note          text,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  primary key (user_id, permission_id)
);
create index if not exists idx_user_permissions_perm on public.user_permissions (permission_id);

alter table public.user_permissions enable row level security;
drop policy if exists sel on public.user_permissions;
-- المستخدم يرى استثناءاته (لبناء قائمته)، ومن يدير الأدوار يرى الجميع
create policy sel on public.user_permissions for select to authenticated
  using (user_id = (select auth.uid()) or (select public.has_permission('roles', 'view')));
-- التعديل عبر fn_set_user_permissions فقط

create or replace function public.has_permission(p_module text, p_action text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.internal_device_ok() and (public.is_super_admin() or (
    exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active)
    and not exists (
      select 1 from public.user_permissions up join public.permissions pm on pm.id = up.permission_id
       where up.user_id = auth.uid() and up.effect = 'deny' and pm.module = p_module and pm.action = p_action)
    and (exists (
      select 1 from public.profiles p
        join public.role_permissions rp on rp.role_id = p.role_id
        join public.permissions pm on pm.id = rp.permission_id
       where p.id = auth.uid() and pm.module = p_module and pm.action = p_action)
      or exists (
      select 1 from public.user_permissions up join public.permissions pm on pm.id = up.permission_id
       where up.user_id = auth.uid() and up.effect = 'grant' and pm.module = p_module and pm.action = p_action))))
$$;

-- حفظ استثناءات مستخدم دفعة واحدة: p_items = [{permission_id, effect: grant|deny|inherit}]
create or replace function public.fn_set_user_permissions(p_user uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare it jsonb; v_role text; v_pid uuid; v_eff text; v_n int := 0; v_old jsonb;
begin
  if not public.has_permission('roles', 'update') then raise exception 'FORBIDDEN'; end if;
  select r.code into v_role from public.profiles p join public.roles r on r.id = p.role_id where p.id = p_user;
  if v_role is null then raise exception 'NOT_FOUND'; end if;
  if v_role = 'super_admin' then raise exception 'SUPER_ADMIN_LOCKED'; end if;
  -- لا أحد يعدّل صلاحيات نفسه (عدا مدير النظام) حتى لا يمنح نفسه ما لم يُمنح
  if p_user = auth.uid() and not public.is_super_admin() then raise exception 'CANNOT_EDIT_SELF'; end if;
  -- منح صلاحية لا يملكها المانح نفسه ممنوع (عدا مدير النظام)
  if not public.is_super_admin() and exists (
       select 1 from jsonb_array_elements(p_items) x join public.permissions pm on pm.id = (x ->> 'permission_id')::uuid
        where x ->> 'effect' = 'grant' and not public.has_permission(pm.module, pm.action)) then
    raise exception 'CANNOT_GRANT_UNOWNED';
  end if;

  select coalesce(jsonb_object_agg(permission_id, effect), '{}') into v_old from public.user_permissions where user_id = p_user;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_pid := (it ->> 'permission_id')::uuid; v_eff := it ->> 'effect';
    if not exists (select 1 from public.permissions where id = v_pid) then raise exception 'INVALID_ITEM'; end if;
    if v_eff = 'inherit' then
      delete from public.user_permissions where user_id = p_user and permission_id = v_pid;
    elsif v_eff in ('grant', 'deny') then
      insert into public.user_permissions (user_id, permission_id, effect, note) values (p_user, v_pid, v_eff, left(it ->> 'note', 200))
      on conflict (user_id, permission_id) do update set effect = excluded.effect, note = excluded.note, created_by = auth.uid(), created_at = now();
    else raise exception 'INVALID_ITEM'; end if;
    v_n := v_n + 1;
  end loop;

  perform public.internal_audit('users', 'permissions', 'user_permissions', p_user, jsonb_build_object('overrides', v_old),
    jsonb_build_object('overrides', (select coalesce(jsonb_object_agg(permission_id, effect), '{}') from public.user_permissions where user_id = p_user)),
    format('تعديل صلاحيات خاصة (%s بند)', v_n));
  insert into public.notifications (user_id, type, title, body)
  values (p_user, 'security', 'تم تعديل صلاحياتك', 'سجّل الخروج ثم الدخول لتطبيق الصلاحيات الجديدة على القوائم');
  return jsonb_build_object('changed', v_n);
end $$;

create or replace function public.fn_user_permission_counts()
returns table (user_id uuid, grants int, denies int)
language sql stable security definer set search_path = public as $$
  select up.user_id, count(*) filter (where effect = 'grant')::int, count(*) filter (where effect = 'deny')::int
    from public.user_permissions up where public.has_permission('roles', 'view') group by up.user_id
$$;

revoke all on function public.fn_set_user_permissions(uuid, jsonb) from public, anon;
revoke all on function public.fn_user_permission_counts() from public, anon;
grant execute on function public.fn_set_user_permissions(uuid, jsonb) to authenticated;
grant execute on function public.fn_user_permission_counts() to authenticated;

drop trigger if exists force_actor on public.user_permissions;
create trigger force_actor before insert or update on public.user_permissions for each row execute function public.trg_force_actor();
