-- ═══════════════════════════════════════════════════════════════════════════
-- patch_22: أجوبة أسئلة التعديلات
--   1) الوحدة «حبة» بدل «علبة»
--   2) اعتماد طلب البضاعة: يُرفض المنتج غير المتوفر في المخزن الرئيسي فقط ويُقبل المتوفر
--   3) الهدايا: 5 هدايا شهرياً لكل فرع/كشك (أي منتج)، وغير المستخدم يُرحَّل للشهر التالي
--   4) أذونات الكشك: تفتحها الإدارة الرئيسية ومدير النظام بفترة محددة، مع الفتح والإقفال
--   5) الفرع الأونلاين: كمية مخصصة له تُخصم من المخزن الرئيسي (وتُعاد إليه)
--   6) مصروفات الكشك من البضاعة: تالف / تستر / مسروق / أخرى
-- ═══════════════════════════════════════════════════════════════════════════

-- ─────────────── 0) الصلاحيات الجديدة ───────────────
insert into public.permissions (module, action)
select v.m, v.a from (values ('gifts','view'), ('gifts','create'), ('gifts','update'),
                             ('kiosk_permits','view'), ('kiosk_permits','create'), ('kiosk_permits','update'),
                             ('online_stock','view'), ('online_stock','create')) v(m, a)
 where not exists (select 1 from public.permissions p where p.module = v.m and p.action = v.a);

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id
  from (values
    ('head_office','gifts','view'), ('head_office','gifts','create'), ('head_office','gifts','update'),
    ('branch_manager','gifts','view'), ('branch_manager','gifts','create'),
    ('sales_staff','gifts','view'), ('sales_staff','gifts','create'),
    ('kiosk','gifts','view'), ('kiosk','gifts','create'),
    ('head_office','kiosk_permits','view'), ('head_office','kiosk_permits','create'), ('head_office','kiosk_permits','update'),
    ('branch_manager','kiosk_permits','view'), ('kiosk','kiosk_permits','view'),
    ('head_office','online_stock','view'), ('head_office','online_stock','create'),
    ('warehouse_manager','online_stock','view'), ('warehouse_manager','online_stock','create'),
    ('kiosk','damaged','view'), ('kiosk','damaged','create')
  ) g(role_code, m, a)
  join public.roles r on r.code = g.role_code
  join public.permissions p on p.module = g.m and p.action = g.a
 where not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.permission_id = p.id);

-- ─────────────── حسابات جديدة: تستر، مسروقات، هدايا ───────────────
insert into public.accounts (code, name, account_type, parent_id, is_system)
select v.code, v.name, 'expense', (select parent_id from public.accounts where code = '5103'), true
  from (values ('5105', 'تستر وعينات تجريبية'), ('5106', 'مسروقات وفقد بضاعة'), ('5107', 'هدايا ترويجية')) v(code, name)
 where not exists (select 1 from public.accounts a where a.code = v.code);

insert into public.account_mappings (key, label, account_id)
select v.k, v.l, a.id from (values ('tester_expense', 'تستر وعينات تجريبية', '5105'),
                                   ('theft_loss', 'مسروقات وفقد بضاعة', '5106'),
                                   ('gifts_expense', 'هدايا ترويجية', '5107')) v(k, l, code)
  join public.accounts a on a.code = v.code
 where not exists (select 1 from public.account_mappings m where m.key = v.k);

-- ─────────────── 1) الوحدة «حبة» ───────────────
do $$
declare v_habba uuid; v_piece uuid;
begin
  select id into v_habba from public.units where name = 'حبة';
  if v_habba is null then
    update public.units set name = 'حبة', abbreviation = 'حبة' where name = 'علبة' returning id into v_habba;
  end if;
  if v_habba is null then
    insert into public.units (name, abbreviation) values ('حبة', 'حبة') returning id into v_habba;
  end if;
  -- توحيد «قطعة» و«علبة» إلى «حبة»
  for v_piece in select id from public.units where name in ('قطعة', 'علبة') and id <> v_habba loop
    update public.products set unit_id = v_habba where unit_id = v_piece;
    begin
      delete from public.units where id = v_piece;
    exception when foreign_key_violation then null;
    end;
  end loop;
end $$;

-- ─────────────── 2) اعتماد طلب البضاعة حسب المتوفر ───────────────
alter table public.stock_request_items add column if not exists decision text
  check (decision in ('approved', 'partial', 'rejected'));
alter table public.stock_request_items add column if not exists qty_available numeric(14,3);

create or replace function public.fn_approve_request(p_request uuid, p_items jsonb default null)
returns text language plpgsql security definer set search_path = public as $$
declare
  r public.stock_requests%rowtype; i public.stock_request_items%rowtype;
  v_main uuid := public.internal_main_branch();
  v_want numeric; v_avail numeric; v_qty numeric; v_dec text;
  v_tot_req numeric := 0; v_tot_app numeric := 0; v_status request_status;
  v_used jsonb := '{}'::jsonb;          -- ما اعتُمد من كل منتج داخل هذا الطلب (لو تكرر المنتج)
  v_missing text[] := '{}';
begin
  if not public.has_permission('requests','approve') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.stock_requests where id = p_request for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if r.status not in ('new','under_review') then raise exception 'INVALID_STATUS: %', r.status; end if;

  for i in select * from public.stock_request_items where request_id = p_request order by created_at, id loop
    if p_items is null then
      v_want := i.qty_requested;
    else
      v_want := coalesce((select (e ->> 'qty_approved')::numeric from jsonb_array_elements(p_items) e
                           where (e ->> 'item_id')::uuid = i.id limit 1), i.qty_requested);
    end if;
    if v_want < 0 or v_want > i.qty_requested then raise exception 'INVALID_APPROVED_QTY'; end if;

    -- المتاح في المخزن الرئيسي (غير المحجوز) ناقص ما اعتُمد للمنتج نفسه في هذا الطلب
    select greatest(coalesce(sb.qty_on_hand - sb.qty_reserved, 0), 0) into v_avail
      from public.stock_balances sb where sb.branch_id = v_main and sb.product_id = i.product_id;
    v_avail := greatest(coalesce(v_avail, 0) - coalesce((v_used ->> i.product_id::text)::numeric, 0), 0);

    v_qty := least(v_want, v_avail);
    v_dec := case when v_qty <= 0 then 'rejected' when v_qty < i.qty_requested then 'partial' else 'approved' end;
    if v_avail <= 0 then
      v_missing := v_missing || (select name from public.products where id = i.product_id);
    end if;

    update public.stock_request_items
       set qty_approved = v_qty, qty_available = v_avail, decision = v_dec,
           note = case when v_avail <= 0 then 'غير متوفر في المخزن الرئيسي'
                       when v_qty < v_want then 'المتوفر ' || v_avail || ' فقط'
                       else note end
     where id = i.id;
    v_used := v_used || jsonb_build_object(i.product_id::text, coalesce((v_used ->> i.product_id::text)::numeric, 0) + v_qty);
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

  if array_length(v_missing, 1) > 0 then
    perform public.internal_notify('request_unavailable', 'منتجات غير متوفرة في طلب ' || r.request_no,
      'رُفضت لعدم توفرها: ' || array_to_string(v_missing, '، '), 'stock_requests', r.id, r.branch_id, array['branch_manager']);
  end if;
  return v_status::text;
end $$;

-- ─────────────── 3) الهدايا ───────────────
create table if not exists public.gift_quotas (
  branch_id uuid primary key references public.branches(id) on delete cascade,
  monthly_qty numeric(14,3) not null default 5 check (monthly_qty >= 0),
  start_month date not null default date_trunc('month', current_date)::date,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table if not exists public.gift_allocations (
  branch_id uuid not null references public.branches(id) on delete cascade,
  month date not null,
  qty numeric(14,3) not null check (qty >= 0),
  created_at timestamptz not null default now(),
  primary key (branch_id, month)
);
create table if not exists public.gift_issues (
  id uuid primary key default gen_random_uuid(),
  gift_no text,
  branch_id uuid not null references public.branches(id),
  product_id uuid not null references public.products(id),
  qty numeric(14,3) not null check (qty > 0),
  recipient_name text,
  recipient_phone text,
  note text,
  unit_cost numeric(14,4) not null default 0,
  issued_at timestamptz not null default now(),
  issued_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists gift_issues_branch_idx on public.gift_issues (branch_id, issued_at desc);

drop trigger if exists doc_no on public.gift_issues;
create trigger doc_no before insert on public.gift_issues for each row execute function public.trg_set_doc_no('gift', 'gift_no');
drop trigger if exists audit on public.gift_issues;
create trigger audit after insert or update or delete on public.gift_issues for each row execute function public.trg_audit('gifts');
drop trigger if exists audit on public.gift_quotas;
create trigger audit after insert or update or delete on public.gift_quotas for each row execute function public.trg_audit('gifts');
drop trigger if exists set_updated_at on public.gift_quotas;
create trigger set_updated_at before update on public.gift_quotas for each row execute function public.trg_set_updated_at();

-- حصة افتراضية 5 لكل فرع وكشك (وكل فرع جديد)
insert into public.gift_quotas (branch_id)
select b.id from public.branches b where b.type = 'branch' on conflict do nothing;

create or replace function public.trg_branch_gift_quota()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.type = 'branch' then insert into public.gift_quotas (branch_id) values (new.id) on conflict do nothing; end if;
  return new;
end $$;
drop trigger if exists gift_quota on public.branches;
create trigger gift_quota after insert on public.branches for each row execute function public.trg_branch_gift_quota();

-- يُنشئ رصيد كل شهر من بداية الحصة حتى الشهر الحالي (الرصيد غير المستخدم يبقى ويُرحَّل)
create or replace function public.internal_gift_sync(p_branch uuid)
returns void language plpgsql security definer set search_path = public as $$
declare q public.gift_quotas%rowtype;
begin
  select * into q from public.gift_quotas where branch_id = p_branch;
  if not found or not q.is_active then return; end if;
  insert into public.gift_allocations (branch_id, month, qty)
  select p_branch, m::date, q.monthly_qty
    from generate_series(q.start_month, date_trunc('month', current_date)::date, interval '1 month') m
  on conflict do nothing;
end $$;

create or replace function public.fn_gift_balance(p_branch uuid default null)
returns table (branch_id uuid, branch_name text, monthly_qty numeric, is_active boolean,
               allocated numeric, used numeric, balance numeric, used_this_month numeric, carried_over numeric)
language plpgsql security definer set search_path = public as $$
declare b record; v_month date := date_trunc('month', current_date)::date;
begin
  if not public.has_permission('gifts','view') then raise exception 'FORBIDDEN'; end if;
  for b in select br.id, br.name from public.branches br
            where br.type = 'branch' and br.is_active and public.can_access_branch(br.id)
              and (p_branch is null or br.id = p_branch)
            order by br.name loop
    perform public.internal_gift_sync(b.id);
    branch_id := b.id; branch_name := b.name;
    select q.monthly_qty, q.is_active into monthly_qty, is_active from public.gift_quotas q where q.branch_id = b.id;
    select coalesce(sum(a.qty), 0) into allocated from public.gift_allocations a where a.branch_id = b.id;
    select coalesce(sum(g.qty), 0) into used from public.gift_issues g where g.branch_id = b.id;
    select coalesce(sum(g.qty), 0) into used_this_month from public.gift_issues g where g.branch_id = b.id and g.issued_at >= v_month;
    balance := allocated - used;
    carried_over := greatest(balance - (coalesce((select a.qty from public.gift_allocations a where a.branch_id = b.id and a.month = v_month), 0) - used_this_month), 0);
    return next;
  end loop;
end $$;

create or replace function public.fn_issue_gift(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid; v_product uuid := nullif(p->>'product_id','')::uuid; v_qty numeric := coalesce((p->>'qty')::numeric, 0);
  v_bal numeric; v_cost numeric; v_id uuid; v_no text; v_total numeric;
begin
  if not public.has_permission('gifts','create') then raise exception 'FORBIDDEN'; end if;
  v_branch := coalesce(nullif(p->>'branch_id','')::uuid, public.auth_branch_id());
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
  if not exists (select 1 from public.products where id = v_product and is_active) then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if public.internal_kiosk_closed(v_branch) then raise exception 'KIOSK_CLOSED'; end if;

  perform 1 from public.gift_quotas where branch_id = v_branch for update;   -- منع الصرف المتزامن فوق الرصيد
  select balance into v_bal from public.fn_gift_balance(v_branch);
  if coalesce(v_bal, 0) < v_qty then raise exception 'GIFT_QUOTA_EXCEEDED: %', coalesce(v_bal, 0); end if;

  select avg_cost into v_cost from public.stock_balances where branch_id = v_branch and product_id = v_product;
  insert into public.gift_issues (branch_id, product_id, qty, recipient_name, recipient_phone, note, unit_cost)
  values (v_branch, v_product, v_qty, nullif(p->>'recipient_name',''), nullif(p->>'recipient_phone',''), nullif(p->>'note',''), coalesce(v_cost, 0))
  returning id, gift_no into v_id, v_no;

  insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id, note)
  values (v_branch, v_product, 'adjustment', v_qty, coalesce(v_cost, 0), 'gift_issues', v_id, 'هدية ' || v_no);

  v_total := round(v_qty * coalesce(v_cost, 0), 3);
  perform public.internal_post_je('gift_issues', v_id::text, 'issue', current_date, v_branch, 'هدية ' || v_no,
    jsonb_build_array(public.internal_line(public.internal_acc('gifts_expense'), v_total, 0, v_branch),
                      public.internal_line(public.internal_acc('inventory'), 0, v_total, v_branch)));
  return jsonb_build_object('id', v_id, 'gift_no', v_no, 'balance', v_bal - v_qty);
end $$;

create or replace function public.fn_set_gift_quota(p_branch uuid, p_monthly numeric, p_active boolean default true)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.has_permission('gifts','update') or not public.sees_all_branches() then raise exception 'FORBIDDEN'; end if;
  if p_monthly is null or p_monthly < 0 then raise exception 'INVALID_QTY'; end if;
  perform public.internal_gift_sync(p_branch);            -- الأشهر السابقة تبقى بحصتها القديمة
  insert into public.gift_quotas (branch_id, monthly_qty, is_active) values (p_branch, p_monthly, coalesce(p_active, true))
  on conflict (branch_id) do update set monthly_qty = excluded.monthly_qty, is_active = excluded.is_active;
  update public.gift_allocations set qty = p_monthly
   where branch_id = p_branch and month = date_trunc('month', current_date)::date;
  perform public.internal_gift_sync(p_branch);
end $$;

alter table public.gift_quotas enable row level security;
alter table public.gift_allocations enable row level security;
alter table public.gift_issues enable row level security;
drop policy if exists sel on public.gift_quotas;
create policy sel on public.gift_quotas for select using (public.can_access_branch(branch_id) and (select public.has_permission('gifts','view')));
drop policy if exists sel on public.gift_allocations;
create policy sel on public.gift_allocations for select using (public.can_access_branch(branch_id) and (select public.has_permission('gifts','view')));
drop policy if exists sel on public.gift_issues;
create policy sel on public.gift_issues for select using (public.can_access_branch(branch_id) and (select public.has_permission('gifts','view')));
-- الكتابة عبر الدوال فقط، وتكلفة الهدية لا تُقرأ مباشرة
revoke all on public.gift_quotas, public.gift_allocations, public.gift_issues from anon, authenticated;
grant select on public.gift_quotas, public.gift_allocations to authenticated;
grant select (id, gift_no, branch_id, product_id, qty, recipient_name, recipient_phone, note, issued_at, issued_by, created_at, updated_at, created_by)
  on public.gift_issues to authenticated;

-- ─────────────── 4) أذونات الكشك ───────────────
create table if not exists public.kiosk_permits (
  id uuid primary key default gen_random_uuid(),
  permit_no text,
  branch_id uuid not null references public.branches(id) on delete cascade,   -- الكشك
  starts_on date not null,
  ends_on date not null,
  status text not null default 'open' check (status in ('open', 'closed')),
  note text,
  closed_by uuid,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  check (ends_on >= starts_on)
);
create index if not exists kiosk_permits_branch_idx on public.kiosk_permits (branch_id, ends_on desc);
drop trigger if exists doc_no on public.kiosk_permits;
create trigger doc_no before insert on public.kiosk_permits for each row execute function public.trg_set_doc_no('permit', 'permit_no');
drop trigger if exists audit on public.kiosk_permits;
create trigger audit after insert or update or delete on public.kiosk_permits for each row execute function public.trg_audit('kiosk_permits');
drop trigger if exists set_updated_at on public.kiosk_permits;
create trigger set_updated_at before update on public.kiosk_permits for each row execute function public.trg_set_updated_at();

-- الكشك مغلق إن لم يكن له إذن مفتوح يشمل اليوم (ينتهي تلقائياً بانتهاء الفترة)
create or replace function public.internal_kiosk_closed(p_branch uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.branches b where b.id = p_branch and b.is_kiosk)
     and not exists (select 1 from public.kiosk_permits k
                      where k.branch_id = p_branch and k.status = 'open'
                        and current_date between k.starts_on and k.ends_on)
$$;

create or replace function public.trg_kiosk_open_check()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.internal_kiosk_closed(new.branch_id) then raise exception 'KIOSK_CLOSED'; end if;
  return new;
end $$;
drop trigger if exists kiosk_open on public.sales_invoices;
create trigger kiosk_open before insert on public.sales_invoices for each row execute function public.trg_kiosk_open_check();
drop trigger if exists kiosk_open on public.shifts;
create trigger kiosk_open before insert on public.shifts for each row execute function public.trg_kiosk_open_check();

create or replace function public.fn_kiosk_permit_open(p_kiosk uuid, p_from date, p_to date, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_name text;
begin
  if not public.has_permission('kiosk_permits','create') or not public.sees_all_branches() then raise exception 'FORBIDDEN'; end if;
  select name into v_name from public.branches where id = p_kiosk and is_kiosk;
  if v_name is null then raise exception 'NOT_A_KIOSK'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'INVALID_PERIOD'; end if;
  -- إذن واحد مفتوح لكل كشك: يُقفل السابق
  update public.kiosk_permits set status = 'closed', closed_by = auth.uid(), closed_at = now()
   where branch_id = p_kiosk and status = 'open';
  insert into public.kiosk_permits (branch_id, starts_on, ends_on, note) values (p_kiosk, p_from, p_to, nullif(p_note, ''))
  returning id into v_id;
  update public.branches set is_active = true where id = p_kiosk and not is_active;
  perform public.internal_notify('kiosk_permit', 'إذن تشغيل الكشك: ' || v_name,
    'من ' || p_from || ' إلى ' || p_to, 'kiosk_permits', v_id, p_kiosk, array['branch_manager']);
  return v_id;
end $$;

create or replace function public.fn_kiosk_permit_set(p_permit uuid, p_status text, p_to date default null)
returns void language plpgsql security definer set search_path = public as $$
declare k public.kiosk_permits%rowtype; v_name text;
begin
  if not public.has_permission('kiosk_permits','update') or not public.sees_all_branches() then raise exception 'FORBIDDEN'; end if;
  select * into k from public.kiosk_permits where id = p_permit for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if p_status not in ('open', 'closed') then raise exception 'INVALID_STATUS: %', p_status; end if;
  if p_to is not null and p_to < k.starts_on then raise exception 'INVALID_PERIOD'; end if;
  if p_status = 'open' then
    update public.kiosk_permits set status = 'closed', closed_by = auth.uid(), closed_at = now()
     where branch_id = k.branch_id and status = 'open' and id <> k.id;
  end if;
  update public.kiosk_permits
     set status = p_status, ends_on = coalesce(p_to, ends_on),
         closed_by = case when p_status = 'closed' then auth.uid() end,
         closed_at = case when p_status = 'closed' then now() end
   where id = p_permit;
  select name into v_name from public.branches where id = k.branch_id;
  perform public.internal_notify('kiosk_permit', case when p_status = 'open' then 'فتح الكشك: ' else 'إقفال الكشك: ' end || v_name,
    'حتى ' || coalesce(p_to, k.ends_on), 'kiosk_permits', k.id, k.branch_id, array['branch_manager']);
end $$;

create or replace view public.v_kiosk_status with (security_invoker = true) as
select b.id as branch_id, b.name as kiosk_name, b.parent_branch_id, pb.name as parent_name, b.is_active,
       k.id as permit_id, k.permit_no, k.starts_on, k.ends_on, k.status as permit_status, k.note,
       case when k.id is null then 'none'
            when k.status = 'closed' then 'closed'
            when current_date < k.starts_on then 'scheduled'
            when current_date > k.ends_on then 'expired'
            else 'open' end as state
  from public.branches b
  left join public.branches pb on pb.id = b.parent_branch_id
  left join lateral (select * from public.kiosk_permits x where x.branch_id = b.id
                      order by (x.status = 'open') desc, x.ends_on desc, x.created_at desc limit 1) k on true
 where b.is_kiosk and public.can_access_branch(b.id);

alter table public.kiosk_permits enable row level security;
drop policy if exists sel on public.kiosk_permits;
create policy sel on public.kiosk_permits for select using (public.can_access_branch(branch_id) and (select public.has_permission('kiosk_permits','view')));
revoke all on public.kiosk_permits from anon, authenticated;
grant select on public.kiosk_permits to authenticated;
grant select on public.v_kiosk_status to authenticated;

-- الأكشاك الحالية النشطة: إذن 30 يوماً حتى لا يتوقف البيع فيها بعد التحديث
insert into public.kiosk_permits (branch_id, starts_on, ends_on, note)
select b.id, current_date, current_date + 30, 'إذن تلقائي عند تفعيل نظام الأذونات'
  from public.branches b
 where b.is_kiosk and b.is_active and not exists (select 1 from public.kiosk_permits k where k.branch_id = b.id);

-- ─────────────── 5) الفرع الأونلاين ───────────────
alter table public.branches add column if not exists is_online boolean not null default false;
do $$ begin
  alter table public.branches add constraint branches_online_chk check (not is_online or (type = 'branch' and not is_kiosk));
exception when duplicate_object then null; end $$;

create table if not exists public.online_allocations (
  id uuid primary key default gen_random_uuid(),
  alloc_no text,
  branch_id uuid not null references public.branches(id),     -- الفرع الأونلاين
  direction text not null check (direction in ('to_online', 'to_main')),
  note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null
);
create table if not exists public.online_allocation_items (
  id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null references public.online_allocations(id) on delete cascade,
  product_id uuid not null references public.products(id),
  qty numeric(14,3) not null check (qty > 0),
  created_at timestamptz not null default now()
);
drop trigger if exists doc_no on public.online_allocations;
create trigger doc_no before insert on public.online_allocations for each row execute function public.trg_set_doc_no('online', 'alloc_no');
drop trigger if exists audit on public.online_allocations;
create trigger audit after insert or update or delete on public.online_allocations for each row execute function public.trg_audit('online_stock');

create or replace function public.fn_online_allocate(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_online uuid := nullif(p->>'branch_id','')::uuid; v_dir text := coalesce(p->>'direction', 'to_online');
  v_main uuid := public.internal_main_branch(); v_from uuid; v_to uuid;
  v_id uuid; v_no text; it jsonb; v_prod uuid; v_qty numeric; v_left numeric; v_take numeric; v_avg numeric;
  v_total numeric := 0; v_order text := public.internal_lot_order(); rec record;
begin
  if not public.has_permission('online_stock','create') or not public.sees_all_branches() then raise exception 'FORBIDDEN'; end if;
  if not exists (select 1 from public.branches where id = v_online and is_online) then raise exception 'NOT_ONLINE_BRANCH'; end if;
  if v_dir not in ('to_online', 'to_main') then raise exception 'INVALID_STATUS: %', v_dir; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'EMPTY_TRANSFER'; end if;
  v_from := case when v_dir = 'to_online' then v_main else v_online end;
  v_to   := case when v_dir = 'to_online' then v_online else v_main end;

  insert into public.online_allocations (branch_id, direction, note) values (v_online, v_dir, nullif(p->>'note',''))
  returning id, alloc_no into v_id, v_no;

  for it in select * from jsonb_array_elements(p->'items') loop
    v_prod := (it->>'product_id')::uuid; v_qty := coalesce((it->>'qty')::numeric, 0);
    if v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    insert into public.online_allocation_items (allocation_id, product_id, qty) values (v_id, v_prod, v_qty);
    v_left := v_qty;
    -- نقل دفعة بدفعة حتى يبقى سعر الشراء والتكلفة كما هي (التسعيرة)
    for rec in select id, purchase_price, unit_cost, (qty_on_hand - qty_reserved) as avail from public.stock_layers
                where branch_id = v_from and product_id = v_prod and (qty_on_hand - qty_reserved) > 0
                order by case when v_order = 'lifo' then -extract(epoch from first_received_at) else extract(epoch from first_received_at) end, created_at
    loop
      exit when v_left <= 0;
      v_take := least(v_left, rec.avail);
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, layer_id, ref_type, ref_id, note)
      values (v_from, v_prod, 'transfer_out', v_take, rec.unit_cost, rec.id, 'online_allocations', v_id, v_no);
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, lot_price, ref_type, ref_id, note)
      values (v_to, v_prod, 'transfer_in', v_take, rec.unit_cost, rec.purchase_price, 'online_allocations', v_id, v_no);
      v_total := v_total + v_take * rec.unit_cost;
      v_left := v_left - v_take;
    end loop;
    if v_left > 0 then
      -- رصيد بلا دفعات (قديم): بمتوسط التكلفة، ويُرفض تلقائياً إن لم تكفِ الكمية
      select avg_cost into v_avg from public.stock_balances where branch_id = v_from and product_id = v_prod;
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id, note)
      values (v_from, v_prod, 'transfer_out', v_left, coalesce(v_avg, 0), 'online_allocations', v_id, v_no);
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id, note)
      values (v_to, v_prod, 'transfer_in', v_left, coalesce(v_avg, 0), 'online_allocations', v_id, v_no);
      v_total := v_total + v_left * coalesce(v_avg, 0);
    end if;
  end loop;

  v_total := round(v_total, 3);
  perform public.internal_post_je('online_allocations', v_id::text, 'post', current_date, v_main,
    case when v_dir = 'to_online' then 'تخصيص مخزون للأونلاين ' else 'إعادة مخزون الأونلاين للرئيسي ' end || v_no,
    jsonb_build_array(public.internal_line(public.internal_acc('inventory'), v_total, 0, v_to),
                      public.internal_line(public.internal_acc('inventory'), 0, v_total, v_from)));
  return jsonb_build_object('id', v_id, 'alloc_no', v_no);
end $$;

alter table public.online_allocations enable row level security;
alter table public.online_allocation_items enable row level security;
drop policy if exists sel on public.online_allocations;
create policy sel on public.online_allocations for select using (public.can_access_branch(branch_id) and (select public.has_permission('online_stock','view')));
drop policy if exists sel on public.online_allocation_items;
create policy sel on public.online_allocation_items for select using (exists (select 1 from public.online_allocations a where a.id = allocation_id));
revoke all on public.online_allocations, public.online_allocation_items from anon, authenticated;
grant select on public.online_allocations, public.online_allocation_items to authenticated;

-- ─────────────── 6) مصروفات الكشك من البضاعة (تالف / تستر / مسروق / أخرى) ───────────────
alter table public.damaged_items add column if not exists loss_type text not null default 'damaged'
  check (loss_type in ('damaged', 'tester', 'stolen', 'other'));

create or replace function public.internal_post_damage(p_dmg uuid)
returns void language plpgsql security definer set search_path = public as $$
declare d public.damaged_items%rowtype; v_key text; v_desc text;
begin
  select * into d from public.damaged_items where id = p_dmg;
  if not found or d.source_type <> 'manual' then return; end if;
  v_key := case d.loss_type when 'tester' then 'tester_expense' when 'stolen' then 'theft_loss' else 'damaged_loss' end;
  v_desc := case d.loss_type when 'tester' then 'تستر' when 'stolen' then 'مسروق / مفقود' when 'other' then 'صرف بضاعة' else 'تالف مخزون' end;
  perform public.internal_post_je('damaged_items', p_dmg::text, 'damage', d.damaged_at, d.branch_id, v_desc,
    jsonb_build_array(
      public.internal_line(public.internal_acc(v_key), d.total_value, 0, d.branch_id),
      public.internal_line(public.internal_acc('inventory'), 0, d.total_value, d.branch_id)));
end $$;

-- تكلفة سجلات التالف والهدايا عبر fn_costs (لمن يملك صلاحية التكلفة)
create or replace function public.fn_costs(p_table text, p_ids text[])
returns table (id text, cost numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.internal_can_view_cost() or p_ids is null then return; end if;
  if p_table = 'products' then
    return query select x.id::text, x.cost_price from public.products x where x.id::text = any(p_ids);
  elsif p_table = 'stock_movements' then
    return query select x.id::text, x.unit_cost from public.stock_movements x
                  where x.id::text = any(p_ids) and public.can_access_branch(x.branch_id);
  elsif p_table = 'sales_invoice_items' then
    return query select x.id::text, x.unit_cost from public.sales_invoice_items x join public.sales_invoices s on s.id = x.invoice_id
                  where x.id::text = any(p_ids) and public.can_access_branch(s.branch_id);
  elsif p_table = 'stock_transfer_items' then
    return query select x.id::text, x.unit_cost from public.stock_transfer_items x join public.stock_transfers t on t.id = x.transfer_id
                  where x.id::text = any(p_ids) and (public.can_access_branch(t.from_branch_id) or public.can_access_branch(t.to_branch_id));
  elsif p_table = 'damaged_items' then
    return query select x.id::text, x.unit_cost from public.damaged_items x
                  where x.id::text = any(p_ids) and public.can_access_branch(x.branch_id);
  elsif p_table = 'gift_issues' then
    return query select x.id::text, x.unit_cost from public.gift_issues x
                  where x.id::text = any(p_ids) and public.can_access_branch(x.branch_id);
  else
    raise exception 'INVALID_ITEM';
  end if;
end $$;

-- ─────────────── صلاحيات تنفيذ الدوال ───────────────
revoke all on function public.internal_gift_sync(uuid) from public, anon, authenticated;
revoke all on function public.internal_kiosk_closed(uuid) from public, anon, authenticated;
revoke all on function public.trg_kiosk_open_check() from public, anon, authenticated;
revoke all on function public.trg_branch_gift_quota() from public, anon, authenticated;
revoke all on function public.fn_gift_balance(uuid) from public, anon;
revoke all on function public.fn_issue_gift(jsonb) from public, anon;
revoke all on function public.fn_set_gift_quota(uuid, numeric, boolean) from public, anon;
revoke all on function public.fn_kiosk_permit_open(uuid, date, date, text) from public, anon;
revoke all on function public.fn_kiosk_permit_set(uuid, text, date) from public, anon;
revoke all on function public.fn_online_allocate(jsonb) from public, anon;
grant execute on function public.fn_gift_balance(uuid), public.fn_issue_gift(jsonb), public.fn_set_gift_quota(uuid, numeric, boolean),
  public.fn_kiosk_permit_open(uuid, date, date, text), public.fn_kiosk_permit_set(uuid, text, date), public.fn_online_allocate(jsonb)
  to authenticated;
