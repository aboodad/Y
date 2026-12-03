-- ═══════════════════════════════════════════════════════════════════════════
-- patch_24: فصل المهام (Segregation of Duties)
--   • من يُنشئ لا يعتمد: العمليات الحساسة فوق حدّ تحدده الإدارة تذهب للاعتماد من شخص آخر
--     (مشتريات، تسوية مخزون، سند صرف، فاتورة مصروفات مورد، تحويل أموال، مصروف، تالف/تستر/مسروق)
--   • من يستلم لا يدفع: من سجّل فاتورة الشراء/المورد لا يصرف دفعتها
--   • لا يعتمد الشخص ما أنشأه: طلب البضاعة، استلام التحويل، اعتماد الجرد، الرواتب، أوامر الشراء
--   • حد خصم نقطة البيع لغير المدراء
--   • المدير العام (super_admin) معفى، وكل إعفاء يُسجَّل في سجل الاستثناءات
--   • تقرير تعارض الصلاحيات
-- آلية الاعتماد: الطلب يُتحقق منه بتنفيذ تجريبي (يُلغى) ثم يُحفظ؛ عند الاعتماد يُنفَّذ باسم المُنشئ نفسه
-- ═══════════════════════════════════════════════════════════════════════════

-- ─────────────── السياسات ───────────────
create table if not exists public.sod_policies (
  key text primary key,
  label text not null,
  kind text not null check (kind in ('approval', 'same_user', 'limit')),
  enabled boolean not null default true,
  threshold numeric(15,3) not null default 0 check (threshold >= 0),
  unit text not null default 'amount' check (unit in ('amount', 'percent', 'none')),
  approve_module text,                 -- صلاحية الاعتماد المطلوبة (module:approve)
  description text,
  sort int not null default 0,
  updated_at timestamptz not null default now(),
  updated_by uuid
);

insert into public.sod_policies (key, label, kind, threshold, unit, approve_module, description, sort) values
  ('purchase',         'فاتورة شراء',                      'approval', 2000, 'amount', 'purchases',         'فاتورة الشراء فوق الحد تحتاج اعتماد شخص آخر قبل ترحيلها', 10),
  ('stock_adjustment', 'تسوية مخزون',                      'approval', 50,   'amount', 'stock_adjustments', 'قيمة التسوية بالتكلفة', 20),
  ('loss_damage',      'تالف / تستر',                      'approval', 20,   'amount', 'damaged',           'قيمة التالف أو التستر بالتكلفة', 30),
  ('loss_theft',       'مسروق / أخرى',                     'approval', 0,    'amount', 'damaged',           'المسروق والمفقود وغيره: كل حالة تحتاج اعتماداً (الحد 0)', 31),
  ('expense',          'مصروف',                            'approval', 50,   'amount', 'expenses',          'المصروف فوق الحد يحتاج اعتماداً', 40),
  ('voucher_payment',  'سند صرف',                          'approval', 200,  'amount', 'vouchers',          'سندات الصرف فقط (القبض لا يحتاج)', 50),
  ('supplier_bill',    'فاتورة مصروفات مورد',              'approval', 500,  'amount', 'supplier_bills',    null, 60),
  ('fund_transfer',    'تحويل أموال بين الصناديق/البنوك',  'approval', 1000, 'amount', 'fund_transfers',    null, 70),
  ('receiver_pays',    'من يستلم لا يدفع',                 'same_user', 0, 'none', null, 'من سجّل فاتورة الشراء أو فاتورة المورد لا يصرف دفعتها', 100),
  ('same_request',     'من يطلب البضاعة لا يعتمد طلبه',    'same_user', 0, 'none', null, null, 110),
  ('same_transfer',    'من يصدر التحويل لا يستلمه',        'same_user', 0, 'none', null, null, 120),
  ('same_count',       'من يُنشئ الجرد لا يعتمده',         'same_user', 0, 'none', null, null, 130),
  ('same_payroll',     'من يُعِدّ الرواتب لا يعتمدها، ومن يعتمدها لا يصرفها', 'same_user', 0, 'none', null, null, 140),
  ('same_po',          'من يُنشئ أمر الشراء لا يعتمده',     'same_user', 0, 'none', null, null, 150),
  ('pos_discount',     'أقصى خصم في نقطة البيع لغير المدراء', 'limit', 10, 'percent', null, 'نسبة من إجمالي الفاتورة؛ المدير وصاحب صلاحية «تجاوز حد الخصم» مستثنى', 200)
on conflict (key) do nothing;

create table if not exists public.sod_exceptions (
  id uuid primary key default gen_random_uuid(),
  rule text not null,
  user_id uuid default auth.uid() references public.profiles(id) on delete set null,
  ref_table text,
  ref_id uuid,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists sod_exceptions_created_idx on public.sod_exceptions (created_at desc);

-- صلاحيات جديدة
insert into public.permissions (module, action)
select v.m, v.a from (values ('discounts','approve'), ('sod','view'), ('sod','update')) v(m, a)
 where not exists (select 1 from public.permissions p where p.module = v.m and p.action = v.a);
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id
  from (values ('branch_manager','discounts','approve'), ('head_office','discounts','approve'),
               ('head_office','sod','view'), ('head_office','sod','update'), ('accountant','sod','view'),
               ('branch_manager','damaged','approve')) g(role_code, m, a)
  join public.roles r on r.code = g.role_code
  join public.permissions p on p.module = g.m and p.action = g.a
 where not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.permission_id = p.id);

-- ─────────────── طلبات الاعتماد ───────────────
alter table public.approval_requests add column if not exists request_no text;
alter table public.approval_requests add column if not exists action text;
alter table public.approval_requests add column if not exists payload jsonb;
alter table public.approval_requests add column if not exists amount numeric(15,3);
alter table public.approval_requests add column if not exists branch_id uuid references public.branches(id);
alter table public.approval_requests add column if not exists summary text;
alter table public.approval_requests add column if not exists result jsonb;
create index if not exists approval_requests_status_idx on public.approval_requests (status, created_at desc);
do $$ begin
  alter table public.approval_requests add constraint approval_requests_requested_by_fkey foreign key (requested_by) references public.profiles(id) on delete set null;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.approval_requests add constraint approval_requests_approved_by_fkey foreign key (approved_by) references public.profiles(id) on delete set null;
exception when duplicate_object then null; end $$;

drop trigger if exists doc_no on public.approval_requests;
create trigger doc_no before insert on public.approval_requests for each row execute function public.trg_set_doc_no('approval', 'request_no');
drop trigger if exists audit on public.approval_requests;
create trigger audit after insert or update or delete on public.approval_requests for each row execute function public.trg_audit('sod');

-- ─────────────── الدوال المساعدة ───────────────
create or replace function public.internal_sod_bypassed()
returns boolean language sql stable as $$
  select coalesce(current_setting('app.sod_bypass', true), '') = 'on'
$$;

-- قيمة العملية بالعملة الأساسية (لمقارنتها بالحد)
create or replace function public.internal_sod_amount(p_key text, p jsonb)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare v numeric := 0; v_rate numeric := 1; v_cur text; v_branch uuid; it jsonb; v_avg numeric; v_base text := public.internal_base_currency();
begin
  if p_key = 'purchase' then
    select coalesce(sum(coalesce((e ->> 'qty')::numeric, 0) * coalesce((e ->> 'unit_cost')::numeric, 0) - coalesce((e ->> 'discount')::numeric, 0)), 0)
      into v from jsonb_array_elements(coalesce(p -> 'items', '[]'::jsonb)) e;
    v := v - coalesce((p ->> 'discount')::numeric, 0) + coalesce((p ->> 'extra_costs')::numeric, 0);
    v_cur := coalesce(nullif(p ->> 'currency_code', ''), (select currency_code from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid), v_base);
    if v_cur <> v_base then v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, current_date), 1); end if;
    return round(v * v_rate, 3);
  elsif p_key = 'stock_adjustment' then
    v_branch := nullif(p ->> 'branch_id', '')::uuid;
    for it in select * from jsonb_array_elements(coalesce(p -> 'items', '[]'::jsonb)) loop
      select avg_cost into v_avg from public.stock_balances where branch_id = v_branch and product_id = (it ->> 'product_id')::uuid;
      v := v + abs(coalesce((it ->> 'qty')::numeric, 0)) * coalesce(nullif(it ->> 'unit_cost', '')::numeric, v_avg,
                 (select cost_price from public.products where id = (it ->> 'product_id')::uuid), 0);
    end loop;
    return round(v, 3);
  elsif p_key in ('loss_damage', 'loss_theft') then
    select coalesce(avg_cost, 0) into v_avg from public.stock_balances
     where branch_id = nullif(p -> 'row' ->> 'branch_id', '')::uuid and product_id = nullif(p -> 'row' ->> 'product_id', '')::uuid;
    return round(coalesce((p -> 'row' ->> 'qty')::numeric, 0) * coalesce(v_avg, 0), 3);
  elsif p_key = 'expense' then
    return round(coalesce((p -> 'row' ->> 'amount')::numeric, 0), 3);
  elsif p_key = 'voucher_payment' then
    if p ->> 'voucher_type' <> 'payment' then return 0; end if;
    v_cur := nullif(nullif(p ->> 'currency_code', ''), v_base);
    if v_cur is not null then
      return round(coalesce((p ->> 'amount_fc')::numeric, 0) * coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, current_date), 1), 3);
    end if;
    return round(coalesce((p ->> 'amount')::numeric, 0), 3);
  elsif p_key = 'supplier_bill' then
    select coalesce(sum(coalesce((l ->> 'amount')::numeric, 0) * (1 + coalesce(nullif(l ->> 'tax_rate', '')::numeric, 0) / 100)), 0)
      into v from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) l;
    v_cur := nullif(coalesce(nullif(p ->> 'currency_code', ''), (select currency_code from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid)), v_base);
    if v_cur is not null then v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, current_date), 1); end if;
    return round(v * v_rate, 3);
  elsif p_key = 'fund_transfer' then
    v_cur := (select currency_code from public.payment_methods where id = nullif(p ->> 'from_method_id', '')::uuid);
    if v_cur is not null and v_cur <> v_base then v_rate := coalesce(nullif(p ->> 'rate_from', '')::numeric, public.fn_rate(v_cur, current_date), 1); end if;
    return round(coalesce((p ->> 'amount_from')::numeric, 0) * v_rate, 3);
  end if;
  return 0;
end $$;

create or replace function public.internal_sod_summary(p_key text, p jsonb)
returns text language plpgsql stable security definer set search_path = public as $$
declare n int;
begin
  return case p_key
    when 'purchase' then 'فاتورة شراء من ' || coalesce((select name from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid), '—')
                         || ' · ' || jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) || ' صنف'
    when 'stock_adjustment' then 'تسوية مخزون (' || case p ->> 'kind' when 'decrease' then 'نقص' else 'زيادة' end || ') · '
                         || jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) || ' صنف' || coalesce(' · ' || nullif(p ->> 'reason', ''), '')
    when 'loss_damage' then (case p -> 'row' ->> 'loss_type' when 'tester' then 'تستر: ' else 'تالف: ' end)
                         || coalesce((select name from public.products where id = nullif(p -> 'row' ->> 'product_id', '')::uuid), '') || ' × ' || coalesce(p -> 'row' ->> 'qty', '')
                         || coalesce(' · ' || nullif(p -> 'row' ->> 'reason', ''), '')
    when 'loss_theft' then (case p -> 'row' ->> 'loss_type' when 'stolen' then 'مسروق/مفقود: ' else 'صرف بضاعة: ' end)
                         || coalesce((select name from public.products where id = nullif(p -> 'row' ->> 'product_id', '')::uuid), '') || ' × ' || coalesce(p -> 'row' ->> 'qty', '')
                         || coalesce(' · ' || nullif(p -> 'row' ->> 'reason', ''), '')
    when 'expense' then 'مصروف: ' || coalesce((select name from public.expense_categories where id = nullif(p -> 'row' ->> 'category_id', '')::uuid), '')
                         || coalesce(' · ' || nullif(p -> 'row' ->> 'description', ''), '')
    when 'voucher_payment' then 'سند صرف' || coalesce(' · ' || nullif(p ->> 'description', ''), '')
    when 'supplier_bill' then 'فاتورة مورد: ' || coalesce((select name from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid), '—')
    when 'fund_transfer' then 'تحويل أموال' || coalesce(' · ' || nullif(p ->> 'note', ''), '')
    else p_key end;
exception when others then
  return p_key;
end $$;

-- البوابة: تُستدعى في بداية الدالة الحساسة. تُعيد null للمتابعة، أو بيانات طلب الاعتماد
create or replace function public.internal_sod_gate(p_key text, p_action text, p jsonb, p_branch uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pol public.sod_policies%rowtype; v_amt numeric; v_id uuid; v_no text; v_br text;
begin
  if public.internal_sod_bypassed() or auth.uid() is null then return null; end if;
  select * into pol from public.sod_policies where key = p_key;
  if not found or not pol.enabled or pol.kind <> 'approval' then return null; end if;
  if public.is_super_admin() then return null; end if;          -- المالك معفى
  v_amt := public.internal_sod_amount(p_key, p);
  if v_amt <= 0 and pol.threshold > 0 then return null; end if;
  if v_amt <= pol.threshold and not (pol.threshold = 0 and v_amt >= 0) then return null; end if;

  -- تنفيذ تجريبي للتحقق من صحة العملية الآن (صلاحيات، أرصدة، فترة مالية...) ثم إلغاؤه
  begin
    perform set_config('app.sod_bypass', 'on', true);
    execute format('select public.%I($1)', p_action) using p;
    raise exception 'SOD_DRYRUN_OK';
  exception when others then
    perform set_config('app.sod_bypass', '', true);
    if sqlerrm <> 'SOD_DRYRUN_OK' then raise; end if;
  end;

  insert into public.approval_requests (module, action, payload, amount, branch_id, summary, status)
  values (p_key, p_action, p, v_amt, p_branch, public.internal_sod_summary(p_key, p), 'pending')
  returning id, request_no into v_id, v_no;

  select name into v_br from public.branches where id = p_branch;
  perform public.internal_notify('approval_pending', 'طلب اعتماد ' || v_no || ': ' || pol.label,
    coalesce(v_br || ' · ', '') || 'القيمة ' || v_amt || ' — بانتظار اعتمادك', 'approval_requests', v_id, p_branch, array['branch_manager']);
  perform public.internal_notify('approval_pending', 'طلب اعتماد ' || v_no || ': ' || pol.label,
    coalesce(v_br || ' · ', '') || 'القيمة ' || v_amt || ' — بانتظار اعتمادك', 'approval_requests', v_id, null,
    array['head_office', 'accountant', 'warehouse_manager', 'super_admin']);
  return jsonb_build_object('pending_approval', true, 'approval_id', v_id, 'request_no', v_no, 'amount', v_amt, 'threshold', pol.threshold, 'label', pol.label);
end $$;

-- قواعد «لا يعتمد الشخص ما أنشأه»: المدير العام معفى مع تسجيل الاستثناء
create or replace function public.internal_sod_check(p_rule text, p_creator uuid, p_ref_table text, p_ref_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or p_creator is null or p_creator <> auth.uid() or public.internal_sod_bypassed() then return; end if;
  if not coalesce((select enabled from public.sod_policies where key = p_rule), false) then return; end if;
  if public.is_super_admin() then
    insert into public.sod_exceptions (rule, ref_table, ref_id, note) values (p_rule, p_ref_table, p_ref_id, 'المدير العام نفّذ المرحلتين بنفسه');
    return;
  end if;
  raise exception 'SOD_SAME_USER: %', coalesce((select label from public.sod_policies where key = p_rule), p_rule);
end $$;

-- ─────────────── إضافة البوابة للدوال الحساسة (في بدايتها بعد فحص الصلاحية) ───────────────
do $$
declare r record; v_def text;
begin
  for r in select * from (values
      ('fn_post_purchase', 'purchase', 'v_branch'),
      ('fn_post_stock_adjustment', 'stock_adjustment', 'v_branch'),
      ('fn_create_voucher', 'voucher_payment', 'v_branch'),
      ('fn_create_supplier_bill', 'supplier_bill', 'v_branch'),
      ('fn_create_fund_transfer', 'fund_transfer', 'v_fb')) v(fn, k, br)
  loop
    v_def := pg_get_functiondef(('public.' || r.fn || '(jsonb)')::regprocedure);
    continue when v_def like '%internal_sod_gate%';
    v_def := regexp_replace(v_def, '\ndeclare\n', E'\ndeclare\n  v__sod jsonb;\n');
    v_def := regexp_replace(v_def, '(has_permission\([^\n]*\n)',
      '\1  v__sod := public.internal_sod_gate(' || quote_literal(r.k) || ', ' || quote_literal(r.fn) || ', p, ' || r.br || ');'
      || chr(10) || '  if v__sod is not null then return v__sod; end if;' || chr(10));
    if v_def not like '%internal_sod_gate%' then raise exception 'SOD gate injection failed for %', r.fn; end if;
    execute v_def;
  end loop;
end $$;

-- ─────────────── المصروف والتالف: إدخال عبر دالة تمر بالبوابة ───────────────
create or replace function public.fn_sod_insert(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_kind text := p ->> 'kind'; r jsonb := coalesce(p -> 'row', '{}'::jsonb);
  v_tbl text; v_perm text; v_key text; v_allowed text[]; v_cols text; v_vals text; v_id uuid; v__sod jsonb;
  v_branch uuid := nullif(r ->> 'branch_id', '')::uuid;
begin
  if v_kind = 'expense' then
    v_tbl := 'expenses'; v_perm := 'expenses'; v_key := 'expense';
    v_allowed := array['branch_id','category_id','amount','expense_date','payment_method_id','description','attachment_url','responsible_employee_id','cost_center_id','shift_id'];
  elsif v_kind = 'loss' then
    v_tbl := 'damaged_items'; v_perm := 'damaged';
    v_key := case when r ->> 'loss_type' in ('stolen', 'other') then 'loss_theft' else 'loss_damage' end;
    v_allowed := array['branch_id','product_id','qty','reason','loss_type','damaged_at'];
  else
    raise exception 'INVALID_ITEM';
  end if;
  if not public.has_permission(v_perm, 'create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;

  v__sod := public.internal_sod_gate(v_key, 'fn_sod_insert', p, v_branch);
  if v__sod is not null then return v__sod; end if;

  select string_agg(quote_ident(c.column_name), ', ' order by c.ordinal_position),
         string_agg(format('($1 ->> %L)::%s', c.column_name, c.udt_name), ', ' order by c.ordinal_position)
    into v_cols, v_vals
    from information_schema.columns c
   where c.table_schema = 'public' and c.table_name = v_tbl and c.column_name = any (v_allowed) and r ? c.column_name;
  perform set_config('app.sod_bypass', 'on', true);
  execute format('insert into public.%I (%s) values (%s) returning id', v_tbl, v_cols, v_vals) into v_id using r;
  perform set_config('app.sod_bypass', '', true);
  return jsonb_build_object('id', v_id);
end $$;

-- منع تجاوز البوابة بالإدخال المباشر
create or replace function public.trg_sod_direct_insert()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_key text; pol public.sod_policies%rowtype; v_amt numeric; v_avg numeric;
begin
  if public.internal_sod_bypassed() or auth.uid() is null or public.is_super_admin() then return new; end if;
  if tg_table_name = 'damaged_items' then
    if new.source_type <> 'manual' then return new; end if;
    v_key := case when new.loss_type in ('stolen', 'other') then 'loss_theft' else 'loss_damage' end;
    select coalesce(avg_cost, 0) into v_avg from public.stock_balances where branch_id = new.branch_id and product_id = new.product_id;
    v_amt := new.qty * coalesce(v_avg, 0);
  else
    if new.payroll_id is not null then return new; end if;
    v_key := 'expense'; v_amt := new.amount;
  end if;
  select * into pol from public.sod_policies where key = v_key;
  if found and pol.enabled and (v_amt > pol.threshold or pol.threshold = 0) then
    raise exception 'SOD_APPROVAL_REQUIRED';
  end if;
  return new;
end $$;
drop trigger if exists sod_direct on public.damaged_items;
create trigger sod_direct before insert on public.damaged_items for each row execute function public.trg_sod_direct_insert();
drop trigger if exists sod_direct on public.expenses;
create trigger sod_direct before insert on public.expenses for each row execute function public.trg_sod_direct_insert();

-- ─────────────── الاعتماد / الرفض / السحب ───────────────
create or replace function public.fn_approval_decide(p_id uuid, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.approval_requests%rowtype; pol public.sod_policies%rowtype; v_res jsonb; v_prev text; v_me uuid := auth.uid();
begin
  select * into a from public.approval_requests where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if a.status <> 'pending' then raise exception 'INVALID_STATUS: %', a.status; end if;
  select * into pol from public.sod_policies where key = a.module;
  if not public.has_permission(coalesce(pol.approve_module, 'settings'), 'approve') then raise exception 'FORBIDDEN'; end if;
  if a.branch_id is not null and not public.can_access_branch(a.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if a.requested_by = v_me then raise exception 'SOD_SAME_USER: %', 'لا يمكنك اعتماد طلبك'; end if;

  if p_approve then
    -- التنفيذ باسم مُنشئ الطلب (يبقى هو «المُنشئ» في المستند وسجل التدقيق)، ثم العودة لهوية المعتمد
    v_prev := coalesce(current_setting('request.jwt.claim.sub', true), '');
    perform set_config('request.jwt.claim.sub', a.requested_by::text, true);
    perform set_config('app.sod_bypass', 'on', true);
    execute format('select public.%I($1)', a.action) into v_res using a.payload;
    perform set_config('app.sod_bypass', '', true);
    perform set_config('request.jwt.claim.sub', v_prev, true);
    update public.approval_requests set status = 'approved', approved_by = v_me, decided_at = now(), note = nullif(p_note, ''), result = v_res
     where id = p_id;
  else
    update public.approval_requests set status = 'rejected', approved_by = v_me, decided_at = now(), note = nullif(p_note, '') where id = p_id;
  end if;

  insert into public.notifications (type, title, body, ref_table, ref_id, user_id)
  values ('approval_decided', (case when p_approve then 'تم اعتماد طلبك ' else 'رُفض طلبك ' end) || a.request_no,
          coalesce(a.summary, '') || coalesce(' · ' || nullif(p_note, ''), ''), 'approval_requests', a.id, a.requested_by);
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end, 'result', v_res);
end $$;

create or replace function public.fn_approval_withdraw(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.approval_requests set status = 'rejected', decided_at = now(), note = 'سحبه مُنشئ الطلب'
   where id = p_id and requested_by = auth.uid() and status = 'pending';
  if not found then raise exception 'NOT_FOUND'; end if;
end $$;

create or replace function public.fn_set_sod_policy(p_key text, p_enabled boolean, p_threshold numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.has_permission('sod', 'update') or not public.sees_all_branches() then raise exception 'FORBIDDEN'; end if;
  if p_threshold is null or p_threshold < 0 then raise exception 'INVALID_AMOUNT'; end if;
  update public.sod_policies set enabled = coalesce(p_enabled, enabled), threshold = p_threshold, updated_at = now(), updated_by = auth.uid()
   where key = p_key;
  if not found then raise exception 'NOT_FOUND'; end if;
  perform public.internal_audit('sod', 'update', 'sod_policies', null, null,
    jsonb_build_object('key', p_key, 'enabled', p_enabled, 'threshold', p_threshold));
end $$;

-- ─────────────── «لا يعتمد ما أنشأه» على مراحل سير العمل ───────────────
create or replace function public.trg_sod_workflow()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'stock_requests' then
    if new.status in ('approved', 'partially_approved', 'rejected') and old.status in ('new', 'under_review') then
      perform public.internal_sod_check('same_request', old.created_by, 'stock_requests', new.id);
    end if;
  elsif tg_table_name = 'stock_transfers' then
    if new.status in ('received', 'has_difference') and old.status not in ('received', 'has_difference') then
      perform public.internal_sod_check('same_transfer', coalesce(old.issued_by, old.created_by), 'stock_transfers', new.id);
    end if;
  elsif tg_table_name = 'stock_counts' then
    if new.status = 'approved' and old.status <> 'approved' then
      perform public.internal_sod_check('same_count', old.created_by, 'stock_counts', new.id);
    end if;
  elsif tg_table_name = 'payrolls' then
    if new.status = 'approved' and old.status <> 'approved' then
      perform public.internal_sod_check('same_payroll', old.created_by, 'payrolls', new.id);
    elsif new.status = 'paid' and old.status <> 'paid' then
      perform public.internal_sod_check('same_payroll', old.approved_by, 'payrolls', new.id);
    end if;
  elsif tg_table_name = 'purchase_orders' then
    if new.approved_by is not null and new.approved_by is distinct from old.approved_by then
      perform public.internal_sod_check('same_po', old.created_by, 'purchase_orders', new.id);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists sod_workflow on public.stock_requests;
create trigger sod_workflow before update on public.stock_requests for each row execute function public.trg_sod_workflow();
drop trigger if exists sod_workflow on public.stock_transfers;
create trigger sod_workflow before update on public.stock_transfers for each row execute function public.trg_sod_workflow();
drop trigger if exists sod_workflow on public.stock_counts;
create trigger sod_workflow before update on public.stock_counts for each row execute function public.trg_sod_workflow();
drop trigger if exists sod_workflow on public.payrolls;
create trigger sod_workflow before update on public.payrolls for each row execute function public.trg_sod_workflow();
drop trigger if exists sod_workflow on public.purchase_orders;
create trigger sod_workflow before update on public.purchase_orders for each row execute function public.trg_sod_workflow();

-- من يستلم لا يدفع: صرف دفعة لفاتورة شراء/مورد سجّلها نفس المستخدم
create or replace function public.trg_sod_receiver_pays()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.voucher_type = 'payment' then
    if new.purchase_invoice_id is not null then
      perform public.internal_sod_check('receiver_pays', (select created_by from public.purchase_invoices where id = new.purchase_invoice_id), 'purchase_invoices', new.purchase_invoice_id);
    end if;
    if new.supplier_bill_id is not null then
      perform public.internal_sod_check('receiver_pays', (select created_by from public.supplier_bills where id = new.supplier_bill_id), 'supplier_bills', new.supplier_bill_id);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists sod_receiver_pays on public.vouchers;
create trigger sod_receiver_pays before insert on public.vouchers for each row execute function public.trg_sod_receiver_pays();

-- حد خصم نقطة البيع
create or replace function public.trg_sod_pos_discount()
returns trigger language plpgsql security definer set search_path = public as $$
declare pol public.sod_policies%rowtype; v_pct numeric;
begin
  if coalesce(new.subtotal, 0) <= 0 or coalesce(new.discount, 0) <= 0 or auth.uid() is null then return new; end if;
  if tg_op = 'UPDATE' and new.discount = old.discount and new.subtotal = old.subtotal then return new; end if;
  select * into pol from public.sod_policies where key = 'pos_discount';
  if not found or not pol.enabled then return new; end if;
  v_pct := round(new.discount / new.subtotal * 100, 2);
  if v_pct > pol.threshold and not public.has_permission('discounts', 'approve') then
    raise exception 'DISCOUNT_LIMIT: %', pol.threshold;
  end if;
  return new;
end $$;
drop trigger if exists sod_pos_discount on public.sales_invoices;
create trigger sod_pos_discount before insert or update on public.sales_invoices for each row execute function public.trg_sod_pos_discount();

-- ─────────────── تقرير تعارض الصلاحيات ───────────────
create or replace function public.internal_user_has(p_user uuid, p_module text, p_action text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p join public.roles r on r.id = p.role_id where p.id = p_user and r.code = 'super_admin')
      or (not exists (select 1 from public.user_permissions up join public.permissions pm on pm.id = up.permission_id
                       where up.user_id = p_user and up.effect = 'deny' and pm.module = p_module and pm.action = p_action)
          and (exists (select 1 from public.profiles p join public.role_permissions rp on rp.role_id = p.role_id
                         join public.permissions pm on pm.id = rp.permission_id
                        where p.id = p_user and pm.module = p_module and pm.action = p_action)
               or exists (select 1 from public.user_permissions up join public.permissions pm on pm.id = up.permission_id
                           where up.user_id = p_user and up.effect = 'grant' and pm.module = p_module and pm.action = p_action)))
$$;

create or replace function public.fn_sod_conflicts()
returns table (user_id uuid, full_name text, role_name text, branch_name text, conflict text, mitigated boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.has_permission('sod', 'view') then raise exception 'FORBIDDEN'; end if;
  return query
  select p.id, p.full_name, r.name, b.name, c.label,
         -- مخفَّف: البوابة تمنع الاعتماد الذاتي فوق الحد
         c.mitigated
    from public.profiles p
    join public.roles r on r.id = p.role_id
    left join public.branches b on b.id = p.branch_id
    cross join (values
      ('purchases','create','vouchers','create', 'يسجل فاتورة الشراء ويصرف دفعة المورد', true),
      ('supplier_bills','create','vouchers','create', 'يسجل فاتورة المورد ويصرف دفعتها', true),
      ('damaged','create','damaged','approve', 'يسجل التالف ويعتمده', true),
      ('expenses','create','expenses','approve', 'يسجل المصروف ويعتمده', true),
      ('stock_adjustments','create','stock_adjustments','approve', 'يسجل تسوية المخزون ويعتمدها', true),
      ('vouchers','create','vouchers','approve', 'يصدر سند الصرف ويعتمده', true),
      ('purchases','create','purchases','approve', 'يسجل الشراء ويعتمده', true),
      ('requests','create','requests','approve', 'يطلب البضاعة ويعتمد الطلب', true),
      ('payroll','create','payroll','approve', 'يُعدّ الرواتب ويعتمدها', true),
      ('users','update','audit','view', 'يدير المستخدمين ويراجع سجل التدقيق', false)
    ) c(m1, a1, m2, a2, label, mitigated)
   where p.is_active and r.code <> 'super_admin'
     and public.internal_user_has(p.id, c.m1, c.a1) and public.internal_user_has(p.id, c.m2, c.a2)
   order by p.full_name, c.label;
end $$;

-- ─────────────── أمان الجداول ───────────────
alter table public.sod_policies enable row level security;
alter table public.sod_exceptions enable row level security;
drop policy if exists sel on public.sod_policies;
create policy sel on public.sod_policies for select using (auth.uid() is not null);
drop policy if exists sel on public.sod_exceptions;
create policy sel on public.sod_exceptions for select using ((select public.has_permission('sod', 'view')));
revoke all on public.sod_policies, public.sod_exceptions from anon, authenticated;
grant select on public.sod_policies, public.sod_exceptions to authenticated;

drop policy if exists ins on public.approval_requests;
drop policy if exists upd on public.approval_requests;
drop policy if exists sel on public.approval_requests;
create policy sel on public.approval_requests for select using (
  requested_by = auth.uid()
  or ((branch_id is null or public.can_access_branch(branch_id))
      and public.has_permission(coalesce((select s.approve_module from public.sod_policies s where s.key = module), 'settings'), 'approve')));
revoke all on public.approval_requests from anon, authenticated;
grant select on public.approval_requests to authenticated;

revoke all on function public.internal_sod_bypassed() from public, anon, authenticated;
revoke all on function public.internal_sod_amount(text, jsonb) from public, anon, authenticated;
revoke all on function public.internal_sod_summary(text, jsonb) from public, anon, authenticated;
revoke all on function public.internal_sod_gate(text, text, jsonb, uuid) from public, anon, authenticated;
revoke all on function public.internal_sod_check(text, uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.internal_user_has(uuid, text, text) from public, anon, authenticated;
revoke all on function public.trg_sod_direct_insert() from public, anon, authenticated;
revoke all on function public.trg_sod_workflow() from public, anon, authenticated;
revoke all on function public.trg_sod_receiver_pays() from public, anon, authenticated;
revoke all on function public.trg_sod_pos_discount() from public, anon, authenticated;
revoke all on function public.fn_sod_insert(jsonb) from public, anon;
revoke all on function public.fn_approval_decide(uuid, boolean, text) from public, anon;
revoke all on function public.fn_approval_withdraw(uuid) from public, anon;
revoke all on function public.fn_set_sod_policy(text, boolean, numeric) from public, anon;
revoke all on function public.fn_sod_conflicts() from public, anon;
grant execute on function public.fn_sod_insert(jsonb), public.fn_approval_decide(uuid, boolean, text), public.fn_approval_withdraw(uuid),
  public.fn_set_sod_policy(text, boolean, numeric), public.fn_sod_conflicts() to authenticated;
