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
