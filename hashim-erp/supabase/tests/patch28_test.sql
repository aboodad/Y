-- اختبار patch_28: فصل المهام قابل للتفعيل والإيقاف من مدير النظام فقط
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.as_(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub', '0000000'||n||'-0000-0000-0000-000000000000', false) $$;
create or replace function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v,'(null)'); exception when others then return 'ERR '||sqlerrm; end $$;
begin;
set role authenticated;
select pg_temp.as_(2);
select '1 head_office set policy → ' || pg_temp.try($q$select fn_set_sod_policy('expense', true, 50)::text$q$);
select '2 head_office set all → ' || pg_temp.try($q$select fn_set_sod_all(true)::text$q$);
select '3 head_office direct update → ' || pg_temp.try($q$update sod_policies set enabled = true returning key$q$);
select pg_temp.as_(1);
select '4 admin all on → ' || pg_temp.try($q$select fn_set_sod_all(true)::text$q$);
select '5 enabled: ' || (select count(*) filter (where enabled) || '/' || count(*) from sod_policies);
select '6 admin one off → ' || pg_temp.try($q$select fn_set_sod_policy('expense', false, 75)::text$q$);
select '7 expense: ' || (select enabled || ' ' || threshold from sod_policies where key = 'expense');
select '8 admin all off → ' || pg_temp.try($q$select fn_set_sod_all(false)::text$q$);
select '9 enabled: ' || (select count(*) filter (where enabled) || '/' || count(*) from sod_policies);
reset role;
select '10 notifications: ' || (select count(*) from notifications where type = 'sod_policy');
select '11 sod:update holders: ' || (select coalesce(string_agg(r.code, ','), '-') from role_permissions rp join roles r on r.id = rp.role_id join permissions p on p.id = rp.permission_id where p.module = 'sod' and p.action = 'update');
rollback;
