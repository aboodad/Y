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
