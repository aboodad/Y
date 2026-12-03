-- =====================================================================
--  patch_09: فصل نقاط البيع لكل فرع + إصلاح عرض سعر البيع
--  1) نقاط البيع (الورديات) يراها فرعها فقط (وأكشاكه)، ولا يراها أو يغلقها فرع آخر
--     ولا الأدوار التي ترى كل الفروع؛ الاستثناء الوحيد مدير النظام (super_admin).
--  2) v_current_sell_price لم يعد View بصلاحيات المالك (تنبيه Supabase: security_definer_view)؛
--     صار View بصلاحيات المستخدم يقرأ من دالة محمية تعيد سعر البيع فقط لفروع المستخدم.
-- =====================================================================

-- ───────── 1) الوصول إلى نقطة بيع فرع ─────────
-- مثل can_access_branch لكن بدون استثناء «يرى كل الفروع»: فقط الفرع نفسه، وأكشاكه، ومدير النظام.
create or replace function public.can_access_pos_branch(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_branch is not null and (
    public.is_super_admin()
    or p_branch = public.auth_branch_id()
    or exists (select 1 from public.branches k
               where k.id = p_branch and k.is_kiosk and k.parent_branch_id = public.auth_branch_id()))
$$;
revoke all on function public.can_access_pos_branch(uuid) from public, anon;
grant execute on function public.can_access_pos_branch(uuid) to authenticated;

-- ───────── 2) قراءة الورديات ─────────
-- يرى المستخدم ورديته دائماً، وورديات نقاط بيع فرعه إن كان يملك صلاحية عرض الورديات.
alter policy sel on public.shifts
  using (user_id = auth.uid()
         or (public.can_access_pos_branch(branch_id) and public.has_permission('shifts','view')));

-- ───────── 3) إغلاق الوردية ─────────
create or replace function public.fn_close_shift(p_shift uuid, p_actual_cash numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.shifts%rowtype;
  v_total numeric; v_cash_sales numeric; v_other numeric; v_returns numeric; v_net_cash numeric; v_expected numeric;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found then raise exception 'SHIFT_NOT_FOUND'; end if;
  if s.status <> 'open' then raise exception 'SHIFT_NOT_OPEN'; end if;
  -- صاحب الوردية يغلقها دائماً. غيره يحتاج صلاحية الاعتماد ويكون من نفس فرع نقطة البيع،
  -- ومدير النظام وحده يغلق ورديات أي فرع.
  if s.user_id <> auth.uid() then
    if not public.can_access_pos_branch(s.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
    if not public.has_permission('shifts','approve') then raise exception 'FORBIDDEN'; end if;
  end if;
  if p_actual_cash is null or p_actual_cash < 0 then raise exception 'INVALID_ACTUAL_CASH'; end if;

  select coalesce(sum(total), 0) into v_total
    from public.sales_invoices where shift_id = s.id and status <> 'cancelled';

  select coalesce(sum(sp.amount) filter (where pm.is_cash), 0),
         coalesce(sum(sp.amount) filter (where not pm.is_cash), 0)
    into v_cash_sales, v_other
    from public.sales_payments sp
    join public.sales_invoices si on si.id = sp.invoice_id
    join public.payment_methods pm on pm.id = sp.payment_method_id
   where si.shift_id = s.id and si.status <> 'cancelled';

  select coalesce(sum(refund_amount), 0) into v_returns
    from public.sales_returns where shift_id = s.id and status = 'posted';

  select coalesce(sum(case when ct.direction = 'in' then ct.amount else -ct.amount end), 0) into v_net_cash
    from public.cash_transactions ct
    join public.payment_methods pm on pm.id = ct.payment_method_id
   where ct.shift_id = s.id and pm.is_cash;

  v_expected := s.opening_cash + v_net_cash;

  update public.shifts
     set closed_at = now(), status = 'closed',
         total_sales = v_total, cash_sales = v_cash_sales, other_sales = v_other, returns_total = v_returns,
         expected_cash = v_expected, actual_cash = p_actual_cash, difference = p_actual_cash - v_expected
   where id = s.id;

  return jsonb_build_object('shift_id', s.id, 'total_sales', v_total, 'cash_sales', v_cash_sales,
    'other_sales', v_other, 'returns_total', v_returns, 'expected_cash', v_expected,
    'actual_cash', p_actual_cash, 'difference', p_actual_cash - v_expected);
end $$;

-- ───────── 4) سعر البيع الحالي لنقطة البيع ─────────
create or replace function public.fn_current_sell_prices()
returns table (branch_id uuid, product_id uuid, layer_id uuid, sell_price numeric(14,2))
language sql stable security definer set search_path = public as $$
  select distinct on (l.branch_id, l.product_id)
         l.branch_id, l.product_id, l.id, l.retail_price
    from public.stock_layers l
   where (l.qty_on_hand - l.qty_reserved) > 0
     and public.can_access_branch(l.branch_id)
     and (public.has_permission('pos','view') or public.has_permission('pricing','view')
          or public.has_permission('inventory','view'))
   order by l.branch_id, l.product_id,
            case when public.internal_lot_order() = 'lifo' then -extract(epoch from l.first_received_at)
                 else extract(epoch from l.first_received_at) end,
            l.created_at
$$;
revoke all on function public.fn_current_sell_prices() from public, anon;
grant execute on function public.fn_current_sell_prices() to authenticated;

-- نفس الاسم والأعمدة حتى لا تتغير الواجهة، لكن بصلاحيات المستخدم (security_invoker)
create or replace view public.v_current_sell_price with (security_invoker = true) as
  select f.branch_id, f.product_id, f.layer_id, f.sell_price::numeric(14,2) as sell_price from public.fn_current_sell_prices() f;
revoke all on public.v_current_sell_price from public, anon;
grant select on public.v_current_sell_price to authenticated;

-- ───────── 5) ملخص نقدية الورديات لشاشة الصندوق ─────────
-- الأدوار المالية التي ترى كل الفروع لم تعد ترى ورديات الفروع الأخرى، لكن شاشة الصندوق تحتاج
-- مجاميعها فقط (الرصيد الافتتاحي والفعلي والفرق). الدالة تعيد المجاميع دون أي تفاصيل لنقطة البيع.
create or replace function public.fn_shift_cash_summary(p_from date, p_to date, p_branch uuid default null)
returns table (opening_cash numeric, actual_cash numeric, difference numeric, closed_count int, open_count int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.has_permission('cashbox','view') then raise exception 'FORBIDDEN'; end if;
  if p_branch is not null and not public.can_access_branch(p_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  return query
  select coalesce(sum(s.opening_cash), 0)::numeric,
         coalesce(sum(s.actual_cash) filter (where s.status = 'closed'), 0)::numeric,
         coalesce(sum(s.difference) filter (where s.status = 'closed'), 0)::numeric,
         (count(*) filter (where s.status = 'closed'))::int,
         (count(*) filter (where s.status = 'open'))::int
    from public.shifts s
   where s.opened_at >= p_from and s.opened_at < p_to + 1
     and public.can_access_branch(s.branch_id)
     and (p_branch is null or s.branch_id = p_branch);
end $$;
revoke all on function public.fn_shift_cash_summary(date, date, uuid) from public, anon;
grant execute on function public.fn_shift_cash_summary(date, date, uuid) to authenticated;
