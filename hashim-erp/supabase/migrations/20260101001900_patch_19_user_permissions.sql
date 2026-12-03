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
