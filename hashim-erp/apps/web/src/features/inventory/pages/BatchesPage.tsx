import { useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Search } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtNum } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Badge } from '@/components/ui/Badge'
import { Input, Select } from '@/components/ui/Field'

/** الدفعات وتواريخ الانتهاء: الصرف يتم تلقائياً من الأقرب انتهاءً (FEFO)، والمنتهي/القريب يظهر هنا */
export default function BatchesPage() {
  const { seesAllBranches } = usePermission()
  const [branch, setBranch] = useState('')
  const [within, setWithin] = useState('90')
  const [q, setQ] = useState('')

  const { data, isLoading } = useQuery({
    queryKey: ['batch-stock', branch, within],
    queryFn: async () => {
      let qq = supabase.from('v_batch_stock').select('*').order('expiry_date', { ascending: true, nullsFirst: false }).limit(1000)
      if (branch) qq = qq.eq('branch_id', branch)
      if (within !== 'all') qq = qq.lte('days_to_expiry', Number(within))
      const { data, error } = await qq
      if (error) throw error
      return data ?? []
    },
  })
  const rows = (data ?? []).filter((r: any) => !q || `${r.product_name} ${r.batch_no ?? ''} ${r.barcode ?? ''}`.toLowerCase().includes(q.toLowerCase()))
  const expired = rows.filter((r: any) => r.days_to_expiry != null && r.days_to_expiry < 0)
  const soon = rows.filter((r: any) => r.days_to_expiry != null && r.days_to_expiry >= 0 && r.days_to_expiry <= 30)

  const tone = (d: number | null) => (d == null ? 'gray' : d < 0 ? 'red' : d <= 30 ? 'amber' : d <= 90 ? 'blue' : 'green')
  const cols: Column<any>[] = [
    { key: 'product_name', header: 'المنتج', render: (r) => <b>{r.product_name}</b> },
    { key: 'batch_no', header: 'رقم الدفعة', render: (r) => <span className="font-mono text-xs">{r.batch_no ?? '—'}</span> },
    { key: 'branch_name', header: 'الموقع' },
    { key: 'expiry_date', header: 'تاريخ الانتهاء', render: (r) => fmtDate(r.expiry_date) },
    { key: 'days', header: 'المتبقي', render: (r) => <Badge tone={tone(r.days_to_expiry) as any}>{r.days_to_expiry == null ? 'بلا تاريخ' : r.days_to_expiry < 0 ? `منتهٍ منذ ${-r.days_to_expiry} يوم` : `${r.days_to_expiry} يوم`}</Badge> },
    { key: 'qty_remaining', header: 'الكمية', render: (r) => <b>{fmtNum(r.qty_remaining)}</b> },
    { key: 'received_at', header: 'تاريخ الاستلام', render: (r) => fmtDate(r.received_at) },
  ]

  return (
    <>
      <PageHeader title="الدفعات وتواريخ الانتهاء" subtitle="تُسجَّل الدفعة عند الشراء، وتنتقل مع التحويلات، ويُصرف دائماً الأقرب انتهاءً أولاً"
        actions={<>
          <div className="relative"><Search className="pointer-events-none absolute start-3 top-2.5 h-4 w-4 text-stone-400" />
            <Input className="ps-9" placeholder="منتج / دفعة..." value={q} onChange={(e) => setQ(e.target.value)} /></div>
          <Select value={within} onChange={(e) => setWithin(e.target.value)} className="w-44">
            <option value="0">المنتهية فقط</option><option value="30">تنتهي خلال 30 يوماً</option><option value="90">خلال 90 يوماً</option>
            <option value="180">خلال 6 أشهر</option><option value="all">كل الدفعات</option></Select>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
        </>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="دفعات منتهية" value={String(expired.length)} sub={`${fmtNum(expired.reduce((s: number, r: any) => s + Number(r.qty_remaining), 0))} حبة`} tone="red" />
        <StatCard label="تنتهي خلال 30 يوماً" value={String(soon.length)} sub={`${fmtNum(soon.reduce((s: number, r: any) => s + Number(r.qty_remaining), 0))} حبة`} tone="gold" />
      </div>
      <DataTable columns={cols} rows={rows} loading={isLoading} empty="لا توجد دفعات ضمن هذا النطاق" />
    </>
  )
}
