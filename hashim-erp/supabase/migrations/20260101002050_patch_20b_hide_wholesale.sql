-- ═══════════════════════════════════════════════════════════════════════════
-- patch_20b: إخفاء سعر الجملة (مع تكلفة الشراء) عن موظف المبيعات والكشك
--   • صلاحية جديدة wholesale:view «سعر الجملة (عرض)» — لكل الأدوار عدا sales_staff و kiosk
--   • fn_product_prices(): سعر الشراء وسعر الجملة لكل منتج، كلٌّ حسب صلاحيته (وإلا فارغ)
--   • التحويلات وطبقات المخزون محمية أصلاً بصلاحيتي transfers:view و pricing:view
-- ═══════════════════════════════════════════════════════════════════════════

insert into public.permissions (module, action)
select 'wholesale', 'view' where not exists (select 1 from public.permissions where module = 'wholesale' and action = 'view');

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r cross join public.permissions p
 where p.module = 'wholesale' and p.action = 'view'
   and r.code in ('head_office', 'accountant', 'warehouse_manager', 'branch_manager')
   and not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.permission_id = p.id);

create or replace function public.fn_product_prices(p_ids text[])
returns table (id text, cost_price numeric, wholesale_price numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_cost boolean := public.has_permission('costs', 'view');
        v_wh boolean := public.has_permission('wholesale', 'view');
begin
  if p_ids is null or not (v_cost or v_wh) then return; end if;
  return query select x.id::text,
                      case when v_cost then x.cost_price end,
                      case when v_wh then x.wholesale_price end
                 from public.products x where x.id::text = any(p_ids);
end $$;

revoke all on function public.fn_product_prices(text[]) from public, anon;
grant execute on function public.fn_product_prices(text[]) to authenticated;
