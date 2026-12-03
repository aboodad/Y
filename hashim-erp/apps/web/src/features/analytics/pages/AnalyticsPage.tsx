import { useMemo, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Bar, BarChart, CartesianGrid, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts'
import { Download, Printer, TrendingDown, TrendingUp } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { fmtDate, fmtMoney, fmtNum, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Tabs } from '@/components/ui/Tabs'
import { Badge } from '@/components/ui/Badge'
import { Button } from '@/components/ui/Button'
import { Input, Select } from '@/components/ui/Field'
import { LOCALE, t } from '@/lib/i18n'

type Tab = 'branches' | 'products' | 'employees' | 'slow' | 'yoy'
const KIND: Record<string, string> = { branch: 'فرع', kiosk: 'كشك', online: 'أونلاين', main: 'المخزن الرئيسي' }
const compact = new Intl.NumberFormat(LOCALE, { notation: 'compact', maximumFractionDigits: 1 })
const monthLabel = (m: string) => new Date(m).toLocaleDateString(LOCALE, { month: 'short', year: '2-digit' })

function presets() {
  const t = new Date(); const y = t.getFullYear(); const m = t.getMonth()
  return {
    this_month: [new Date(y, m, 1), t], last_month: [new Date(y, m - 1, 1), new Date(y, m, 0)],
    last_30: [new Date(Date.now() - 29 * 864e5), t], quarter: [new Date(y, Math.floor(m / 3) * 3, 1), t], this_year: [new Date(y, 0, 1), t],
  } as Record<string, [Date, Date]>
}
const PRESET_LABELS: [string, string][] = [['this_month', 'هذا الشهر'], ['last_month', 'الشهر الماضي'], ['last_30', 'آخر 30 يوماً'], ['quarter', 'هذا الربع'], ['this_year', 'هذا العام'], ['custom', 'فترة مخصصة']]

const pct = (cur?: number | null, prev?: number | null) => (prev && Number(prev) !== 0 && cur != null ? ((Number(cur) - Number(prev)) / Math.abs(Number(prev))) * 100 : null)
function Delta({ v }: { v: number | null }) {
  if (v == null || !isFinite(v)) return null
  const up = v >= 0
  return <span className={`inline-flex items-center gap-0.5 text-xs font-bold ${up ? 'text-emerald-700' : 'text-red-600'}`}>{up ? <TrendingUp className="h-3.5 w-3.5" /> : <TrendingDown className="h-3.5 w-3.5" />}{Math.abs(v).toFixed(1)}٪</span>
}
const Profit = ({ v }: { v: number | null | undefined }) => (v == null ? <span className="text-brand-300">—</span> : <b className={Number(v) < 0 ? 'text-red-600' : 'text-emerald-700'}>{fmtMoney(v)}</b>)
const Margin = ({ v }: { v: number | null | undefined }) => (v == null ? <span className="text-brand-300">—</span> : <Badge tone={v >= 30 ? 'green' : v >= 15 ? 'amber' : 'red'}>{Number(v).toFixed(1)}٪</Badge>)

function toCsv(rows: any[], cols: [string, string][]) {
  const esc = (x: unknown) => `"${t(String(x ?? '')).replace(/"/g, '""')}"`
  return '﻿' + [cols.map((c) => esc(c[1])).join(','), ...rows.map((r) => cols.map((c) => esc(r[c[0]])).join(','))].join('\n')
}

/** لوحة تحليل الإدارة: الربحية لكل فرع/كشك/صنف/موظف، الراكد، والمقارنة السنوية */
export default function AnalyticsPage() {
  const [preset, setPreset] = useState('this_month')
  const [from, setFrom] = useState(toISODate(presets().this_month[0]))
  const [to, setTo] = useState(toISODate(new Date()))
  const [branch, setBranch] = useState('')
  const [slowDays, setSlowDays] = useState(60)
  const [tab, setTab] = useState<Tab>('branches')

  const applyPreset = (k: string) => {
    setPreset(k)
    if (k !== 'custom') { const [a, b] = presets()[k]; setFrom(toISODate(a)); setTo(toISODate(b)) }
  }

  const q = useQuery({
    queryKey: ['analytics', from, to, branch, slowDays],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('fn_analytics', { p_from: from, p_to: to, p_branch: branch || null, p_slow_days: slowDays })
      if (error) throw new Error(errMsg(error))
      return data as any
    },
  })
  const d = q.data
  const s = d?.summary ?? {}
  const canCost = !!d?.can_cost

  const yoy = useMemo(() => (d?.yoy ?? []).map((r: any) => ({ ...r, label: monthLabel(r.month) })), [d])
  const yoyTotals = useMemo(() => yoy.reduce((a: any, r: any) => ({ cur: a.cur + Number(r.revenue), ly: a.ly + Number(r.revenue_ly) }), { cur: 0, ly: 0 }), [yoy])

  const brCols: Column<any>[] = [
    { key: 'name', header: 'الفرع / الكشك', render: (r) => <div><b>{r.name}</b> <span className="text-xs text-brand-400">· {KIND[r.kind]}</span></div> },
    { key: 'revenue', header: 'صافي المبيعات', render: (r) => fmtMoney(r.revenue) },
    { key: 'invoices', header: 'الفواتير', render: (r) => fmtNum(r.invoices) },
    { key: 'avg_ticket', header: 'متوسط الفاتورة', render: (r) => (r.avg_ticket == null ? '—' : fmtMoney(r.avg_ticket)) },
    ...(canCost ? [
      { key: 'gross_profit', header: 'مجمل الربح', render: (r: any) => <Profit v={r.gross_profit} /> },
      { key: 'margin', header: 'الهامش', render: (r: any) => <Margin v={r.margin} /> },
    ] : []),
    { key: 'expenses', header: 'المصروفات', render: (r) => fmtMoney(r.expenses) },
    ...(canCost ? [
      { key: 'losses', header: 'تالف وهدايا', render: (r: any) => fmtMoney(r.losses) },
      { key: 'operating_profit', header: 'الربح التشغيلي', render: (r: any) => <Profit v={r.operating_profit} /> },
    ] : []),
  ]
  const prCols: Column<any>[] = [
    { key: 'name', header: 'الصنف', render: (r) => <b>{r.name}</b> },
    { key: 'qty', header: 'الكمية المباعة', render: (r) => fmtNum(r.qty) },
    { key: 'revenue', header: 'صافي المبيعات', render: (r) => fmtMoney(r.revenue) },
    ...(canCost ? [
      { key: 'cogs', header: 'التكلفة', render: (r: any) => fmtMoney(r.cogs) },
      { key: 'profit', header: 'الربح', render: (r: any) => <Profit v={r.profit} /> },
      { key: 'margin', header: 'الهامش', render: (r: any) => <Margin v={r.margin} /> },
    ] : []),
  ]
  const emCols: Column<any>[] = [
    { key: 'name', header: 'الموظف', render: (r) => <div><b>{r.name}</b>{r.branch && <span className="text-xs text-brand-400"> · {r.branch}</span>}</div> },
    { key: 'invoices', header: 'الفواتير', render: (r) => fmtNum(r.invoices) },
    { key: 'revenue', header: 'صافي المبيعات', render: (r) => fmtMoney(r.revenue) },
    { key: 'avg_ticket', header: 'متوسط الفاتورة', render: (r) => (r.avg_ticket == null ? '—' : fmtMoney(r.avg_ticket)) },
    ...(canCost ? [{ key: 'profit', header: 'الربح المحقق', render: (r: any) => <Profit v={r.profit} /> }] : []),
    { key: 'discounts', header: 'الخصومات الممنوحة', render: (r) => fmtMoney(r.discounts) },
    { key: 'returns', header: 'المرتجعات', render: (r) => (Number(r.returns) ? <span className="text-red-600">{fmtMoney(r.returns)}</span> : fmtMoney(0)) },
  ]
  const slCols: Column<any>[] = [
    { key: 'name', header: 'الصنف', render: (r) => <b>{r.name}</b> },
    { key: 'qty', header: 'الرصيد', render: (r) => fmtNum(r.qty) },
    ...(canCost ? [{ key: 'value', header: 'القيمة المجمدة (تكلفة)', render: (r: any) => <b className="text-amber-700">{fmtMoney(r.value)}</b> }] : []),
    { key: 'last_sale', header: 'آخر بيع', render: (r) => (r.last_sale ? fmtDate(r.last_sale) : <Badge tone="red">لم يُبع أبداً</Badge>) },
    { key: 'days_since', header: 'منذ', render: (r) => (r.days_since == null ? '—' : `${fmtNum(r.days_since)} يوم`) },
  ]
  const yoyCols: Column<any>[] = [
    { key: 'label', header: 'الشهر', render: (r) => <b>{r.label}</b> },
    { key: 'revenue', header: 'المبيعات', render: (r) => fmtMoney(r.revenue) },
    { key: 'revenue_ly', header: 'نفس الشهر العام الماضي', render: (r) => fmtMoney(r.revenue_ly) },
    { key: 'growth', header: 'النمو', render: (r) => (r.growth == null ? <span className="text-brand-300">—</span> : <Delta v={Number(r.growth)} />) },
    ...(canCost ? [
      { key: 'profit', header: 'مجمل الربح', render: (r: any) => <Profit v={r.profit} /> },
      { key: 'profit_ly', header: 'ربح العام الماضي', render: (r: any) => <Profit v={r.profit_ly} /> },
    ] : []),
  ]

  const exportTab = () => {
    const map: Record<Tab, [any[], Column<any>[]]> = {
      branches: [d?.branches ?? [], brCols], products: [d?.products ?? [], prCols], employees: [d?.employees ?? [], emCols], slow: [d?.slow ?? [], slCols], yoy: [yoy, yoyCols],
    }
    const [rows, cols] = map[tab]
    const blob = new Blob([toCsv(rows, cols.map((c) => [c.key, String(c.header)]))], { type: 'text/csv;charset=utf-8' })
    const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = `analytics-${tab}-${from}_${to}.csv`; a.click()
  }

  return (
    <>
      <PageHeader title="تحليل الإدارة" subtitle="الربحية لكل فرع وكشك وصنف وموظف، الأصناف الراكدة، والمقارنة مع العام الماضي"
        actions={<>
          <Button variant="secondary" onClick={exportTab} disabled={!d}><Download className="h-4 w-4" /> تصدير Excel</Button>
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /> طباعة</Button>
        </>} />

      <div className="card mb-5 grid gap-3 p-4 sm:grid-cols-2 lg:grid-cols-5 print:hidden">
        <Select value={preset} onChange={(e) => applyPreset(e.target.value)}>{PRESET_LABELS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>
        <Input type="date" value={from} max={to} onChange={(e) => { setPreset('custom'); setFrom(e.target.value) }} />
        <Input type="date" value={to} min={from} onChange={(e) => { setPreset('custom'); setTo(e.target.value) }} />
        <BranchSelect includeAll value={branch} onChange={setBranch} />
        {tab === 'slow' && <Select value={slowDays} onChange={(e) => setSlowDays(Number(e.target.value))}>{[30, 60, 90, 180].map((n) => <option key={n} value={n}>راكد منذ {n} يوماً</option>)}</Select>}
      </div>

      {q.isError && <div className="card mb-4 p-4 text-sm text-red-700">{(q.error as Error).message}</div>}

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="صافي المبيعات" value={fmtMoney(s.revenue)} loading={q.isLoading} variant="hero" trend={{ pct: pct(s.revenue, s.prev_revenue), label: 'مقابل الفترة السابقة' }} />
        {canCost
          ? <StatCard label="مجمل الربح" value={fmtMoney(s.gross_profit)} tone="green" loading={q.isLoading}
              sub={`الهامش ${s.revenue ? ((Number(s.gross_profit) / Number(s.revenue)) * 100).toFixed(1) : 0}٪`} trend={{ pct: pct(s.gross_profit, s.prev_gross_profit), label: 'مقابل الفترة السابقة' }} />
          : <StatCard label="عدد الفواتير" value={fmtNum(s.invoices)} loading={q.isLoading} />}
        {canCost
          ? <StatCard label="الربح التشغيلي" value={fmtMoney(s.operating_profit)} tone={Number(s.operating_profit) < 0 ? 'red' : 'blue'} loading={q.isLoading} sub="بعد المصروفات والتالف والهدايا" />
          : <StatCard label="المصروفات" value={fmtMoney(s.expenses)} tone="red" loading={q.isLoading} />}
        <StatCard label="متوسط الفاتورة" value={s.avg_ticket == null ? '—' : fmtMoney(s.avg_ticket)} loading={q.isLoading} sub={`${fmtNum(s.invoices)} فاتورة · مرتجعات ${fmtMoney(s.returns)}`} />
      </div>
      {!canCost && d && <p className="mb-4 text-xs text-brand-400">أرقام التكلفة والربح تظهر لمن يملك صلاحية «تكلفة الشراء (عرض)».</p>}

      <Tabs value={tab} onChange={setTab} tabs={[['branches', 'الفروع والأكشاك'], ['products', 'الأصناف'], ['employees', 'الموظفون'], ['slow', 'الأصناف الراكدة'], ['yoy', 'مقارنة سنوية']] as const} />

      {tab === 'branches' && <>
        {(d?.branches ?? []).length > 0 && (
          <div className="card mb-4 h-72 p-4" dir="ltr">
            <ResponsiveContainer width="100%" height="100%">
              <BarChart data={d.branches} margin={{ top: 8, right: 8, left: 0, bottom: 0 }}>
                <CartesianGrid strokeDasharray="3 6" stroke="#ecdfc2" vertical={false} />
                <XAxis dataKey="name" tickLine={false} axisLine={false} fontSize={11} stroke="#8a6a44" />
                <YAxis tickLine={false} axisLine={false} fontSize={11} stroke="#b48a58" width={56} tickFormatter={(v) => compact.format(v)} />
                <Tooltip formatter={(v: any) => fmtMoney(v)} />
                <Legend />
                <Bar dataKey="revenue" name="صافي المبيعات" fill="#a9842f" radius={[6, 6, 0, 0]} />
                {canCost && <Bar dataKey="gross_profit" name="مجمل الربح" fill="#2f7d5b" radius={[6, 6, 0, 0]} />}
                {canCost && <Bar dataKey="operating_profit" name="الربح التشغيلي" fill="#3b6ea8" radius={[6, 6, 0, 0]} />}
              </BarChart>
            </ResponsiveContainer>
          </div>
        )}
        <DataTable columns={brCols} rows={d?.branches} loading={q.isLoading} />
      </>}

      {tab === 'products' && <DataTable columns={prCols} rows={d?.products} loading={q.isLoading} />}
      {tab === 'employees' && <DataTable columns={emCols} rows={(d?.employees ?? []).map((r: any, i: number) => ({ ...r, id: r.id ?? `e${i}` }))} loading={q.isLoading} />}

      {tab === 'slow' && <>
        <div className="mb-3 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="أصناف راكدة" value={fmtNum(d?.slow?.length ?? 0)} tone="gold" />
          {canCost && <StatCard label="رأس مال مجمَّد" value={fmtMoney((d?.slow ?? []).reduce((a: number, r: any) => a + Number(r.value ?? 0), 0))} tone="red" />}
        </div>
        <p className="mb-3 text-xs text-brand-400">أصناف لها رصيد في المخزون ولم تُبع منذ {d?.slow_days ?? slowDays} يوماً أو أكثر — مرشحة للعروض أو النقل لفرع آخر.</p>
        <DataTable columns={slCols} rows={d?.slow} loading={q.isLoading} />
      </>}

      {tab === 'yoy' && <>
        <div className="mb-3 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="مبيعات آخر 12 شهراً" value={fmtMoney(yoyTotals.cur)} />
          <StatCard label="نفس الفترة العام الماضي" value={fmtMoney(yoyTotals.ly)} />
          <StatCard label="النمو السنوي" value={pct(yoyTotals.cur, yoyTotals.ly) == null ? '—' : `${pct(yoyTotals.cur, yoyTotals.ly)!.toFixed(1)}٪`} tone={(pct(yoyTotals.cur, yoyTotals.ly) ?? 0) >= 0 ? 'green' : 'red'} />
        </div>
        <div className="card mb-4 h-72 p-4" dir="ltr">
          <ResponsiveContainer width="100%" height="100%">
            <BarChart data={yoy} margin={{ top: 8, right: 8, left: 0, bottom: 0 }}>
              <CartesianGrid strokeDasharray="3 6" stroke="#ecdfc2" vertical={false} />
              <XAxis dataKey="label" tickLine={false} axisLine={false} fontSize={11} stroke="#8a6a44" />
              <YAxis tickLine={false} axisLine={false} fontSize={11} stroke="#b48a58" width={56} tickFormatter={(v) => compact.format(v)} />
              <Tooltip formatter={(v: any) => fmtMoney(v)} />
              <Legend />
              <Bar dataKey="revenue_ly" name="العام الماضي" fill="#d8c3a0" radius={[6, 6, 0, 0]} />
              <Bar dataKey="revenue" name="هذا العام" fill="#a9842f" radius={[6, 6, 0, 0]} />
            </BarChart>
          </ResponsiveContainer>
        </div>
        <DataTable columns={yoyCols} rows={yoy.map((r: any) => ({ ...r, id: r.month }))} loading={q.isLoading} />
      </>}
    </>
  )
}
