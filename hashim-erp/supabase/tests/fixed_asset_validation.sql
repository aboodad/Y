insert into auth.users (id) values ('11111111-1111-1111-1111-111111111111');
insert into public.profiles (id, branch_id, role_id, username, full_name)
select '11111111-1111-1111-1111-111111111111', b.id, r.id, 'admin', 'm' from branches b, roles r where b.type='main_warehouse' and r.code='super_admin';
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);
set role authenticated;
create temp table x as select (select id from branches where type='main_warehouse') b, (select id from payment_methods where type='cash') m;
do $$ declare c jsonb; begin
  foreach c in array array[
    '{"salvage_value":1000}'::jsonb, '{"salvage_value":1500}', '{"funding":"opening","opening_accumulated":1200}',
    '{"funding":"opening","opening_months":60}', '{"useful_life_months":0}'] loop
    begin perform public.fn_create_fixed_asset(jsonb_build_object('name','هاشم','branch_id',(select b from x),'cost',1000,'payment_method_id',(select m from x)) || c);
      raise notice 'FAIL accepted %', c;
    exception when others then raise notice '% -> %', c, sqlerrm; end;
  end loop; end $$;
select 'ok valid asset' t, public.fn_create_fixed_asset(jsonb_build_object('name','هاشم','branch_id',b,'cost',1000,'salvage_value',100,'payment_method_id',m)) is not null from x;
select 'ok no salvage' t, public.fn_create_fixed_asset(jsonb_build_object('name','هاشم2','branch_id',b,'cost',1000,'payment_method_id',m)) is not null from x;
