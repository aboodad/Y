-- patch_29: اسم العميل ورقمه إلزاميان فقط عند الدفع بالتحويل أو البيع بالآجل؛ النقدي (والشبكة) اختياري
do $$
declare d text; pairs text[]; i int;
begin
  d := pg_get_functiondef('public.fn_create_sale(jsonb)'::regprocedure);
  pairs := array[
    -- متغيرات
    E'  v_curphone text;\n', E'  v_curphone text;\n  v_ptype text; v_needs_customer boolean := false;\n',
    -- إزالة الإلزام العام قبل الدفع
    E'  if not (v_offline is not null and v_offline < timestamptz ''2026-12-01 00:00+03'') then\n    if v_customer is null then raise exception ''CUSTOMER_REQUIRED''; end if;\n    if v_curphone is null then raise exception ''CUSTOMER_PHONE_REQUIRED''; end if;\n  end if;\n', '',
    -- نوع طريقة الدفع
    E'select nullif(currency_code, v_base) into v_mcur from public.payment_methods where id = (pay ->> ''payment_method_id'')::uuid;',
    E'select nullif(currency_code, v_base), type::text into v_mcur, v_ptype from public.payment_methods where id = (pay ->> ''payment_method_id'')::uuid;\n    if v_ptype = ''transfer'' then v_needs_customer := true; end if;',
    -- الإلزام بعد معرفة طريقة الدفع والمتبقي
    E'  if v_remaining > 0 and v_customer is null then raise exception ''CUSTOMER_REQUIRED_FOR_CREDIT''; end if;',
    E'  if v_remaining > 0 and v_customer is null then raise exception ''CUSTOMER_REQUIRED_FOR_CREDIT''; end if;\n  if (v_needs_customer or v_remaining > 0) and not (v_offline is not null and v_offline < timestamptz ''2026-12-01 00:00+03'') then\n    if v_customer is null then raise exception ''CUSTOMER_REQUIRED''; end if;\n    if v_curphone is null then raise exception ''CUSTOMER_PHONE_REQUIRED''; end if;\n  end if;'
  ];
  for i in 1 .. array_length(pairs, 1) by 2 loop
    if position(pairs[i] in d) = 0 then raise exception 'fn_create_sale pattern missing: %', left(pairs[i], 60); end if;
    d := replace(d, pairs[i], pairs[i+1]);
  end loop;
  execute d;
end $$;
