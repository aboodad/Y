-- ═══════════════════════════════════════════════════════════════════════════
-- patch_20: إخفاء تكلفة الشراء عن موظف المبيعات والكشك (من الخادم وليس الواجهة فقط)
--   • صلاحية جديدة costs:view «عرض تكلفة الشراء» — لكل الأدوار عدا sales_staff و kiosk
--     (قابلة للتعديل لكل دور أو لكل مستخدم من شاشة الأدوار)
--   • قفل أعمدة التكلفة نفسها في patch_21 (بعد نشر الواجهة التي تقرأ التكلفة عبر fn_costs)
--   • القراءة عبر fn_costs() والعروض فقط، وتُعيد قيمة فارغة لمن لا يملك الصلاحية
-- ═══════════════════════════════════════════════════════════════════════════

insert into public.permissions (module, action)
select 'costs', 'view' where not exists (select 1 from public.permissions where module = 'costs' and action = 'view');

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r cross join public.permissions p
 where p.module = 'costs' and p.action = 'view'
   and r.code in ('head_office', 'accountant', 'warehouse_manager', 'branch_manager')
   and not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.permission_id = p.id);

create or replace function public.internal_can_view_cost()
returns boolean language sql stable security definer set search_path = public as $$
  select public.has_permission('costs', 'view')
$$;

-- تكلفة سجلات محددة لمن يملك الصلاحية وضمن فروعه فقط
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
  else
    raise exception 'INVALID_ITEM';
  end if;
end $$;

-- مصادر التكلفة للعروض (تُستدعى مرة واحدة لكل استعلام)
create or replace function public.internal_stock_costs()
returns table (branch_id uuid, product_id uuid, avg_cost numeric)
language sql stable security definer set search_path = public as $$
  select sb.branch_id, sb.product_id, sb.avg_cost from public.stock_balances sb
   where public.internal_can_view_cost() and public.can_access_branch(sb.branch_id)
$$;

create or replace function public.internal_branch_stock_value()
returns table (branch_id uuid, stock_value numeric)
language sql stable security definer set search_path = public as $$
  select sb.branch_id, sum(sb.qty_on_hand * sb.avg_cost) from public.stock_balances sb
   where public.internal_can_view_cost() and public.can_access_branch(sb.branch_id)
   group by sb.branch_id
$$;

create or replace function public.internal_sales_cost_totals()
returns table (branch_id uuid, product_id uuid, cost_total numeric)
language sql stable security definer set search_path = public as $$
  select s.branch_id, i.product_id, sum(i.qty * i.unit_cost)
    from public.sales_invoice_items i join public.sales_invoices s on s.id = i.invoice_id and s.status <> 'cancelled'
   where public.internal_can_view_cost() and public.can_access_branch(s.branch_id)
   group by s.branch_id, i.product_id
$$;

-- العروض: نفس الأعمدة، والتكلفة/القيمة/الهامش فارغة لمن لا يملك الصلاحية
create or replace view public.v_stock_status with (security_invoker = true) as
select sb.branch_id, b.name as branch_name, sb.product_id, p.name as product_name, p.barcode, p.sku, p.category_id,
       sb.qty_on_hand, sb.qty_reserved, (sb.qty_on_hand - sb.qty_reserved) as qty_available,
       c.avg_cost::numeric(14,4) as avg_cost, round(sb.qty_on_hand * c.avg_cost, 3) as stock_value,
       p.min_stock, (p.min_stock > 0 and sb.qty_on_hand <= p.min_stock) as is_low, (sb.qty_on_hand = 0) as is_out
  from public.stock_balances sb
  join public.products p on p.id = sb.product_id
  join public.branches b on b.id = sb.branch_id
  left join public.internal_stock_costs() c on c.branch_id = sb.branch_id and c.product_id = sb.product_id;

create or replace view public.v_top_products with (security_invoker = true) as
select si.branch_id, sii.product_id, p.name as product_name, sum(sii.qty) as qty_sold, sum(sii.line_total) as revenue,
       sum(sii.line_total) - max(c.cost_total) as gross_margin
  from public.sales_invoice_items sii
  join public.sales_invoices si on si.id = sii.invoice_id and si.status <> 'cancelled'
  join public.products p on p.id = sii.product_id
  left join public.internal_sales_cost_totals() c on c.branch_id = si.branch_id and c.product_id = sii.product_id
 group by si.branch_id, sii.product_id, p.name;

create or replace view public.v_dashboard_kpis with (security_invoker = true) as
select b.id as branch_id, b.name as branch_name, b.type,
  coalesce((select sum(s.total) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled' and s.invoice_date >= date_trunc('day', now())), 0) as sales_today,
  coalesce((select sum(s.total) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled' and s.invoice_date >= date_trunc('month', now())), 0) as sales_month,
  coalesce((select sum(pi.total) from public.purchase_invoices pi where pi.branch_id = b.id and pi.status = 'posted' and pi.invoice_date >= date_trunc('month', now())::date), 0) as purchases_month,
  coalesce((select sum(e.amount) from public.expenses e where e.branch_id = b.id and e.status = 'posted' and e.expense_date >= date_trunc('month', now())::date), 0) as expenses_month,
  coalesce(sv.stock_value, 0) as stock_value,
  coalesce((select sum(s.remaining) from public.sales_invoices s where s.branch_id = b.id and s.status <> 'cancelled'), 0) as customers_due,
  coalesce((select sum(l.debit - l.credit) from public.branch_ledger l where l.branch_id = b.id), 0) as branch_balance
from public.branches b
left join public.internal_branch_stock_value() sv on sv.branch_id = b.id
where b.is_active;

revoke all on function public.internal_can_view_cost() from public, anon, authenticated;
-- تُستدعى من العروض (بصلاحيات المستخدم)؛ كل منها يتحقق من الصلاحية والفرع بنفسه
revoke all on function public.internal_stock_costs() from public, anon;
revoke all on function public.internal_branch_stock_value() from public, anon;
revoke all on function public.internal_sales_cost_totals() from public, anon;
grant execute on function public.internal_stock_costs() to authenticated;
grant execute on function public.internal_branch_stock_value() to authenticated;
grant execute on function public.internal_sales_cost_totals() to authenticated;
revoke all on function public.fn_costs(text, text[]) from public, anon;
grant execute on function public.fn_costs(text, text[]) to authenticated;
