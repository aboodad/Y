import { useState } from 'react'
import { Link } from 'react-router-dom'
import { Printer } from 'lucide-react'
import { usePermission } from '@/hooks/usePermission'
import { fmtFc, fmtMoney, sumBy, toISODate } from '@/lib/formatters'
import { useCurrencyInfo } from '@/hooks/useLookups'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { Input } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { useReportRpc } from '../hooks'

/** أعمار الديون: ما على العملاء (ذمم مدينة) وما للموردين (ذمم دائنة) موزعاً حسب عمر الفاتورة */
export default function AgingPage() {
  const { seesAllBranches } = usePermission()
  const { byCode } = useCurrencyInfo()
  const [tab, setTab] = useState<'ar' | 'ap'>('ar')
  const [asOf, setAsOf] = useState(toISODate(new Date()))
  const [branch, setBranch] = useState('')
  const ar = useReportRpc<any>([asOf, branch], 'fn_ar_aging', { p_as_of: asOf, p_branch: branch || null }, tab === 'ar')
  const ap = useReportRpc<any>([asOf], 'fn_ap_aging', { p_as_of: asOf }, tab === 'ap')
  const q = tab === 'ar' ? ar : ap
  const rows = (q.data ?? []).map((r: any) => ({ ...r, id: r.customer_id ?? r.supplier_id }))
  const link = (r: any) => (tab === 'ar' ? `/customers/${r.customer_id}` : `/suppliers/${r.supplier_id}`)

  const m = (k: string) => (r: any) => (Number(r[k]) ? fmtMoney(r[k], false) : '—')
  const cols: Column<any>[] = [
    { key: 'name', header: tab === 'ar' ? 'العميل' : 'المورد', render: (r) => <Link to={link(r)} className="font-semibold text-brand-700 hover:underline">{r.customer_name ?? r.supplier_name}</Link> },
    { key: 'phone', header: 'الهاتف', render: (r) => <span dir="ltr">{r.phone ?? ''}</span> },
    { key: 'not_due', header: 'لم يستحق بعد', render: m('not_due') },
    { key: 'b0_30', header: 'متأخر 1 – 30', render: m('b0_30') },
    { key: 'b31_60', header: '31 – 60', render: m('b31_60') },
    { key: 'b61_90', header: '61 – 90', render: m('b61_90') },
    { key: 'b90_plus', header: 'أكثر من 90', render: (r) => <span className={Number(r.b90_plus) > 0 ? 'font-bold text-red-600' : ''}>{m('b90_plus')(r)}</span> },
    { key: 'credits', header: 'دفعات غير مخصصة', render: m('credits') },
    { key: 'total', header: 'الرصيد', render: (r) => <><b>{fmtMoney(r.total)}</b>{r.currency_code && r.total_fc != null && <div className="text-[11px] text-brand-400">{fmtFc(r.total_fc, byCode(r.currency_code)?.symbol ?? r.currency_code, byCode(r.currency_code)?.decimals)}</div>}</> },
  ]

  return (
    <>
      <PageHeader title="أعمار الديون" subtitle="التأخير يُحسب من تاريخ الاستحقاق (تاريخ الفاتورة + مدة السداد)؛ الرصيد الافتتاحي ضمن أكثر من 90 يوماً"
        actions={<>
          <Input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} className="w-40" />
          {tab === 'ar' && seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>} />
      <Tabs tabs={[['ar', 'ذمم العملاء'], ['ap', 'ذمم الموردين']] as const} value={tab} onChange={setTab} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-6">
        <StatCard label="لم يستحق بعد" value={fmtMoney(sumBy(rows, 'not_due'))} />
        <StatCard label="متأخر 1 – 30" value={fmtMoney(sumBy(rows, 'b0_30'))} tone="green" />
        <StatCard label="31 – 60 يوم" value={fmtMoney(sumBy(rows, 'b31_60'))} tone="gold" />
        <StatCard label="61 – 90 يوم" value={fmtMoney(sumBy(rows, 'b61_90'))} tone="blue" />
        <StatCard label="أكثر من 90 يوم" value={fmtMoney(sumBy(rows, 'b90_plus'))} tone="red" />
        <StatCard label="إجمالي الرصيد" value={fmtMoney(sumBy(rows, 'total'))} variant="hero" />
      </div>
      <DataTable columns={cols} rows={rows} loading={q.isLoading} empty="لا توجد أرصدة مستحقة" />
    </>
  )
}
