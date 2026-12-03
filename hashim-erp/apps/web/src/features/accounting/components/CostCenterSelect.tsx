import { Select } from '@/components/ui/Field'
import { useCostCenters } from '../hooks'

/** قائمة اختيار مركز تكلفة فرعي فعّال (اختياري) */
export function CostCenterSelect({ value, onChange, className, placeholder = '— بدون مركز تكلفة —' }: {
  value: string; onChange: (id: string) => void; className?: string; placeholder?: string
}) {
  const { data } = useCostCenters()
  const list = (data ?? []).filter((c) => !c.is_group && c.is_active)
  return (
    <Select value={value} onChange={(e) => onChange(e.target.value)} className={className}>
      <option value="">{placeholder}</option>
      {list.map((c) => <option key={c.id} value={c.id}>{c.code} — {c.name}</option>)}
    </Select>
  )
}

/** هل توجد مراكز تكلفة قابلة للاستخدام؟ (لإظهار الحقل فقط عند الحاجة) */
export function useHasCostCenters() {
  const { data } = useCostCenters()
  return (data ?? []).some((c) => !c.is_group && c.is_active)
}
