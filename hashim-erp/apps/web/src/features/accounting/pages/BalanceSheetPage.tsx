import { useMemo, useState } from 'react'
import { Printer } from 'lucide-react'
import clsx from 'clsx'
import { usePermission } from '@/hooks/usePermission'
import { useAuth } from '@/store/auth.store'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { Input } from '@/components/ui/Field'
import { PageHeader } from '@/components/shared/PageHeader'
import { Button } from '@/components/ui/Button'
import { PeriodBar } from '../components/PeriodBar'
import { StatementTable, type StmtRow } from '../components/StatementTable'
import { useAccounts, useReportRpc } from '../hooks'
import { buildTree, flatten, rollup } from '../lib'
import { ReportSkeleton } from '@/components/ui/Skeleton'

export default function BalanceSheetPage() {
  const { seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [branch, setBranch] = useState(seesAllBranches ? '' : myBranch)
  const [asOf, setAsOf] = useState(toISODate(new Date()))
  const { data: accounts } = useAccounts()
  const { data, isLoading } = useReportRpc<any>([asOf, branch], 'fn_balance_sheet', { p_as_of: asOf, p_branch: branch || null })
  // مقارنة مع تاريخ سابق (افتراضياً نهاية السنة الماضية)
  const [cmp, setCmp] = useState('')
  const { data: prevData } = useReportRpc<any>([cmp, branch], 'fn_balance_sheet', { p_as_of: cmp, p_branch: branch || null }, !!cmp)

  const model = useMemo(() => {
    const tree = buildTree(accounts ?? [])
    const flat = flatten(tree)
    const load = (d: any[] | undefined) => {
      const amt = new Map<string, number>((d ?? []).filter((r: any) => r.account_id).map((r: any) => [r.account_id, Number(r.amount)]))
      return { sums: rollup(tree, (id) => amt.get(id) ?? 0), profit: Number((d ?? []).find((r: any) => !r.account_id)?.amount ?? 0) }
    }
    const cur = load(data), prv = load(cmp ? prevData : [])
    const rootSum = (sums: Map<string, number>, code: string) => sums.get(flat.find((n) => n.code === code)?.id ?? '') ?? 0
    const section = (root: string): StmtRow[] => {
      const node = flat.find((n) => n.code === root)
      if (!node) return []
      const out: StmtRow[] = [{ label: node.name, kind: 'head' }]
      flatten(node.children).forEach((n) => {
        const v = cur.sums.get(n.id) ?? 0, pv = prv.sums.get(n.id) ?? 0
        if (v === 0 && pv === 0) return
        out.push({ label: n.name, kind: n.is_group ? 'sub' : undefined, value: v, prev: pv, indent: n.depth - 1 })
      })
      return out
    }
    const tot = (x: typeof cur) => {
      const assets = rootSum(x.sums, '1'), liab = rootSum(x.sums, '2'), eq = rootSum(x.sums, '3') + x.profit
      return { assets, liab, eq }
    }
    const a = tot(cur), b = tot(prv)
    const equity = section('3')
    if (cur.profit !== 0 || prv.profit !== 0) equity.push({ label: 'صافي الربح (الخسارة) المرحّل غير المقفل', value: cur.profit, prev: prv.profit, indent: 1 })
    return {
      assets: [...section('1'), { label: 'إجمالي الأصول', kind: 'total' as const, value: a.assets, prev: b.assets }],
      other: [...section('2'), { label: 'إجمالي الخصوم', kind: 'sub' as const, value: a.liab, prev: b.liab }, ...equity,
        { label: 'إجمالي حقوق الملكية', kind: 'sub' as const, value: a.eq, prev: b.eq },
        { label: 'إجمالي الخصوم وحقوق الملكية', kind: 'total' as const, value: a.liab + a.eq, prev: b.liab + b.eq }],
      diff: Math.round((a.assets - a.liab - a.eq) * 1000) / 1000,
    }
  }, [accounts, data, prevData, cmp])
  const compare: [string, string] | undefined = cmp ? [fmtDate(asOf), fmtDate(cmp)] : undefined

  return (
    <>
      <PageHeader title="الميزانية العمومية" subtitle="المركز المالي في تاريخ محدد (الأصول = الخصوم + حقوق الملكية)"
        actions={<>
          <PeriodBar single to={asOf} branch={branch} onTo={setAsOf} onBranch={setBranch} showBranch={seesAllBranches} />
          {cmp ? <Input type="date" title="تاريخ المقارنة" value={cmp} onChange={(e) => setCmp(e.target.value)} className="w-40" />
            : <Button variant="secondary" onClick={() => setCmp(`${new Date(asOf).getFullYear() - 1}-12-31`)}>مقارنة</Button>}
          {cmp && <Button variant="ghost" onClick={() => setCmp('')}>إلغاء المقارنة</Button>}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>} />
      {isLoading ? <ReportSkeleton sections={3} lines={4} /> : (<>
        <div className={clsx('mx-auto mb-4 max-w-2xl rounded-xl border p-3 text-center text-sm font-semibold', model.diff === 0 ? 'border-emerald-200 bg-emerald-50 text-emerald-700' : 'border-red-200 bg-red-50 text-red-700')}>
          {model.diff === 0 ? 'الميزانية متوازنة ✓' : `الميزانية غير متوازنة — الفرق ${fmtMoney(model.diff)} (راجع القيود اليدوية أو فرع محدد بعمليات بين الفروع)`}
        </div>
        <div className="grid gap-6 lg:grid-cols-2">
          <StatementTable rows={model.assets} compare={compare} />
          <StatementTable rows={model.other} compare={compare} />
        </div>
      </>)}
    </>
  )
}
