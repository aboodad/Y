import { useMemo, useState } from 'react'
import { Printer } from 'lucide-react'
import clsx from 'clsx'
import { usePermission } from '@/hooks/usePermission'
import { useAuth } from '@/store/auth.store'
import { fmtMoney, round2, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { Button } from '@/components/ui/Button'
import { PeriodBar } from '../components/PeriodBar'
import { StatementTable, type StmtRow } from '../components/StatementTable'
import { useReportRpc } from '../hooks'
import { ReportSkeleton } from '@/components/ui/Skeleton'

const SECTIONS: [string, string, string][] = [
  ['operating', 'التدفقات من الأنشطة التشغيلية', 'صافي النقد من الأنشطة التشغيلية'],
  ['investing', 'التدفقات من الأنشطة الاستثمارية', 'صافي النقد من الأنشطة الاستثمارية'],
  ['financing', 'التدفقات من الأنشطة التمويلية', 'صافي النقد من الأنشطة التمويلية'],
]

/** قائمة التدفقات النقدية (الطريقة المباشرة من القيود): كل حركة نقدية تُنسب للحساب المقابل لها */
export default function CashFlowPage() {
  const { seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [branch, setBranch] = useState(seesAllBranches ? '' : myBranch)
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), 0, 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const { data, isLoading } = useReportRpc<any>([from, to, branch], 'fn_cash_flow', { p_from: from, p_to: to, p_branch: branch || null })

  const model = useMemo(() => {
    const all = (data ?? []) as any[]
    const opening = Number(all.find((r) => r.section === 'opening')?.amount ?? 0)
    const closing = Number(all.find((r) => r.section === 'closing')?.amount ?? 0)
    const rows: StmtRow[] = [{ label: 'رصيد النقدية أول الفترة', kind: 'sub', value: opening }]
    let net = 0
    SECTIONS.forEach(([k, head, total]) => {
      const items = all.filter((r) => r.section === k).sort((a, b) => a.account_code.localeCompare(b.account_code))
      const sum = items.reduce((s, r) => s + Number(r.amount), 0)
      net += sum
      rows.push({ label: head, kind: 'head' })
      items.forEach((r) => rows.push({ label: `${r.account_code} — ${r.account_name}`, value: Number(r.amount), indent: 1 }))
      rows.push({ label: total, kind: 'sub', value: sum })
    })
    rows.push({ label: 'صافي التغير في النقدية', kind: 'sub', value: net })
    rows.push({ label: 'رصيد النقدية آخر الفترة', kind: 'total', value: closing })
    return { rows, check: round2(opening + net - closing) }
  }, [data])

  return (
    <>
      <PageHeader title="قائمة التدفقات النقدية" subtitle="مصادر النقد واستخداماته خلال الفترة (الصناديق والبنوك والمحافظ)"
        actions={<>
          <PeriodBar from={from} to={to} branch={branch} onFrom={setFrom} onTo={setTo} onBranch={setBranch} showBranch={seesAllBranches} />
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>} />
      {isLoading ? <ReportSkeleton sections={3} lines={3} /> : (<>
        <div className={clsx('mx-auto mb-4 max-w-2xl rounded-xl border p-3 text-center text-sm font-semibold', model.check === 0 ? 'border-emerald-200 bg-emerald-50 text-emerald-700' : 'border-red-200 bg-red-50 text-red-700')}>
          {model.check === 0 ? 'رصيد أول المدة + صافي التغير = رصيد آخر المدة ✓' : `فرق تحقق ${fmtMoney(model.check)}`}
        </div>
        <StatementTable rows={model.rows} />
      </>)}
    </>
  )
}
