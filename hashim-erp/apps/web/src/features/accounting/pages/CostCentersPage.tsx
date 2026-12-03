import { CrudPage } from '@/components/shared/CrudPage'

/** مراكز التكلفة: شجرة (رئيسي ← فرعي)، والقيود تُحمَّل على المراكز الفرعية فقط */
export default function CostCentersPage() {
  return (
    <CrudPage title="مراكز التكلفة" table="cost_centers" module="accounting" orderBy="code" ascending searchKeys={['code', 'name']} canDelete
      subtitle="الأقسام/المشاريع التي تُوزَّع عليها الإيرادات والمصروفات. القيود تُحمَّل على المراكز الفرعية فقط"
      select="*, parent:cost_centers!parent_id(name)"
      columns={[
        { key: 'code', label: 'الرمز' }, { key: 'name', label: 'المركز' },
        { key: 'parent', label: 'يتبع', render: (r) => r.parent?.name ?? '—' },
        { key: 'is_group', label: 'النوع', render: (r) => (r.is_group ? 'رئيسي' : 'فرعي') },
        { key: 'is_active', label: 'الحالة' },
      ]}
      fields={[
        { name: 'code', label: 'الرمز', required: true }, { name: 'name', label: 'اسم المركز', required: true },
        { name: 'parent_id', label: 'يتبع المركز الرئيسي', type: 'select', optionsFrom: { table: 'cost_centers', filter: { is_group: true } } },
        { name: 'is_group', label: 'مركز رئيسي (تجميعي)', type: 'checkbox', default: false },
        { name: 'is_active', label: 'نشط', type: 'checkbox', default: true },
        { name: 'note', label: 'ملاحظات', type: 'textarea' },
      ]} />
  )
}
