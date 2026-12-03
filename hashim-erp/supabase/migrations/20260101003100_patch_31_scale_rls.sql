-- patch_31: جاهزية 13 فرعاً — سياسات الوصول تُحسب مرة واحدة لكل استعلام بدل كل صف
-- can_access_branch(x) داخل السياسات كانت تُستدعى لكل صف (دالة SECURITY DEFINER لا تُدمج في الخطة)،
-- فلوحة التحكم على سنة مبيعات (475 ألف فاتورة) أخذت 44 ثانية. نفس المنطق تماماً، لكن كقائمة تُحسب مرة واحدة.

-- الفروع التي يصل إليها المستخدم (نفس منطق can_access_branch)
create or replace function public.my_branch_ids() returns uuid[]
language sql stable security definer set search_path = public as $$
  select case
    when public.sees_all_branches() then (select coalesce(array_agg(id), '{}') from public.branches)
    else (select coalesce(array_agg(id), '{}') from public.branches b
           where b.id = public.auth_branch_id()
              or (b.is_kiosk and b.parent_branch_id = public.auth_branch_id()))
  end
$$;
-- نفس منطق can_access_pos_branch (مدير النظام فقط يرى كل نقاط البيع)
create or replace function public.my_pos_branch_ids() returns uuid[]
language sql stable security definer set search_path = public as $$
  select case
    when public.is_super_admin() then (select coalesce(array_agg(id), '{}') from public.branches)
    else (select coalesce(array_agg(id), '{}') from public.branches b
           where b.id = public.auth_branch_id()
              or (b.is_kiosk and b.parent_branch_id = public.auth_branch_id()))
  end
$$;
revoke all on function public.my_branch_ids() from public, anon;
revoke all on function public.my_pos_branch_ids() from public, anon;
grant execute on function public.my_branch_ids() to authenticated;
grant execute on function public.my_pos_branch_ids() to authenticated;

-- إعادة كتابة كل سياسة تستخدم can_access_branch / can_access_pos_branch
do $$
declare r record; q text; c text; sql text; n int := 0;
begin
  for r in
    select p.schemaname, p.tablename, p.policyname, p.permissive, p.roles, p.cmd, p.qual, p.with_check
      from pg_policies p
     where p.schemaname = 'public'
       and coalesce(p.qual, '') || coalesce(p.with_check, '') ~ 'can_access_(pos_)?branch\('
  loop
    q := r.qual; c := r.with_check;
    q := regexp_replace(q, 'can_access_pos_branch\(([a-z_.]+)\)', '(\1 = ANY ((SELECT public.my_pos_branch_ids())::uuid[]))', 'g');
    q := regexp_replace(q, 'can_access_branch\(([a-z_.]+)\)', '(\1 = ANY ((SELECT public.my_branch_ids())::uuid[]))', 'g');
    c := regexp_replace(c, 'can_access_pos_branch\(([a-z_.]+)\)', '(\1 = ANY ((SELECT public.my_pos_branch_ids())::uuid[]))', 'g');
    c := regexp_replace(c, 'can_access_branch\(([a-z_.]+)\)', '(\1 = ANY ((SELECT public.my_branch_ids())::uuid[]))', 'g');
    if coalesce(q, '') || coalesce(c, '') ~ 'can_access_(pos_)?branch\(' then
      raise exception 'unhandled policy %.%', r.tablename, r.policyname;
    end if;
    sql := format('alter policy %I on %I.%I', r.policyname, r.schemaname, r.tablename);
    if q is not null then sql := sql || ' using (' || q || ')'; end if;
    if c is not null then sql := sql || ' with check (' || c || ')'; end if;
    execute sql;
    n := n + 1;
  end loop;
  raise notice 'policies rewritten: %', n;
end $$;

-- السياستان اللتان نبّه عليهما مستشار Supabase (auth.uid لكل صف)
do $$
declare r record; q text;
begin
  for r in select tablename, policyname, qual from pg_policies
            where schemaname = 'public' and tablename in ('approval_requests', 'sod_policies') and qual like '%auth.uid()%'
  loop
    q := replace(replace(replace(r.qual, 'SELECT auth.uid()', '#UID#'), 'auth.uid()', '(SELECT auth.uid())'), '#UID#', 'SELECT auth.uid()');
    execute format('alter policy %I on public.%I using (%s)', r.policyname, r.tablename, q);
  end loop;
end $$;

-- فهارس المفاتيح الأجنبية الناقصة (مستشار الأداء)
create index if not exists idx_approval_requests_branch on public.approval_requests (branch_id);
create index if not exists idx_gift_issues_issued_by on public.gift_issues (issued_by);
create index if not exists idx_gift_issues_product on public.gift_issues (product_id);
create index if not exists idx_kiosk_permits_created_by on public.kiosk_permits (created_by);
create index if not exists idx_online_alloc_items_alloc on public.online_allocation_items (allocation_id);
create index if not exists idx_online_alloc_items_product on public.online_allocation_items (product_id);
create index if not exists idx_online_alloc_branch on public.online_allocations (branch_id);
create index if not exists idx_online_alloc_created_by on public.online_allocations (created_by);
create index if not exists idx_sod_exceptions_user on public.sod_exceptions (user_id);

-- فهارس مكررة (تُبطئ الكتابة دون فائدة)
drop index if exists public.idx_cash_tx_branch_date;
drop index if exists public.idx_stock_adj_items;
drop index if exists public.idx_mv_ref;
drop index if exists public.idx_transfer_items_transfer;
drop index if exists public.idx_transfers_to;
drop index if exists public.idx_supplier_payments_supplier;

-- ملاحظات المستشار الأمني
alter function public.internal_sod_bypassed() set search_path = public;
revoke execute on function public.internal_prices_include_tax() from public;
grant execute on function public.internal_prices_include_tax() to authenticated;

-- نفس الإصلاح داخل دوال التكلفة والأسعار التي تقرأ جداول كبيرة (كانت تفحص الفرع لكل صف)
do $$
declare f text; d text;
begin
  foreach f in array array['internal_branch_stock_value()', 'internal_stock_costs()', 'internal_sales_cost_totals()', 'fn_current_sell_prices()', 'fn_costs(text,text[])'] loop
    d := pg_get_functiondef(('public.' || f)::regprocedure);
    d := regexp_replace(d, 'public\.can_access_branch\(([a-z_.]+)\)', '\1 = any ((select public.my_branch_ids())::uuid[])', 'g');
    if d ~ 'can_access_branch\(' then raise exception 'unhandled in %', f; end if;
    execute d;
  end loop;
end $$;

-- الأكثر مبيعاً: آخر 30 يوماً (كانت تجمع كل المبيعات منذ البداية في كل فتح للوحة)
create or replace function public.internal_sales_cost_totals_since(p_since timestamptz)
returns table(branch_id uuid, product_id uuid, cost_total numeric)
language sql stable security definer set search_path = public as $$
  select s.branch_id, i.product_id, sum(i.qty * i.unit_cost)
    from public.sales_invoice_items i join public.sales_invoices s on s.id = i.invoice_id and s.status <> 'cancelled'
   where public.internal_can_view_cost() and s.invoice_date >= p_since
     and s.branch_id = any ((select public.my_branch_ids())::uuid[])
   group by s.branch_id, i.product_id
$$;
revoke all on function public.internal_sales_cost_totals_since(timestamptz) from public, anon;
grant execute on function public.internal_sales_cost_totals_since(timestamptz) to authenticated;

create or replace view public.v_top_products with (security_invoker = true) as
 select si.branch_id, sii.product_id, p.name as product_name,
        sum(sii.qty) as qty_sold, sum(sii.line_total) as revenue,
        sum(sii.line_total) - max(c.cost_total) as gross_margin
   from public.sales_invoice_items sii
   join public.sales_invoices si on si.id = sii.invoice_id and si.status <> 'cancelled'
                                and si.invoice_date >= now() - interval '30 days'
   join public.products p on p.id = sii.product_id
   left join public.internal_sales_cost_totals_since(now() - interval '30 days') c(branch_id, product_id, cost_total)
          on c.branch_id = si.branch_id and c.product_id = sii.product_id
  group by si.branch_id, sii.product_id, p.name;

-- آخر بيع لكل صنف في كل فرع: جدول ملخّص يتحدث مع كل بيع (بدل مسح كل المبيعات منذ البداية للأصناف الراكدة)
create table if not exists public.product_last_sale (
  branch_id uuid not null references public.branches(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  last_sale_at timestamptz not null,
  primary key (branch_id, product_id)
);
alter table public.product_last_sale enable row level security;
create index if not exists idx_product_last_sale_product on public.product_last_sale (product_id);
insert into public.product_last_sale (branch_id, product_id, last_sale_at)
select si.branch_id, sii.product_id, max(si.invoice_date)
  from public.sales_invoice_items sii join public.sales_invoices si on si.id = sii.invoice_id
 where si.status <> 'cancelled' and si.invoice_date is not null
 group by 1, 2
on conflict (branch_id, product_id) do update set last_sale_at = greatest(product_last_sale.last_sale_at, excluded.last_sale_at);

create or replace function public.trg_product_last_sale() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_branch uuid; v_at timestamptz;
begin
  select branch_id, coalesce(invoice_date, now()) into v_branch, v_at from public.sales_invoices where id = new.invoice_id;
  if v_branch is not null then
    insert into public.product_last_sale (branch_id, product_id, last_sale_at) values (v_branch, new.product_id, v_at)
    on conflict (branch_id, product_id) do update set last_sale_at = greatest(product_last_sale.last_sale_at, excluded.last_sale_at);
  end if;
  return new;
end $$;
revoke execute on function public.trg_product_last_sale() from public, anon, authenticated;
drop trigger if exists last_sale on public.sales_invoice_items;
create trigger last_sale after insert on public.sales_invoice_items for each row execute function public.trg_product_last_sale();

-- التحليلات: الأصناف الراكدة من الملخّص، وتكلفة الأشهر بربط واحد بدل استعلام لكل فاتورة
do $$
declare d text; pairs text[]; i int;
begin
  d := pg_get_functiondef('public.fn_analytics(date,date,uuid,integer)'::regprocedure);
  if position('product_last_sale' in d) > 0 then return; end if;   -- مطبّق مسبقاً
  pairs := array[
E'    select sii.product_id, max(si.invoice_date) as last_sale
      from public.sales_invoice_items sii join public.sales_invoices si on si.id = sii.invoice_id
     where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
     group by 1',
E'    select pls.product_id, max(pls.last_sale_at) as last_sale
      from public.product_last_sale pls
     where pls.branch_id in (select id from _an_br)
     group by 1',
E'    select date_trunc(''month'', si.invoice_date)::date as m,
           sum(si.subtotal - si.discount) as revenue,
           sum((select coalesce(sum(i.qty * i.unit_cost), 0) from public.sales_invoice_items i where i.invoice_id = si.id)) as cost
      from public.sales_invoices si
     where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
       and si.invoice_date >= (date_trunc(''month'', p_to::timestamp) - interval ''23 months'')
       and si.invoice_date < (date_trunc(''month'', p_to::timestamp) + interval ''1 month'')
     group by 1',
E'    select x.m, sum(x.rev) as revenue, sum(x.cost) as cost from (
      select date_trunc(''month'', si.invoice_date)::date as m, si.subtotal - si.discount as rev, 0::numeric as cost
        from public.sales_invoices si
       where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
         and si.invoice_date >= (date_trunc(''month'', p_to::timestamp) - interval ''23 months'')
         and si.invoice_date < (date_trunc(''month'', p_to::timestamp) + interval ''1 month'')
      union all
      select date_trunc(''month'', si.invoice_date)::date, 0, i.qty * i.unit_cost
        from public.sales_invoices si join public.sales_invoice_items i on i.invoice_id = si.id
       where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
         and si.invoice_date >= (date_trunc(''month'', p_to::timestamp) - interval ''23 months'')
         and si.invoice_date < (date_trunc(''month'', p_to::timestamp) + interval ''1 month'')) x
     group by 1',
E'    select coalesce(sum(si.subtotal - si.discount), 0) as revenue,
           coalesce(sum((select coalesce(sum(i.qty * i.unit_cost), 0) from public.sales_invoice_items i where i.invoice_id = si.id)), 0) as cost,
           count(*) as invoices
      from public.sales_invoices si
     where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
       and si.invoice_date >= v_pa::timestamptz and si.invoice_date < (v_pb + 1)::timestamptz',
E'    select coalesce(sum(si.subtotal - si.discount), 0) as revenue,
           coalesce((select sum(i.qty * i.unit_cost) from public.sales_invoices s2 join public.sales_invoice_items i on i.invoice_id = s2.id
                      where s2.status <> ''cancelled'' and s2.branch_id in (select id from _an_br)
                        and s2.invoice_date >= v_pa::timestamptz and s2.invoice_date < (v_pb + 1)::timestamptz), 0) as cost,
           count(*) as invoices
      from public.sales_invoices si
     where si.status <> ''cancelled'' and si.branch_id in (select id from _an_br)
       and si.invoice_date >= v_pa::timestamptz and si.invoice_date < (v_pb + 1)::timestamptz'
  ];
  for i in 1 .. array_length(pairs, 1) by 2 loop
    if position(pairs[i] in d) = 0 then raise exception 'fn_analytics pattern % missing', (i + 1) / 2; end if;
    d := replace(d, pairs[i], pairs[i+1]);
  end loop;
  d := replace(d, 'where public.can_access_branch(b.id) and (p_branch is null', 'where b.id = any (public.my_branch_ids()) and (p_branch is null');
  execute d;
end $$;
create or replace function public.fn_income_statement(p_from date, p_to date, p_branch uuid default null)
returns table(account_id uuid, account_code text, account_name text, account_type account_type, parent_id uuid, amount numeric)
language sql stable set search_path = public as $$
  -- patch_31: التجميع أولاً ثم الربط بالحسابات (أسرع على ملايين الأسطر)
  with x as (
    select l.account_id, sum(l.debit) as dr, sum(l.credit) as cr
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where e.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)
       and coalesce(e.source_type, '') <> 'fiscal_years'
     group by l.account_id
  )
  select a.id, a.code, a.name, a.account_type, a.parent_id,
         coalesce(case when a.account_type = 'revenue' then x.cr - x.dr else x.dr - x.cr end, 0)
    from public.accounts a left join x on x.account_id = a.id
   where a.account_type in ('revenue', 'expense') and not a.is_group
   order by a.code
$$;

create or replace function public.fn_trial_balance(p_from date, p_to date, p_branch uuid default null)
returns table(account_id uuid, account_code text, account_name text, account_type account_type, parent_id uuid, is_group boolean, opening numeric, period_debit numeric, period_credit numeric, closing numeric)
language sql stable set search_path = public as $$
  -- patch_31: التجميع أولاً ثم الربط بالحسابات
  with x as (
    select l.account_id,
           sum(l.debit - l.credit) filter (where e.entry_date < p_from) as op,
           sum(l.debit)  filter (where e.entry_date between p_from and p_to) as dr,
           sum(l.credit) filter (where e.entry_date between p_from and p_to) as cr,
           sum(l.debit - l.credit) filter (where e.entry_date <= p_to) as cl
      from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where (p_branch is null or l.branch_id = p_branch) and e.entry_date <= p_to
     group by l.account_id
  )
  select a.id, a.code, a.name, a.account_type, a.parent_id, a.is_group,
         coalesce(x.op, 0), coalesce(x.dr, 0), coalesce(x.cr, 0), coalesce(x.cl, 0)
    from public.accounts a left join x on x.account_id = a.id
   order by a.code
$$;

-- لوحة التحكم: «مستحقات العملاء» كانت تمسح كل فواتير الفرع منذ البداية؛ الآن الفواتير المفتوحة فقط بفهرس جزئي
-- (دالة محمية لأن مقارنات الأرقام لا تُمرَّر تحت سياسات الوصول فلا يُستخدم الفهرس الجزئي داخل العرض)
create index if not exists idx_sales_branch_open on public.sales_invoices (branch_id) where remaining > 0 and status <> 'cancelled';
create or replace function public.internal_branch_customers_due()
returns table(branch_id uuid, due numeric)
language sql stable security definer set search_path = public as $$
  select s.branch_id, sum(s.remaining)
    from public.sales_invoices s
   where s.remaining > 0 and s.status <> 'cancelled'
     and s.branch_id = any ((select public.my_branch_ids())::uuid[])
     and (public.has_permission('sales', 'view') or public.has_permission('pos', 'view'))
   group by s.branch_id
$$;
revoke all on function public.internal_branch_customers_due() from public, anon;
grant execute on function public.internal_branch_customers_due() to authenticated;
do $$
declare d text;
  a text := E'COALESCE(( SELECT sum(s.remaining) AS sum\n           FROM sales_invoices s\n          WHERE s.branch_id = b.id AND s.status <> ''cancelled''::sale_status), 0::numeric) AS customers_due';
  j text := E'LEFT JOIN internal_branch_stock_value() sv(branch_id, stock_value) ON sv.branch_id = b.id';
begin
  d := pg_get_viewdef('public.v_dashboard_kpis'::regclass, true);
  if position('internal_branch_customers_due' in d) > 0 then return; end if;   -- مطبّق مسبقاً
  if position(a in d) = 0 or position(j in d) = 0 then raise exception 'kpis pattern missing'; end if;
  d := replace(d, a, 'COALESCE(cd.due, 0::numeric) AS customers_due');
  d := replace(d, j, j || E'\n     LEFT JOIN internal_branch_customers_due() cd(branch_id, due) ON cd.branch_id = b.id');
  execute 'create or replace view public.v_dashboard_kpis with (security_invoker = true) as ' || d;
end $$;

-- مهلة الاستعلام للمستخدمين: 20 ثانية بدل 8 (تقارير السنة لكل الفروع على خادم صغير قد تتجاوز 8 ثوانٍ)
alter role authenticated set statement_timeout = '20s';
