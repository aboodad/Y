-- اختبار patch_27: نفس سيناريوهات patch_26 لكن بوضع «الضريبة تُضاف فوق السعر» + حماية الإعداد
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.as_(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub', '0000000'||n||'-0000-0000-0000-000000000000', false) $$;
create or replace function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v,'(null)'); exception when others then return 'ERR '||sqlerrm; end $$;
create or replace function pg_temp.br(c text) returns text language sql as $$ select id::text from public.branches where code = c $$;
create or replace function pg_temp.pr(c text) returns text language sql as $$ select id::text from public.products where sku = c $$;
create or replace function pg_temp.cash() returns text language sql as $$ select id::text from public.payment_methods where name = 'نقدي' $$;
-- يُشغَّل على نسخة من القاعدة (القيود تُرحَّل عند إتمام المعاملة)
select '0a methods: ' || (select string_agg(name, ',' order by name) from payment_methods);
select '0b products on 5%%: ' || (select count(*) filter (where tax_rate_id = internal_default_tax_rate()) || '/' || count(*) from products);
set role authenticated;
select pg_temp.as_(2);
select '0c head_office changes tax mode → ' || pg_temp.try($q$update settings set value = '{"value": false}' where key = 'tax.prices_include' returning 'ok'$q$);
select pg_temp.as_(1);
select '0d super_admin changes tax mode → ' || pg_temp.try($q$update settings set value = '{"value": false}' where key = 'tax.prices_include' returning 'ok'$q$);
reset role;
select '0e mode now inclusive? ' || internal_prices_include_tax();
insert into customers (name) values ('بدون رقم');
set role authenticated;
select pg_temp.as_(6);
select '   open shift: ' || pg_temp.try('select (fn_open_shift(0) is not null)::text');

-- 1) العميل
select '1a no customer → ' || pg_temp.try(format($q$select fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}')::text$q$, pg_temp.pr('P1'), pg_temp.cash()));
select '1b phone without name (new) → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_phone":"99887766","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}')::text$q$, pg_temp.pr('P1'), pg_temp.cash()));
select '1c customer without phone → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_id":"%s","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}')::text$q$, (select id from customers where name='بدون رقم'), pg_temp.pr('P1'), pg_temp.cash()));
select '1d same + phone given → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_id":"%s","customer_phone":"91112222","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'invoice_no'$q$, (select id from customers where name='بدون رقم'), pg_temp.pr('P1'), pg_temp.cash()));
select '1e new name+phone → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_name":"سالم","customer_phone":"+968 9333 4444","items":[{"product_id":"%s","qty":2,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":210}]}')->>'total'$q$, pg_temp.pr('P1'), pg_temp.cash()));
select '1f existing phone reuses customer → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_name":"اسم آخر","customer_phone":"+96893334444","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id'$q$, pg_temp.pr('P1'), pg_temp.cash()));
select '1g old offline sale without customer → ' || pg_temp.try(format($q$select fn_create_sale('{"offline_created_at":"%s","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id'$q$, (now() - interval '1 hour')::text, pg_temp.pr('P1'), pg_temp.cash()));
reset role;
select '   customers: ' || (select string_agg(name || ':' || coalesce(phone,'-') || ':' || (select count(*) from sales_invoices si where si.customer_id = c.id), ' | ' order by name) from customers c where name in ('بدون رقم','سالم','اسم آخر'));

-- 2) الضريبة الشاملة
select (select id from sales_invoices where customer_id = (select id from customers where name='سالم') order by invoice_no limit 1) as inv1 \gset
select '2a invoice 210 (2×105): ' || (select 'total ' || total || ' sub ' || subtotal || ' tax ' || tax_amount || ' disc ' || discount from sales_invoices where id = :'inv1');
select '2b line: ' || (select 'line_total ' || line_total || ' tax ' || tax_amount || ' rate ' || tax_rate from sales_invoice_items where invoice_id = :'inv1');
select '2c journal: ' || (select string_agg(a.code || ' ' || l.debit || '/' || l.credit, ', ' order by a.code) from journal_lines l join accounts a on a.id = l.account_id join journal_entries e on e.id = l.entry_id
   where e.source_type = 'sales_invoices' and e.source_id = :'inv1');
set role authenticated;
select pg_temp.as_(6);
select pg_temp.try(format($q$select fn_create_sale('{"customer_phone":"91112222","discount":10,"items":[{"product_id":"%s","qty":2,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":200}]}')->>'id'$q$, pg_temp.pr('P1'), pg_temp.cash())) as inv2 \gset
reset role;
select '2d header discount 10 on 210: ' || (select 'total ' || total || ' sub ' || subtotal || ' tax ' || tax_amount || ' disc ' || discount || ' | items tax ' || (select sum(tax_amount) from sales_invoice_items where invoice_id = si.id) from sales_invoices si where si.id = :'inv2');
select '2e journal: ' || (select string_agg(a.code || ' ' || l.debit || '/' || l.credit, ', ' order by a.code) || ' balanced=' || (sum(debit) = sum(credit)) from journal_lines l join accounts a on a.id = l.account_id join journal_entries e on e.id = l.entry_id where e.source_type = 'sales_invoices' and e.source_id = :'inv2');
set role authenticated;
select pg_temp.as_(6);
select '2f discount 10.5 of 105 (10%% of pre-tax) → ' || pg_temp.try(format($q$select fn_create_sale('{"customer_phone":"91112222","discount":10.5,"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":99.225}]}') ? 'id'$q$, pg_temp.pr('P1'), pg_temp.cash()));

-- 3) المرتجع والاستبدال بالضريبة المشمولة
select '3a return 1 of 2 → ' || pg_temp.try(format($q$select fn_post_sales_return('{"invoice_id":"%s","refund_method_id":"%s","reason":"x","items":[{"invoice_item_id":"%s","qty":1,"condition":"resalable"}]}')->>'refund_amount'$q$,
  :'inv1', pg_temp.cash(), (select id from sales_invoice_items where invoice_id = :'inv1')));
reset role;
select '3b return journal: ' || coalesce((select string_agg(a.code || ' ' || l.debit || '/' || l.credit, ', ' order by a.code) from journal_lines l join accounts a on a.id = l.account_id join journal_entries e on e.id = l.entry_id
   where e.source_type = 'sales_returns' and e.source_id = (select id::text from sales_returns where invoice_id = :'inv1')), '(none)');
select (select id from sales_invoices where customer_id = (select id from customers where name='بدون رقم') order by invoice_no limit 1) as inv3 \gset
set role authenticated;
select pg_temp.as_(5);
select '   bm shift: ' || pg_temp.try('select (fn_open_shift(0) is not null)::text');
select '3c exchange 1×105 for P2 @84 → ' || pg_temp.try(format($q$select fn_post_exchange('{"invoice_id":"%s","settlement_method_id":"%s","returned":[{"invoice_item_id":"%s","qty":1}],"given":[{"product_id":"%s","qty":1,"unit_price":84}]}')::text$q$,
  :'inv3', pg_temp.cash(), (select id from sales_invoice_items where invoice_id = :'inv3'), pg_temp.pr('P2')));
reset role;
select '3d exchange journal: ' || coalesce((select string_agg(a.code || ' ' || l.debit || '/' || l.credit, ', ' order by a.code, l.debit) from journal_lines l join accounts a on a.id = l.account_id join journal_entries e on e.id = l.entry_id
   where e.source_type = 'exchanges' and e.source_id = (select id::text from exchanges where original_invoice_id = :'inv3')), '(none)');

-- 4) منتج جديد وأمر بيع
insert into products (sku, name, retail_price) values ('P9', 'جديد', 21);
select '4a new product tax: ' || (select t.rate from products p join tax_rates t on t.id = p.tax_rate_id where sku = 'P9');
set role authenticated;
select pg_temp.as_(2);
select '4b quote 2×21 → ' || pg_temp.try(format($q$select fn_save_sales_order('{"doc_kind":"quote","branch_id":"%s","items":[{"product_id":"%s","qty":2,"unit_price":21}]}')->>'id'$q$, pg_temp.br('B1'), pg_temp.pr('P9')));
reset role;
select '4c quote: ' || (select 'total ' || total || ' sub ' || subtotal || ' tax ' || tax_amount from sales_orders order by created_at desc limit 1);

-- 5) التحقق الشامل
select '5a all entries balanced: ' || (select count(*) from (select entry_id from journal_lines group by entry_id having sum(debit) <> sum(credit)) x)::text || ' unbalanced';
select '5b vat_output balance: ' || (select coalesce(sum(credit - debit), 0) from journal_lines where account_id = internal_acc('vat_output'));

