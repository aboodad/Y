-- =====================================================================
--  patch_10: تسجيل الأصل الثابت برسائل تحقق واضحة
--  كان إدخال قيمة تخريدية ≥ التكلفة يُظهر للمستخدم خطأ قاعدة البيانات الخام
--  (violates check constraint "fixed_assets_check"). صار الفحص قبل الإدخال برسالة مفهومة.
-- =====================================================================
create or replace function public.fn_create_fixed_asset(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_cat public.asset_categories%rowtype;
  v_funding text := coalesce(nullif(p ->> 'funding', ''), 'method');
  v_cost numeric := round(coalesce((p ->> 'cost')::numeric, 0), 2);
  v_open numeric := round(coalesce((p ->> 'opening_accumulated')::numeric, 0), 2);
  v_date date := coalesce(nullif(p ->> 'acquisition_date', '')::date, current_date);
  v_method uuid := nullif(p ->> 'payment_method_id', '')::uuid; v_facc uuid := nullif(p ->> 'funding_account_id', '')::uuid;
  v_id uuid; v_counter uuid; v_name text := nullif(trim(p ->> 'name'), '');
  v_salvage numeric := round(coalesce(nullif(p ->> 'salvage_value', '')::numeric, 0), 2);
  v_life int; v_open_months int := coalesce(nullif(p ->> 'opening_months', '')::int, 0);
begin
  if not public.has_permission('fixed_assets', 'create') then raise exception 'FORBIDDEN'; end if;
  if v_branch is null or not public.can_access_branch(v_branch) then raise exception 'FORBIDDEN_BRANCH'; end if;
  if v_name is null then raise exception 'NAME_REQUIRED'; end if;
  if v_cost <= 0 then raise exception 'INVALID_AMOUNT'; end if;
  perform public.internal_assert_open(v_date);
  if nullif(p ->> 'category_id', '') is not null then
    select * into v_cat from public.asset_categories where id = (p ->> 'category_id')::uuid;
  end if;
  -- تحقق مبكر برسائل واضحة بدل أخطاء قيود الجدول
  v_life := coalesce(nullif(p ->> 'useful_life_months', '')::int, v_cat.default_life_months, 60);
  if v_salvage < 0 or v_open < 0 or v_open_months < 0 then raise exception 'INVALID_AMOUNT'; end if;
  if v_life <= 0 then raise exception 'INVALID_USEFUL_LIFE'; end if;
  if v_salvage >= v_cost then raise exception 'ASSET_SALVAGE_TOO_HIGH'; end if;
  if v_open > v_cost - v_salvage then raise exception 'ASSET_OPENING_TOO_HIGH'; end if;
  if v_open_months >= v_life then raise exception 'ASSET_OPENING_MONTHS_TOO_HIGH'; end if;
  if v_funding = 'method' then
    if v_open > 0 then raise exception 'OPENING_ONLY_FOR_EXISTING_ASSETS'; end if;
    if v_method is null or not exists (select 1 from public.payment_methods where id = v_method and is_active) then
      raise exception 'INVALID_PAYMENT_METHOD';
    end if;
  elsif v_funding = 'account' then
    if v_facc is null then raise exception 'ACCOUNT_REQUIRED'; end if;
  elsif v_funding <> 'opening' then
    raise exception 'INVALID_FUNDING';
  end if;

  insert into public.fixed_assets (asset_no, name, category_id, branch_id, cost_center_id, acquisition_date, depreciation_start,
       cost, salvage_value, useful_life_months, method, opening_accumulated, opening_months, funding, payment_method_id,
       funding_account_id, serial_no, location, note)
  values (public.internal_next_doc_no('fxasset', v_branch), v_name, v_cat.id, v_branch, nullif(p ->> 'cost_center_id', '')::uuid,
          v_date, coalesce(nullif(p ->> 'depreciation_start', '')::date, v_date), v_cost,
          v_salvage, v_life,
          coalesce(nullif(p ->> 'method', ''), v_cat.default_method, 'straight_line'),
          v_open, v_open_months, v_funding,
          case when v_funding = 'method' then v_method end, case when v_funding = 'account' then v_facc end,
          nullif(p ->> 'serial_no', ''), nullif(p ->> 'location', ''), nullif(p ->> 'note', ''))
  returning id into v_id;

  v_counter := case v_funding when 'method' then public.internal_method_acc(v_method)
                              when 'opening' then public.internal_acc('opening_equity') else v_facc end;
  perform public.internal_post_je('fixed_assets', v_id::text, 'acquire', v_date, v_branch, 'اقتناء أصل: ' || v_name,
    jsonb_build_array(
      public.internal_line(public.internal_asset_acc(v_id, 'asset'), v_cost, 0, v_branch),
      public.internal_line(public.internal_asset_acc(v_id, 'accum'), 0, v_open, v_branch, 'مجمع إهلاك سابق'),
      public.internal_line(v_counter, 0, v_cost - v_open, v_branch)));
  if v_funding = 'method' then
    insert into public.cash_transactions (branch_id, payment_method_id, tx_type, direction, amount, ref_type, ref_id)
    values (v_branch, v_method, 'asset', 'out', v_cost, 'fixed_assets', v_id);
  end if;
  return v_id;
end $$;
