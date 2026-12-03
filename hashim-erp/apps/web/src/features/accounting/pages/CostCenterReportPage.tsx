import { useState } from 'react'
import { Printer } from 'lucide-react'
import { usePermission } from '@/hooks/usePermission'
import { useAuth } from '@/store/auth.store'
import { fmtMoney, sumBy, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { PeriodBar } from '../components/PeriodBar'
import { useReportRpc } from '../hooks'

/** ربحية مراكز التكلفة: إيرادات ومصروفات كل مركز خلال الفترة */
export default function CostCenterReportPage() {
  const { seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [branch, setBranch] = useState(seesAllBranches ? '' : myBranch)
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), 0, 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const { data, isLoading } = useReportRpc<any>([from, to, branch], 'fn_cost_center_report', { p_from: from, p_to: to, p_branch: branch || null })
  const rows = (data ?? []).map((r: any, i: number) => ({ ...r, id: r.cost_center_id ?? `none-${i}` }))

  const cols: Column<any>[] = [
    { key: 'code', header: 'الرمز', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.cost_center_code ?? ''}</span> },
    { key: 'name', header: 'مركز التكلفة', render: (r) => <b className={r.cost_center_id ? '' : 'text-brand-300'}>{r.cost_center_name}</b> },
    { key: 'revenue', header: 'الإيرادات', render: (r) => fmtMoney(r.revenue) },
    { key: 'expense', header: 'المصروفات', render: (r) => fmtMoney(r.expense) },
    { key: 'net', header: 'الصافي', render: (r) => <b className={Number(r.net) < 0 ? 'text-red-600' : 'text-emerald-700'}>{fmtMoney(r.net)}</b> },
  ]
  return (
    <>
      <PageHeader title="تقرير مراكز التكلفة" subtitle="الإيرادات والمصروفات المحمّلة على كل مركز (من القيود)"
        actions={<>
          <PeriodBar from={from} to={to} branch={branch} onFrom={setFrom} onTo={setTo} onBranch={setBranch} showBranch={seesAllBranches} />
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>} />
      <div className="mb-5 grid grid-cols-1 gap-4 sm:grid-cols-3">
        <StatCard label="إجمالي الإيرادات" value={fmtMoney(sumBy(rows, 'revenue'))} tone="green" />
        <StatCard label="إجمالي المصروفات" value={fmtMoney(sumBy(rows, 'expense'))} tone="red" />
        <StatCard label="الصافي" value={fmtMoney(sumBy(rows, 'net'))} variant="hero" />
      </div>
      <DataTable columns={cols} rows={rows} loading={isLoading} empty="لا توجد إيرادات أو مصروفات في الفترة" />
    </>
  )
}
