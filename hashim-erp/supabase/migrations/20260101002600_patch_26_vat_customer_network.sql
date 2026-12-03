-- patch_26: ضريبة 5% شاملة في السعر، إلزام اسم العميل ورقمه في كل بيع، «شبكة» بدل «حساب بنكي»
-- ═══════════ 1) طريقة الدفع ═══════════
update public.payment_methods set name = 'شبكة' where name = 'حساب بنكي';

-- ═══════════ 2) ضريبة القيمة المضافة 5% ═══════════
insert into public.tax_rates (name, rate, applies_to)
select 'ضريبة القيمة المضافة 5%', 5, 'both'
where not exists (select 1 from public.tax_rates where rate = 5 and is_active);

create or replace function public.internal_default_tax_rate() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.tax_rates where rate = 5 and is_active order by created_at limit 1
$$;
revoke execute on function public.internal_default_tax_rate() from public, anon;

-- كل المنتجات الحالية بلا ضريبة أو بنسبة صفر ← 5%
update public.products p set tax_rate_id = public.internal_default_tax_rate()
 where p.tax_rate_id is null
    or p.tax_rate_id in (select id from public.tax_rates where rate = 0);

-- المنتج بلا ضريبة محددة يأخذ 5% (للإعفاء اختر «بدون ضريبة» 0%)
create or replace function public.trg_product_default_tax() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.tax_rate_id is null then new.tax_rate_id := public.internal_default_tax_rate(); end if;
  return new;
end $$;
revoke execute on function public.trg_product_default_tax() from public, anon, authenticated;
drop trigger if exists default_tax on public.products;
create trigger default_tax before insert or update of tax_rate_id on public.products for each row execute function public.trg_product_default_tax();

-- الضريبة المشمولة لكل سطر (تُستخدم في المرتجع والاستبدال)
alter table public.sales_invoice_items add column if not exists tax_amount numeric(14,3);
alter table public.exchange_items add column if not exists tax_amount numeric(14,3);
grant select (tax_amount) on public.sales_invoice_items to authenticated;

-- ═══════════ 3) البيع: سعر شامل الضريبة + العميل إلزامي ═══════════
create or replace function public.fn_create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_shift public.shifts%rowtype;
  v_prof public.profiles%rowtype;
  v_inv uuid; v_inv_no text;
  it jsonb; pay jsonb;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_subtotal numeric := 0; v_discount numeric := 0; v_taxtotal numeric := 0;
  v_header_disc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_total numeric; v_paid numeric := 0; v_received numeric := 0; v_amt numeric; v_recv numeric;
  v_customer uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_change numeric; v_remaining numeric; v_lotcost numeric;
  v_client uuid := nullif(p ->> 'client_ref', '')::uuid;
  v_offline timestamptz := nullif(p ->> 'offline_created_at', '')::timestamptz;
  v_order uuid := nullif(p ->> 'sales_order_id', '')::uuid;
  v_base text := public.internal_base_currency(); v_pcur text; v_mcur text; v_pfc numeric; v_prate numeric;
  x record;
  v_gross numeric := 0; v_linedisc numeric := 0; v_factor numeric;
  v_cname text := nullif(btrim(coalesce(p ->> 'customer_name', '')), '');
  v_cphone text := nullif(regexp_replace(coalesce(p ->> 'customer_phone', ''), '[^0-9+]', '', 'g'), '');
  v_curphone text;
begin
  if not public.has_permission('pos','create') then raise exception 'FORBIDDEN'; end if;

  -- مزامنة بيع تم دون اتصال: إن سبق تسجيله يُعاد نفس الرد
  if v_client is not null then
    select id, invoice_no, total, paid_amount, change_amount, remaining into x from public.sales_invoices where client_ref = v_client;
    if found then
      return jsonb_build_object('id', x.id, 'invoice_no', x.invoice_no, 'total', x.total, 'paid', x.paid_amount,
                                'change', x.change_amount, 'remaining', x.remaining, 'duplicate', true);
    end if;
  end if;

  -- patch_26: اسم العميل ورقمه إلزاميان في كل بيع (يُنشأ العميل تلقائياً برقمه إن لم يكن مسجلاً)
  if v_customer is null and v_cphone is not null then
    select id into v_customer from public.customers where phone = v_cphone;
    if v_customer is null then
      if v_cname is null then raise exception 'CUSTOMER_REQUIRED'; end if;
      insert into public.customers (name, phone) values (v_cname, v_cphone)
      on conflict (phone) do update set phone = excluded.phone
      returning id into v_customer;
    end if;
  end if;
  if v_customer is not null then
    select phone into v_curphone from public.customers where id = v_customer;
    if not found then raise exception 'CUSTOMER_NOT_FOUND'; end if;
    if v_curphone is null and v_cphone is not null then
      update public.customers set phone = v_cphone where id = v_customer
        and not exists (select 1 from public.customers c2 where c2.phone = v_cphone);
      select phone into v_curphone from public.customers where id = v_customer;
    end if;
  end if;
  -- مبيعات دون اتصال سُجّلت قبل تفعيل الإلزام تُقبل كما هي
  if not (v_offline is not null and v_offline < timestamptz '2026-12-01 00:00+03') then
    if v_customer is null then raise exception 'CUSTOMER_REQUIRED'; end if;
    if v_curphone is null then raise exception 'CUSTOMER_PHONE_REQUIRED'; end if;
  end if;

  select * into v_shift from public.shifts where user_id = v_uid and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  select * into v_prof from public.profiles where id = v_uid;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_CART'; end if;
  if v_header_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
  if v_offline is not null and (v_offline > now() + interval '5 minutes' or v_offline < now() - interval '7 days') then
    v_offline := null;
  end if;

  insert into public.sales_invoices (branch_id, shift_id, customer_id, sold_by, client_ref, offline_created_at, invoice_date, sales_order_id)
  values (v_shift.branch_id, v_shift.id, v_customer, v_prof.employee_id, v_client, v_offline, coalesce(v_offline, now()), v_order)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND: %', it ->> 'product_id'; end if;

    v_qty   := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_disc  := coalesce((it ->> 'discount')::numeric, 0);
    v_rate  := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net   := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    -- patch_26: الأسعار شاملة الضريبة؛ تُستخرج الضريبة من السعر
    v_tax   := round(v_net * v_rate / (100 + v_rate), 3);

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_lotcost := public.internal_lot_cost(v_shift.branch_id, v_prod.id, v_qty, v_bal.avg_cost);
    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total, tax_amount)
    values (v_inv, v_prod.id, v_qty, v_price, v_lotcost, v_disc, v_rate, v_net, v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_lotcost, 'sales_invoices', v_inv);

    v_gross := v_gross + v_qty * v_price;
    v_linedisc := v_linedisc + v_disc;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := v_gross - v_discount;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  -- خصم الفاتورة يُخفّض الضريبة المشمولة بنسبته
  if v_header_disc > 0 and v_gross - v_linedisc > 0 then
    v_factor := v_total / (v_gross - v_linedisc);
    v_taxtotal := round(v_taxtotal * v_factor, 3);
    update public.sales_invoice_items set tax_amount = round(tax_amount * v_factor, 3) where invoice_id = v_inv;
  end if;
  -- القيد: الإجمالي = المجموع قبل الضريبة − الخصم + الضريبة
  v_subtotal := v_gross - v_taxtotal;

  for pay in select * from jsonb_array_elements(coalesce(p -> 'payments', '[]'::jsonb)) loop
    v_amt  := round((pay ->> 'amount')::numeric, 3);
    v_recv := coalesce((pay ->> 'received_amount')::numeric, v_amt);
    if v_amt is null or v_amt <= 0 then raise exception 'INVALID_PAYMENT'; end if;
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = (pay ->> 'payment_method_id')::uuid;
    v_pcur := nullif(nullif(pay ->> 'currency_code', ''), v_base);
    if v_mcur is distinct from v_pcur and v_pcur is not null then raise exception 'CURRENCY_MISMATCH'; end if;
    v_pcur := coalesce(v_pcur, v_mcur);
    v_prate := case when v_pcur is not null then coalesce(nullif(pay ->> 'exchange_rate', '')::numeric, public.fn_rate(v_pcur, current_date)) end;
    v_pfc := case when v_pcur is not null then coalesce(nullif(pay ->> 'amount_fc', '')::numeric, round(v_amt / v_prate, 3)) end;
    insert into public.sales_payments (invoice_id, payment_method_id, amount, received_amount, currency_code, amount_fc, exchange_rate)
    values (v_inv, (pay ->> 'payment_method_id')::uuid, v_amt, v_recv, v_pcur, v_pfc, v_prate);
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_shift.branch_id, v_shift.id, (pay ->> 'payment_method_id')::uuid, 'sale', 'in', v_amt, 'sales_invoices', v_inv);
    v_paid := v_paid + v_amt;
    v_received := v_received + v_recv;
  end loop;

  if v_paid > v_total + 0.0005 then raise exception 'OVERPAID'; end if;
  v_remaining := greatest(v_total - v_paid, 0);
  if v_remaining > 0 and v_customer is null then raise exception 'CUSTOMER_REQUIRED_FOR_CREDIT'; end if;
  v_change := greatest(v_received - v_paid, 0);

  update public.sales_invoices
     set subtotal = v_subtotal, discount = v_discount, tax_amount = v_taxtotal, total = v_total,
         paid_amount = v_paid, change_amount = v_change, remaining = v_remaining
   where id = v_inv;

  if v_order is not null then
    update public.sales_orders set status = 'converted', converted_invoice_id = v_inv
     where id = v_order and status in ('draft','sent','accepted');
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', v_total,
                            'paid', v_paid, 'change', v_change, 'remaining', v_remaining);
end $$;

-- ═══════════ 4) المرتجع والاستبدال ═══════════
create or replace function public.internal_post_sales_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.sales_returns%rowtype; v_gross numeric; v_tax numeric; v_cost numeric; v_net numeric;
begin
  select * into s from public.sales_returns where id = p_ret;
  if not found or s.status <> 'posted' then return; end if;

  select coalesce(sum(sri.refund_amount), 0),
         coalesce(sum(case when sii.line_total > 0
                      then sri.refund_amount * coalesce(sii.tax_amount, sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.line_total
                      else 0 end), 0),
         coalesce(sum(case when sri.condition = 'resalable' then sri.qty * sii.unit_cost else 0 end), 0)
    into v_gross, v_tax, v_cost
    from public.sales_return_items sri
    join public.sales_invoice_items sii on sii.id = sri.invoice_item_id
   where sri.return_id = p_ret;
  v_tax := round(v_tax, 3); v_cost := round(v_cost, 3); v_net := v_gross - v_tax;

  perform public.internal_post_je('sales_returns', p_ret::text, 'return', s.return_date::date, s.branch_id,
    'مرتجع مبيعات ' || s.return_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('sales_returns'), v_net, 0, s.branch_id),
      public.internal_line(public.internal_acc('vat_output'), v_tax, 0, s.branch_id),
      public.internal_line(public.internal_method_acc(s.refund_method_id), 0, v_gross - s.credit_amount, s.branch_id, 'رد قيمة المرتجع'),
      public.internal_line(public.internal_acc('receivables'), 0, s.credit_amount, s.branch_id, 'خصم المرتجع من الذمة', 'customer', s.customer_id),
      public.internal_line(public.internal_acc('inventory'), v_cost, 0, s.branch_id),
      public.internal_line(public.internal_acc('cogs'), 0, v_cost, s.branch_id)));
end $$;

create or replace function public.internal_post_exchange(p_ex uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  x public.exchanges%rowtype; v_rg numeric; v_rt numeric; v_ret_cost numeric; v_ret_tax numeric; v_ret_net numeric;
  v_given_net numeric; v_given_tax numeric; v_given_cost numeric; v_diff numeric; v_lines jsonb; v_gt numeric;
begin
  select * into x from public.exchanges where id = p_ex;
  if not found or x.status <> 'posted' then return; end if;

  select coalesce(sum(ei.qty * sii.line_total / sii.qty), 0),
         coalesce(sum(ei.qty * coalesce(sii.tax_amount, sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.qty), 0),
         coalesce(sum(case when ei.condition = 'resalable' then ei.qty * sii.unit_cost else 0 end), 0)
    into v_rg, v_rt, v_ret_cost
    from public.exchange_items ei join public.sales_invoice_items sii on sii.id = ei.invoice_item_id
   where ei.exchange_id = p_ex and ei.direction = 'returned';
  v_ret_tax := case when v_rg > 0 then round(x.returned_total * v_rt / v_rg, 3) else 0 end;
  v_ret_net := x.returned_total - v_ret_tax;
  v_ret_cost := round(v_ret_cost, 3);

  select coalesce(sum(qty * unit_price), 0), sum(tax_amount) into v_given_net, v_gt
    from public.exchange_items where exchange_id = p_ex and direction = 'given';
  if v_gt is not null then   -- patch_26: أسعار شاملة الضريبة
    v_given_tax := round(v_gt, 3);
    v_given_net := x.new_total - v_given_tax;
  else
    v_given_net := round(v_given_net, 2);
    v_given_tax := x.new_total - v_given_net;
  end if;

  select round(coalesce(sum(qty_out * unit_cost), 0), 2) into v_given_cost
    from public.stock_movements where ref_type = 'exchanges' and ref_id = p_ex and movement_type = 'exchange_out';

  v_diff := x.new_total - x.returned_total;
  v_lines := jsonb_build_array(
    public.internal_line(public.internal_acc('sales_returns'), v_ret_net, 0, x.branch_id),
    public.internal_line(public.internal_acc('vat_output'), v_ret_tax, 0, x.branch_id),
    public.internal_line(public.internal_acc('sales_revenue'), 0, v_given_net, x.branch_id),
    public.internal_line(public.internal_acc('vat_output'), 0, v_given_tax, x.branch_id),
    public.internal_line(public.internal_method_acc(x.settlement_method_id), greatest(v_diff, 0), greatest(-v_diff, 0), x.branch_id, 'تسوية فرق الاستبدال'),
    public.internal_line(public.internal_acc('inventory'), v_ret_cost, 0, x.branch_id),
    public.internal_line(public.internal_acc('cogs'), 0, v_ret_cost, x.branch_id),
    public.internal_line(public.internal_acc('cogs'), v_given_cost, 0, x.branch_id),
    public.internal_line(public.internal_acc('inventory'), 0, v_given_cost, x.branch_id));

  perform public.internal_post_je('exchanges', p_ex::text, 'exchange', x.created_at::date, x.branch_id,
                                  'استبدال ' || x.exchange_no, v_lines);
end $$;

create or replace function public.fn_post_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ex uuid; v_ex_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_rate numeric; v_line numeric; v_tax numeric; v_cond item_condition;
  v_ret_total numeric := 0; v_new_total numeric := 0; v_diff numeric;
  v_method uuid := nullif(p ->> 'settlement_method_id', '')::uuid;
begin
  if not public.has_permission('exchanges','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.sales_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_shift from public.shifts where user_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  if jsonb_array_length(coalesce(p -> 'returned', '[]'::jsonb)) = 0
     or jsonb_array_length(coalesce(p -> 'given', '[]'::jsonb)) = 0 then
    raise exception 'EXCHANGE_NEEDS_BOTH_SIDES';
  end if;

  insert into public.exchanges (original_invoice_id, branch_id, customer_id, shift_id, settlement_method_id, status)
  values (v_inv.id, v_inv.branch_id, v_inv.customer_id, v_shift.id, v_method, 'posted')
  returning id, exchange_no into v_ex, v_ex_no;

  -- المنتجات المُرجَعة
  for it in select * from jsonb_array_elements(p -> 'returned') loop
    select * into ii from public.sales_invoice_items
     where id = (it ->> 'invoice_item_id')::uuid and invoice_id = v_inv.id;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_cond := coalesce(nullif(it ->> 'condition', ''), 'resalable')::item_condition;
    v_line := round(ii.line_total / ii.qty * v_qty, 3);

    insert into public.exchange_items (exchange_id, direction, product_id, qty, unit_price, condition, invoice_item_id)
    values (v_ex, 'returned', ii.product_id, v_qty, round(ii.line_total / ii.qty, 3), v_cond, ii.id);

    if v_cond = 'resalable' then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (v_inv.branch_id, ii.product_id, 'exchange_in', v_qty, ii.unit_cost, 'exchanges', v_ex);
    else
      insert into public.damaged_items (branch_id, product_id, qty, unit_cost, reason, source_type, source_id)
      values (v_inv.branch_id, ii.product_id, v_qty, ii.unit_cost, 'استبدال - تالف', 'sales_return', v_ex);
    end if;
    v_ret_total := v_ret_total + v_line;
  end loop;

  -- المنتجات البديلة
  for it in select * from jsonb_array_elements(p -> 'given') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := coalesce((it ->> 'unit_price')::numeric, v_prod.retail_price);
    v_rate := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);

    select * into v_bal from public.stock_balances
     where branch_id = v_inv.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_tax := round(v_qty * v_price * v_rate / (100 + v_rate), 3);   -- patch_26: السعر شامل الضريبة
    insert into public.exchange_items (exchange_id, direction, product_id, qty, unit_price, condition, tax_amount)
    values (v_ex, 'given', v_prod.id, v_qty, v_price, 'resalable', v_tax);
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_inv.branch_id, v_prod.id, 'exchange_out', v_qty, v_bal.avg_cost, 'exchanges', v_ex);

    v_new_total := v_new_total + v_qty * v_price;
  end loop;

  v_ret_total := round(v_ret_total, 3); v_new_total := round(v_new_total, 3);
  v_diff := v_new_total - v_ret_total;

  update public.exchanges set returned_total = v_ret_total, new_total = v_new_total, difference = v_diff where id = v_ex;

  if v_diff > 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'sale', 'in', v_diff, 'exchanges', v_ex);
  elsif v_diff < 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'refund', 'out', abs(v_diff), 'exchanges', v_ex);
  end if;

  update public.sales_invoices set status = 'partially_returned' where id = v_inv.id and status = 'completed';

  return jsonb_build_object('id', v_ex, 'exchange_no', v_ex_no, 'returned_total', v_ret_total,
                            'new_total', v_new_total, 'difference', v_diff);
end $$;

-- ═══════════ 5) عروض الأسعار وأوامر البيع ═══════════
create or replace function public.fn_save_sales_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_kind text := coalesce(p ->> 'doc_kind', 'quote');
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.auth_branch_id());
  v_no text; v_status text; it jsonb; v_prod public.products%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sub numeric := 0; v_dsum numeric := 0; v_tsum numeric := 0; v_hdisc numeric := round(coalesce(nullif(p ->> 'discount', '')::numeric, 0), 3);
begin
  if v_kind not in ('quote','order') then raise exception 'INVALID_KIND'; end if;
  if not public.has_permission('sales_orders', case when v_id is null then 'create' else 'update' end) then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;
  if v_hdisc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
  if v_kind = 'order' and nullif(p ->> 'customer_id', '') is null then raise exception 'PARTY_REQUIRED'; end if;

  if v_id is not null then
    select status, order_no into v_status, v_no from public.sales_orders where id = v_id and public.can_access_branch(branch_id) for update;
    if not found then raise exception 'NOT_FOUND'; end if;
    if v_status not in ('draft','sent') then raise exception 'INVALID_STATUS: %', v_status; end if;
    delete from public.sales_order_items where order_id = v_id;
    update public.sales_orders
       set customer_id = nullif(p ->> 'customer_id', '')::uuid, customer_name = nullif(p ->> 'customer_name', ''),
           order_date = coalesce(nullif(p ->> 'order_date', '')::date, order_date), valid_until = nullif(p ->> 'valid_until', '')::date,
           delivery_date = nullif(p ->> 'delivery_date', '')::date, note = nullif(p ->> 'note', ''), terms = nullif(p ->> 'terms', '')
     where id = v_id;
  else
    v_no := public.internal_next_doc_no(case v_kind when 'quote' then 'quote' else 'sorder' end, v_branch);
    insert into public.sales_orders (order_no, doc_kind, branch_id, customer_id, customer_name, order_date, valid_until, delivery_date, note, terms,
                                     status)
    values (v_no, v_kind, v_branch, nullif(p ->> 'customer_id', '')::uuid, nullif(p ->> 'customer_name', ''),
            coalesce(nullif(p ->> 'order_date', '')::date, current_date), nullif(p ->> 'valid_until', '')::date,
            nullif(p ->> 'delivery_date', '')::date, nullif(p ->> 'note', ''), nullif(p ->> 'terms', ''),
            case v_kind when 'order' then 'accepted' else 'draft' end)
    returning id into v_id;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_prod from public.products where id = (it ->> 'product_id')::uuid and is_active;
    if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    v_price := round(coalesce(nullif(it ->> 'unit_price', '')::numeric, v_prod.retail_price), 3);
    v_disc := round(coalesce(nullif(it ->> 'discount', '')::numeric, 0), 3);
    v_rate := coalesce((select rate from public.tax_rates where id = v_prod.tax_rate_id and is_active), 0);
    v_net := v_qty * v_price - v_disc;
    if v_net < 0 or v_disc < 0 then raise exception 'INVALID_DISCOUNT'; end if;
    v_tax := round(v_net * v_rate / (100 + v_rate), 3);   -- patch_26: شامل الضريبة
    insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
    values (v_id, v_prod.id, v_qty, v_price, v_disc, v_rate, v_net);
    v_sub := v_sub + v_qty * v_price; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;

  update public.sales_orders
     set tax_amount = case when v_sub - v_dsum > 0 then round(v_tsum * (v_sub - v_dsum - v_hdisc) / (v_sub - v_dsum), 3) else 0 end,
         discount = round(v_dsum + v_hdisc, 3),
         total = round(v_sub - v_dsum - v_hdisc, 3)
   where id = v_id;
  update public.sales_orders set subtotal = round(v_sub, 3) - tax_amount where id = v_id;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

-- ═══════════ 6) حد الخصم والتحليل مع الأسعار الشاملة ═══════════
create or replace function public.trg_sod_pos_discount()
returns trigger language plpgsql security definer set search_path = public as $$
declare pol public.sod_policies%rowtype; v_pct numeric;
begin
  if coalesce(new.subtotal, 0) <= 0 or coalesce(new.discount, 0) <= 0 or auth.uid() is null then return new; end if;
  if tg_op = 'UPDATE' and new.discount = old.discount and new.subtotal = old.subtotal then return new; end if;
  select * into pol from public.sod_policies where key = 'pos_discount';
  if not found or not pol.enabled then return new; end if;
  -- patch_26: النسبة من الإجمالي شامل الضريبة
  v_pct := round(new.discount / (new.subtotal + coalesce(new.tax_amount, 0)) * 100, 2);
  if v_pct > pol.threshold and not public.has_permission('discounts', 'approve') then
    raise exception 'DISCOUNT_LIMIT: %', pol.threshold;
  end if;
  return new;
end $$;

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
           case when sii.tax_amount is not null then sii.line_total - sii.tax_amount else sii.qty * sii.unit_price - sii.discount end as net_line, sii.qty * sii.unit_cost as cost,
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
