import { Select } from '@/components/ui/Field'
import { useBranches } from '@/hooks/useLookups'
import { usePermission } from '@/hooks/usePermission'

/** الفروع المتاحة للمستخدم فقط: الإدارة ترى الكل، ومدير الفرع يرى فرعه وأكشاكه */
export function BranchSelect({ value, onChange, includeAll, onlyBranches, className }: {
  value: string; onChange: (v: string) => void; includeAll?: boolean; onlyBranches?: boolean; className?: string
}) {
  const { data } = useBranches()
  const { seesAllBranches, profile } = usePermission()
  const mine = profile?.branch_id
  const list = (data ?? []).filter((b: any) => b.is_active && (!onlyBranches || b.type === 'branch')
    && (seesAllBranches || b.id === mine || (b.is_kiosk && b.parent_branch_id === mine)))
  return (
    <Select value={value} onChange={(e) => onChange(e.target.value)} className={className}>
      {includeAll && <option value="">{seesAllBranches ? 'كل الفروع' : 'فرعي وأكشاكه'}</option>}
      {list.map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}
    </Select>
  )
}
