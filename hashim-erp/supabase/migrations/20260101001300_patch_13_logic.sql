-- =====================================================================
--  تصحيح 13: المنطق (الدوال والـ Triggers والعروض) للإضافات الجديدة
--  كل مستند جديد يولّد قيداً مزدوجاً عبر محرك الترحيل نفسه، ويُرفض بتاريخ داخل فترة مقفلة.
--  العملة الأجنبية: كل سطر قيد على طرف/حساب بعملة أجنبية يحمل المبلغ بالعملة الأجنبية وسعره،
--  وفروق العملة المحققة تُرحَّل عند السداد، وغير المحققة بإعادة التقييم (مع عكس تلقائي).
-- =====================================================================

-- ═════════════════════════ A) العملات ═════════════════════════
create or replace function public.internal_base_currency() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select code from public.currencies where is_base limit 1), 'OMR')
$$;

-- سعر الصرف في تاريخ (آخر سعر قبله، وإلا أقدم سعر متاح)
create or replace function public.fn_rate(p_currency text, p_date date default current_date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric;
begin
  if p_currency is null or p_currency = public.internal_base_currency() then return 1; end if;
  select rate into v from public.exchange_rates
   where currency_code = p_currency and rate_date <= coalesce(p_date, current_date)
   order by rate_date desc limit 1;
  if v is null then
    select rate into v from public.exchange_rates where currency_code = p_currency order by rate_date limit 1;
  end if;
  if v is null then raise exception 'RATE_MISSING: %', p_currency; end if;
  return v;
end $$;

-- سطر قيد مع عملة أجنبية ومركز تكلفة (اختياريان)
create or replace function public.internal_line_fc(p_account uuid, p_debit numeric, p_credit numeric,
  p_branch uuid default null, p_memo text default null, p_party_type text default null, p_party uuid default null,
  p_currency text default null, p_amount_fc numeric default null, p_rate numeric default null, p_cost_center uuid default null)
returns jsonb language sql immutable set search_path = public as $$
  select public.internal_line(p_account, p_debit, p_credit, p_branch, p_memo, p_party_type, p_party)
      || jsonb_strip_nulls(jsonb_build_object(
           'cost_center_id', p_cost_center,
           'currency_code', p_currency,
           'amount_fc', case when p_currency is not null then p_amount_fc end,
           'fx_rate', case when p_currency is not null then p_rate end))
$$;

-- متوسط سعر الطرف الدفتري (الرصيد بالأساسية ÷ الرصيد بالأجنبية)، وإلا سعر اليوم
create or replace function public.internal_party_book_rate(p_type text, p_party uuid, p_cur text, p_date date default current_date)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select case when sum(amount_fc) <> 0 and sum(debit - credit) / sum(amount_fc) > 0
                 then sum(debit - credit) / sum(amount_fc) end
       from public.journal_lines
      where party_type = p_type and party_id = p_party and currency_code = p_cur),
    public.fn_rate(p_cur, p_date))
$$;

-- حماية العملة الأساسية بعد بدء القيود
create or replace function public.trg_currency_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.is_base then raise exception 'BASE_CURRENCY_LOCKED'; end if;
    return old;
  end if;
  if tg_op = 'UPDATE' and (new.is_base is distinct from old.is_base or new.code is distinct from old.code)
     and exists (select 1 from public.journal_entries) then
    raise exception 'BASE_CURRENCY_LOCKED';
  end if;
  if new.is_base then new.is_active := true; end if;
  return new;
end $$;
drop trigger if exists currency_guard on public.currencies;
create trigger currency_guard before update or delete on public.currencies
  for each row execute function public.trg_currency_guard();

-- عملة الطرف لا تتغير بعد وجود قيود عليه
create or replace function public.trg_party_currency_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_type text := case tg_table_name when 'customers' then 'customer' else 'supplier' end;
begin
  if new.currency_code = public.internal_base_currency() then new.currency_code := null; end if;
  if tg_op = 'UPDATE' and new.currency_code is distinct from old.currency_code
     and exists (select 1 from public.journal_lines where party_type = v_type and party_id = old.id) then
    raise exception 'PARTY_HAS_ENTRIES: لا يمكن تغيير عملة طرف عليه قيود';
  end if;
  return new;
end $$;
drop trigger if exists currency_guard on public.customers;
create trigger currency_guard before insert or update of currency_code on public.customers
  for each row execute function public.trg_party_currency_guard();
drop trigger if exists currency_guard on public.suppliers;
create trigger currency_guard before insert or update of currency_code on public.suppliers
  for each row execute function public.trg_party_currency_guard();

-- طريقة دفع بعملة أجنبية: حساب محاسبي مستقل بنفس العملة (يُنشأ تلقائياً إن لزم)
create or replace function public.trg_method_currency() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_base text := public.internal_base_currency(); v_acur text; v_parent uuid; v_code text; v_acc uuid; v_shared boolean;
begin
  if new.currency_code = v_base then new.currency_code := null; end if;
  if tg_op = 'UPDATE' and new.currency_code is distinct from old.currency_code
     and exists (select 1 from public.cash_transactions where payment_method_id = old.id) then
    raise exception 'METHOD_HAS_TRANSACTIONS: لا يمكن تغيير عملة طريقة دفع عليها حركات';
  end if;
  if new.currency_code is null then return new; end if;

  if new.account_id is not null then
    select currency_code into v_acur from public.accounts where id = new.account_id;
    v_shared := exists (select 1 from public.payment_methods m where m.account_id = new.account_id and m.id <> new.id
                         and coalesce(m.currency_code, v_base) <> new.currency_code);
    if v_acur is distinct from new.currency_code then
      if v_acur is null and not v_shared and not exists (select 1 from public.journal_lines where account_id = new.account_id) then
        update public.accounts set currency_code = new.currency_code where id = new.account_id;
      else
        new.account_id := null;
      end if;
    elsif v_shared then
      new.account_id := null;
    end if;
  end if;

  if new.account_id is null then
    select id into v_parent from public.accounts where code = '11' and is_group;
    if v_parent is null then select id into v_parent from public.accounts where code = '1' and is_group; end if;
    select s.c::text into v_code
      from (select generate_series(1105, 1109) as c union all select generate_series(1180, 1199)) s
     where not exists (select 1 from public.accounts a where a.code = s.c::text)
     order by s.c limit 1;
    if v_code is null then raise exception 'NO_FREE_ACCOUNT_CODE'; end if;
    insert into public.accounts (code, name, account_type, parent_id, is_group, currency_code)
    values (v_code, new.name || ' (' || new.currency_code || ')', 'asset', v_parent, false, new.currency_code)
    returning id into v_acc;
    new.account_id := v_acc;
  end if;
  return new;
end $$;
drop trigger if exists method_currency on public.payment_methods;
create trigger method_currency before insert or update of currency_code, account_id on public.payment_methods
  for each row execute function public.trg_method_currency();

-- ═════════════════════════ B) محرك الترحيل (مع العملة الأجنبية) ═════════════════════════
create or replace function public.internal_post_je(
  p_source_type text, p_source_id text, p_event text, p_date date, p_branch uuid,
  p_desc text, p_lines jsonb, p_replace boolean default false) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_old uuid; l jsonb; v_n int := 0; v_net numeric;
begin
  if p_source_type is not null then
    select id into v_old from public.journal_entries
     where source_type = p_source_type and source_id = p_source_id and source_event = p_event
       and reversal_of is null and status = 'posted';
    if v_old is not null then
      if not p_replace then return v_old; end if;
      perform public.internal_reverse_je(v_old, p_date, 'تحديث المصدر');
    end if;
  end if;

  if not exists (
    select 1 from jsonb_array_elements(p_lines) e
     where round(coalesce((e ->> 'debit')::numeric, 0) - coalesce((e ->> 'credit')::numeric, 0), 3) <> 0
  ) then return null; end if;

  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event)
  values (coalesce(p_date, current_date), p_branch, p_desc, p_source_type, p_source_id, p_event)
  returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_net := round(coalesce((l ->> 'debit')::numeric, 0) - coalesce((l ->> 'credit')::numeric, 0), 3);
    continue when v_net = 0;
    v_n := v_n + 1;
    insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id,
                                      cost_center_id, currency_code, amount_fc, fx_rate)
    values (v_id, v_n, (l ->> 'account_id')::uuid, coalesce(nullif(l ->> 'branch_id', '')::uuid, p_branch),
            greatest(v_net, 0), greatest(-v_net, 0), l ->> 'memo', l ->> 'party_type', nullif(l ->> 'party_id', '')::uuid,
            nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'currency_code', ''),
            round((l ->> 'amount_fc')::numeric, 3), (l ->> 'fx_rate')::numeric);
  end loop;
  return v_id;
end $$;

create or replace function public.internal_reverse_je(p_entry uuid, p_date date default current_date, p_reason text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.journal_entries%rowtype; v_id uuid;
begin
  select * into e from public.journal_entries where id = p_entry for update;
  if not found then raise exception 'ENTRY_NOT_FOUND'; end if;
  if e.status <> 'posted' or e.reversal_of is not null then raise exception 'ENTRY_NOT_REVERSIBLE'; end if;
  insert into public.journal_entries (entry_date, branch_id, description, source_type, source_id, source_event, reversal_of)
  values (coalesce(p_date, current_date), e.branch_id,
          'عكس القيد ' || e.entry_no || coalesce(' — ' || p_reason, ''), e.source_type, e.source_id, e.source_event, e.id)
  returning id into v_id;
  insert into public.journal_lines (entry_id, line_no, account_id, branch_id, debit, credit, memo, party_type, party_id,
                                    cost_center_id, currency_code, amount_fc, fx_rate)
  select v_id, line_no, account_id, branch_id, credit, debit, memo, party_type, party_id,
         cost_center_id, currency_code, -amount_fc, fx_rate
    from public.journal_lines where entry_id = e.id;
  update public.journal_entries set status = 'reversed', reversed_by = v_id where id = e.id;
  return v_id;
end $$;

-- تعبئة المبلغ بالعملة الأجنبية تلقائياً لسطر على طرف/حساب بعملة أجنبية (بسعر تاريخ القيد)
create or replace function public.trg_jl_fc() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_base text := public.internal_base_currency(); v_cur text; v_date date;
begin
  if new.currency_code = v_base then new.currency_code := null; end if;
  if new.currency_code is not null and new.amount_fc is not null then
    if new.fx_rate is null then
      new.fx_rate := case when new.amount_fc <> 0 then abs((new.debit - new.credit) / new.amount_fc) end;
    end if;
    return new;
  end if;
  if new.currency_code is null then
    if new.party_type = 'supplier' then select currency_code into v_cur from public.suppliers where id = new.party_id;
    elsif new.party_type = 'customer' then select currency_code into v_cur from public.customers where id = new.party_id; end if;
    if v_cur is null or v_cur = v_base then select currency_code into v_cur from public.accounts where id = new.account_id; end if;
    if v_cur is null or v_cur = v_base then new.amount_fc := null; new.fx_rate := null; return new; end if;
    new.currency_code := v_cur;
  end if;
  if new.fx_rate is null then
    select entry_date into v_date from public.journal_entries where id = new.entry_id;
    new.fx_rate := public.fn_rate(new.currency_code, v_date);
  end if;
  new.amount_fc := round((new.debit - new.credit) / new.fx_rate, 3);
  return new;
end $$;
drop trigger if exists jl_fc on public.journal_lines;
create trigger jl_fc before insert on public.journal_lines for each row execute function public.trg_jl_fc();

-- ═════════════════════════ C) الأرصدة الافتتاحية بعملة الطرف ═════════════════════════
create or replace function public.internal_post_customer_opening(p_cust uuid, p_replace boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare c public.customers%rowtype; v_main uuid := public.internal_main_branch(); v_cur text; v_rate numeric := 1; v_b numeric;
begin
  select * into c from public.customers where id = p_cust;
  if not found then return; end if;
  v_cur := nullif(c.currency_code, public.internal_base_currency());
  if v_cur is not null then v_rate := public.fn_rate(v_cur, c.created_at::date); end if;
  v_b := round(c.opening_balance * v_rate, 3);
  perform public.internal_post_je('customers', p_cust::text, 'opening', c.created_at::date, v_main,
    'رصيد افتتاحي للعميل ' || c.name,
    jsonb_build_array(
      public.internal_line_fc(public.internal_acc('receivables'), v_b, 0, v_main, null, 'customer', p_cust, v_cur, c.opening_balance, v_rate),
      public.internal_line(public.internal_acc('opening_equity'), 0, v_b, v_main)), p_replace);
end $$;

create or replace function public.internal_post_supplier_opening(p_sup uuid, p_replace boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare s public.suppliers%rowtype; v_main uuid := public.internal_main_branch(); v_cur text; v_rate numeric := 1; v_b numeric;
begin
  select * into s from public.suppliers where id = p_sup;
  if not found then return; end if;
  v_cur := nullif(s.currency_code, public.internal_base_currency());
  if v_cur is not null then v_rate := public.fn_rate(v_cur, s.created_at::date); end if;
  v_b := round(s.opening_balance * v_rate, 3);
  perform public.internal_post_je('suppliers', p_sup::text, 'opening', s.created_at::date, v_main,
    'رصيد افتتاحي للمورد ' || s.name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('opening_equity'), v_b, 0, v_main),
      public.internal_line_fc(public.internal_acc('payables'), 0, v_b, v_main, null, 'supplier', p_sup, v_cur, -s.opening_balance, v_rate)), p_replace);
end $$;

-- ═════════════════════════ D) المشتريات: عملة أجنبية + أمر شراء + دفعات وانتهاء + استحقاق ═════════════════════════
-- p = { supplier_id, branch_id, invoice_date?, due_date?, currency_code?, exchange_rate?, purchase_order_id?,
--       discount?, extra_costs?, paid_amount?, payment_method_id?, note?,
--       items:[{product_id, qty, unit_cost, discount?, tax_rate?, batch_no?, expiry_date?}] }  — المبالغ بعملة الفاتورة
create or replace function public.fn_post_purchase(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := (p ->> 'branch_id')::uuid;
  v_supplier uuid := (p ->> 'supplier_id')::uuid;
  v_date date := coalesce(nullif(p ->> 'invoice_date', '')::date, current_date);
  v_base text := public.internal_base_currency();
  v_sup public.suppliers%rowtype; v_cur text; v_rate numeric;
  v_po uuid := nullif(p ->> 'purchase_order_id', '')::uuid; v_po_status text; v_po_supplier uuid;
  v_inv uuid; v_inv_no text; it jsonb; v_mv bigint; v_prod uuid; v_track boolean;
  v_hdisc numeric := coalesce((p ->> 'discount')::numeric, 0);
  v_extra numeric := coalesce((p ->> 'extra_costs')::numeric, 0);
  v_paid  numeric := coalesce((p ->> 'paid_amount')::numeric, 0);
  v_qty numeric; v_cost numeric; v_disc numeric; v_trate numeric; v_net numeric; v_tax numeric;
  v_sum_net numeric := 0; v_subtotal numeric := 0; v_ldisc numeric := 0; v_taxtotal numeric := 0;
  v_alloc numeric; v_landed numeric; v_total numeric;
  b_sub numeric; b_disc numeric; b_tax numeric; b_extra numeric; b_total numeric;
  v_batch text; v_exp date;
begin
  if not public.has_permission('purchases','create') then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_INVOICE'; end if;
  select * into v_sup from public.suppliers where id = v_supplier;
  if not found then raise exception 'PARTY_REQUIRED'; end if;

  v_cur := coalesce(nullif(p ->> 'currency_code', ''), v_sup.currency_code, v_base);
  if v_cur <> coalesce(v_sup.currency_code, v_base) then raise exception 'CURRENCY_MISMATCH'; end if;
  v_rate := case when v_cur = v_base then 1
                 else coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date)) end;
  if v_rate is null or v_rate <= 0 then raise exception 'INVALID_RATE'; end if;

  if v_po is not null then
    select status, supplier_id into v_po_status, v_po_supplier from public.purchase_orders where id = v_po for update;
    if not found then raise exception 'PO_NOT_FOUND'; end if;
    if v_po_supplier <> v_supplier then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_po_status not in ('approved','partially_received') then raise exception 'PO_NOT_APPROVED'; end if;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_sum_net := v_sum_net + (it ->> 'qty')::numeric * (it ->> 'unit_cost')::numeric
                 - coalesce((it ->> 'discount')::numeric, 0);
  end loop;
  v_alloc := v_extra - v_hdisc;

  insert into public.purchase_invoices (supplier_id, branch_id, invoice_date, note, status, currency_code, exchange_rate,
                                        due_date, purchase_order_id)
  values (v_supplier, v_branch, v_date, p ->> 'note', 'posted', nullif(v_cur, v_base), v_rate,
          coalesce(nullif(p ->> 'due_date', '')::date, v_date + coalesce(v_sup.payment_terms_days, 0)), v_po)
  returning id, invoice_no into v_inv, v_inv_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_prod := (it ->> 'product_id')::uuid;
    v_qty  := (it ->> 'qty')::numeric;
    v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := coalesce((it ->> 'discount')::numeric, 0);
    v_trate := coalesce((it ->> 'tax_rate')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    v_net := v_qty * v_cost - v_disc;
    v_tax := round(v_net * v_trate / 100, 3);
    v_landed := case when v_sum_net > 0 then (v_net + v_alloc * v_net / v_sum_net) / v_qty else v_cost end;
    v_landed := greatest(v_landed, 0) * v_rate;
    v_batch := nullif(trim(it ->> 'batch_no'), '');
    v_exp := nullif(it ->> 'expiry_date', '')::date;
    select track_expiry into v_track from public.products where id = v_prod;
    if coalesce(v_track, false) and v_exp is null then raise exception 'EXPIRY_REQUIRED'; end if;

    insert into public.purchase_invoice_items (invoice_id, product_id, qty, unit_cost, discount, tax_rate, line_total,
                                               unit_cost_fc, batch_no, expiry_date)
    values (v_inv, v_prod, v_qty, round(v_cost * v_rate, 4), round(v_disc * v_rate, 3), v_trate,
            round((v_net + v_tax) * v_rate, 3), case when v_cur <> v_base then v_cost end, v_batch, v_exp);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, lot_price, ref_type, ref_id)
    values (v_branch, v_prod, 'purchase', v_qty, v_landed, round(v_net / v_qty * v_rate, 3), 'purchase_invoices', v_inv)
    returning id into v_mv;

    if v_batch is not null or v_exp is not null then
      insert into public.product_batches (branch_id, product_id, batch_no, expiry_date, qty_received, qty_remaining,
                                          movement_id, source_type, source_id)
      values (v_branch, v_prod, v_batch, v_exp, v_qty, v_qty, v_mv, 'purchase_invoices', v_inv);
    end if;

    update public.products set cost_price = round(v_landed, 3) where id = v_prod;

    if v_po is not null then
      update public.purchase_order_items set received_qty = received_qty + v_qty where po_id = v_po and product_id = v_prod;
    end if;

    v_subtotal := v_subtotal + v_qty * v_cost;
    v_ldisc := v_ldisc + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_ldisc := v_ldisc + v_hdisc;
  v_total := v_subtotal - v_ldisc + v_taxtotal + v_extra;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;
  if v_paid < 0 or v_paid > v_total then raise exception 'INVALID_PAID_AMOUNT'; end if;

  b_sub := round(v_subtotal * v_rate, 3); b_disc := round(v_ldisc * v_rate, 3);
  b_tax := round(v_taxtotal * v_rate, 3); b_extra := round(v_extra * v_rate, 3);
  b_total := b_sub - b_disc + b_tax + b_extra;

  update public.purchase_invoices
     set subtotal = b_sub, discount = b_disc, tax_amount = b_tax, extra_costs = b_extra,
         total = b_total, paid_amount = 0, remaining = b_total, payment_status = 'unpaid',
         total_fc = case when v_cur <> v_base then round(v_total, 3) end, paid_fc = 0,
         remaining_fc = case when v_cur <> v_base then round(v_total, 3) end
   where id = v_inv;

  if v_po is not null then
    update public.purchase_orders po
       set status = case when exists (select 1 from public.purchase_order_items i where i.po_id = v_po and i.received_qty < i.qty)
                         then 'partially_received' else 'received' end
     where po.id = v_po;
  end if;

  if v_paid > 0 then
    insert into public.supplier_payments (supplier_id, invoice_id, amount, payment_method_id, paid_at, currency_code, amount_fc, exchange_rate)
    values (v_supplier, v_inv, case when v_cur <> v_base then round(v_paid * v_rate, 3) else v_paid end,
            nullif(p ->> 'payment_method_id', '')::uuid, v_date,
            nullif(v_cur, v_base), case when v_cur <> v_base then round(v_paid, 3) end, case when v_cur <> v_base then v_rate end);
  end if;

  return jsonb_build_object('id', v_inv, 'invoice_no', v_inv_no, 'total', b_total, 'total_fc', case when v_cur <> v_base then v_total end,
                            'paid', v_paid, 'remaining', v_total - v_paid);
end $$;

create or replace function public.internal_post_purchase(p_inv uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i public.purchase_invoices%rowtype; v_cur text;
begin
  select * into i from public.purchase_invoices where id = p_inv;
  if not found or i.status <> 'posted' then return; end if;
  v_cur := nullif(i.currency_code, public.internal_base_currency());
  perform public.internal_post_je('purchase_invoices', p_inv::text, 'purchase', i.invoice_date, i.branch_id,
    'فاتورة شراء ' || i.invoice_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('inventory'), i.total - i.tax_amount, 0, i.branch_id),
      public.internal_line(public.internal_acc('vat_input'), i.tax_amount, 0, i.branch_id),
      public.internal_line_fc(public.internal_acc('payables'), 0, i.total, i.branch_id, null, 'supplier', i.supplier_id,
                              v_cur, -i.total_fc, i.exchange_rate)));
end $$;

create or replace function public.internal_post_purchase_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_r public.purchase_returns%rowtype; v_tax numeric; v_inv public.purchase_invoices%rowtype; v_cur text;
begin
  select * into v_r from public.purchase_returns where id = p_ret;
  if not found or v_r.status <> 'posted' then return; end if;
  select * into v_inv from public.purchase_invoices where id = v_r.invoice_id;
  v_cur := nullif(v_inv.currency_code, public.internal_base_currency());
  select round(coalesce(sum(case when ii.line_total > 0
                           then pri.line_total * (ii.line_total - (ii.qty * ii.unit_cost - ii.discount)) / ii.line_total
                           else 0 end), 0), 3)
    into v_tax
    from public.purchase_return_items pri
    left join lateral (select x.* from public.purchase_invoice_items x
                        where x.invoice_id = v_r.invoice_id and x.product_id = pri.product_id limit 1) ii on true
   where pri.return_id = p_ret;
  perform public.internal_post_je('purchase_returns', p_ret::text, 'return', v_r.return_date, v_r.branch_id,
    'مرتجع مشتريات ' || v_r.return_no,
    jsonb_build_array(
      public.internal_line_fc(public.internal_acc('payables'), v_r.total, 0, v_r.branch_id, null, 'supplier', v_r.supplier_id,
                              v_cur, case when v_cur is not null then round(v_r.total / v_inv.exchange_rate, 3) end, v_inv.exchange_rate),
      public.internal_line(public.internal_acc('inventory'), 0, v_r.total - v_tax, v_r.branch_id),
      public.internal_line(public.internal_acc('vat_input'), 0, v_tax, v_r.branch_id)));
end $$;

-- ═════════════════════════ E) فواتير الخدمات الآجلة ═════════════════════════
-- p = { supplier_id, branch_id, bill_date?, due_date?, supplier_ref?, currency_code?, exchange_rate?, note?,
--       lines:[{account_id, amount, tax_rate?, cost_center_id?, description?}] }  — المبالغ بعملة المورد
create or replace function public.fn_create_supplier_bill(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_sup public.suppliers%rowtype; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'bill_date', '')::date, current_date);
  v_base text := public.internal_base_currency(); v_cur text; v_rate numeric;
  v_id uuid; v_no text; l jsonb; v_n int := 0; a public.accounts%rowtype;
  v_amt numeric; v_trate numeric; v_tax numeric; v_b numeric; v_bt numeric;
  v_sub_fc numeric := 0; v_tax_fc numeric := 0; v_sub_b numeric := 0; v_tax_b numeric := 0; v_lines jsonb := '[]'::jsonb;
begin
  if not public.has_permission('supplier_bills','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_sup from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid;
  if not found then raise exception 'PARTY_REQUIRED'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(v_date);
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;
  v_cur := nullif(coalesce(nullif(p ->> 'currency_code', ''), v_sup.currency_code), v_base);
  if v_cur is distinct from nullif(v_sup.currency_code, v_base) then raise exception 'CURRENCY_MISMATCH'; end if;
  v_rate := case when v_cur is null then 1 else coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date)) end;
  if v_rate <= 0 then raise exception 'INVALID_RATE'; end if;

  insert into public.supplier_bills (supplier_id, branch_id, bill_date, due_date, supplier_ref, currency_code, exchange_rate, note)
  values (v_sup.id, v_branch, v_date, coalesce(nullif(p ->> 'due_date', '')::date, v_date + v_sup.payment_terms_days),
          nullif(p ->> 'supplier_ref', ''), v_cur, v_rate, nullif(p ->> 'note', ''))
  returning id, bill_no into v_id, v_no;

  for l in select * from jsonb_array_elements(p -> 'lines') loop
    select * into a from public.accounts where id = nullif(l ->> 'account_id', '')::uuid;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if a.account_type not in ('expense','asset') or exists (select 1 from public.account_mappings m where m.account_id = a.id
         and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody','cash_default')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
    v_amt := round(coalesce((l ->> 'amount')::numeric, 0), 3);
    if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    v_trate := coalesce(nullif(l ->> 'tax_rate', '')::numeric, 0);
    v_tax := round(v_amt * v_trate / 100, 3);
    v_n := v_n + 1;
    insert into public.supplier_bill_lines (bill_id, line_no, account_id, cost_center_id, description, amount, tax_rate, tax_amount)
    values (v_id, v_n, a.id, nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'description', ''), v_amt, v_trate, v_tax);
    v_b := round(v_amt * v_rate, 3); v_bt := round(v_tax * v_rate, 3);
    v_lines := v_lines || public.internal_line_cc(a.id, v_b, 0, v_branch, nullif(l ->> 'description', ''), null, null,
                                                  nullif(l ->> 'cost_center_id', '')::uuid);
    v_sub_fc := v_sub_fc + v_amt; v_tax_fc := v_tax_fc + v_tax; v_sub_b := v_sub_b + v_b; v_tax_b := v_tax_b + v_bt;
  end loop;

  v_lines := v_lines
    || public.internal_line(public.internal_acc('vat_input'), v_tax_b, 0, v_branch)
    || public.internal_line_fc(public.internal_acc('payables'), 0, v_sub_b + v_tax_b, v_branch, null, 'supplier', v_sup.id,
                               v_cur, -(v_sub_fc + v_tax_fc), v_rate);

  update public.supplier_bills
     set subtotal = v_sub_b, tax_amount = v_tax_b, total = v_sub_b + v_tax_b, remaining = v_sub_b + v_tax_b,
         total_fc = case when v_cur is not null then v_sub_fc + v_tax_fc end,
         remaining_fc = case when v_cur is not null then v_sub_fc + v_tax_fc end
   where id = v_id;

  perform public.internal_post_je('supplier_bills', v_id::text, 'post', v_date, v_branch,
    'فاتورة خدمات ' || v_no || ' — ' || v_sup.name || coalesce(' (' || nullif(p ->> 'supplier_ref', '') || ')', ''), v_lines);
  return jsonb_build_object('id', v_id, 'bill_no', v_no, 'total', v_sub_b + v_tax_b);
end $$;

create or replace function public.fn_cancel_supplier_bill(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare b public.supplier_bills%rowtype; v_je uuid;
begin
  if not public.has_permission('supplier_bills','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into b from public.supplier_bills where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if b.status <> 'posted' then raise exception 'INVALID_STATUS: %', b.status; end if;
  if not public.can_access_branch(b.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if b.paid_amount > 0 or b.paid_fc > 0 then raise exception 'DOC_HAS_PAYMENTS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'supplier_bills' and source_id = b.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء فاتورة الخدمات')); end if;
  update public.supplier_bills set status = 'cancelled', remaining = 0, remaining_fc = case when remaining_fc is not null then 0 end,
         cancelled_at = now(), cancelled_by = auth.uid() where id = b.id;
end $$;

-- ═════════════════════════ F) الدفعات: تخصيص بالعملة الأجنبية + فروق العملة المحققة ═════════════════════════
create or replace function public.trg_supplier_payment_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_inv public.purchase_invoices%rowtype; v_bill public.supplier_bills%rowtype; v_base text := public.internal_base_currency();
begin
  if new.invoice_id is not null and new.bill_id is not null then raise exception 'INVALID_ALLOCATION'; end if;
  if new.invoice_id is not null then
    select * into v_inv from public.purchase_invoices where id = new.invoice_id for update;
    if not found or v_inv.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
    if v_inv.supplier_id <> new.supplier_id then raise exception 'SUPPLIER_MISMATCH'; end if;
    if v_inv.currency_code is not null and v_inv.currency_code <> v_base and v_inv.total_fc is not null then
      if new.amount_fc is null or coalesce(new.currency_code, '') <> v_inv.currency_code then raise exception 'CURRENCY_MISMATCH'; end if;
      if new.amount_fc > v_inv.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set paid_fc = paid_fc + new.amount_fc,
             remaining_fc = remaining_fc - new.amount_fc,
             paid_amount = paid_amount + round(new.amount_fc * exchange_rate, 3),
             remaining = case when remaining_fc - new.amount_fc <= 0.0005 then 0
                              else greatest(remaining - round(new.amount_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - new.amount_fc <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.invoice_id;
    else
      if new.amount > v_inv.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set paid_amount = paid_amount + new.amount,
             remaining = greatest(remaining - new.amount, 0),
             payment_status = (case when remaining - new.amount <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.invoice_id;
    end if;
  elsif new.bill_id is not null then
    select * into v_bill from public.supplier_bills where id = new.bill_id for update;
    if not found or v_bill.status <> 'posted' then raise exception 'INVALID_INVOICE'; end if;
    if v_bill.supplier_id <> new.supplier_id then raise exception 'SUPPLIER_MISMATCH'; end if;
    if v_bill.currency_code is not null and v_bill.total_fc is not null then
      if new.amount_fc is null or coalesce(new.currency_code, '') <> v_bill.currency_code then raise exception 'CURRENCY_MISMATCH'; end if;
      if new.amount_fc > v_bill.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.supplier_bills
         set paid_fc = paid_fc + new.amount_fc,
             remaining_fc = remaining_fc - new.amount_fc,
             paid_amount = paid_amount + round(new.amount_fc * exchange_rate, 3),
             remaining = case when remaining_fc - new.amount_fc <= 0.0005 then 0
                              else greatest(remaining - round(new.amount_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - new.amount_fc <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.bill_id;
    else
      if new.amount > v_bill.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.supplier_bills
         set paid_amount = paid_amount + new.amount,
             remaining = greatest(remaining - new.amount, 0),
             payment_status = (case when remaining - new.amount <= 0.0005 then 'paid' else 'partial' end)::public.pay_status
       where id = new.bill_id;
    end if;
  end if;
  return new;
end $$;

create or replace function public.trg_supplier_payment_cash() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_branch uuid;
begin
  select branch_id into v_branch from public.purchase_invoices where id = new.invoice_id;
  if v_branch is null then select branch_id into v_branch from public.supplier_bills where id = new.bill_id; end if;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  if v_branch is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, new.payment_method_id, 'supplier_payment', 'out', new.amount, 'supplier_payments', new.id);
  end if;
  return new;
end $$;

create or replace function public.internal_post_supplier_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  p public.supplier_payments%rowtype; v_branch uuid; v_base text := public.internal_base_currency();
  v_cur text; v_mcur text; v_book numeric; v_ap numeric; v_diff numeric; v_lines jsonb; v_date date;
begin
  select * into p from public.supplier_payments where id = p_pay;
  if not found then return; end if;
  v_date := p.paid_at::date;
  select branch_id into v_branch from public.purchase_invoices where id = p.invoice_id;
  if v_branch is null then select branch_id into v_branch from public.supplier_bills where id = p.bill_id; end if;
  v_branch := coalesce(v_branch, public.internal_main_branch());
  v_cur := nullif(p.currency_code, v_base);

  if v_cur is null or p.amount_fc is null then
    v_lines := jsonb_build_array(
      public.internal_line(public.internal_acc('payables'), p.amount, 0, v_branch, null, 'supplier', p.supplier_id),
      public.internal_line(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch));
  else
    v_book := coalesce((select exchange_rate from public.purchase_invoices where id = p.invoice_id),
                       (select exchange_rate from public.supplier_bills where id = p.bill_id),
                       public.internal_party_book_rate('supplier', p.supplier_id, v_cur, v_date));
    v_ap := round(p.amount_fc * v_book, 3);
    v_diff := v_ap - p.amount;       -- موجب = ربح (دفعنا بالأساسية أقل من القيمة الدفترية)
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = p.payment_method_id;
    v_lines := jsonb_build_array(
      public.internal_line_fc(public.internal_acc('payables'), v_ap, 0, v_branch, null, 'supplier', p.supplier_id, v_cur, p.amount_fc, v_book),
      case when v_mcur = v_cur
        then public.internal_line_fc(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch, null, null, null,
                                     v_cur, -p.amount_fc, p.exchange_rate)
        else public.internal_line(public.internal_method_acc(p.payment_method_id), 0, p.amount, v_branch) end);
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, v_branch, 'فرق عملة محقق');
    elsif v_diff < 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, v_branch, 'فرق عملة محقق');
    end if;
  end if;
  perform public.internal_post_je('supplier_payments', p_pay::text, 'pay', v_date, v_branch, 'دفعة لمورد', v_lines);
end $$;

create or replace function public.internal_post_customer_payment(p_pay uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.customer_payments%rowtype; v_base text := public.internal_base_currency();
  v_cur text; v_mcur text; v_book numeric; v_ar numeric; v_diff numeric; v_lines jsonb;
begin
  select * into c from public.customer_payments where id = p_pay;
  if not found then return; end if;
  v_cur := nullif(c.currency_code, v_base);
  if v_cur is null or c.amount_fc is null then
    v_lines := jsonb_build_array(
      public.internal_line(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id),
      public.internal_line(public.internal_acc('receivables'), 0, c.amount, c.branch_id, null, 'customer', c.customer_id));
  else
    v_book := public.internal_party_book_rate('customer', c.customer_id, v_cur, c.paid_at::date);
    v_ar := round(c.amount_fc * v_book, 3);
    v_diff := c.amount - v_ar;       -- موجب = ربح (قبضنا بالأساسية أكثر من القيمة الدفترية)
    select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = c.payment_method_id;
    v_lines := jsonb_build_array(
      case when v_mcur = v_cur
        then public.internal_line_fc(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id, null, null, null,
                                     v_cur, c.amount_fc, c.exchange_rate)
        else public.internal_line(public.internal_method_acc(c.payment_method_id), c.amount, 0, c.branch_id) end,
      public.internal_line_fc(public.internal_acc('receivables'), 0, v_ar, c.branch_id, null, 'customer', c.customer_id, v_cur, -c.amount_fc, v_book));
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, c.branch_id, 'فرق عملة محقق');
    elsif v_diff < 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, c.branch_id, 'فرق عملة محقق');
    end if;
  end if;
  perform public.internal_post_je('customer_payments', p_pay::text, 'collect', c.paid_at::date, c.branch_id, 'تحصيل من عميل', v_lines);
end $$;

-- ═════════════════════════ G) سندات القبض والصرف (عملة أجنبية + تخصيص على فاتورة خدمات) ═════════════════════════
create or replace function public.fn_create_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_type text := p ->> 'voucher_type';
  v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid;
  v_amount numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  v_date date := coalesce(nullif(p ->> 'voucher_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid;
  v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid;
  v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid;
  v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_sinv uuid := nullif(p ->> 'sales_invoice_id', '')::uuid;
  v_pinv uuid := nullif(p ->> 'purchase_invoice_id', '')::uuid;
  v_bill uuid := nullif(p ->> 'supplier_bill_id', '')::uuid;
  v_desc text := nullif(p ->> 'description', '');
  v_base text := public.internal_base_currency();
  v_cur text := nullif(nullif(p ->> 'currency_code', ''), public.internal_base_currency());
  v_fc numeric := round(nullif(p ->> 'amount_fc', '')::numeric, 3);
  v_rate numeric; v_pcur text; v_mcur text;
  v_id uuid; v_no text; v_link uuid; v_ltable text; v_macc uuid; v_other jsonb; v_sign numeric;
begin
  if not public.has_permission('vouchers', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_type not in ('receipt','payment') then raise exception 'INVALID_VOUCHER_TYPE'; end if;
  if v_party not in ('customer','supplier','employee','account') then raise exception 'INVALID_PARTY'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if not exists (select 1 from public.payment_methods where id = v_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);

  if v_cur is not null then
    if v_fc is null or v_fc <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date));
    if v_rate <= 0 then raise exception 'INVALID_RATE'; end if;
    v_amount := round(v_fc * v_rate, 3);
  else
    v_fc := null; v_rate := null;
  end if;
  if v_amount <= 0 then raise exception 'INVALID_AMOUNT'; end if;

  if v_party = 'customer' and v_cust is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'supplier' and v_sup is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'employee' and v_emp is null then raise exception 'PARTY_REQUIRED'; end if;
  if v_party = 'account' then
    if v_counter is null then raise exception 'ACCOUNT_REQUIRED'; end if;
    if exists (select 1 from public.account_mappings m where m.account_id = v_counter
                and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL: استخدم نوع الطرف المناسب (عميل/مورد/موظف) لهذا الحساب';
    end if;
  end if;
  if v_party = 'employee' and v_type = 'receipt' then
    raise exception 'EMPLOYEE_RECEIPT_NOT_ALLOWED: استرداد السلف يتم بالخصم من الراتب';
  end if;
  if v_party = 'employee' and v_cur is not null then raise exception 'CURRENCY_MISMATCH'; end if;

  -- العملة: عملة الطرف = عملة السند، وطريقة الدفع بالعملة الأساسية أو بنفس العملة
  v_pcur := nullif(case v_party when 'customer' then (select currency_code from public.customers where id = v_cust)
                                when 'supplier' then (select currency_code from public.suppliers where id = v_sup) end, v_base);
  if v_party in ('customer','supplier') and v_pcur is distinct from v_cur then raise exception 'CURRENCY_MISMATCH'; end if;
  select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = v_method;
  if v_mcur is not null and v_mcur is distinct from v_cur then raise exception 'CURRENCY_MISMATCH'; end if;

  if v_sinv is not null and (v_party <> 'customer' or v_type <> 'receipt'
     or not exists (select 1 from public.sales_invoices where id = v_sinv and customer_id = v_cust)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_pinv is not null and v_bill is not null then raise exception 'INVALID_ALLOCATION'; end if;
  if v_pinv is not null and (v_party <> 'supplier' or v_type <> 'payment'
     or not exists (select 1 from public.purchase_invoices where id = v_pinv and supplier_id = v_sup)) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;
  if v_bill is not null and (v_party <> 'supplier' or v_type <> 'payment'
     or not exists (select 1 from public.supplier_bills where id = v_bill and supplier_id = v_sup and status = 'posted')) then
    raise exception 'INVOICE_PARTY_MISMATCH';
  end if;

  v_no := public.internal_next_doc_no(case v_type when 'receipt' then 'rcpt' else 'pymt' end, v_branch);
  insert into public.vouchers (voucher_no, voucher_type, voucher_date, branch_id, payment_method_id, amount, party_type,
                               customer_id, supplier_id, employee_id, counter_account_id, cost_center_id,
                               sales_invoice_id, purchase_invoice_id, supplier_bill_id, ref_no, description,
                               currency_code, amount_fc, exchange_rate)
  values (v_no, v_type, v_date, v_branch, v_method, v_amount, v_party,
          case when v_party = 'customer' then v_cust end, case when v_party = 'supplier' then v_sup end,
          case when v_party = 'employee' then v_emp end, case when v_party = 'account' then v_counter end, v_cc,
          v_sinv, v_pinv, v_bill, nullif(p ->> 'ref_no', ''), v_desc, v_cur, v_fc, v_rate)
  returning id into v_id;

  if v_party = 'customer' and v_type = 'receipt' then
    insert into public.customer_payments (customer_id, invoice_id, branch_id, amount, payment_method_id, paid_at,
                                          currency_code, amount_fc, exchange_rate)
    values (v_cust, v_sinv, v_branch, v_amount, v_method, v_date, v_cur, v_fc, v_rate) returning id into v_link;
    v_ltable := 'customer_payments';
  elsif v_party = 'supplier' and v_type = 'payment' then
    insert into public.supplier_payments (supplier_id, invoice_id, bill_id, amount, payment_method_id, paid_at, ref_no, note,
                                          currency_code, amount_fc, exchange_rate)
    values (v_sup, v_pinv, v_bill, v_amount, v_method, v_date, coalesce(nullif(p ->> 'ref_no', ''), v_no), v_desc,
            v_cur, v_fc, v_rate) returning id into v_link;
    v_ltable := 'supplier_payments';
  elsif v_party = 'employee' then
    insert into public.employee_adjustments (employee_id, adj_type, amount, adj_date, reason, payment_method_id)
    values (v_emp, 'advance', v_amount, v_date, coalesce(v_desc, 'سند صرف ' || v_no), v_method) returning id into v_link;
    v_ltable := 'employee_adjustments';
  else
    -- قيد مباشر: حساب عام، أو رد مبلغ لعميل، أو استرداد مبلغ من مورد
    v_macc := public.internal_method_acc(v_method);
    v_sign := case when v_type = 'receipt' then -1 else 1 end;  -- إشارة السطر المقابل
    v_other := case v_party
      when 'customer' then public.internal_line_fc(public.internal_acc('receivables'), 0, 0, v_branch, v_no, 'customer', v_cust, v_cur, v_sign * v_fc, v_rate)
      when 'supplier' then public.internal_line_fc(public.internal_acc('payables'), 0, 0, v_branch, v_no, 'supplier', v_sup, v_cur, v_sign * v_fc, v_rate)
      else public.internal_line_cc(v_counter, 0, 0, v_branch, v_no, null, null, v_cc) end;
    v_other := v_other || case when v_type = 'receipt' then jsonb_build_object('debit', 0, 'credit', v_amount)
                               else jsonb_build_object('debit', v_amount, 'credit', 0) end;
    perform public.internal_post_je('vouchers', v_id::text, 'post', v_date, v_branch,
      case v_type when 'receipt' then 'سند قبض ' else 'سند صرف ' end || v_no || coalesce(' — ' || v_desc, ''),
      jsonb_build_array(
        public.internal_line_fc(v_macc, case when v_type = 'receipt' then v_amount else 0 end,
                                case when v_type = 'payment' then v_amount else 0 end, v_branch, null, null, null,
                                case when v_mcur is not null then v_cur end, -v_sign * v_fc, v_rate),
        v_other));
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'voucher', (case when v_type = 'receipt' then 'in' else 'out' end)::public.flow_direction,
            v_amount, 'vouchers', v_id);
  end if;

  update public.vouchers set linked_table = v_ltable, linked_id = v_link where id = v_id;
  return jsonb_build_object('id', v_id, 'voucher_no', v_no, 'amount', v_amount);
end $$;

-- ═════════════════════════ H) المبيعات: بيع بدون اتصال (منع التكرار) + أمر البيع + دفع بعملة أجنبية ═════════════════════════
-- p = { client_ref?, offline_created_at?, sales_order_id?, customer_id?, discount?, items:[...],
--       payments:[{payment_method_id, amount, received_amount?, currency_code?, amount_fc?, exchange_rate?}] }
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
    v_tax   := round(v_net * v_rate / 100, 3);

    select * into v_bal from public.stock_balances
     where branch_id = v_shift.branch_id and product_id = v_prod.id for update;
    if not found or (v_bal.qty_on_hand - v_bal.qty_reserved) < v_qty then
      raise exception 'INSUFFICIENT_STOCK: %', v_prod.name;
    end if;

    v_lotcost := public.internal_lot_cost(v_shift.branch_id, v_prod.id, v_qty, v_bal.avg_cost);
    insert into public.sales_invoice_items (invoice_id, product_id, qty, unit_price, unit_cost, discount, tax_rate, line_total)
    values (v_inv, v_prod.id, v_qty, v_price, v_lotcost, v_disc, v_rate, v_net + v_tax);

    insert into public.stock_movements (branch_id, product_id, movement_type, qty_out, unit_cost, ref_type, ref_id)
    values (v_shift.branch_id, v_prod.id, 'sale', v_qty, v_lotcost, 'sales_invoices', v_inv);

    v_subtotal := v_subtotal + v_qty * v_price;
    v_discount := v_discount + v_disc;
    v_taxtotal := v_taxtotal + v_tax;
  end loop;

  v_discount := v_discount + v_header_disc;
  v_total := v_subtotal - v_discount + v_taxtotal;
  if v_total < 0 then raise exception 'INVALID_TOTAL'; end if;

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

-- الاستحقاق وحد الائتمان للعميل
create or replace function public.trg_sales_invoice_terms() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_c public.customers%rowtype; v_bal numeric;
begin
  if new.customer_id is null then return new; end if;
  select * into v_c from public.customers where id = new.customer_id;
  if new.due_date is null then
    new.due_date := (coalesce(new.invoice_date, now()))::date + coalesce(v_c.payment_terms_days, 0);
  end if;
  if tg_op = 'UPDATE' and v_c.credit_limit is not null and new.remaining > coalesce(old.remaining, 0) then
    select coalesce(sum(debit - credit), 0) into v_bal from public.journal_lines
     where party_type = 'customer' and party_id = new.customer_id;
    if v_bal + new.remaining > v_c.credit_limit and not public.has_permission('sales','approve') then
      raise exception 'CREDIT_LIMIT_EXCEEDED: %', greatest(v_c.credit_limit - v_bal, 0);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists terms on public.sales_invoices;
create trigger terms before insert or update of remaining, customer_id on public.sales_invoices
  for each row execute function public.trg_sales_invoice_terms();

-- إغلاق الوردية: النقدية بالعملة الأجنبية لا تدخل في رصيد الصندوق المتوقع (تُعدّ بعملتها)
create or replace function public.fn_close_shift(p_shift uuid, p_actual_cash numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.shifts%rowtype; v_base text := public.internal_base_currency();
  v_total numeric; v_cash_sales numeric; v_other numeric; v_returns numeric; v_net_cash numeric; v_expected numeric;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found then raise exception 'SHIFT_NOT_FOUND'; end if;
  if s.status <> 'open' then raise exception 'SHIFT_NOT_OPEN'; end if;
  if s.user_id <> auth.uid() then
    if not public.can_access_pos_branch(s.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
    if not public.has_permission('shifts','approve') then raise exception 'FORBIDDEN'; end if;
  end if;
  if p_actual_cash is null or p_actual_cash < 0 then raise exception 'INVALID_ACTUAL_CASH'; end if;

  select coalesce(sum(total), 0) into v_total
    from public.sales_invoices where shift_id = s.id and status <> 'cancelled';

  select coalesce(sum(sp.amount) filter (where pm.is_cash and coalesce(pm.currency_code, v_base) = v_base), 0),
         coalesce(sum(sp.amount) filter (where not (pm.is_cash and coalesce(pm.currency_code, v_base) = v_base)), 0)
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
   where ct.shift_id = s.id and pm.is_cash and coalesce(pm.currency_code, v_base) = v_base;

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

-- ═════════════════════════ I) مرتجع فاتورة آجلة: يُخفّض ذمة العميل بدل رد نقدي ═════════════════════════
alter table public.sales_returns add column if not exists credit_amount numeric(15,3) not null default 0;

create or replace function public.fn_post_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_inv public.sales_invoices%rowtype; v_shift public.shifts%rowtype;
  v_ret uuid; v_ret_no text; it jsonb; ii public.sales_invoice_items%rowtype;
  v_qty numeric; v_prev numeric; v_amt numeric; v_total numeric := 0; v_cond public.item_condition;
  v_method uuid := nullif(p ->> 'refund_method_id', '')::uuid; v_all boolean; v_credit numeric := 0;
begin
  if not public.has_permission('returns','create') then raise exception 'FORBIDDEN'; end if;
  select * into v_inv from public.sales_invoices where id = (p ->> 'invoice_id')::uuid for update;
  if not found or v_inv.status = 'cancelled' then raise exception 'INVALID_INVOICE'; end if;
  if not public.can_access_branch(v_inv.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_shift from public.shifts where user_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'EMPTY_RETURN'; end if;

  insert into public.sales_returns (invoice_id, branch_id, customer_id, shift_id, refund_method_id, reason, status, approved_by)
  values (v_inv.id, v_inv.branch_id, v_inv.customer_id, v_shift.id, v_method, p ->> 'reason', 'posted', auth.uid())
  returning id, return_no into v_ret, v_ret_no;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    select * into ii from public.sales_invoice_items
     where id = (it ->> 'invoice_item_id')::uuid and invoice_id = v_inv.id;
    if not found then raise exception 'ITEM_NOT_IN_INVOICE'; end if;
    v_qty := (it ->> 'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;

    select coalesce(sum(sri.qty), 0) into v_prev
      from public.sales_return_items sri join public.sales_returns sr on sr.id = sri.return_id
     where sri.invoice_item_id = ii.id and sr.status = 'posted';
    if v_prev + v_qty > ii.qty then raise exception 'RETURN_EXCEEDS_SOLD'; end if;

    v_amt  := round(ii.line_total / ii.qty * v_qty, 3);
    v_cond := coalesce(nullif(it ->> 'condition', ''), 'resalable')::public.item_condition;

    insert into public.sales_return_items (return_id, invoice_item_id, product_id, qty, reason, condition, refund_amount)
    values (v_ret, ii.id, ii.product_id, v_qty, it ->> 'reason', v_cond, v_amt);

    if v_cond = 'resalable' then
      insert into public.stock_movements (branch_id, product_id, movement_type, qty_in, unit_cost, ref_type, ref_id)
      values (v_inv.branch_id, ii.product_id, 'sale_return', v_qty, ii.unit_cost, 'sales_returns', v_ret);
    else
      insert into public.damaged_items (branch_id, product_id, qty, unit_cost, reason, source_type, source_id)
      values (v_inv.branch_id, ii.product_id, v_qty, ii.unit_cost, coalesce(it ->> 'reason', p ->> 'reason'), 'sales_return', v_ret);
    end if;
    v_total := v_total + v_amt;
  end loop;

  -- الجزء غير المسدد من فاتورة آجلة يُخصم من ذمة العميل، والباقي يُرد نقداً
  if v_inv.customer_id is not null and v_inv.remaining > 0 then
    v_credit := least(v_total, v_inv.remaining);
    update public.sales_invoices set remaining = remaining - v_credit where id = v_inv.id;
  end if;

  update public.sales_returns set refund_amount = v_total, credit_amount = v_credit where id = v_ret;

  if v_total - v_credit > 0 then
    insert into public.cash_transactions (branch_id, shift_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_inv.branch_id, v_shift.id, v_method, 'refund', 'out', v_total - v_credit, 'sales_returns', v_ret);
  end if;

  select not exists (
    select 1 from public.sales_invoice_items sii
     where sii.invoice_id = v_inv.id
       and sii.qty > coalesce((select sum(sri.qty)
                                 from public.sales_return_items sri
                                 join public.sales_returns sr on sr.id = sri.return_id
                                where sri.invoice_item_id = sii.id and sr.status = 'posted'), 0))
    into v_all;
  update public.sales_invoices
     set status = (case when v_all then 'returned' else 'partially_returned' end)::public.sale_status
   where id = v_inv.id;

  return jsonb_build_object('id', v_ret, 'return_no', v_ret_no, 'refund_amount', v_total - v_credit, 'credit_amount', v_credit);
end $$;

create or replace function public.internal_post_sales_return(p_ret uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.sales_returns%rowtype; v_gross numeric; v_tax numeric; v_cost numeric; v_net numeric;
begin
  select * into s from public.sales_returns where id = p_ret;
  if not found or s.status <> 'posted' then return; end if;

  select coalesce(sum(sri.refund_amount), 0),
         coalesce(sum(case when sii.line_total > 0
                      then sri.refund_amount * (sii.line_total - (sii.qty * sii.unit_price - sii.discount)) / sii.line_total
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

-- ═════════════════════════ J) الأرصدة من الأستاذ العام (مصدر واحد للحقيقة) + أعمار الديون حسب الاستحقاق ═════════════════════════
create or replace function public.fn_party_balances(p_type text)
returns table (party_id uuid, balance numeric, balance_fc numeric)
language sql stable security definer set search_path = public as $$
  select l.party_id, sum(l.debit - l.credit), sum(coalesce(l.amount_fc, 0))
    from public.journal_lines l
   where l.party_type = p_type and l.party_id is not null
     and (public.has_permission('accounting', 'view')
          or public.has_permission(case p_type when 'customer' then 'customers' when 'supplier' then 'suppliers' else 'employees' end, 'view'))
   group by l.party_id
$$;

create or replace view public.v_customer_balance with (security_invoker = true) as
select c.id as customer_id, c.name, c.phone, c.opening_balance,
  coalesce(x.total_sales, 0) as total_sales, coalesce(x.total_paid, 0) as total_paid,
  coalesce(b.balance, 0) as balance_due,
  coalesce(c.currency_code, public.internal_base_currency()) as currency_code,
  case when c.currency_code is not null then coalesce(b.balance_fc, 0) end as balance_fc,
  c.credit_limit,
  case when c.credit_limit is not null then c.credit_limit - coalesce(b.balance, 0) end as credit_available
from public.customers c
left join (
  select customer_id, sum(total) as total_sales, sum(paid_amount) as total_paid
    from public.sales_invoices where status <> 'cancelled' and customer_id is not null group by customer_id) x
  on x.customer_id = c.id
left join public.fn_party_balances('customer') b on b.party_id = c.id;

create or replace view public.v_supplier_balance with (security_invoker = true) as
select s.id as supplier_id, s.name, s.phone, s.opening_balance,
  coalesce((select sum(total) from public.purchase_invoices pi where pi.supplier_id = s.id and pi.status = 'posted'), 0)
    + coalesce((select sum(total) from public.supplier_bills sb where sb.supplier_id = s.id and sb.status = 'posted'), 0) as total_purchases,
  coalesce((select sum(amount) from public.supplier_payments sp where sp.supplier_id = s.id), 0) as total_paid,
  coalesce((select sum(total) from public.purchase_returns pr where pr.supplier_id = s.id and pr.status = 'posted'), 0) as total_returns,
  -coalesce(b.balance, 0) as balance,
  coalesce(s.currency_code, public.internal_base_currency()) as currency_code,
  case when s.currency_code is not null then -coalesce(b.balance_fc, 0) end as balance_fc
from public.suppliers s
left join public.fn_party_balances('supplier') b on b.party_id = s.id;

drop function if exists public.fn_ar_aging(date, uuid);
create function public.fn_ar_aging(p_as_of date default current_date, p_branch uuid default null)
returns table (customer_id uuid, customer_name text, phone text, not_due numeric, b0_30 numeric, b31_60 numeric,
               b61_90 numeric, b90_plus numeric, credits numeric, total numeric, currency_code text, total_fc numeric)
language sql stable security invoker set search_path = public as $$
  with led as (
    select l.party_id, sum(l.debit - l.credit) as bal, sum(coalesce(l.amount_fc, 0)) as bal_fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.party_type = 'customer' and e.entry_date <= p_as_of and (p_branch is null or l.branch_id = p_branch)
     group by l.party_id
  ), inv as (
    select i.customer_id, (p_as_of - coalesce(i.due_date, i.invoice_date::date)) as od, i.remaining
      from public.sales_invoices i
     where i.status <> 'cancelled' and i.customer_id is not null and i.remaining > 0
       and i.invoice_date::date <= p_as_of and (p_branch is null or i.branch_id = p_branch)
  ), agg as (
    select inv.customer_id,
           coalesce(sum(remaining) filter (where od < 0), 0) as nd,
           coalesce(sum(remaining) filter (where od between 0 and 30), 0) as a,
           coalesce(sum(remaining) filter (where od between 31 and 60), 0) as b,
           coalesce(sum(remaining) filter (where od between 61 and 90), 0) as c,
           coalesce(sum(remaining) filter (where od > 90), 0) as d,
           coalesce(sum(remaining), 0) as s
      from inv group by inv.customer_id
  )
  select c.id, c.name, c.phone, coalesce(g.nd, 0), coalesce(g.a, 0), coalesce(g.b, 0), coalesce(g.c, 0), coalesce(g.d, 0),
         coalesce(led.bal, 0) - coalesce(g.s, 0), coalesce(led.bal, 0),
         coalesce(c.currency_code, public.internal_base_currency()),
         case when c.currency_code is not null then led.bal_fc end
    from public.customers c
    left join led on led.party_id = c.id
    left join agg g on g.customer_id = c.id
   where coalesce(led.bal, 0) <> 0 or coalesce(g.s, 0) <> 0
   order by 10 desc
$$;

drop function if exists public.fn_ap_aging(date);
create function public.fn_ap_aging(p_as_of date default current_date)
returns table (supplier_id uuid, supplier_name text, phone text, not_due numeric, b0_30 numeric, b31_60 numeric,
               b61_90 numeric, b90_plus numeric, credits numeric, total numeric, currency_code text, total_fc numeric)
language sql stable security invoker set search_path = public as $$
  with led as (
    select l.party_id, sum(l.credit - l.debit) as bal, -sum(coalesce(l.amount_fc, 0)) as bal_fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.party_type = 'supplier' and e.entry_date <= p_as_of
     group by l.party_id
  ), inv as (
    select i.supplier_id, (p_as_of - coalesce(i.due_date, i.invoice_date)) as od, i.remaining
      from public.purchase_invoices i where i.status = 'posted' and i.remaining > 0 and i.invoice_date <= p_as_of
    union all
    select b.supplier_id, (p_as_of - coalesce(b.due_date, b.bill_date)), b.remaining
      from public.supplier_bills b where b.status = 'posted' and b.remaining > 0 and b.bill_date <= p_as_of
  ), agg as (
    select inv.supplier_id,
           coalesce(sum(remaining) filter (where od < 0), 0) as nd,
           coalesce(sum(remaining) filter (where od between 0 and 30), 0) as a,
           coalesce(sum(remaining) filter (where od between 31 and 60), 0) as b,
           coalesce(sum(remaining) filter (where od between 61 and 90), 0) as c,
           coalesce(sum(remaining) filter (where od > 90), 0) as d,
           coalesce(sum(remaining), 0) as s
      from inv group by inv.supplier_id
  )
  select s.id, s.name, s.phone, coalesce(g.nd, 0), coalesce(g.a, 0), coalesce(g.b, 0), coalesce(g.c, 0), coalesce(g.d, 0),
         coalesce(led.bal, 0) - coalesce(g.s, 0), coalesce(led.bal, 0),
         coalesce(s.currency_code, public.internal_base_currency()),
         case when s.currency_code is not null then led.bal_fc end
    from public.suppliers s
    left join led on led.party_id = s.id
    left join agg g on g.supplier_id = s.id
   where coalesce(led.bal, 0) <> 0 or coalesce(g.s, 0) <> 0
   order by 10 desc
$$;

-- ═════════════════════════ K) إعادة تقييم العملات الأجنبية (فروق غير محققة) ═════════════════════════
create or replace function public.fn_fx_revaluation(p_date date default current_date, p_auto_reverse boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := gen_random_uuid(); r record; v_rate numeric; v_target numeric; v_diff numeric;
  v_lines jsonb := '[]'::jsonb; v_det jsonb := '[]'::jsonb; v_gain numeric := 0; v_loss numeric := 0;
  v_je uuid; v_rev uuid; v_main uuid := public.internal_main_branch();
begin
  if not public.has_permission('accounting','approve') then raise exception 'FORBIDDEN'; end if;
  perform public.internal_assert_open(p_date);
  for r in
    select l.account_id, l.party_type, l.party_id, l.currency_code, l.branch_id,
           sum(l.debit - l.credit) as base, sum(coalesce(l.amount_fc, 0)) as fc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where l.currency_code is not null and e.entry_date <= p_date
     group by l.account_id, l.party_type, l.party_id, l.currency_code, l.branch_id
  loop
    v_rate := public.fn_rate(r.currency_code, p_date);
    v_target := round(r.fc * v_rate, 3);
    v_diff := v_target - r.base;
    continue when abs(v_diff) < 0.001;
    v_lines := v_lines || public.internal_line_fc(r.account_id, greatest(v_diff, 0), greatest(-v_diff, 0), r.branch_id,
                                                  'إعادة تقييم ' || r.currency_code, r.party_type, r.party_id, r.currency_code, 0, v_rate);
    if v_diff > 0 then
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, r.branch_id, 'أرباح إعادة تقييم العملات');
      v_gain := v_gain + v_diff;
    else
      v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, r.branch_id, 'خسائر إعادة تقييم العملات');
      v_loss := v_loss - v_diff;
    end if;
    v_det := v_det || jsonb_build_object('account_id', r.account_id, 'party_type', r.party_type, 'party_id', r.party_id,
                                         'currency', r.currency_code, 'fc', r.fc, 'book', r.base, 'rate', v_rate,
                                         'target', v_target, 'diff', v_diff);
  end loop;
  if jsonb_array_length(v_det) = 0 then return jsonb_build_object('lines', 0, 'gain', 0, 'loss', 0); end if;

  insert into public.fx_revaluations (id, reval_date, branch_id, total_gain, total_loss, details)
  values (v_id, p_date, v_main, v_gain, v_loss, v_det);
  v_je := public.internal_post_je('fx_revaluations', v_id::text, 'reval', p_date, v_main,
                                  'إعادة تقييم العملات الأجنبية في ' || to_char(p_date, 'YYYY-MM-DD'), v_lines);
  if p_auto_reverse then
    v_rev := public.internal_reverse_je(v_je, p_date + 1, 'عكس تلقائي لإعادة التقييم');
  end if;
  update public.fx_revaluations set entry_id = v_je, reversal_entry_id = v_rev where id = v_id;
  return jsonb_build_object('id', v_id, 'gain', v_gain, 'loss', v_loss, 'lines', jsonb_array_length(v_det));
end $$;

-- ═════════════════════════ L) إشعارات دائن ومدين ═════════════════════════
-- p = { note_type: credit|debit, party_type: customer|supplier, customer_id?|supplier_id?, branch_id, note_date?,
--       amount (بعملة الطرف، قبل الضريبة), tax_rate?, account_id?, cost_center_id?, sales_invoice_id?, purchase_invoice_id?, reason, exchange_rate? }
create or replace function public.fn_create_party_note(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_type text := p ->> 'note_type'; v_party text := p ->> 'party_type';
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'note_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_sup uuid := nullif(p ->> 'supplier_id', '')::uuid;
  v_sinv uuid := nullif(p ->> 'sales_invoice_id', '')::uuid; v_pinv uuid := nullif(p ->> 'purchase_invoice_id', '')::uuid;
  v_base text := public.internal_base_currency(); v_cur text; v_rate numeric := 1;
  v_amt numeric; v_trate numeric; v_tax numeric; v_fc numeric; a_b numeric; t_b numeric; v_total numeric;
  v_acc uuid := nullif(p ->> 'account_id', '')::uuid; v_cc uuid := nullif(p ->> 'cost_center_id', '')::uuid;
  v_ctrl uuid; v_vat uuid; v_reduces boolean; v_id uuid; v_no text; v_lines jsonb; a public.accounts%rowtype;
  v_si public.sales_invoices%rowtype; v_pi public.purchase_invoices%rowtype; v_pfc numeric;
begin
  if not public.has_permission('party_notes','create') then raise exception 'FORBIDDEN'; end if;
  if v_type not in ('credit','debit') then raise exception 'INVALID_KIND'; end if;
  if v_party not in ('customer','supplier') then raise exception 'INVALID_PARTY'; end if;
  if (v_party = 'customer' and v_cust is null) or (v_party = 'supplier' and v_sup is null) then raise exception 'PARTY_REQUIRED'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'reason'), '') is null then raise exception 'REASON_REQUIRED'; end if;
  perform public.internal_assert_open(v_date);

  v_cur := nullif(case v_party when 'customer' then (select currency_code from public.customers where id = v_cust)
                               else (select currency_code from public.suppliers where id = v_sup) end, v_base);
  if v_cur is not null then
    v_rate := coalesce(nullif(p ->> 'exchange_rate', '')::numeric, public.fn_rate(v_cur, v_date));
  end if;
  v_amt := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  v_trate := coalesce(nullif(p ->> 'tax_rate', '')::numeric, 0);
  v_tax := round(v_amt * v_trate / 100, 3);
  v_fc := v_amt + v_tax;
  a_b := round(v_amt * v_rate, 3); t_b := round(v_tax * v_rate, 3); v_total := a_b + t_b;

  -- يخفّض الرصيد: إشعار دائن لعميل، أو إشعار مدين لمورد
  v_reduces := (v_party = 'customer' and v_type = 'credit') or (v_party = 'supplier' and v_type = 'debit');
  v_ctrl := public.internal_acc(case v_party when 'customer' then 'receivables' else 'payables' end);
  v_vat := public.internal_acc(case v_party when 'customer' then 'vat_output' else 'vat_input' end);
  if v_acc is null then
    v_acc := public.internal_acc(case
      when v_party = 'customer' and v_type = 'credit' then 'sales_discount'
      when v_party = 'customer' and v_type = 'debit' then 'other_income_default'
      when v_party = 'supplier' and v_type = 'debit' then 'purchase_discount'
      else 'expense_default' end);
  else
    select * into a from public.accounts where id = v_acc;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if exists (select 1 from public.account_mappings m where m.account_id = v_acc
                and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
  end if;

  -- التخصيص على فاتورة (للإشعار الذي يخفّض الرصيد فقط)
  if v_sinv is not null then
    if not (v_party = 'customer' and v_reduces) then raise exception 'INVALID_ALLOCATION'; end if;
    select * into v_si from public.sales_invoices where id = v_sinv for update;
    if not found or v_si.customer_id is distinct from v_cust or v_si.status = 'cancelled' then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_total > v_si.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
    update public.sales_invoices set remaining = greatest(remaining - v_total, 0) where id = v_sinv;
  end if;
  if v_pinv is not null then
    if not (v_party = 'supplier' and v_reduces) then raise exception 'INVALID_ALLOCATION'; end if;
    select * into v_pi from public.purchase_invoices where id = v_pinv for update;
    if not found or v_pi.supplier_id <> v_sup or v_pi.status <> 'posted' then raise exception 'INVOICE_PARTY_MISMATCH'; end if;
    if v_pi.total_fc is not null then
      if v_fc > v_pi.remaining_fc + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set remaining_fc = remaining_fc - v_fc,
             remaining = case when remaining_fc - v_fc <= 0.0005 then 0 else greatest(remaining - round(v_fc * exchange_rate, 3), 0) end,
             payment_status = (case when remaining_fc - v_fc <= 0.0005 then 'paid' else payment_status::text end)::public.pay_status
       where id = v_pinv;
    else
      if v_total > v_pi.remaining + 0.0005 then raise exception 'PAYMENT_EXCEEDS_REMAINING'; end if;
      update public.purchase_invoices
         set remaining = greatest(remaining - v_total, 0),
             payment_status = (case when remaining - v_total <= 0.0005 then 'paid' else payment_status::text end)::public.pay_status
       where id = v_pinv;
    end if;
  end if;

  v_no := public.internal_next_doc_no(case v_type when 'credit' then 'crnote' else 'drnote' end, v_branch);
  insert into public.party_notes (note_no, note_type, party_type, customer_id, supplier_id, branch_id, note_date, currency_code,
                                  exchange_rate, amount, tax_rate, tax_amount, total, total_fc, account_id, cost_center_id,
                                  sales_invoice_id, purchase_invoice_id, reason)
  values (v_no, v_type, v_party, v_cust, v_sup, v_branch, v_date, v_cur, v_rate, a_b, v_trate, t_b, v_total,
          case when v_cur is not null then v_fc end, v_acc, v_cc, v_sinv, v_pinv, trim(p ->> 'reason'))
  returning id into v_id;

  v_pfc := case when v_cur is not null then v_fc end;
  if v_party = 'customer' and v_type = 'credit' then
    v_lines := jsonb_build_array(
      public.internal_line_cc(v_acc, a_b, 0, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, t_b, 0, v_branch),
      public.internal_line_fc(v_ctrl, 0, v_total, v_branch, v_no, 'customer', v_cust, v_cur, -v_pfc, v_rate));
  elsif v_party = 'customer' then
    v_lines := jsonb_build_array(
      public.internal_line_fc(v_ctrl, v_total, 0, v_branch, v_no, 'customer', v_cust, v_cur, v_pfc, v_rate),
      public.internal_line_cc(v_acc, 0, a_b, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, 0, t_b, v_branch));
  elsif v_type = 'debit' then
    v_lines := jsonb_build_array(
      public.internal_line_fc(v_ctrl, v_total, 0, v_branch, v_no, 'supplier', v_sup, v_cur, v_pfc, v_rate),
      public.internal_line_cc(v_acc, 0, a_b, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, 0, t_b, v_branch));
  else
    v_lines := jsonb_build_array(
      public.internal_line_cc(v_acc, a_b, 0, v_branch, null, null, null, v_cc),
      public.internal_line(v_vat, t_b, 0, v_branch),
      public.internal_line_fc(v_ctrl, 0, v_total, v_branch, v_no, 'supplier', v_sup, v_cur, -v_pfc, v_rate));
  end if;

  perform public.internal_post_je('party_notes', v_id::text, 'post', v_date, v_branch,
    case v_type when 'credit' then 'إشعار دائن ' else 'إشعار مدين ' end || v_no || ' — ' || trim(p ->> 'reason'), v_lines);
  return jsonb_build_object('id', v_id, 'note_no', v_no, 'total', v_total);
end $$;

create or replace function public.fn_cancel_party_note(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare n public.party_notes%rowtype; v_je uuid; v_fc numeric;
begin
  if not public.has_permission('party_notes','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into n from public.party_notes where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if n.status <> 'posted' then raise exception 'INVALID_STATUS: %', n.status; end if;
  if not public.can_access_branch(n.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  if n.sales_invoice_id is not null then
    update public.sales_invoices set remaining = least(remaining + n.total, total - paid_amount) where id = n.sales_invoice_id;
  end if;
  if n.purchase_invoice_id is not null then
    v_fc := coalesce(n.total_fc, 0);
    update public.purchase_invoices
       set remaining_fc = case when total_fc is not null then least(remaining_fc + v_fc, total_fc - paid_fc) end,
           remaining = least(remaining + n.total, total - paid_amount),
           payment_status = (case when paid_amount > 0 then 'partial' else 'unpaid' end)::public.pay_status
     where id = n.purchase_invoice_id;
  end if;
  select id into v_je from public.journal_entries
   where source_type = 'party_notes' and source_id = n.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء الإشعار')); end if;
  update public.party_notes set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = n.id;
end $$;

-- ═════════════════════════ M) التحويل بين الصناديق والبنوك (وبين الفروع، وبين العملات) ═════════════════════════
-- p = { transfer_date?, from_branch_id, to_branch_id?, from_method_id, to_method_id, amount_from, amount_to?, fees?, ref_no?, note?,
--       rate_from?, rate_to? }
create or replace function public.fn_create_fund_transfer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_date date := coalesce(nullif(p ->> 'transfer_date', '')::date, current_date);
  v_fb uuid := nullif(p ->> 'from_branch_id', '')::uuid; v_tb uuid;
  fm public.payment_methods%rowtype; tm public.payment_methods%rowtype;
  v_base text := public.internal_base_currency(); v_fcur text; v_tcur text;
  a_from numeric; a_to numeric; v_fees numeric; r_from numeric; r_to numeric; b_from numeric; b_to numeric; b_fees numeric; v_diff numeric;
  v_id uuid; v_no text; v_lines jsonb; f_acc uuid; t_acc uuid;
begin
  if not public.has_permission('fund_transfers','create') then raise exception 'FORBIDDEN'; end if;
  v_tb := coalesce(nullif(p ->> 'to_branch_id', '')::uuid, v_fb);
  if v_fb is null or not public.can_access_branch(v_fb) or not public.can_access_branch(v_tb) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into fm from public.payment_methods where id = nullif(p ->> 'from_method_id', '')::uuid and is_active;
  if not found then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  select * into tm from public.payment_methods where id = nullif(p ->> 'to_method_id', '')::uuid and is_active;
  if not found then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  if fm.id = tm.id and v_fb = v_tb then raise exception 'SAME_BRANCH'; end if;
  perform public.internal_assert_open(v_date);

  v_fcur := coalesce(fm.currency_code, v_base); v_tcur := coalesce(tm.currency_code, v_base);
  a_from := round(coalesce((p ->> 'amount_from')::numeric, 0), 3);
  a_to := case when v_fcur = v_tcur then a_from else round(coalesce((p ->> 'amount_to')::numeric, 0), 3) end;
  v_fees := round(coalesce(nullif(p ->> 'fees', '')::numeric, 0), 3);
  if a_from <= 0 or a_to <= 0 or v_fees < 0 then raise exception 'INVALID_AMOUNT'; end if;
  r_from := coalesce(nullif(p ->> 'rate_from', '')::numeric, public.fn_rate(v_fcur, v_date));
  r_to := coalesce(nullif(p ->> 'rate_to', '')::numeric, public.fn_rate(v_tcur, v_date));
  b_from := round(a_from * r_from, 3); b_fees := round(v_fees * r_from, 3);
  b_to := case when v_fcur = v_tcur then b_from else round(a_to * r_to, 3) end;
  v_diff := b_to - b_from;

  insert into public.fund_transfers (transfer_date, from_branch_id, to_branch_id, from_method_id, to_method_id, amount_from, amount_to,
                                     base_from, base_to, fees, fx_diff, ref_no, note)
  values (v_date, v_fb, v_tb, fm.id, tm.id, a_from, a_to, b_from, b_to, v_fees, v_diff, nullif(p ->> 'ref_no', ''), nullif(p ->> 'note', ''))
  returning id, transfer_no into v_id, v_no;

  f_acc := public.internal_method_acc(fm.id); t_acc := public.internal_method_acc(tm.id);
  v_lines := jsonb_build_array(
    public.internal_line_fc(t_acc, b_to, 0, v_tb, 'تحويل ' || v_no, null, null, nullif(v_tcur, v_base), a_to, r_to),
    public.internal_line_fc(f_acc, 0, b_from, v_fb, 'تحويل ' || v_no, null, null, nullif(v_fcur, v_base), -a_from, r_from));
  if v_diff > 0 then
    v_lines := v_lines || public.internal_line(public.internal_acc('fx_gain'), 0, v_diff, v_fb, 'فرق عملة التحويل');
  elsif v_diff < 0 then
    v_lines := v_lines || public.internal_line(public.internal_acc('fx_loss'), -v_diff, 0, v_fb, 'فرق عملة التحويل');
  end if;
  if v_fb <> v_tb then
    v_lines := v_lines
      || public.internal_line(public.internal_acc('inter_branch'), b_to, 0, v_fb, 'تحويل نقدية لفرع')
      || public.internal_line(public.internal_acc('inter_branch'), 0, b_to, v_tb, 'تحويل نقدية من فرع');
  end if;
  if v_fees > 0 then
    v_lines := v_lines
      || public.internal_line(public.internal_acc('bank_charges'), b_fees, 0, v_fb, 'رسوم التحويل')
      || public.internal_line_fc(f_acc, 0, b_fees, v_fb, 'رسوم التحويل', null, null, nullif(v_fcur, v_base), -v_fees, r_from);
  end if;
  perform public.internal_post_je('fund_transfers', v_id::text, 'post', v_date, v_fb,
    'تحويل بين الصناديق ' || v_no || ': ' || fm.name || ' ← ' || tm.name, v_lines);

  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (v_fb, fm.id, 'transfer', 'out', b_from + b_fees, 'fund_transfers', v_id),
         (v_tb, tm.id, 'transfer', 'in', b_to, 'fund_transfers', v_id);
  return jsonb_build_object('id', v_id, 'transfer_no', v_no, 'base_from', b_from, 'base_to', b_to, 'fx_diff', v_diff);
end $$;

create or replace function public.fn_cancel_fund_transfer(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.fund_transfers%rowtype; v_je uuid;
begin
  if not public.has_permission('fund_transfers','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into t from public.fund_transfers where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if t.status <> 'posted' then raise exception 'INVALID_STATUS: %', t.status; end if;
  if not public.can_access_branch(t.from_branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'fund_transfers' and source_id = t.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء التحويل')); end if;
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (t.from_branch_id, t.from_method_id, 'transfer', 'in', t.base_from + round(t.fees * (t.base_from / t.amount_from), 3), 'fund_transfers', t.id),
         (t.to_branch_id, t.to_method_id, 'transfer', 'out', t.base_to, 'fund_transfers', t.id);
  update public.fund_transfers set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = t.id;
end $$;

-- ═════════════════════════ N) الديون المعدومة ومخصصها ═════════════════════════
-- p = { kind: provision|release|write_off, entry_date?, branch_id, customer_id?, amount (للشطب: بعملة العميل), use_provision?, note? }
create or replace function public.fn_create_bad_debt(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_kind text := p ->> 'kind'; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'entry_date', '')::date, current_date);
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_amt numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3);
  v_use boolean := coalesce((p ->> 'use_provision')::boolean, true);
  v_base text := public.internal_base_currency(); v_cur text; v_book numeric := 1; v_b numeric; v_id uuid; v_no text; v_lines jsonb; v_cname text;
begin
  if not public.has_permission('bad_debts','create') then raise exception 'FORBIDDEN'; end if;
  if v_kind not in ('provision','release','write_off') then raise exception 'INVALID_KIND'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  perform public.internal_assert_open(v_date);
  v_b := v_amt;
  if v_kind = 'write_off' then
    if v_cust is null then raise exception 'PARTY_REQUIRED'; end if;
    select nullif(currency_code, v_base), name into v_cur, v_cname from public.customers where id = v_cust;
    if v_cur is not null then
      v_book := public.internal_party_book_rate('customer', v_cust, v_cur, v_date);
      v_b := round(v_amt * v_book, 3);
    end if;
  end if;

  insert into public.bad_debt_entries (kind, entry_date, branch_id, customer_id, amount, amount_fc, use_provision, note)
  values (v_kind, v_date, v_branch, case when v_kind = 'write_off' then v_cust end, v_b,
          case when v_cur is not null then v_amt end, v_use, nullif(p ->> 'note', ''))
  returning id, entry_no into v_id, v_no;

  v_lines := case v_kind
    when 'provision' then jsonb_build_array(
      public.internal_line(public.internal_acc('bad_debt_expense'), v_b, 0, v_branch),
      public.internal_line(public.internal_acc('bad_debt_provision'), 0, v_b, v_branch))
    when 'release' then jsonb_build_array(
      public.internal_line(public.internal_acc('bad_debt_provision'), v_b, 0, v_branch),
      public.internal_line(public.internal_acc('bad_debt_expense'), 0, v_b, v_branch))
    else jsonb_build_array(
      public.internal_line(public.internal_acc(case when v_use then 'bad_debt_provision' else 'bad_debt_expense' end), v_b, 0, v_branch),
      public.internal_line_fc(public.internal_acc('receivables'), 0, v_b, v_branch, v_no, 'customer', v_cust, v_cur, -v_amt, v_book)) end;
  perform public.internal_post_je('bad_debt_entries', v_id::text, 'post', v_date, v_branch,
    case v_kind when 'provision' then 'تكوين مخصص ديون مشكوك فيها ' when 'release' then 'رد مخصص ديون ' else 'شطب دين معدوم ' end
      || v_no || coalesce(' — ' || v_cname, ''), v_lines);
  return jsonb_build_object('id', v_id, 'entry_no', v_no, 'amount', v_b);
end $$;

create or replace function public.fn_cancel_bad_debt(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare b public.bad_debt_entries%rowtype; v_je uuid;
begin
  if not public.has_permission('bad_debts','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into b from public.bad_debt_entries where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if b.status <> 'posted' then raise exception 'INVALID_STATUS: %', b.status; end if;
  if not public.can_access_branch(b.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'bad_debt_entries' and source_id = b.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, coalesce(p_reason, 'إلغاء')); end if;
  update public.bad_debt_entries set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid() where id = b.id;
end $$;

-- ═════════════════════════ O) القروض وجدول الأقساط ═════════════════════════
create or replace function public.fn_loan_schedule(p_principal numeric, p_annual_rate numeric, p_months int, p_method text, p_first_due date)
returns table (seq int, due_date date, principal numeric, interest numeric, total numeric)
language plpgsql immutable set search_path = public as $$
declare r numeric := coalesce(p_annual_rate, 0) / 100 / 12; v_bal numeric := p_principal; v_pmt numeric; v_int numeric; v_pr numeric; i int;
begin
  if p_method = 'annuity' and r > 0 then
    v_pmt := round(p_principal * r / (1 - power(1 + r, -p_months)), 3);
  end if;
  for i in 1..p_months loop
    v_int := round(v_bal * r, 3);
    if i = p_months then v_pr := v_bal;
    elsif p_method = 'annuity' and r > 0 then v_pr := v_pmt - v_int;
    else v_pr := round(p_principal / p_months, 3); end if;
    seq := i; due_date := (p_first_due + make_interval(months => i - 1))::date;
    principal := v_pr; interest := v_int; total := v_pr + v_int;
    v_bal := v_bal - v_pr;
    return next;
  end loop;
end $$;

-- p = { lender, branch_id, start_date?, first_due_date?, principal, annual_rate?, months, method?, liability_account_id?,
--       interest_account_id?, receive_method_id?, counter_account_id?, note? }
create or replace function public.fn_create_loan(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_start date := coalesce(nullif(p ->> 'start_date', '')::date, current_date);
  v_first date; v_prin numeric := round(coalesce((p ->> 'principal')::numeric, 0), 3);
  v_rate numeric := coalesce(nullif(p ->> 'annual_rate', '')::numeric, 0); v_months int := coalesce((p ->> 'months')::int, 0);
  v_method text := coalesce(nullif(p ->> 'method', ''), 'annuity');
  v_liab uuid := coalesce(nullif(p ->> 'liability_account_id', '')::uuid, public.internal_acc('loans_payable'));
  v_intacc uuid := coalesce(nullif(p ->> 'interest_account_id', '')::uuid, public.internal_acc('loan_interest'));
  v_recv uuid := nullif(p ->> 'receive_method_id', '')::uuid; v_counter uuid := nullif(p ->> 'counter_account_id', '')::uuid;
  v_id uuid; v_no text; v_debit_acc uuid;
begin
  if not public.has_permission('loans','create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'lender'), '') is null then raise exception 'NAME_REQUIRED'; end if;
  if v_prin <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_months < 1 or v_months > 600 then raise exception 'INVALID_MONTHS'; end if;
  if v_method not in ('annuity','equal_principal') then raise exception 'INVALID_KIND'; end if;
  if v_recv is null and v_counter is null then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_start);
  v_first := coalesce(nullif(p ->> 'first_due_date', '')::date, (v_start + interval '1 month')::date);

  insert into public.loans (lender, branch_id, start_date, first_due_date, principal, annual_rate, months, method,
                            liability_account_id, interest_account_id, receive_method_id, note)
  values (trim(p ->> 'lender'), v_branch, v_start, v_first, v_prin, v_rate, v_months, v_method, v_liab, v_intacc, v_recv, nullif(p ->> 'note', ''))
  returning id, loan_no into v_id, v_no;

  insert into public.loan_installments (loan_id, seq, due_date, principal, interest, total)
  select v_id, s.seq, s.due_date, s.principal, s.interest, s.total
    from public.fn_loan_schedule(v_prin, v_rate, v_months, v_method, v_first) s;

  v_debit_acc := coalesce(case when v_recv is not null then public.internal_method_acc(v_recv) end, v_counter);
  perform public.internal_post_je('loans', v_id::text, 'receive', v_start, v_branch, 'استلام قرض ' || v_no || ' — ' || trim(p ->> 'lender'),
    jsonb_build_array(
      public.internal_line(v_debit_acc, v_prin, 0, v_branch),
      public.internal_line(v_liab, 0, v_prin, v_branch)));
  if v_recv is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_recv, 'loan', 'in', v_prin, 'loans', v_id);
  end if;
  return jsonb_build_object('id', v_id, 'loan_no', v_no);
end $$;

create or replace function public.fn_pay_loan_installment(p_id uuid, p_method uuid, p_date date default current_date) returns void
language plpgsql security definer set search_path = public as $$
declare i public.loan_installments%rowtype; l public.loans%rowtype; v_date date := coalesce(p_date, current_date);
begin
  if not public.has_permission('loans','update') then raise exception 'FORBIDDEN'; end if;
  select * into i from public.loan_installments where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if i.status <> 'pending' then raise exception 'INVALID_STATUS: %', i.status; end if;
  select * into l from public.loans where id = i.loan_id for update;
  if l.status <> 'active' then raise exception 'INVALID_STATUS: %', l.status; end if;
  if not public.can_access_branch(l.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if not exists (select 1 from public.payment_methods where id = p_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);
  perform public.internal_post_je('loan_installments', i.id::text, 'pay', v_date, l.branch_id,
    'سداد القسط ' || i.seq || ' من القرض ' || l.loan_no,
    jsonb_build_array(
      public.internal_line(l.liability_account_id, i.principal, 0, l.branch_id, 'أصل القسط'),
      public.internal_line(l.interest_account_id, i.interest, 0, l.branch_id, 'فائدة القسط'),
      public.internal_line(public.internal_method_acc(p_method), 0, i.total, l.branch_id)));
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (l.branch_id, p_method, 'loan', 'out', i.total, 'loan_installments', i.id);
  update public.loan_installments set status = 'paid', paid_at = v_date, payment_method_id = p_method where id = i.id;
  if not exists (select 1 from public.loan_installments where loan_id = l.id and status = 'pending') then
    update public.loans set status = 'closed' where id = l.id;
  end if;
end $$;

create or replace function public.fn_cancel_loan(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.loans%rowtype; v_je uuid;
begin
  if not public.has_permission('loans','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into l from public.loans where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if l.status <> 'active' then raise exception 'INVALID_STATUS: %', l.status; end if;
  if exists (select 1 from public.loan_installments where loan_id = l.id and status = 'paid') then raise exception 'DOC_HAS_PAYMENTS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'loans' and source_id = l.id::text and source_event = 'receive' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء القرض'); end if;
  if l.receive_method_id is not null then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (l.branch_id, l.receive_method_id, 'loan', 'out', l.principal, 'loans', l.id);
  end if;
  update public.loans set status = 'cancelled' where id = l.id;
end $$;

-- ═════════════════════════ P) العُهد: صرف ← تسوية بالمصروفات + رد الباقي ═════════════════════════
create or replace function public.fn_issue_custody(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_date date := coalesce(nullif(p ->> 'issue_date', '')::date, current_date);
  v_amt numeric := round(coalesce((p ->> 'amount')::numeric, 0), 3); v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid;
  v_id uuid; v_no text; v_name text;
begin
  if not public.has_permission('custody','create') then raise exception 'FORBIDDEN'; end if;
  select full_name, coalesce(v_branch, branch_id) into v_name, v_branch from public.employees where id = v_emp;
  if v_name is null then raise exception 'PARTY_REQUIRED'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if not exists (select 1 from public.payment_methods where id = v_method and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
  perform public.internal_assert_open(v_date);
  insert into public.custodies (employee_id, branch_id, issue_date, amount, payment_method_id, purpose)
  values (v_emp, v_branch, v_date, v_amt, v_method, nullif(p ->> 'purpose', ''))
  returning id, custody_no into v_id, v_no;
  perform public.internal_post_je('custodies', v_id::text, 'issue', v_date, v_branch, 'صرف عهدة ' || v_no || ' — ' || v_name,
    jsonb_build_array(
      public.internal_line(public.internal_acc('employee_custody'), v_amt, 0, v_branch, null, 'employee', v_emp),
      public.internal_line(public.internal_method_acc(v_method), 0, v_amt, v_branch)));
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (v_branch, v_method, 'custody', 'out', v_amt, 'custodies', v_id);
  return jsonb_build_object('id', v_id, 'custody_no', v_no);
end $$;

-- p = { custody_id, settle_date?, lines:[{account_id, amount, cost_center_id?, description?}], returned_amount?, return_method_id?, note? }
create or replace function public.fn_settle_custody(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.custodies%rowtype; v_date date := coalesce(nullif(p ->> 'settle_date', '')::date, current_date);
  v_ret numeric := round(coalesce(nullif(p ->> 'returned_amount', '')::numeric, 0), 3);
  v_rmethod uuid := nullif(p ->> 'return_method_id', '')::uuid;
  v_sid uuid; l jsonb; a public.accounts%rowtype; v_amt numeric; v_exp numeric := 0; v_lines jsonb := '[]'::jsonb; v_left numeric;
begin
  if not public.has_permission('custody','approve') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.custodies where id = nullif(p ->> 'custody_id', '')::uuid for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(v_date);
  if v_ret < 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_ret > 0 and not exists (select 1 from public.payment_methods where id = v_rmethod and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;

  insert into public.custody_settlements (custody_id, settle_date, returned_amount, return_method_id, note)
  values (c.id, v_date, v_ret, v_rmethod, nullif(p ->> 'note', '')) returning id into v_sid;

  for l in select * from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    select * into a from public.accounts where id = nullif(l ->> 'account_id', '')::uuid;
    if not found or a.is_group or not a.is_active then raise exception 'ACCOUNT_REQUIRED'; end if;
    if a.account_type not in ('expense','asset') or exists (select 1 from public.account_mappings m where m.account_id = a.id
         and m.key in ('receivables','payables','inventory','employee_advances','payroll_payable','employee_custody')) then
      raise exception 'ACCOUNT_IS_CONTROL';
    end if;
    v_amt := round(coalesce((l ->> 'amount')::numeric, 0), 3);
    if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
    insert into public.custody_settlement_lines (settlement_id, account_id, cost_center_id, description, amount)
    values (v_sid, a.id, nullif(l ->> 'cost_center_id', '')::uuid, nullif(l ->> 'description', ''), v_amt);
    v_lines := v_lines || public.internal_line_cc(a.id, v_amt, 0, c.branch_id, nullif(l ->> 'description', ''), null, null,
                                                  nullif(l ->> 'cost_center_id', '')::uuid);
    v_exp := v_exp + v_amt;
  end loop;
  if v_exp + v_ret <= 0 then raise exception 'NO_ITEMS'; end if;
  v_left := c.amount - c.settled_amount - c.returned_amount;
  if v_exp + v_ret > v_left + 0.0005 then raise exception 'CUSTODY_EXCEEDED: %', v_left; end if;

  if v_ret > 0 then
    v_lines := v_lines || public.internal_line(public.internal_method_acc(v_rmethod), v_ret, 0, c.branch_id, 'رد باقي العهدة');
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (c.branch_id, v_rmethod, 'custody', 'in', v_ret, 'custody_settlements', v_sid);
  end if;
  v_lines := v_lines || public.internal_line(public.internal_acc('employee_custody'), 0, v_exp + v_ret, c.branch_id, null, 'employee', c.employee_id);
  update public.custody_settlements set expenses_total = v_exp where id = v_sid;
  perform public.internal_post_je('custody_settlements', v_sid::text, 'settle', v_date, c.branch_id, 'تسوية العهدة ' || c.custody_no, v_lines);

  update public.custodies
     set settled_amount = settled_amount + v_exp, returned_amount = returned_amount + v_ret,
         status = case when amount - (settled_amount + v_exp) - (returned_amount + v_ret) <= 0.0005 then 'settled' else 'open' end
   where id = c.id;
  return jsonb_build_object('settlement_id', v_sid, 'remaining', v_left - v_exp - v_ret);
end $$;

create or replace function public.fn_cancel_custody(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.custodies%rowtype; v_je uuid;
begin
  if not public.has_permission('custody','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into c from public.custodies where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' or c.settled_amount > 0 or c.returned_amount > 0 then raise exception 'INVALID_STATUS: %', c.status; end if;
  if not public.can_access_branch(c.branch_id) then raise exception 'FORBIDDEN_BRANCH'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'custodies' and source_id = c.id::text and source_event = 'issue' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء العهدة'); end if;
  insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
  values (c.branch_id, c.payment_method_id, 'custody', 'in', c.amount, 'custodies', c.id);
  update public.custodies set status = 'cancelled' where id = c.id;
end $$;

-- ═════════════════════════ Q) الزكاة ═════════════════════════
-- الوعاء بطريقتين: صافي الأصول (حقوق الملكية + ربح الفترة + الخصوم طويلة الأجل − صافي الأصول الثابتة)
-- أو رأس المال العامل (الأصول المتداولة − الخصوم المتداولة). الحسابات حسب رموز الدليل: 11/12/21/22.
create or replace function public.fn_zakat_preview(p_date date default current_date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_ca numeric; v_fa numeric; v_cl numeric; v_ll numeric; v_eq numeric; v_pr numeric;
begin
  if not (public.has_permission('zakat','view') or public.has_permission('accounting','view')) then raise exception 'FORBIDDEN'; end if;
  with b as (
    select a.code, a.account_type, sum(l.debit - l.credit) as dc
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join public.accounts a on a.id = l.account_id
     where e.entry_date <= p_date
     group by a.code, a.account_type)
  select coalesce(sum(dc) filter (where account_type = 'asset' and code like '11%'), 0),
         coalesce(sum(dc) filter (where account_type = 'asset' and code like '12%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'liability' and code like '21%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'liability' and code like '22%'), 0),
         coalesce(-sum(dc) filter (where account_type = 'equity'), 0),
         coalesce(-sum(dc) filter (where account_type in ('revenue','expense')), 0)
    into v_ca, v_fa, v_cl, v_ll, v_eq, v_pr
    from b;
  return jsonb_build_object(
    'as_of', p_date, 'current_assets', v_ca, 'fixed_assets_net', v_fa, 'current_liabilities', v_cl,
    'long_term_liabilities', v_ll, 'equity', v_eq, 'period_profit', v_pr,
    'net_assets_base', greatest(v_eq + v_pr + v_ll - v_fa, 0),
    'working_capital_base', greatest(v_ca - v_cl, 0));
end $$;

-- p = { period_end, branch_id?, method: net_assets|working_capital, rate? (افتراضي 2.5), adjustment?, note? }
create or replace function public.fn_post_zakat(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_end date := coalesce(nullif(p ->> 'period_end', '')::date, current_date);
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  v_method text := coalesce(nullif(p ->> 'method', ''), 'net_assets');
  v_rate numeric := coalesce(nullif(p ->> 'rate', '')::numeric, 2.5);
  v_adj numeric := round(coalesce(nullif(p ->> 'adjustment', '')::numeric, 0), 3);
  v_prev jsonb; v_base numeric; v_amt numeric; v_id uuid; v_no text;
begin
  if not public.has_permission('zakat','create') then raise exception 'FORBIDDEN'; end if;
  if v_method not in ('net_assets','working_capital') then raise exception 'INVALID_KIND'; end if;
  if v_rate <= 0 or v_rate > 100 then raise exception 'INVALID_RATE'; end if;
  perform public.internal_assert_open(v_end);
  v_prev := public.fn_zakat_preview(v_end);
  v_base := greatest(round((v_prev ->> (v_method || '_base'))::numeric, 3) + v_adj, 0);
  v_amt := round(v_base * v_rate / 100, 3);
  if v_amt <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  insert into public.zakat_calculations (period_end, branch_id, method, components, zakat_base, adjustment, rate, zakat_amount, note)
  values (v_end, v_branch, v_method, v_prev, v_base, v_adj, v_rate, v_amt, nullif(p ->> 'note', ''))
  returning id, calc_no into v_id, v_no;
  perform public.internal_post_je('zakat_calculations', v_id::text, 'post', v_end, v_branch, 'مخصص الزكاة ' || v_no,
    jsonb_build_array(
      public.internal_line(public.internal_acc('zakat_expense'), v_amt, 0, v_branch),
      public.internal_line(public.internal_acc('zakat_payable'), 0, v_amt, v_branch)));
  return jsonb_build_object('id', v_id, 'calc_no', v_no, 'zakat_base', v_base, 'zakat_amount', v_amt);
end $$;

create or replace function public.fn_cancel_zakat(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare z public.zakat_calculations%rowtype; v_je uuid;
begin
  if not public.has_permission('zakat','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into z from public.zakat_calculations where id = p_id for update;
  if not found or z.status <> 'posted' then raise exception 'INVALID_STATUS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'zakat_calculations' and source_id = z.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء احتساب الزكاة'); end if;
  update public.zakat_calculations set status = 'cancelled' where id = z.id;
end $$;

-- ═════════════════════════ R) إقرار ضريبة القيمة المضافة (إقفال المدخلات والمخرجات) ═════════════════════════
create or replace function public.fn_vat_preview(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_out numeric; v_in numeric;
begin
  if not (public.has_permission('vat_returns','view') or public.has_permission('accounting','view')) then raise exception 'FORBIDDEN'; end if;
  select coalesce(sum(l.credit - l.debit) filter (where l.account_id = public.internal_acc('vat_output')), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.account_id = public.internal_acc('vat_input')), 0)
    into v_out, v_in
    from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
   where e.entry_date between p_from and p_to and coalesce(e.source_type, '') <> 'vat_returns';
  return jsonb_build_object('period_from', p_from, 'period_to', p_to, 'output_vat', v_out, 'input_vat', v_in, 'net_vat', v_out - v_in,
    'overlap', exists (select 1 from public.vat_returns r where r.status = 'posted' and r.period_from <= p_to and r.period_to >= p_from));
end $$;

-- p = { period_from, period_to, post_date?, branch_id?, note? }
create or replace function public.fn_post_vat_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_from date := (p ->> 'period_from')::date; v_to date := (p ->> 'period_to')::date;
  v_post date := coalesce(nullif(p ->> 'post_date', '')::date, current_date);
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  v_prev jsonb; v_out numeric; v_in numeric; v_net numeric; v_id uuid; v_no text;
begin
  if not public.has_permission('vat_returns','create') then raise exception 'FORBIDDEN'; end if;
  if v_from is null or v_to is null or v_to < v_from then raise exception 'INVALID_DATES'; end if;
  if exists (select 1 from public.vat_returns r where r.status = 'posted' and r.period_from <= v_to and r.period_to >= v_from) then
    raise exception 'VAT_PERIOD_OVERLAP';
  end if;
  perform public.internal_assert_open(v_post);
  v_prev := public.fn_vat_preview(v_from, v_to);
  v_out := (v_prev ->> 'output_vat')::numeric; v_in := (v_prev ->> 'input_vat')::numeric; v_net := v_out - v_in;
  insert into public.vat_returns (period_from, period_to, post_date, branch_id, output_vat, input_vat, net_vat, note)
  values (v_from, v_to, v_post, v_branch, v_out, v_in, v_net, nullif(p ->> 'note', ''))
  returning id, return_no into v_id, v_no;
  perform public.internal_post_je('vat_returns', v_id::text, 'post', v_post, v_branch,
    'إقرار ضريبة القيمة المضافة ' || v_no || ' (' || v_from || ' — ' || v_to || ')',
    jsonb_build_array(
      public.internal_line(public.internal_acc('vat_output'), v_out, 0, v_branch, 'إقفال ضريبة المخرجات'),
      public.internal_line(public.internal_acc('vat_input'), 0, v_in, v_branch, 'إقفال ضريبة المدخلات'),
      public.internal_line(public.internal_acc('vat_payable'), greatest(-v_net, 0), greatest(v_net, 0), v_branch,
                           case when v_net >= 0 then 'ضريبة مستحقة السداد' else 'ضريبة مستردة' end)));
  return jsonb_build_object('id', v_id, 'return_no', v_no, 'output_vat', v_out, 'input_vat', v_in, 'net_vat', v_net);
end $$;

create or replace function public.fn_cancel_vat_return(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r public.vat_returns%rowtype; v_je uuid;
begin
  if not public.has_permission('vat_returns','cancel') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.vat_returns where id = p_id for update;
  if not found or r.status <> 'posted' then raise exception 'INVALID_STATUS'; end if;
  perform public.internal_assert_open(current_date);
  select id into v_je from public.journal_entries
   where source_type = 'vat_returns' and source_id = r.id::text and source_event = 'post' and reversal_of is null and status = 'posted';
  if v_je is not null then perform public.internal_reverse_je(v_je, current_date, 'إلغاء الإقرار'); end if;
  update public.vat_returns set status = 'cancelled' where id = r.id;
end $$;

-- ═════════════════════════ S) المصروفات المقدمة والإيرادات المقبوضة مقدماً (توزيع شهري) ═════════════════════════
-- p = { kind, name, branch_id, total_amount, start_month, months, source_account_id?, target_account_id, cost_center_id?, fund_method_id?, note? }
create or replace function public.fn_create_amortization(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_kind text := p ->> 'kind'; v_branch uuid := nullif(p ->> 'branch_id', '')::uuid;
  v_total numeric := round(coalesce((p ->> 'total_amount')::numeric, 0), 3); v_months int := coalesce((p ->> 'months')::int, 0);
  v_start date := date_trunc('month', coalesce(nullif(p ->> 'start_month', '')::date, current_date))::date;
  v_src uuid; v_tgt uuid := nullif(p ->> 'target_account_id', '')::uuid; v_fund uuid := nullif(p ->> 'fund_method_id', '')::uuid;
  t public.accounts%rowtype; v_id uuid; v_no text; v_date date := coalesce(nullif(p ->> 'fund_date', '')::date, current_date);
begin
  if not public.has_permission('amortization','create') then raise exception 'FORBIDDEN'; end if;
  if v_kind not in ('prepaid_expense','deferred_revenue') then raise exception 'INVALID_KIND'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if nullif(trim(p ->> 'name'), '') is null then raise exception 'NAME_REQUIRED'; end if;
  if v_total <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_months < 1 or v_months > 600 then raise exception 'INVALID_MONTHS'; end if;
  v_src := coalesce(nullif(p ->> 'source_account_id', '')::uuid,
                    public.internal_acc(case v_kind when 'prepaid_expense' then 'prepaid_expenses' else 'deferred_revenue' end));
  select * into t from public.accounts where id = v_tgt;
  if not found or t.is_group or not t.is_active
     or t.account_type::text <> (case v_kind when 'prepaid_expense' then 'expense' else 'revenue' end) then
    raise exception 'ACCOUNT_REQUIRED';
  end if;
  insert into public.amortization_schedules (kind, name, branch_id, total_amount, start_month, months, source_account_id,
                                             target_account_id, cost_center_id, fund_method_id, note)
  values (v_kind, trim(p ->> 'name'), v_branch, v_total, v_start, v_months, v_src, v_tgt, nullif(p ->> 'cost_center_id', '')::uuid,
          v_fund, nullif(p ->> 'note', ''))
  returning id, sched_no into v_id, v_no;

  if v_fund is not null then
    if not exists (select 1 from public.payment_methods where id = v_fund and is_active) then raise exception 'INVALID_PAYMENT_METHOD'; end if;
    perform public.internal_assert_open(v_date);
    perform public.internal_post_je('amortization_schedules', v_id::text, 'fund', v_date, v_branch,
      case v_kind when 'prepaid_expense' then 'دفع مقدم ' else 'قبض مقدم ' end || v_no || ' — ' || trim(p ->> 'name'),
      case v_kind when 'prepaid_expense' then jsonb_build_array(
          public.internal_line(v_src, v_total, 0, v_branch), public.internal_line(public.internal_method_acc(v_fund), 0, v_total, v_branch))
        else jsonb_build_array(
          public.internal_line(public.internal_method_acc(v_fund), v_total, 0, v_branch), public.internal_line(v_src, 0, v_total, v_branch)) end);
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_fund, 'voucher', (case v_kind when 'prepaid_expense' then 'out' else 'in' end)::public.flow_direction,
            v_total, 'amortization_schedules', v_id);
  end if;
  return jsonb_build_object('id', v_id, 'sched_no', v_no);
end $$;

-- ترحيل الأقساط الشهرية المستحقة حتى تاريخ (قسط كل شهر بتاريخ آخر يوم فيه؛ الشهر المقفل يُرحَّل في أول يوم مفتوح)
create or replace function public.fn_run_amortization(p_upto date default current_date) returns int
language plpgsql security definer set search_path = public as $$
declare s record; v_n int := 0; v_mend date; v_amt numeric; v_lock date := public.internal_lock_date(); v_post date; k int;
begin
  if not (public.has_permission('amortization','create') or public.has_permission('accounting','create')) then raise exception 'FORBIDDEN'; end if;
  for s in select * from public.amortization_schedules where status = 'active' and public.can_access_branch(branch_id) for update loop
    k := s.posted_months;
    loop
      exit when k >= s.months;
      v_mend := ((s.start_month + make_interval(months => k + 1))::date - 1);
      exit when v_mend > p_upto;
      v_amt := case when k = s.months - 1 then s.total_amount - (select posted_amount from public.amortization_schedules where id = s.id)
                    else round(s.total_amount / s.months, 3) end;
      v_post := case when v_lock is not null and v_mend <= v_lock then v_lock + 1 else v_mend end;
      perform public.internal_post_je('amortization_schedules', s.id::text, 'm' || (k + 1), v_post, s.branch_id,
        s.name || ' — قسط ' || (k + 1) || ' من ' || s.months,
        case s.kind when 'prepaid_expense' then jsonb_build_array(
            public.internal_line_cc(s.target_account_id, v_amt, 0, s.branch_id, null, null, null, s.cost_center_id),
            public.internal_line(s.source_account_id, 0, v_amt, s.branch_id))
          else jsonb_build_array(
            public.internal_line(s.source_account_id, v_amt, 0, s.branch_id),
            public.internal_line_cc(s.target_account_id, 0, v_amt, s.branch_id, null, null, null, s.cost_center_id)) end);
      k := k + 1;
      update public.amortization_schedules
         set posted_months = k, posted_amount = posted_amount + v_amt,
             status = case when k >= months then 'completed' else 'active' end
       where id = s.id;
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end $$;

create or replace function public.fn_cancel_amortization(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.has_permission('amortization','cancel') then raise exception 'FORBIDDEN'; end if;
  update public.amortization_schedules set status = 'cancelled'
   where id = p_id and status = 'active' and public.can_access_branch(branch_id);
  if not found then raise exception 'INVALID_STATUS'; end if;
end $$;

-- ═════════════════════════ T) المرفقات: القسم المسؤول عن كل نوع مستند ═════════════════════════
create or replace function public.internal_entity_module(p_entity text) returns text
language sql immutable set search_path = public as $$
  select case p_entity
    when 'vouchers' then 'vouchers' when 'journal_entries' then 'accounting' when 'supplier_bills' then 'supplier_bills'
    when 'party_notes' then 'party_notes' when 'expenses' then 'expenses' when 'custodies' then 'custody'
    when 'fund_transfers' then 'fund_transfers' when 'purchase_invoices' then 'purchases' when 'sales_invoices' then 'sales'
    when 'loans' then 'loans' when 'purchase_orders' then 'purchase_orders' when 'sales_orders' then 'sales_orders'
    when 'cheques' then 'cheques' when 'leave_requests' then 'leaves' when 'fixed_assets' then 'fixed_assets'
    when 'bad_debt_entries' then 'bad_debts' when 'amortization_schedules' then 'amortization'
    else 'accounting' end
$$;

-- ═════════════════════════ U) عروض الأسعار وأوامر البيع ═════════════════════════
-- p = { id?, doc_kind: quote|order, branch_id?, customer_id?, customer_name?, order_date?, valid_until?, delivery_date?,
--       discount?, note?, terms?, items:[{product_id, qty, unit_price?, discount?}] }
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
    v_tax := round(v_net * v_rate / 100, 3);
    insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
    values (v_id, v_prod.id, v_qty, v_price, v_disc, v_rate, v_net + v_tax);
    v_sub := v_sub + v_qty * v_price; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;

  update public.sales_orders
     set subtotal = round(v_sub, 3), discount = round(v_dsum + v_hdisc, 3), tax_amount = v_tsum,
         total = round(v_sub - v_dsum - v_hdisc + v_tsum, 3)
   where id = v_id;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

create or replace function public.fn_set_sales_order_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o public.sales_orders%rowtype;
begin
  if not public.has_permission('sales_orders','update') then raise exception 'FORBIDDEN'; end if;
  select * into o from public.sales_orders where id = p_id for update;
  if not found or not public.can_access_branch(o.branch_id) then raise exception 'NOT_FOUND'; end if;
  if not ((o.status = 'draft' and p_status in ('sent','accepted','cancelled'))
       or (o.status = 'sent' and p_status in ('accepted','rejected','expired','cancelled'))
       or (o.status = 'accepted' and p_status in ('cancelled'))) then
    raise exception 'INVALID_STATUS: %', o.status;
  end if;
  update public.sales_orders set status = p_status where id = p_id;
end $$;

create or replace function public.fn_convert_quote_to_order(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q public.sales_orders%rowtype; v_id uuid; v_no text;
begin
  if not public.has_permission('sales_orders','create') then raise exception 'FORBIDDEN'; end if;
  select * into q from public.sales_orders where id = p_id for update;
  if not found or not public.can_access_branch(q.branch_id) then raise exception 'NOT_FOUND'; end if;
  if q.doc_kind <> 'quote' or q.status not in ('draft','sent','accepted') then raise exception 'INVALID_STATUS: %', q.status; end if;
  if q.customer_id is null then raise exception 'PARTY_REQUIRED'; end if;
  v_no := public.internal_next_doc_no('sorder', q.branch_id);
  insert into public.sales_orders (order_no, doc_kind, branch_id, customer_id, order_date, delivery_date, status, subtotal, discount,
                                   tax_amount, total, note, terms, converted_from)
  values (v_no, 'order', q.branch_id, q.customer_id, current_date, q.delivery_date, 'accepted', q.subtotal, q.discount,
          q.tax_amount, q.total, q.note, q.terms, q.id)
  returning id into v_id;
  insert into public.sales_order_items (order_id, product_id, qty, unit_price, discount, tax_rate, line_total)
  select v_id, product_id, qty, unit_price, discount, tax_rate, line_total from public.sales_order_items where order_id = q.id;
  update public.sales_orders set status = 'converted' where id = q.id;
  return jsonb_build_object('id', v_id, 'order_no', v_no);
end $$;

-- ═════════════════════════ V) أوامر الشراء ═════════════════════════
-- p = { id?, supplier_id, branch_id?, order_date?, expected_date?, discount?, note?, items:[{product_id, qty, unit_cost, discount?, tax_rate?}] }
create or replace function public.fn_save_purchase_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_sup public.suppliers%rowtype; v_status text;
  v_branch uuid := coalesce(nullif(p ->> 'branch_id', '')::uuid, public.internal_main_branch());
  it jsonb; v_qty numeric; v_cost numeric; v_disc numeric; v_rate numeric; v_net numeric; v_tax numeric;
  v_sub numeric := 0; v_dsum numeric := 0; v_tsum numeric := 0; v_hdisc numeric := round(coalesce(nullif(p ->> 'discount', '')::numeric, 0), 3);
  v_no text;
begin
  if not public.has_permission('purchase_orders', case when v_id is null then 'create' else 'update' end) then raise exception 'FORBIDDEN'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  select * into v_sup from public.suppliers where id = nullif(p ->> 'supplier_id', '')::uuid;
  if not found then raise exception 'PARTY_REQUIRED'; end if;
  if jsonb_array_length(coalesce(p -> 'items', '[]'::jsonb)) = 0 then raise exception 'NO_ITEMS'; end if;

  if v_id is not null then
    select status, po_no into v_status, v_no from public.purchase_orders where id = v_id for update;
    if not found then raise exception 'NOT_FOUND'; end if;
    if v_status <> 'draft' then raise exception 'INVALID_STATUS: %', v_status; end if;
    delete from public.purchase_order_items where po_id = v_id;
    update public.purchase_orders
       set supplier_id = v_sup.id, branch_id = v_branch, currency_code = v_sup.currency_code,
           order_date = coalesce(nullif(p ->> 'order_date', '')::date, order_date),
           expected_date = nullif(p ->> 'expected_date', '')::date, note = nullif(p ->> 'note', '')
     where id = v_id;
  else
    insert into public.purchase_orders (supplier_id, branch_id, order_date, expected_date, currency_code, note)
    values (v_sup.id, v_branch, coalesce(nullif(p ->> 'order_date', '')::date, current_date), nullif(p ->> 'expected_date', '')::date,
            v_sup.currency_code, nullif(p ->> 'note', ''))
    returning id, po_no into v_id, v_no;
  end if;

  for it in select * from jsonb_array_elements(p -> 'items') loop
    v_qty := (it ->> 'qty')::numeric; v_cost := (it ->> 'unit_cost')::numeric;
    v_disc := round(coalesce(nullif(it ->> 'discount', '')::numeric, 0), 3);
    v_rate := coalesce(nullif(it ->> 'tax_rate', '')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'INVALID_ITEM'; end if;
    if not exists (select 1 from public.products where id = (it ->> 'product_id')::uuid and is_active) then raise exception 'PRODUCT_NOT_FOUND'; end if;
    v_net := v_qty * v_cost - v_disc; v_tax := round(v_net * v_rate / 100, 3);
    insert into public.purchase_order_items (po_id, product_id, qty, unit_cost, discount, tax_rate, line_total)
    values (v_id, (it ->> 'product_id')::uuid, v_qty, v_cost, v_disc, v_rate, round(v_net + v_tax, 3))
    on conflict (po_id, product_id) do update set qty = purchase_order_items.qty + excluded.qty, line_total = purchase_order_items.line_total + excluded.line_total;
    v_sub := v_sub + v_qty * v_cost; v_dsum := v_dsum + v_disc; v_tsum := v_tsum + v_tax;
  end loop;
  update public.purchase_orders
     set subtotal = round(v_sub, 3), discount = round(v_dsum + v_hdisc, 3), tax_amount = v_tsum, total = round(v_sub - v_dsum - v_hdisc + v_tsum, 3)
   where id = v_id;
  return jsonb_build_object('id', v_id, 'po_no', v_no);
end $$;

create or replace function public.fn_set_purchase_order_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o public.purchase_orders%rowtype;
begin
  select * into o from public.purchase_orders where id = p_id for update;
  if not found or not public.can_access_branch(o.branch_id) then raise exception 'NOT_FOUND'; end if;
  if p_status = 'approved' then
    if not public.has_permission('purchase_orders','approve') then raise exception 'FORBIDDEN'; end if;
    if o.status <> 'draft' then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = p_id;
  elsif p_status = 'cancelled' then
    if not public.has_permission('purchase_orders','cancel') then raise exception 'FORBIDDEN'; end if;
    if o.status not in ('draft','approved','partially_received') then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'cancelled' where id = p_id;
  elsif p_status = 'received' then   -- إقفال أمر مستلم جزئياً (لن يُستلم الباقي)
    if not public.has_permission('purchase_orders','approve') then raise exception 'FORBIDDEN'; end if;
    if o.status <> 'partially_received' then raise exception 'INVALID_STATUS: %', o.status; end if;
    update public.purchase_orders set status = 'received' where id = p_id;
  else
    raise exception 'INVALID_STATUS: %', p_status;
  end if;
end $$;

-- ═════════════════════════ W) الدفعات وتواريخ الانتهاء: صرف بالأقرب انتهاءً (FEFO) ═════════════════════════
create or replace function public.trg_stock_movement_batches() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_rem numeric; b record; v_take numeric; m record; v_inv uuid;
begin
  if new.qty_out > 0 then
    if not exists (select 1 from public.product_batches where branch_id = new.branch_id and product_id = new.product_id and qty_remaining > 0) then
      return null;
    end if;
    v_rem := new.qty_out;
    for b in select id, qty_remaining from public.product_batches
              where branch_id = new.branch_id and product_id = new.product_id and qty_remaining > 0
              order by expiry_date nulls last, received_at for update
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, b.qty_remaining);
      update public.product_batches set qty_remaining = qty_remaining - v_take where id = b.id;
      insert into public.batch_moves (batch_id, movement_id, qty) values (b.id, new.id, -v_take);
      v_rem := v_rem - v_take;
    end loop;

  elsif new.qty_in > 0 and new.movement_type = 'transfer_in' then
    -- الوجهة ترث دفعات المصدر لنفس التحويل
    v_rem := new.qty_in;
    for m in select pb.batch_no, pb.expiry_date, -bm.qty as q
               from public.batch_moves bm
               join public.product_batches pb on pb.id = bm.batch_id
               join public.stock_movements sm on sm.id = bm.movement_id
              where sm.ref_type = new.ref_type and sm.ref_id = new.ref_id and sm.movement_type = 'transfer_out'
                and sm.product_id = new.product_id and bm.qty < 0
              order by pb.expiry_date nulls last
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, m.q);
      insert into public.product_batches (branch_id, product_id, batch_no, expiry_date, qty_received, qty_remaining, movement_id, source_type, source_id)
      values (new.branch_id, new.product_id, m.batch_no, m.expiry_date, v_take, v_take, new.id, new.ref_type, new.ref_id);
      v_rem := v_rem - v_take;
    end loop;

  elsif new.qty_in > 0 and new.movement_type = 'sale_return' then
    -- المرتجع يعود لنفس الدفعات التي صُرف منها
    select invoice_id into v_inv from public.sales_returns where id = new.ref_id;
    v_rem := new.qty_in;
    for m in select bm.batch_id, -sum(bm.qty) as q
               from public.batch_moves bm join public.stock_movements sm on sm.id = bm.movement_id
              where sm.ref_type = 'sales_invoices' and sm.ref_id = v_inv and sm.product_id = new.product_id and sm.branch_id = new.branch_id
              group by bm.batch_id
    loop
      exit when v_rem <= 0;
      v_take := least(v_rem, m.q);
      if v_take > 0 then
        update public.product_batches set qty_remaining = qty_remaining + v_take where id = m.batch_id;
        insert into public.batch_moves (batch_id, movement_id, qty) values (m.batch_id, new.id, v_take);
        v_rem := v_rem - v_take;
      end if;
    end loop;
  end if;
  return null;
end $$;
drop trigger if exists batches on public.stock_movements;
create trigger batches after insert on public.stock_movements for each row execute function public.trg_stock_movement_batches();

create or replace view public.v_batch_stock with (security_invoker = true) as
select b.id, b.branch_id, br.name as branch_name, b.product_id, p.name as product_name, p.barcode, p.sku,
       b.batch_no, b.expiry_date, b.qty_received, b.qty_remaining, b.received_at,
       case when b.expiry_date is null then null else b.expiry_date - current_date end as days_to_expiry
  from public.product_batches b
  join public.products p on p.id = b.product_id
  join public.branches br on br.id = b.branch_id
 where b.qty_remaining > 0;

-- ═════════════════════════ X) الحضور والانصراف والإجازات ═════════════════════════
create or replace function public.internal_hr_tz() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select value ->> 'value' from public.settings where key = 'hr.timezone' and branch_id is null limit 1), 'Asia/Muscat')
$$;

-- تسجيل حضور/انصراف الموظف المرتبط بالمستخدم الحالي
create or replace function public.fn_attendance_punch() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid; v_branch uuid; v_tz text := public.internal_hr_tz(); v_local timestamp := now() at time zone public.internal_hr_tz();
  v_day date; v_start time; v_hours numeric; v_late int; a public.attendance%rowtype; v_worked int;
begin
  select employee_id, branch_id into v_emp, v_branch from public.profiles where id = auth.uid() and is_active;
  if v_emp is null then raise exception 'NO_EMPLOYEE_LINK'; end if;
  v_day := v_local::date;
  v_start := coalesce((select (value ->> 'value')::time from public.settings where key = 'hr.work_start' and branch_id is null), '09:00');
  v_hours := coalesce((select (value ->> 'value')::numeric from public.settings where key = 'hr.work_hours' and branch_id is null), 8);
  select * into a from public.attendance where employee_id = v_emp and work_date = v_day for update;
  if not found then
    v_late := greatest(0, floor(extract(epoch from (v_local::time - v_start)) / 60))::int;
    insert into public.attendance (employee_id, branch_id, work_date, check_in, status, late_minutes)
    values (v_emp, v_branch, v_day, now(), case when v_late > 10 then 'late' else 'present' end, case when v_late > 10 then v_late else 0 end);
    return jsonb_build_object('action', 'check_in', 'late_minutes', case when v_late > 10 then v_late else 0 end);
  elsif a.check_in is not null and a.check_out is null then
    v_worked := floor(extract(epoch from (now() - a.check_in)) / 60)::int;
    update public.attendance set check_out = now(), overtime_minutes = greatest(0, v_worked - (v_hours * 60)::int) where id = a.id;
    return jsonb_build_object('action', 'check_out', 'worked_minutes', v_worked);
  elsif a.check_in is null then
    update public.attendance set check_in = now(), status = 'present' where id = a.id;
    return jsonb_build_object('action', 'check_in', 'late_minutes', 0);
  else
    raise exception 'ALREADY_CHECKED_OUT';
  end if;
end $$;

-- إدخال/تعديل يدوي من المسؤول: p = { employee_id, work_date, status, check_in?, check_out?, late_minutes?, overtime_minutes?, note? }
create or replace function public.fn_save_attendance(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_branch uuid; v_id uuid; v_status text := coalesce(nullif(p ->> 'status', ''), 'present');
begin
  if not public.has_permission('attendance','update') then raise exception 'FORBIDDEN'; end if;
  select branch_id into v_branch from public.employees where id = v_emp;
  if v_branch is null then raise exception 'PARTY_REQUIRED'; end if;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_status not in ('present','absent','late','leave','holiday') then raise exception 'INVALID_STATUS: %', v_status; end if;
  insert into public.attendance (employee_id, branch_id, work_date, check_in, check_out, status, late_minutes, overtime_minutes, note)
  values (v_emp, v_branch, (p ->> 'work_date')::date, nullif(p ->> 'check_in', '')::timestamptz, nullif(p ->> 'check_out', '')::timestamptz,
          v_status, coalesce(nullif(p ->> 'late_minutes', '')::int, 0), coalesce(nullif(p ->> 'overtime_minutes', '')::int, 0), nullif(p ->> 'note', ''))
  on conflict (employee_id, work_date) do update
    set check_in = excluded.check_in, check_out = excluded.check_out, status = excluded.status,
        late_minutes = excluded.late_minutes, overtime_minutes = excluded.overtime_minutes, note = excluded.note
  returning id into v_id;
  return v_id;
end $$;

-- طلب إجازة (للموظف نفسه، أو لمن يملك صلاحية الإجازات)
create or replace function public.fn_request_leave(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := nullif(p ->> 'employee_id', '')::uuid; v_own uuid; v_branch uuid; v_from date := (p ->> 'from_date')::date;
  v_to date := coalesce(nullif(p ->> 'to_date', '')::date, (p ->> 'from_date')::date); v_id uuid;
begin
  select employee_id into v_own from public.profiles where id = auth.uid();
  v_emp := coalesce(v_emp, v_own);
  if v_emp is null then raise exception 'NO_EMPLOYEE_LINK'; end if;
  if v_emp is distinct from v_own then
    if not public.has_permission('leaves','create') then raise exception 'FORBIDDEN'; end if;
    select branch_id into v_branch from public.employees where id = v_emp;
    if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  end if;
  if v_from is null or v_to < v_from then raise exception 'INVALID_DATES'; end if;
  if not exists (select 1 from public.leave_types where id = nullif(p ->> 'leave_type_id', '')::uuid and is_active) then raise exception 'INVALID_KIND'; end if;
  if exists (select 1 from public.leave_requests where employee_id = v_emp and status in ('pending','approved')
              and from_date <= v_to and to_date >= v_from) then raise exception 'LEAVE_OVERLAP'; end if;
  insert into public.leave_requests (employee_id, leave_type_id, from_date, to_date, days, reason)
  values (v_emp, (p ->> 'leave_type_id')::uuid, v_from, v_to, coalesce(nullif(p ->> 'days', '')::numeric, (v_to - v_from + 1)),
          nullif(p ->> 'reason', ''))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.fn_decide_leave(p_id uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r public.leave_requests%rowtype; v_branch uuid; d date;
begin
  if not public.has_permission('leaves','approve') then raise exception 'FORBIDDEN'; end if;
  select * into r from public.leave_requests where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if r.status <> 'pending' then raise exception 'INVALID_STATUS: %', r.status; end if;
  select branch_id into v_branch from public.employees where id = r.employee_id;
  if not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  update public.leave_requests
     set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = p_id;
  if p_approve then
    for d in select generate_series(r.from_date, r.to_date, interval '1 day')::date loop
      insert into public.attendance (employee_id, branch_id, work_date, status, note)
      values (r.employee_id, v_branch, d, 'leave', 'إجازة معتمدة')
      on conflict (employee_id, work_date) do update set status = 'leave', note = 'إجازة معتمدة'
        where public.attendance.check_in is null;
    end loop;
  end if;
end $$;

-- خصم الغياب والإجازات بدون راتب لشهر فترة الرواتب (راتب اليوم = الأساسي ÷ 30) — قابل لإعادة التشغيل قبل اعتماد الرواتب
create or replace function public.fn_attendance_deductions(p_period uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare per public.payroll_periods%rowtype; v_from date; v_to date; e record; v_abs int; v_unpaid numeric; v_days numeric; v_amt numeric;
  v_ref text; v_n int := 0;
begin
  if not public.has_permission('payroll','create') then raise exception 'FORBIDDEN'; end if;
  select * into per from public.payroll_periods where id = p_period;
  if not found then raise exception 'PERIOD_NOT_FOUND'; end if;
  if per.status not in ('open','calculated') then raise exception 'INVALID_STATUS: %', per.status; end if;
  v_from := make_date(per.year, per.month, 1);
  v_to := (v_from + interval '1 month')::date - 1;
  v_ref := 'att:' || to_char(v_from, 'YYYY-MM');
  for e in select * from public.employees where status = 'active' loop
    select count(*) into v_abs from public.attendance where employee_id = e.id and work_date between v_from and v_to and status = 'absent';
    select coalesce(sum(least(r.to_date, v_to) - greatest(r.from_date, v_from) + 1), 0) into v_unpaid
      from public.leave_requests r join public.leave_types t on t.id = r.leave_type_id
     where r.employee_id = e.id and r.status = 'approved' and not t.is_paid and r.from_date <= v_to and r.to_date >= v_from;
    v_days := v_abs + v_unpaid;
    if v_days > 0 and e.base_salary > 0 then
      v_amt := round(e.base_salary / 30 * v_days, 3);
      insert into public.employee_adjustments (employee_id, adj_type, amount, adj_date, reason, source_ref)
      values (e.id, 'deduction', v_amt, v_to, 'خصم غياب/إجازة بدون راتب (' || v_days || ' يوم) — ' || to_char(v_from, 'YYYY-MM'), v_ref)
      on conflict (employee_id, source_ref) where source_ref is not null do update
        set amount = excluded.amount, reason = excluded.reason
        where public.employee_adjustments.payroll_id is null
           or public.employee_adjustments.payroll_id in (select id from public.payrolls where status = 'draft');
      v_n := v_n + 1;
    end if;
  end loop;
  return jsonb_build_object('employees', v_n);
end $$;

create or replace view public.v_leave_balance with (security_invoker = true) as
select e.id as employee_id, e.full_name, e.branch_id, lt.id as leave_type_id, lt.name as leave_type, lt.is_paid, lt.annual_days,
       coalesce(u.used, 0) as used_days, lt.annual_days - coalesce(u.used, 0) as remaining_days
  from public.employees e
  cross join public.leave_types lt
  left join lateral (
    select sum(lr.days) as used from public.leave_requests lr
     where lr.employee_id = e.id and lr.leave_type_id = lt.id and lr.status = 'approved'
       and extract(year from lr.from_date) = extract(year from current_date)) u on true
 where e.status = 'active' and lt.is_active;
