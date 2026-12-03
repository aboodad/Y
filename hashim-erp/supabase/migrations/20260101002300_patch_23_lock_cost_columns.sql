-- ═══════════════════════════════════════════════════════════════════════════
-- patch_23: قفل أعمدة التكلفة وسعر الجملة في المنتجات — لا يقرأها أحد مباشرة من الواجهة البرمجية، فقط عبر fn_costs / fn_product_prices والعروض
-- يُطبَّق بعد نشر واجهة 9.4 (التي لم تعد تطلب هذه الأعمدة مباشرة)
-- ملاحظة: أي عمود جديد يُضاف لهذه الجداول لاحقاً يحتاج grant select صريحاً له
-- ═══════════════════════════════════════════════════════════════════════════
-- قفل أعمدة التكلفة: القراءة المباشرة لكل الأعمدة عدا التكلفة
do $$
declare r record; v_cols text;
begin
  for r in select * from (values ('products', 'cost_price|wholesale_price'), ('sales_invoice_items', 'unit_cost'), ('stock_balances', 'avg_cost'),
                                 ('stock_movements', 'unit_cost'), ('stock_transfer_items', 'unit_cost'), ('damaged_items', 'unit_cost|total_value')) v(t, c)
  loop
    select string_agg(quote_ident(column_name), ', ' order by ordinal_position) into v_cols
      from information_schema.columns where table_schema = 'public' and table_name = r.t and column_name <> all(string_to_array(r.c, '|'));
    execute format('revoke select on public.%I from anon, authenticated', r.t);
    execute format('grant select (%s) on public.%I to authenticated', v_cols, r.t);
  end loop;
end $$;

