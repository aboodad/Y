import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { withCache } from '@/lib/offline'
import { setBaseCurrency } from '@/lib/formatters'

// البيانات المرجعية نادرة التغير: تُحفظ 30 دقيقة (وتتجدد فوراً عند تعديلها من شاشاتها)
const LOOKUP_STALE = 30 * 60_000

export const useBranches = () =>
  useQuery({
    queryKey: ['branches'],
    queryFn: async () => {
      const { data, error } = await supabase.from('branches').select('id,code,name,type,is_active,is_kiosk,is_online,parent_branch_id').order('name')
      if (error) throw error
      return data ?? []
    },
    staleTime: LOOKUP_STALE,
  })

export const useMainWarehouse = () => {
  const q = useBranches()
  return { ...q, data: q.data?.find((b) => b.type === 'main_warehouse') }
}

export const usePaymentMethods = () =>
  useQuery({
    queryKey: ['payment_methods'],
    networkMode: 'always',
    queryFn: () => withCache('payment_methods', async () => {
      const { data, error } = await supabase.from('payment_methods').select('id,name,type,is_cash,currency_code,account_id').eq('is_active', true).order('name')
      if (error) throw error
      return (data ?? []) as { id: string; name: string; type: string; is_cash: boolean; currency_code: string | null; account_id: string | null }[]
    }),
    staleTime: LOOKUP_STALE,
  })

export const useCategories = () =>
  useQuery({
    queryKey: ['categories'],
    queryFn: async () => {
      const { data, error } = await supabase.from('categories').select('id,name').eq('is_active', true).order('sort_order')
      if (error) throw error
      return data ?? []
    },
    staleTime: LOOKUP_STALE,
  })

/** جدول مرجعي فعّال مرتب بالاسم (id + name + أعمدة إضافية اختيارية) */
const useActiveList = (table: string, columns: string, orderBy: string, filter: Record<string, unknown> = { is_active: true }) =>
  useQuery({
    queryKey: ['lookup', table, columns],
    queryFn: async () => {
      let q = supabase.from(table).select(columns)
      Object.entries(filter).forEach(([k, v]) => { q = q.eq(k, v as any) })
      const { data, error } = await q.order(orderBy)
      if (error) throw error
      return (data ?? []) as any[]
    },
    staleTime: LOOKUP_STALE,
  })
export const useSuppliers = () => useActiveList('suppliers', 'id,name,currency_code,payment_terms_days', 'name')
export const useExpenseCategories = () => useActiveList('expense_categories', 'id,name,kind', 'name')
export const useIncomeTypes = () => useActiveList('income_types', 'id,name', 'name')
export const useActiveEmployees = () => useActiveList('employees', 'id,full_name', 'full_name', { status: 'active' })

export const useCompany = () =>
  useQuery({
    queryKey: ['company'],
    queryFn: async () => {
      const { data } = await supabase.from('company_profile').select('*').limit(1).maybeSingle()
      return data
    },
    staleTime: 10 * 60_000,
  })

/** وردية المستخدم المفتوحة (إن وُجدت) */
export const useOpenShift = (userId?: string) =>
  useQuery({
    queryKey: ['open-shift', userId],
    enabled: !!userId,
    networkMode: 'always',
    queryFn: () => withCache(`open-shift:${userId}`, async () => {
      const { data, error } = await supabase.from('shifts').select('*').eq('user_id', userId!).eq('status', 'open').maybeSingle()
      if (error) throw error
      return data
    }),
  })

/** قراءة إعداد عام من جدول settings (branch_id = null) */
export const useSetting = <T,>(key: string, fallback: T) =>
  useQuery({
    queryKey: ['setting', key],
    queryFn: async () => {
      const { data } = await supabase.from('settings').select('value').eq('key', key).is('branch_id', null).maybeSingle()
      return ((data?.value as T) ?? fallback) as T
    },
    staleTime: 60_000,
  })

/** حفظ إعداد عام (تحديث إن وُجد وإلا إدراج) */
export async function saveSetting(key: string, value: unknown) {
  const { data } = await supabase.from('settings').select('id').eq('key', key).is('branch_id', null).maybeSingle()
  const res = data
    ? await supabase.from('settings').update({ value }).eq('id', data.id)
    : await supabase.from('settings').insert({ key, value })
  if (res.error) throw res.error
}

// ── هوية الشركة (الاسم + الشعار) لشاشة الدخول: تُقرأ قبل تسجيل الدخول عبر دالة عامة، وتُخزَّن محلياً للظهور الفوري
const BRANDING_KEY = 'hashim.branding'
export interface Branding { name?: string; logo_url?: string | null }
const cachedBranding = (): Branding | undefined => {
  try { return JSON.parse(localStorage.getItem(BRANDING_KEY) ?? 'null') ?? undefined } catch { return undefined }
}
export const saveBrandingCache = (b: Branding) => { try { localStorage.setItem(BRANDING_KEY, JSON.stringify(b)) } catch { /* ignore */ } }

export const useBranding = () =>
  useQuery({
    queryKey: ['branding'],
    initialData: cachedBranding,
    initialDataUpdatedAt: 0,
    staleTime: 60_000,
    retry: 1,
    queryFn: async (): Promise<Branding> => {
      const { data, error } = await supabase.rpc('fn_public_branding')
      if (error) throw error
      const b = (data ?? {}) as Branding
      saveBrandingCache(b)
      return b
    },
  })

// ── العملات وأسعار الصرف
export interface Currency { code: string; name: string; symbol: string; decimals: number; is_base: boolean; is_active: boolean }

export const useCurrencies = () =>
  useQuery({
    queryKey: ['currencies'],
    queryFn: async () => {
      const { data, error } = await supabase.from('currencies').select('*').order('is_base', { ascending: false }).order('code')
      if (error) throw error
      const list = (data ?? []) as Currency[]
      const base = list.find((c) => c.is_base)
      if (base) setBaseCurrency(base.symbol, base.decimals)
      return list
    },
    staleTime: LOOKUP_STALE,
  })

/** العملة الأساسية ودالة رمز أي عملة */
export function useCurrencyInfo() {
  const { data } = useCurrencies()
  const base = data?.find((c) => c.is_base)
  const byCode = (code?: string | null) => data?.find((c) => c.code === (code || base?.code))
  return { currencies: data ?? [], base, baseCode: base?.code ?? 'OMR', byCode, isForeign: (code?: string | null) => !!code && code !== (base?.code ?? 'OMR') }
}

/** آخر سعر صرف لكل عملة (بالعملة الأساسية لكل وحدة أجنبية) */
export const useLatestRates = () =>
  useQuery({
    queryKey: ['exchange_rates', 'latest'],
    queryFn: async () => {
      const { data, error } = await supabase.from('exchange_rates').select('currency_code,rate,rate_date').order('rate_date', { ascending: false }).limit(500)
      if (error) throw error
      const m: Record<string, number> = {}
      ;(data ?? []).forEach((r: any) => { if (m[r.currency_code] == null) m[r.currency_code] = Number(r.rate) })
      return m
    },
    staleTime: 10 * 60_000,
  })

/** أسماء المستخدمين لعرض «بواسطة / اعتمدها» */
export const useUserNames = () => {
  const q = useQuery({
    queryKey: ['user-names'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('fn_user_names')
      if (error) throw error
      const m: Record<string, string> = {}
      ;((data ?? []) as { id: string; full_name: string }[]).forEach((u) => { m[u.id] = u.full_name })
      return m
    },
    staleTime: 10 * 60_000,
  })
  return (id?: string | null) => (id ? q.data?.[id] ?? '…' : '—')
}
