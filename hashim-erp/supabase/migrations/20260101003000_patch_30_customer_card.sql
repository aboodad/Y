-- patch_30: الشبكة مثل التحويل والآجل: اسم العميل ورقمه إلزاميان؛ النقدي وحده اختياري
do $$
declare d text; a text := 'if v_ptype = ''transfer'' then v_needs_customer := true; end if;';
begin
  d := pg_get_functiondef('public.fn_create_sale(jsonb)'::regprocedure);
  if position(a in d) = 0 then raise exception 'pattern missing'; end if;
  execute replace(d, a, 'if v_ptype in (''transfer'', ''bank'') then v_needs_customer := true; end if;');
end $$;
