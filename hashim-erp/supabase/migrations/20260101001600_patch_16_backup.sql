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
