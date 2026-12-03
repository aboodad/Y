import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Calculator, Stamp } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { POSTED_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'

const firstOfQuarter = () => { const d = new Date(); return toISODate(new Date(d.getFullYear(), Math.floor(d.getMonth() / 3) * 3 - 3, 1)) }
const endOfPrevQuarter = () => { const d = new Date(); return toISODate(new Date(d.getFullYear(), Math.floor(d.getMonth() / 3) * 3, 0)) }

/** إقرارات ضريبة القيمة المضافة (إقفال المدخلات والمخرجات) واحتساب الزكاة */
export default function ZakatVatPage() {
  const { can } = usePermission()
  const [tab, setTab] = useState<'vat' | 'zakat'>(can('vat_returns', 'view') ? 'vat' : 'zakat')
  return (
    <>
      <PageHeader title="الضريبة والزكاة" subtitle="إقفال ضريبة الفترة في حساب «مستحقة السداد»، واحتساب مخصص الزكاة من الميزانية" />
      <Tabs tabs={[['vat', 'إقرارات ضريبة القيمة المضافة'], ['zakat', 'الزكاة']] as const} value={tab} onChange={setTab} />
      {tab === 'vat' ? <VatTab /> : <ZakatTab />}
    </>
  )
}

function VatTab() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const [from, setFrom] = useState(firstOfQuarter())
  const [to, setTo] = useState(endOfPrevQuarter())
  const [busy, setBusy] = useState(false)
  const { data: prev } = useQuery({
    queryKey: ['vat-preview', from, to], enabled: !!from && !!to,
    queryFn: async () => { const { data, error } = await supabase.rpc('fn_vat_preview', { p_from: from, p_to: to }); if (error) throw error; return data as any },
  })
  const { data, isLoading } = useQuery({
    queryKey: ['vat_returns'],
    queryFn: async () => (await supabase.from('vat_returns').select('*').order('period_to', { ascending: false })).data ?? [],
  })
  const post = async () => {
    if (!(await askConfirm({ title: `ترحيل إقرار الفترة ${from} — ${to}؟`, description: 'تُقفل ضريبتا المخرجات والمدخلات في حساب «ضريبة القيمة المضافة المستحقة»، ويُسدَّد الصافي لاحقاً بسند صرف على هذا الحساب.', confirmLabel: 'ترحيل الإقرار', tone: 'brand' }))) return
    setBusy(true)
    const { error } = await supabase.rpc('fn_post_vat_return', { p: { period_from: from, period_to: to } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم ترحيل الإقرار')
    ;['vat_returns', 'vat-preview', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء الإقرار ${r.return_no}؟`, confirmLabel: 'إلغاء', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_vat_return', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    ;['vat_returns', 'vat-preview'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cols: Column<any>[] = [
    { key: 'return_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.return_no}</span> },
    { key: 'period', header: 'الفترة', render: (r) => `${fmtDate(r.period_from)} — ${fmtDate(r.period_to)}` },
    { key: 'output_vat', header: 'المخرجات (المبيعات)', render: (r) => fmtMoney(r.output_vat) },
    { key: 'input_vat', header: 'المدخلات (المشتريات)', render: (r) => fmtMoney(r.input_vat) },
    { key: 'net_vat', header: 'الصافي', render: (r) => <b className={Number(r.net_vat) >= 0 ? 'text-red-600' : 'text-emerald-700'}>{fmtMoney(r.net_vat)}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={POSTED_STATUS} value={r.status} /> },
    ...(can('vat_returns', 'cancel') ? [{ key: '_c', header: '', render: (r: any) => r.status === 'posted' && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => cancel(r)}><Ban className="h-4 w-4" /></Button> }] : []),
  ]
  return (
    <>
      <div className="card mb-4 space-y-4 p-4">
        <div className="flex flex-wrap items-end gap-3">
          <Field label="من"><Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></Field>
          <Field label="إلى"><Input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></Field>
          {can('vat_returns', 'create') && <Button loading={busy} disabled={!prev || prev.overlap} onClick={post}><Stamp className="h-4 w-4" /> ترحيل الإقرار</Button>}
          {prev?.overlap && <span className="text-sm font-semibold text-red-600">الفترة تتداخل مع إقرار مُرحّل</span>}
        </div>
        {prev && <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
          <StatCard label="ضريبة المخرجات" value={fmtMoney(prev.output_vat)} tone="blue" />
          <StatCard label="ضريبة المدخلات" value={fmtMoney(prev.input_vat)} tone="green" />
          <StatCard label={Number(prev.net_vat) >= 0 ? 'الصافي المستحق للسداد' : 'الصافي المسترد'} value={fmtMoney(Math.abs(Number(prev.net_vat)))} variant="hero" />
        </div>}
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} empty="لا توجد إقرارات" />
    </>
  )
}

function ZakatTab() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const [end, setEnd] = useState(toISODate(new Date(new Date().getFullYear() - 1, 11, 31)))
  const [method, setMethod] = useState<'net_assets' | 'working_capital'>('net_assets')
  const [rate, setRate] = useState('2.5')
  const [adj, setAdj] = useState('')
  const [busy, setBusy] = useState(false)
  const { data: prev } = useQuery({
    queryKey: ['zakat-preview', end], enabled: !!end,
    queryFn: async () => { const { data, error } = await supabase.rpc('fn_zakat_preview', { p_date: end }); if (error) throw error; return data as any },
  })
  const { data, isLoading } = useQuery({
    queryKey: ['zakat_calculations'],
    queryFn: async () => (await supabase.from('zakat_calculations').select('*').order('period_end', { ascending: false })).data ?? [],
  })
  const base = prev ? Math.max(Number(prev[`${method}_base`]) + (Number(adj) || 0), 0) : 0
  const amount = base * (Number(rate) || 0) / 100
  const post = async () => {
    if (!(await askConfirm({ title: `ترحيل مخصص الزكاة ${fmtMoney(amount)}؟`, description: 'يُرحَّل مصروف الزكاة مقابل «زكاة مستحقة»، ويُسدَّد لاحقاً بسند صرف على هذا الحساب.', confirmLabel: 'ترحيل', tone: 'brand' }))) return
    setBusy(true)
    const { error } = await supabase.rpc('fn_post_zakat', { p: { period_end: end, method, rate: Number(rate), adjustment: Number(adj) || 0 } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم ترحيل مخصص الزكاة')
    ;['zakat_calculations', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء ${r.calc_no}؟`, confirmLabel: 'إلغاء', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_zakat', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['zakat_calculations'] })
  }
  const row = (l: string, v: any, sign = '') => <div className="flex justify-between py-1"><span className="text-brand-500">{sign} {l}</span><span>{fmtMoney(v)}</span></div>
  const cols: Column<any>[] = [
    { key: 'calc_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.calc_no}</span> },
    { key: 'period_end', header: 'نهاية الفترة', render: (r) => fmtDate(r.period_end) },
    { key: 'method', header: 'الطريقة', render: (r) => (r.method === 'net_assets' ? 'صافي الأصول' : 'رأس المال العامل') },
    { key: 'zakat_base', header: 'الوعاء', render: (r) => fmtMoney(r.zakat_base) },
    { key: 'rate', header: 'النسبة', render: (r) => `${Number(r.rate)}%` },
    { key: 'zakat_amount', header: 'الزكاة', render: (r) => <b>{fmtMoney(r.zakat_amount)}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={POSTED_STATUS} value={r.status} /> },
    ...(can('zakat', 'cancel') ? [{ key: '_c', header: '', render: (r: any) => r.status === 'posted' && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => cancel(r)}><Ban className="h-4 w-4" /></Button> }] : []),
  ]
  return (
    <>
      <div className="card mb-4 grid gap-4 p-4 lg:grid-cols-2">
        <div className="space-y-3">
          <Field label="نهاية الفترة الزكوية"><Input type="date" value={end} onChange={(e) => setEnd(e.target.value)} /></Field>
          <Field label="طريقة احتساب الوعاء"><Select value={method} onChange={(e) => setMethod(e.target.value as any)}>
            <option value="net_assets">صافي الأصول (حقوق الملكية + الربح + الخصوم طويلة الأجل − الأصول الثابتة)</option>
            <option value="working_capital">رأس المال العامل (الأصول المتداولة − الخصوم المتداولة)</option></Select></Field>
          <div className="grid grid-cols-2 gap-3">
            <Field label="النسبة %" hint="2.5% للسنة الهجرية، 2.577% للميلادية"><Input type="number" step="any" value={rate} onChange={(e) => setRate(e.target.value)} /></Field>
            <Field label="تعديلات على الوعاء (+/−)"><Input type="number" step="any" value={adj} onChange={(e) => setAdj(e.target.value)} /></Field>
          </div>
          {can('zakat', 'create') && <Button loading={busy} disabled={!(amount > 0)} onClick={post}><Calculator className="h-4 w-4" /> ترحيل مخصص الزكاة</Button>}
        </div>
        {prev && <div className="rounded-xl bg-cream-100 p-4 text-sm">
          {method === 'net_assets' ? <>
            {row('حقوق الملكية', prev.equity, '+')}{row('ربح الفترة غير المقفل', prev.period_profit, '+')}
            {row('الخصوم طويلة الأجل', prev.long_term_liabilities, '+')}{row('صافي الأصول الثابتة', prev.fixed_assets_net, '−')}
          </> : <>{row('الأصول المتداولة', prev.current_assets, '+')}{row('الخصوم المتداولة', prev.current_liabilities, '−')}</>}
          {Number(adj) !== 0 && row('تعديلات', Number(adj), Number(adj) > 0 ? '+' : '−')}
          <div className="mt-2 flex justify-between border-t border-cream-300 pt-2 font-bold"><span>الوعاء الزكوي</span><span>{fmtMoney(base)}</span></div>
          <div className="mt-1 flex justify-between text-lg font-bold text-brand-700"><span>الزكاة المستحقة</span><span>{fmtMoney(amount)}</span></div>
          <p className="mt-2 text-xs text-brand-400">تقدير محاسبي من أرصدة الدليل (رموز 11/12/21/22). راجع أي بنود خاصة مع مستشارك الشرعي/الضريبي وأضفها في «التعديلات».</p>
        </div>}
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} empty="لا توجد احتسابات" />
    </>
  )
}
