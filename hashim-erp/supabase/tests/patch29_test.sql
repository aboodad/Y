-- اختبار patch_29: العميل إلزامي للتحويل والآجل فقط
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.as_(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub', '0000000'||n||'-0000-0000-0000-000000000000', false) $$;
create or replace function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v,'(null)'); exception when others then return 'ERR '||sqlerrm; end $$;
create or replace function pg_temp.pr(c text) returns text language sql as $$ select id::text from public.products where sku = c $$;
create or replace function pg_temp.pm(t text) returns text language sql as $$ select id::text from public.payment_methods where type::text = t and is_active order by created_at limit 1 $$;
begin;
insert into payment_methods (name, type) select 'تحويل', 'transfer' where not exists (select 1 from payment_methods where type = 'transfer');
insert into payment_methods (name, type) select 'شبكة', 'bank' where not exists (select 1 from payment_methods where type = 'bank');
set role authenticated;
select pg_temp.as_(6);
select '   shift: ' || pg_temp.try('select (fn_open_shift(0) is not null)::text');
select '1 cash, no customer → ' || pg_temp.try(format($q$select (fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('cash')));
select '2 card (شبكة), no customer (required) → ' || pg_temp.try(format($q$select (fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('bank')));
select '3 transfer, no customer → ' || pg_temp.try(format($q$select (fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('transfer')));
select '4 cash + transfer split, no customer → ' || pg_temp.try(format($q$select (fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":50},{"payment_method_id":"%s","amount":55}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('cash'), pg_temp.pm('transfer')));
select '5 credit (part paid), no customer → ' || pg_temp.try(format($q$select (fn_create_sale('{"items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":50}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('cash')));
select '6 transfer + name & phone → ' || pg_temp.try(format($q$select (fn_create_sale('{"customer_name":"محول","customer_phone":"92220000","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('transfer')));
select '7 credit + name & phone → ' || pg_temp.try(format($q$select (fn_create_sale('{"customer_name":"آجل","customer_phone":"92220001","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[]}')->>'remaining')$q$, pg_temp.pr('P1')));
select '8 cash with optional customer → ' || pg_temp.try(format($q$select (fn_create_sale('{"customer_name":"نقدي اختياري","customer_phone":"92220002","items":[{"product_id":"%s","qty":1,"unit_price":105}],"payments":[{"payment_method_id":"%s","amount":105}]}') ? 'id')::text$q$, pg_temp.pr('P1'), pg_temp.pm('cash')));
reset role;
select '9 customers created: ' || (select string_agg(name, ',' order by name) from customers where phone like '9222000%');
rollback;
