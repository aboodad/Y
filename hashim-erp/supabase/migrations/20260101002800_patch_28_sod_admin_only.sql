-- patch_28: تفعيل وإيقاف قواعد فصل المهام وتعديل حدودها لمدير النظام فقط
create or replace function public.fn_set_sod_policy(p_key text, p_enabled boolean, p_threshold numeric)
returns void language plpgsql security definer set search_path = public as $$
declare v_old boolean;
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  if p_threshold is null or p_threshold < 0 then raise exception 'INVALID_AMOUNT'; end if;
  select enabled into v_old from public.sod_policies where key = p_key for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  update public.sod_policies set enabled = coalesce(p_enabled, enabled), threshold = p_threshold, updated_at = now(), updated_by = auth.uid()
   where key = p_key;
  perform public.internal_audit('sod', 'update', 'sod_policies', null, null,
    jsonb_build_object('key', p_key, 'enabled', p_enabled, 'threshold', p_threshold));
  if p_enabled is not null and p_enabled is distinct from v_old then
    perform public.internal_notify('sod_policy', 'فصل المهام: ' || case when p_enabled then 'تفعيل قاعدة' else 'إيقاف قاعدة' end,
      (select label from public.sod_policies where key = p_key), 'sod_policies', null, null, array['super_admin','head_office','accountant']);
  end if;
end $$;

-- تفعيل أو إيقاف كل القواعد دفعة واحدة
create or replace function public.fn_set_sod_all(p_enabled boolean)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_super_admin() then raise exception 'FORBIDDEN'; end if;
  if p_enabled is null then raise exception 'INVALID_INPUT'; end if;
  update public.sod_policies set enabled = p_enabled, updated_at = now(), updated_by = auth.uid() where enabled <> p_enabled;
  get diagnostics n = row_count;
  perform public.internal_audit('sod', 'update', 'sod_policies', null, null, jsonb_build_object('all', true, 'enabled', p_enabled, 'changed', n));
  if n > 0 then
    perform public.internal_notify('sod_policy', case when p_enabled then 'تم تفعيل فصل المهام' else 'تم إيقاف فصل المهام' end,
      n || ' قاعدة', 'sod_policies', null, null, array['super_admin','head_office','accountant']);
  end if;
  return n;
end $$;
revoke all on function public.fn_set_sod_all(boolean) from public, anon;
grant execute on function public.fn_set_sod_all(boolean) to authenticated;

-- الصلاحية صارت لمدير النظام وحده؛ تُسحب من الأدوار الأخرى لتطابق الواجهة
delete from public.role_permissions rp
 using public.permissions p, public.roles r
 where rp.permission_id = p.id and rp.role_id = r.id
   and p.module = 'sod' and p.action = 'update' and r.code <> 'super_admin';
