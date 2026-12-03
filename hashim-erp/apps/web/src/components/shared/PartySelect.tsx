import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { Select } from '@/components/ui/Field'

export type PartyType = 'customer' | 'supplier' | 'employee'

const SRC: Record<PartyType, { table: string; label: string; filter: [string, unknown] }> = {
  customer: { table: 'customers', label: 'name', filter: ['is_active', true] },
  supplier: { table: 'suppliers', label: 'name', filter: ['is_active', true] },
  employee: { table: 'employees', label: 'full_name', filter: ['status', 'active'] },
}

/** اختيار طرف (عميل / مورد / موظف) */
export function PartySelect({ type, value, onChange, className, placeholder }: {
  type: PartyType; value: string; onChange: (id: string) => void; className?: string; placeholder?: string
}) {
  const s = SRC[type]
  const { data } = useQuery({
    queryKey: ['party-select', type],
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from(s.table).select(`id,${s.label}`).eq(s.filter[0], s.filter[1] as any).order(s.label)
      if (error) throw error
      return (data ?? []) as any[]
    },
  })
  return (
    <Select value={value} onChange={(e) => onChange(e.target.value)} className={className}>
      <option value="">{placeholder ?? '— اختر —'}</option>
      {(data ?? []).map((r) => <option key={r.id} value={r.id}>{r[s.label]}</option>)}
    </Select>
  )
}

/** فواتير مفتوحة (عليها متبقٍ) لطرف — لتخصيص السند على فاتورة */
/**
 * فواتير الطرف المفتوحة للتخصيص. مع includeBills تظهر فواتير الموردين (الخدمات) أيضاً بقيمة "bill:<id>".
 * للطرف بعملة أجنبية يُعرض المتبقي بعملته.
 */
export function OpenInvoiceSelect({ type, partyId, value, onChange, className, includeBills }: {
  type: 'customer' | 'supplier'; partyId: string; value: string; onChange: (id: string) => void; className?: string; includeBills?: boolean
}) {
  const { data } = useQuery({
    queryKey: ['open-invoices', type, partyId, !!includeBills],
    enabled: !!partyId,
    queryFn: async () => {
      if (type === 'customer') {
        const { data, error } = await supabase.from('sales_invoices').select('id,invoice_no,remaining')
          .eq('customer_id', partyId).neq('status', 'cancelled').gt('remaining', 0).order('invoice_no')
        if (error) throw error
        return (data ?? []).map((r: any) => ({ id: r.id, no: r.invoice_no, rem: r.remaining, fc: null as number | null, cur: null as string | null }))
      }
      const [inv, bills] = await Promise.all([
        supabase.from('purchase_invoices').select('id,invoice_no,remaining,remaining_fc,currency_code').eq('supplier_id', partyId).eq('status', 'posted').gt('remaining', 0).order('invoice_no'),
        includeBills ? supabase.from('supplier_bills').select('id,bill_no,remaining,remaining_fc,currency_code').eq('supplier_id', partyId).eq('status', 'posted').gt('remaining', 0).order('bill_no')
          : Promise.resolve({ data: [], error: null } as any),
      ])
      if (inv.error) throw inv.error
      if (bills.error) throw bills.error
      return [
        ...(inv.data ?? []).map((r: any) => ({ id: r.id, no: r.invoice_no, rem: r.remaining, fc: r.currency_code ? r.remaining_fc : null, cur: r.currency_code })),
        ...(bills.data ?? []).map((r: any) => ({ id: `bill:${r.id}`, no: `${r.bill_no} (فاتورة خدمات)`, rem: r.remaining, fc: r.currency_code ? r.remaining_fc : null, cur: r.currency_code })),
      ]
    },
  })
  return (
    <Select value={value} onChange={(e) => onChange(e.target.value)} className={className} disabled={!partyId}>
      <option value="">— بدون تخصيص (على الحساب) —</option>
      {(data ?? []).map((r) => <option key={r.id} value={r.id}>{r.no} — متبقٍ {r.fc != null ? `${Number(r.fc).toFixed(2)} ${r.cur}` : Number(r.rem).toFixed(3)}</option>)}
    </Select>
  )
}
