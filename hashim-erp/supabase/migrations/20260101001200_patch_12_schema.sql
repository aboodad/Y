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
