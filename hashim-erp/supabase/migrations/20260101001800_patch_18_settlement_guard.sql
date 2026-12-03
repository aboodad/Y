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
