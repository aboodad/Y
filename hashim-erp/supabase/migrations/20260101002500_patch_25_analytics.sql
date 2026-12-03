-- ═══════════════════════════════════════════════════════════════════════════
-- patch_25: لوحة تحليل الإدارة
--   ربحية كل فرع/كشك/أونلاين، كل صنف، كل موظف؛ الأصناف الراكدة؛ مقارنة كل شهر بنفس الشهر من العام الماضي
--   • الإيراد = صافي المبيعات بدون الضريبة (الإجمالي - الخصم) ناقص المرتجعات
--   • تكلفة المبيعات = تكلفة البنود المباعة ناقص تكلفة المرتجع
--   • الربح التشغيلي = مجمل الربح - المصروفات - (تالف/تستر/مسروق) - الهدايا
--   • أرقام التكلفة والربح تعود فارغة لمن لا يملك صلاحية «تكلفة الشراء» (costs:view)
--   • النطاق: فروع المستخدم فقط (can_access_branch)
-- ═══════════════════════════════════════════════════════════════════════════

insert into public.permissions (module, action)
select 'analytics', 'view' where not exists (select 1 from public.permissions where module = 'analytics' and action = 'view');
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r cross join public.permissions p
 where p.module = 'analytics' and p.action = 'view' and r.code in ('head_office', 'accountant', 'branch_manager')
   and not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.permission_id = p.id);

create index if not exists sales_invoices_date_branch_idx on public.sales_invoices (invoice_date, branch_id) where status <> 'cancelled';
create index if not exists sales_returns_date_branch_idx on public.sales_returns (return_date, branch_id);

create or replace function public.fn_analytics(p_from date, p_to date, p_branch uuid default null, p_slow_days int default 60)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_cost boolean := public.internal_can_view_cost();
  v_a timestamptz := p_from::timestamptz; v_b timestamptz := (p_to + 1)::timestamptz;
  v_days int := greatest(p_to - p_from + 1, 1);
  v_pa date := p_from - (p_to - p_from + 1); v_pb date := p_from - 1;      -- الفترة السابقة المساوية
  v_out jsonb;
begin
  if not public.has_permission('analytics', 'view') then raise exception 'FORBIDDEN'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'INVALID_PERIOD'; end if;
  if p_to - p_from > 731 then raise exception 'INVALID_PERIOD'; end if;
  if p_branch is not null and not public.can_access_branch(p_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;

  create temp table if not exists _an_br (id uuid primary key) on commit drop;
  truncate _an_br;
  insert into _an_br select b.id from public.branches b
   where public.can_access_branch(b.id) and (p_branch is null or b.id = p_branch);

  with
  -- بنود المبيعات في الفترة
  sl as (
    select si.branch_id, si.sold_by, sii.product_id, sii.qty, sii.line_total,
           sii.qty * sii.unit_price - sii.discount as net_line, sii.qty * sii.unit_cost as cost,
           si.id as invoice_id, si.discount as inv_disc, si.subtotal as inv_sub
      from public.sales_invoices si join public.sales_invoice_items sii on sii.invoice_id = si.id
     where si.status <> 'cancelled' and si.invoice_date >= v_a and si.invoice_date < v_b and si.branch_id in (select id from _an_br)
  ),
  -- توزيع خصم رأس الفاتورة على البنود نسبياً
  sl2 as (
    select sl.*, net_line - case when x.items_net > 0 then (sl.inv_disc - x.line_disc) * net_line / x.items_net else 0 end as revenue
      from sl join (select invoice_id, sum(net_line) as items_net, max(inv_sub) - sum(net_line) as line_disc
                      from sl group by invoice_id) x using (invoice_id)
  ),
  rt as (
    select sr.branch_id, si.sold_by, sri.product_id, sri.qty, sri.refund_amount, sri.qty * sii.unit_cost as cost
      from public.sales_returns sr
      join public.sales_return_items sri on sri.return_id = sr.id
      left join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
      left join public.sales_invoices si on si.id = sr.invoice_id
     where sr.return_date >= v_a and sr.return_date < v_b and sr.branch_id in (select id from _an_br)
  ),
  br as (
    select b.id, b.name, case when b.type = 'main_warehouse' then 'main' when b.is_kiosk then 'kiosk' when b.is_online then 'online' else 'branch' end as kind,
           coalesce(s.revenue, 0) - coalesce(r.refund, 0) as revenue,
           coalesce(s.cost, 0) - coalesce(r.cost, 0) as cogs,
           coalesce(s.invoices, 0) as invoices, coalesce(r.refund, 0) as returns,
           coalesce(e.amount, 0) as expenses, coalesce(d.loss, 0) as losses, coalesce(g.gifts, 0) as gifts
      from public.branches b
      left join (select branch_id, sum(revenue) revenue, sum(cost) cost, count(distinct invoice_id) invoices from sl2 group by 1) s on s.branch_id = b.id
      left join (select branch_id, sum(refund_amount) refund, sum(cost) cost from rt group by 1) r on r.branch_id = b.id
      left join (select branch_id, sum(amount) amount from public.expenses
                  where status = 'posted' and expense_date between p_from and p_to group by 1) e on e.branch_id = b.id
      left join (select branch_id, sum(total_value) loss from public.damaged_items
                  where source_type = 'manual' and damaged_at between p_from and p_to group by 1) d on d.branch_id = b.id
      left join (select branch_id, sum(qty * unit_cost) gifts from public.gift_issues
                  where issued_at >= v_a and issued_at < v_b group by 1) g on g.branch_id = b.id
     where b.id in (select id from _an_br)
  ),
  pr as (
    select p.id, p.name, p.barcode,
           coalesce(s.qty, 0) - coalesce(r.qty, 0) as qty,
           coalesce(s.revenue, 0) - coalesce(r.refund, 0) as revenue,
           coalesce(s.cost, 0) - coalesce(r.cost, 0) as cogs
      from public.products p
      join (select product_id, sum(qty) qty, sum(revenue) revenue, sum(cost) cost from sl2 group by 1) s on s.product_id = p.id
      left join (select product_id, sum(qty) qty, sum(refund_amount) refund, sum(cost) cost from rt group by 1) r on r.product_id = p.id
  ),
  em as (
    select s.sold_by, pf.full_name, b.name as branch_name,
           s.invoices, s.revenue - coalesce(r.refund, 0) as revenue, s.cost - coalesce(r.cost, 0) as cogs,
           s.disc as discounts, coalesce(r.refund, 0) as returns, coalesce(r.n, 0) as return_lines
      from (select sold_by, count(distinct invoice_id) invoices, sum(revenue) revenue, sum(cost) cost,
                   (select coalesce(sum(si.discount), 0) from public.sales_invoices si
                     where si.sold_by = sl2.sold_by and si.status <> 'cancelled' and si.invoice_date >= v_a and si.invoice_date < v_b
                       and si.branch_id in (select id from _an_br)) as disc
              from sl2 group by sold_by) s
      left join (select sold_by, sum(refund_amount) refund, sum(cost) cost, count(*) n from rt group by 1) r on r.sold_by = s.sold_by
      left join public.employees pf on pf.id = s.sold_by
      left join public.branches b on b.id = pf.branch_id
  ),
  -- الأصناف الراكدة: رصيد موجود ولم يُبع منذ p_slow_days يوماً
  st as (
    select sb.product_id, sum(sb.qty_on_hand) as qty, sum(sb.qty_on_hand * sb.avg_cost) as value
      from public.stock_balances sb where sb.branch_id in (select id from _an_br) and sb.qty_on_hand > 0
     group by 1
  ),
  ls as (
    select sii.product_id, max(si.invoice_date) as last_sale
      from public.sales_invoice_items sii join public.sales_invoices si on si.id = sii.invoice_id
     where si.status <> 'cancelled' and si.branch_id in (select id from _an_br)
     group by 1
  ),
  slow as (
    select p.id, p.name, p.barcode, st.qty, st.value, ls.last_sale,
           case when ls.last_sale is null then null else (current_date - ls.last_sale::date) end as days_since
      from st join public.products p on p.id = st.product_id
      left join ls on ls.product_id = st.product_id
     where ls.last_sale is null or ls.last_sale < now() - make_interval(days => p_slow_days)
  ),
  -- 12 شهراً حتى شهر p_to، مقابل نفس الأشهر من العام السابق
  months as (
    select generate_series(date_trunc('month', p_to::timestamp) - interval '11 months', date_trunc('month', p_to::timestamp), interval '1 month')::date as m
  ),
  msales as (
    select date_trunc('month', si.invoice_date)::date as m,
           sum(si.subtotal - si.discount) as revenue,
           sum((select coalesce(sum(i.qty * i.unit_cost), 0) from public.sales_invoice_items i where i.invoice_id = si.id)) as cost
      from public.sales_invoices si
     where si.status <> 'cancelled' and si.branch_id in (select id from _an_br)
       and si.invoice_date >= (date_trunc('month', p_to::timestamp) - interval '23 months')
       and si.invoice_date < (date_trunc('month', p_to::timestamp) + interval '1 month')
     group by 1
  ),
  mret as (
    select date_trunc('month', sr.return_date)::date as m, sum(sri.refund_amount) as refund, sum(sri.qty * coalesce(sii.unit_cost, 0)) as cost
      from public.sales_returns sr join public.sales_return_items sri on sri.return_id = sr.id
      left join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
     where sr.branch_id in (select id from _an_br)
       and sr.return_date >= (date_trunc('month', p_to::timestamp) - interval '23 months')
     group by 1
  ),
  mnet as (
    select coalesce(s.m, r.m) as m, coalesce(s.revenue, 0) - coalesce(r.refund, 0) as revenue,
           coalesce(s.revenue, 0) - coalesce(r.refund, 0) - (coalesce(s.cost, 0) - coalesce(r.cost, 0)) as profit
      from msales s full join mret r on r.m = s.m
  ),
  prev as (
    select coalesce(sum(si.subtotal - si.discount), 0) as revenue,
           coalesce(sum((select coalesce(sum(i.qty * i.unit_cost), 0) from public.sales_invoice_items i where i.invoice_id = si.id)), 0) as cost,
           count(*) as invoices
      from public.sales_invoices si
     where si.status <> 'cancelled' and si.branch_id in (select id from _an_br)
       and si.invoice_date >= v_pa::timestamptz and si.invoice_date < (v_pb + 1)::timestamptz
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'days', v_days, 'prev_from', v_pa, 'prev_to', v_pb),
    'can_cost', v_cost,
    'summary', (select jsonb_build_object(
        'revenue', round(sum(revenue), 3),
        'cogs', case when v_cost then round(sum(cogs), 3) end,
        'gross_profit', case when v_cost then round(sum(revenue - cogs), 3) end,
        'expenses', round(sum(expenses), 3),
        'losses', case when v_cost then round(sum(losses + gifts), 3) end,
        'operating_profit', case when v_cost then round(sum(revenue - cogs - expenses - losses - gifts), 3) end,
        'invoices', sum(invoices), 'returns', round(sum(returns), 3),
        'avg_ticket', case when sum(invoices) > 0 then round(sum(revenue) / sum(invoices), 3) end,
        'prev_revenue', (select round(revenue, 3) from prev),
        'prev_gross_profit', case when v_cost then (select round(revenue - cost, 3) from prev) end,
        'prev_invoices', (select invoices from prev)) from br),
    'branches', coalesce((select jsonb_agg(jsonb_build_object(
        'id', id, 'name', name, 'kind', kind, 'revenue', round(revenue, 3), 'invoices', invoices, 'returns', round(returns, 3),
        'cogs', case when v_cost then round(cogs, 3) end,
        'gross_profit', case when v_cost then round(revenue - cogs, 3) end,
        'margin', case when v_cost and revenue > 0 then round((revenue - cogs) / revenue * 100, 1) end,
        'expenses', round(expenses, 3),
        'losses', case when v_cost then round(losses + gifts, 3) end,
        'operating_profit', case when v_cost then round(revenue - cogs - expenses - losses - gifts, 3) end,
        'avg_ticket', case when invoices > 0 then round(revenue / invoices, 3) end)
        order by revenue desc) from br where kind <> 'main' or revenue <> 0 or expenses <> 0), '[]'::jsonb),
    'products', coalesce((select jsonb_agg(x order by (x ->> 'revenue')::numeric desc) from (
        select jsonb_build_object('id', id, 'name', name, 'barcode', barcode, 'qty', round(qty, 3), 'revenue', round(revenue, 3),
          'cogs', case when v_cost then round(cogs, 3) end,
          'profit', case when v_cost then round(revenue - cogs, 3) end,
          'margin', case when v_cost and revenue > 0 then round((revenue - cogs) / revenue * 100, 1) end) as x
          from pr order by revenue desc limit 300) t), '[]'::jsonb),
    'employees', coalesce((select jsonb_agg(jsonb_build_object(
        'id', sold_by, 'name', coalesce(full_name, '—'), 'branch', branch_name, 'invoices', invoices, 'revenue', round(revenue, 3),
        'profit', case when v_cost then round(revenue - cogs, 3) end,
        'avg_ticket', case when invoices > 0 then round(revenue / invoices, 3) end,
        'discounts', round(discounts, 3), 'returns', round(returns, 3))
        order by revenue desc) from em), '[]'::jsonb),
    'slow', coalesce((select jsonb_agg(jsonb_build_object(
        'id', id, 'name', name, 'barcode', barcode, 'qty', round(qty, 3),
        'value', case when v_cost then round(value, 3) end,
        'last_sale', last_sale, 'days_since', days_since)
        order by coalesce(days_since, 99999) desc, value desc) from (select * from slow order by coalesce(days_since, 99999) desc limit 300) z), '[]'::jsonb),
    'slow_days', p_slow_days,
    'yoy', (select jsonb_agg(jsonb_build_object(
        'month', mo.m,
        'revenue', round(coalesce(cur.revenue, 0), 3),
        'revenue_ly', round(coalesce(ly.revenue, 0), 3),
        'profit', case when v_cost then round(coalesce(cur.profit, 0), 3) end,
        'profit_ly', case when v_cost then round(coalesce(ly.profit, 0), 3) end,
        'growth', case when coalesce(ly.revenue, 0) > 0 then round((coalesce(cur.revenue, 0) - ly.revenue) / ly.revenue * 100, 1) end)
        order by mo.m)
        from months mo
        left join mnet cur on cur.m = mo.m
        left join mnet ly on ly.m = (mo.m - interval '1 year')::date)
  ) into v_out;
  return v_out;
end $$;

revoke all on function public.fn_analytics(date, date, uuid, int) from public, anon;
grant execute on function public.fn_analytics(date, date, uuid, int) to authenticated;
