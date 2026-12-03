-- patch_27: طريقة احتساب الضريبة اختيارية من مدير النظام: شاملة في السعر أو مضافة فوقه
insert into public.settings (key, value, branch_id)
select 'tax.prices_include', '{"value": true}'::jsonb, null
where not exists (select 1 from public.settings where key = 'tax.prices_include' and branch_id is null);

create or replace function public.internal_prices_include_tax() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select (value ->> 'value')::boolean from public.settings where key = 'tax.prices_include' and branch_id is null), true)
$$;
grant execute on function public.internal_prices_include_tax() to authenticated;
revoke execute on function public.internal_prices_include_tax() from anon;

-- تغيير الإعداد لمدير النظام فقط (مفروض من الخادم)
create or replace function public.trg_settings_admin_only() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return coalesce(new, old); end if;
  if coalesce(new.key, old.key) = 'tax.prices_include' and not public.is_super_admin() then
    raise exception 'FORBIDDEN';
  end if;
  if tg_op = 'UPDATE' and new.key = 'tax.prices_include' then
    perform public.internal_notify('tax_mode', 'تغيير طريقة احتساب الضريبة',
      case when (new.value ->> 'value')::boolean then 'الأسعار شاملة الضريبة' else 'الضريبة تُضاف فوق السعر' end,
      'settings', new.id, null, array['super_admin','head_office','accountant']);
  end if;
  return coalesce(new, old);
end $$;
revoke execute on function public.trg_settings_admin_only() from public, anon, authenticated;
drop trigger if exists admin_only on public.settings;
create trigger admin_only before insert or update or delete on public.settings for each row execute function public.trg_settings_admin_only();

-- كل فاتورة تحفظ الطريقة التي احتُسبت بها
alter table public.sales_invoices add column if not exists prices_include_tax boolean;
alter table public.sales_orders add column if not exists prices_include_tax boolean;
update public.sales_invoices si set prices_include_tax = true
 where prices_include_tax is null and exists (select 1 from public.sales_invoice_items i where i.invoice_id = si.id and i.tax_amount is not null);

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
  v_incl boolean := public.internal_prices_include_tax();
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

  insert into public.sales_invoices (branch_id, shift_id, customer_id, sold_by, client_ref, offline_created_at, invoice_date, sales_order_id, prices_include_tax)
  values (v_shift.branch_id, v_shift.id, v_customer, v_prof.employee_id, v_client, v_offline, coalesce(v_offline, now()), v_order, v_incl)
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
    -- patch_27: شاملة (تُستخرج من السعر) أو مضافة فوقه حسب إعداد مدير النظام
    v_tax   := case when v_incl then round(v_net * v_rate / (100 + v_rate), 3) else round(v_net * v_rate / 100, 3) end;

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_lotcost := public.internal_lot_cost(v_shift.branch_id, v_prod.id, v_qty, v_bal.avg_cost);
    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total, tax_amount)
    values (v_inv, v_prod.id, v_qty, v_price, v_lotcost, v_disc, v_rate, case when v_incl then v_net else v_net + v_tax end, v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_lotcost, 'sales_invoices', v_inv);

    v_gross := v_gross + v_qty * v_price;
    v_linedisc := v_linedisc + v_disc;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := case when v_incl then v_gross - v_discount else v_gross - v_discount + v_taxtotal end;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  -- شاملة: خصم الفاتورة يُخفّض الضريبة المشمولة بنسبته
  if v_incl and v_header_disc > 0 and v_gross - v_linedisc > 0 then
    v_factor := v_total / (v_gross - v_linedisc);
    v_taxtotal := round(v_taxtotal * v_factor, 3);
    update public.sales_invoice_items set tax_amount = round(tax_amount * v_factor, 3) where invoice_id = v_inv;
  end if;
  -- القيد: الإجمالي = المجموع قبل الضريبة − الخصم + الضريبة
  v_subtotal := case when v_incl then v_gross - v_taxtotal else v_gross end;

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

create or replace function public.fn_post_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ex uuid; v_ex_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_prod public.products%rowtype; v_bal public.stock_balances%rowtype;
  v_qty numeric; v_price numeric; v_rate numeric; v_line numeric; v_tax numeric; v_cond item_condition;
  v_ret_total numeric := 0; v_new_total numeric := 0; v_diff numeric;
  v_method uuid := nullif(p ->> 'settlement_method_id', '')::uuid;
  v_incl boolean := public.internal_prices_include_tax();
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

    v_tax := case when v_incl then round(v_qty * v_price * v_rate / (100 + v_rate), 3) else round(v_qty * v_price * v_rate / 100, 3) end;
    insert into public.exchange_items (exchange_id, direction, product_id, qty, unit_price, condition, tax_amount)
    values (v_ex, 'given', v_prod.id, v_qty, v_price, 'resalable', v_tax);
    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_inv.branch_id, v_prod.id, 'exchange_out', v_qty, v_bal.avg_cost, 'exchanges', v_ex);

    v_new_total := v_new_total + v_qty * v_price + case when v_incl then 0 else v_tax end;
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

create or replace function public.fn_save_sales_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_kind text := coalesce(p ->> 'doc_kind', 'quote');
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.auth_branch_id());
  v_no text; v_status text; it jsonb; v_prod public.products%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sub numeric := 0; v_dsum numeric := 0; v_tsum numeric := 0; v_hdisc numeric := round(coalesce(nullif(p ->> 'discount', '')::numeric, 0), 3);
  v_incl boolean := public.internal_prices_include_tax();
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
    v_tax := case when v_incl then round(v_net * v_rate / (100 + v_rate), 3) else round(v_net * v_rate / 100, 3) end;
    insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
    values (v_id, v_prod.id, v_qty, v_price, v_disc, v_rate, case when v_incl then v_net else v_net + v_tax end);
    v_sub := v_sub + v_qty * v_price; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;

  if v_incl then
    update public.sales_orders
       set tax_amount = case when v_sub - v_dsum > 0 then round(v_tsum * (v_sub - v_dsum - v_hdisc) / (v_sub - v_dsum), 3) else 0 end,
           discount = round(v_dsum + v_hdisc, 3),
           total = round(v_sub - v_dsum - v_hdisc, 3), prices_include_tax = true
     where id = v_id;
    update public.sales_orders set subtotal = round(v_sub, 3) - tax_amount where id = v_id;
  else
    update public.sales_orders
       set subtotal = round(v_sub, 3), discount = round(v_dsum + v_hdisc, 3), tax_amount = v_tsum,
           total = round(v_sub - v_dsum - v_hdisc + v_tsum, 3), prices_include_tax = false
     where id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

create or replace function public.trg_sod_pos_discount()
returns trigger language plpgsql security definer set search_path = public as $$
declare pol public.sod_policies%rowtype; v_pct numeric;
begin
  if coalesce(new.subtotal, 0) <= 0 or coalesce(new.discount, 0) <= 0 or auth.uid() is null then return new; end if;
  if tg_op = 'UPDATE' and new.discount = old.discount and new.subtotal = old.subtotal then return new; end if;
  select * into pol from public.sod_policies where key = 'pos_discount';
  if not found or not pol.enabled then return new; end if;
  -- النسبة من مجموع الأسعار كما يراها الكاشير (شاملة أو قبل الضريبة)
  v_pct := round(new.discount / (new.subtotal + case when coalesce(new.prices_include_tax, false) then coalesce(new.tax_amount, 0) else 0 end) * 100, 2);
  if v_pct > pol.threshold and not public.has_permission('discounts', 'approve') then
    raise exception 'DISCOUNT_LIMIT: %', pol.threshold;
  end if;
  return new;
end $$;
