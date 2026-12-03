import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'

/** طريقة احتساب الضريبة (يحددها مدير النظام): true = الأسعار شاملة الضريبة، false = تُضاف فوق السعر.
 *  تُحفظ محلياً لتعمل نقطة البيع دون اتصال بنفس طريقة الخادم. */
const KEY = 'hashim.tax_inclusive'
const cached = (): boolean => { try { return localStorage.getItem(KEY) !== '0' } catch { return true } }

export function useTaxInclusive(): boolean {
  const { data } = useQuery({
    queryKey: ['tax-inclusive'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('internal_prices_include_tax')
      if (error) throw error
      const v = data !== false
      try { localStorage.setItem(KEY, v ? '1' : '0') } catch { /* ignore */ }
      return v
    },
    staleTime: 60_000,
    initialData: cached,
    initialDataUpdatedAt: 0,
  })
  return data ?? true
}
