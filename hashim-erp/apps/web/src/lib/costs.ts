import { supabase } from './supabase'
import { usePermission } from '@/hooks/usePermission'

/**
 * تكلفة الشراء محمية في الخادم: لا تُقرأ مباشرة من الجداول، بل عبر fn_costs
 * التي تُعيد التكلفة لمن يملك صلاحية «عرض تكلفة الشراء» (costs:view) وضمن فروعه فقط.
 */
export type CostTable = 'products' | 'stock_movements' | 'sales_invoice_items' | 'stock_transfer_items' | 'damaged_items' | 'gift_issues'

export async function fetchCosts(table: CostTable, ids: (string | number)[]): Promise<Record<string, number>> {
  const out: Record<string, number> = {}
  const uniq = [...new Set(ids.map(String))]
  for (let i = 0; i < uniq.length; i += 1000) {
    const { data, error } = await supabase.rpc('fn_costs', { p_table: table, p_ids: uniq.slice(i, i + 1000) })
    if (error) return out
    ;((data ?? []) as { id: string; cost: number }[]).forEach((r) => { out[r.id] = Number(r.cost) })
  }
  return out
}

export const useCanViewCost = () => usePermission().can('costs', 'view')

export const useCanViewWholesale = () => usePermission().can('wholesale', 'view')

/** سعر الشراء وسعر الجملة للمنتجات — كلٌّ يعود فارغاً (undefined) لمن لا يملك صلاحيته */
export type ProductPrices = Record<string, { cost_price?: number; wholesale_price?: number }>
export async function fetchProductPrices(ids: (string | number)[]): Promise<ProductPrices> {
  const out: ProductPrices = {}
  const uniq = [...new Set(ids.map(String))]
  const n = (v: unknown) => (v == null ? undefined : Number(v))
  for (let i = 0; i < uniq.length; i += 1000) {
    const { data, error } = await supabase.rpc('fn_product_prices', { p_ids: uniq.slice(i, i + 1000) })
    if (error) return out
    ;((data ?? []) as { id: string; cost_price: number | null; wholesale_price: number | null }[])
      .forEach((r) => { out[r.id] = { cost_price: n(r.cost_price), wholesale_price: n(r.wholesale_price) } })
  }
  return out
}
