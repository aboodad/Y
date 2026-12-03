import { useMemo, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Search } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { fmtMoney } from '@/lib/formatters'
import { ListSkeleton } from '@/components/ui/Skeleton'
import { ScanButton } from '@/components/shared/ScanButton'
import { fetchProductPrices, useCanViewCost, useCanViewWholesale } from '@/lib/costs'

export interface PickedProduct {
  id: string; name: string; barcode: string | null; sku: string
  cost_price: number; wholesale_price: number; retail_price: number
}

/**
 * اختيار منتج: حقل بحث (اسم / باركود / رمز) وتحته قائمة بكل المنتجات الفعّالة.
 * القائمة تُعرض داخل الصفحة (وليست منسدلة عائمة) فلا تُقصّ داخل النوافذ ولا تختفي عند النقر.
 */
export function ProductPicker({ onPick, placeholder = 'ابحث عن منتج (اسم / باركود / رمز)...', priceField = 'cost_price', maxHeight = 'max-h-56' }: {
  onPick: (p: PickedProduct) => void; placeholder?: string; priceField?: 'cost_price' | 'wholesale_price' | 'retail_price'; maxHeight?: string
}) {
  const [q, setQ] = useState('')
  const canCost = useCanViewCost()
  const canWholesale = useCanViewWholesale()
  const { data, isLoading } = useQuery({
    queryKey: ['product-picker', 'all', canCost, canWholesale],
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('products')
        .select('id,name,barcode,sku,retail_price')
        .eq('is_active', true)
        .order('name')
        .limit(2000)
      if (error) throw error
      const pr = canCost || canWholesale ? await fetchProductPrices((data ?? []).map((p: any) => p.id)) : {}
      return (data ?? []).map((p: any) => ({ ...p, cost_price: pr[p.id]?.cost_price ?? 0, wholesale_price: pr[p.id]?.wholesale_price ?? 0 })) as PickedProduct[]
    },
  })

  const rows = useMemo(() => {
    const s = q.trim().toLowerCase()
    if (!s) return data ?? []
    return (data ?? []).filter((p) =>
      p.name.toLowerCase().includes(s) || (p.barcode ?? '').toLowerCase().includes(s) || (p.sku ?? '').toLowerCase().includes(s))
  }, [data, q])

  // مسح باركود (كاميرا أو قارئ USB + Enter): تطابق تام يضيف المنتج مباشرة، وإلا يُعرض كبحث
  const pickExact = (code: string) => {
    const c = code.trim()
    const hit = (data ?? []).filter((p) => p.barcode === c || p.sku === c)
    if (hit.length === 1) { onPick(hit[0]); setQ('') } else setQ(c)
  }

  // نمنع انتقال النقر إلى عنصر <label> المحيط (Field) لأنه كان يعيد التركيز/النقر ويُفسد الاختيار
  const stop = (e: React.SyntheticEvent) => e.stopPropagation()

  return (
    <div onClick={stop} onMouseDown={stop}>
      <div className="flex gap-2">
        <div className="relative flex-1">
          <Search className="pointer-events-none absolute start-3 top-2.5 h-4 w-4 text-stone-400" />
          <input className="input ps-9" value={q} onChange={(e) => setQ(e.target.value)} placeholder={placeholder}
            onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); pickExact(q) } }} />
        </div>
        <ScanButton onScan={pickExact} />
      </div>
      <div className={`mt-2 overflow-y-auto rounded-xl border border-cream-300 bg-white ${maxHeight}`}>
        {isLoading && <ListSkeleton rows={3} compact />}
        {!isLoading && rows.length === 0 && <div className="p-3 text-center text-sm text-stone-400">لا نتائج</div>}
        <ul className="divide-y divide-cream-200">
          {rows.map((p) => (
            <li key={p.id}>
              <button type="button" className="flex w-full items-center justify-between gap-2 px-3 py-2.5 text-start text-sm hover:bg-brand-50 active:bg-brand-100"
                onClick={(e) => { e.preventDefault(); e.stopPropagation(); onPick(p) }}>
                <span className="min-w-0 flex-1 truncate">{p.name} <span className="text-xs text-stone-400">{p.barcode ?? p.sku}</span></span>
                {(priceField === 'retail_price' || (priceField === 'cost_price' ? canCost : canWholesale)) && <span className="shrink-0 text-xs text-stone-500">{fmtMoney(p[priceField])}</span>}
              </button>
            </li>
          ))}
        </ul>
      </div>
      {!isLoading && <div className="mt-1 text-[11px] text-stone-400">{rows.length} منتج</div>}
    </div>
  )
}
