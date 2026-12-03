import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Plus, RefreshCw, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useCurrencies, useCurrencyInfo } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'

/** العملات وأسعار الصرف وإعادة تقييم الأرصدة بالعملات الأجنبية */
export default function CurrenciesPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const { data: currencies, isLoading } = useCurrencies()
  const { base } = useCurrencyInfo()
  const [tab, setTab] = useState<'rates' | 'currencies' | 'reval'>('rates')
  const [rateOpen, setRateOpen] = useState(false)
  const [rate, setRate] = useState({ currency_code: '', rate_date: toISODate(new Date()), rate: '', note: '' })
  const [curOpen, setCurOpen] = useState(false)
  const [cur, setCur] = useState({ code: '', name: '', symbol: '', decimals: '2' })
  const [revalDate, setRevalDate] = useState(toISODate(new Date()))
  const [busy, setBusy] = useState(false)
  const foreign = (currencies ?? []).filter((c) => !c.is_base)

  const { data: rates, isLoading: ratesLoading } = useQuery({
    queryKey: ['exchange_rates', 'list'],
    queryFn: async () => {
      const { data, error } = await supabase.from('exchange_rates').select('*').order('rate_date', { ascending: false }).limit(300)
      if (error) throw error
      return data ?? []
    },
  })
  const { data: revals } = useQuery({
    queryKey: ['fx_revaluations'], enabled: tab === 'reval',
    queryFn: async () => (await supabase.from('fx_revaluations').select('*').order('reval_date', { ascending: false }).limit(100)).data ?? [],
  })

  const saveRate = async () => {
    if (!rate.currency_code || !(Number(rate.rate) > 0)) return toast.error('اختر العملة وأدخل سعراً صحيحاً')
    setBusy(true)
    const { error } = await supabase.from('exchange_rates').upsert(
      { currency_code: rate.currency_code, rate_date: rate.rate_date, rate: Number(rate.rate), note: rate.note || null },
      { onConflict: 'currency_code,rate_date' })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم حفظ سعر الصرف'); setRateOpen(false)
    qc.invalidateQueries({ queryKey: ['exchange_rates'] })
  }
  const delRate = async (r: any) => {
    if (!(await askConfirm({ title: 'حذف سعر الصرف؟', description: 'المستندات المرحّلة تحتفظ بسعرها ولا تتأثر.', confirmLabel: 'احذف', tone: 'danger' }))) return
    const { error } = await supabase.from('exchange_rates').delete().eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['exchange_rates'] })
  }
  const saveCur = async () => {
    const code = cur.code.trim().toUpperCase()
    if (!/^[A-Z]{3}$/.test(code) || !cur.name || !cur.symbol) return toast.error('الرمز 3 أحرف إنجليزية (مثل AED) والاسم والرمز المختصر مطلوبة')
    const { error } = await supabase.from('currencies').insert({ code, name: cur.name, symbol: cur.symbol, decimals: Number(cur.decimals) || 2 })
    if (error) return toast.error(errMsg(error))
    toast.success('تمت إضافة العملة'); setCurOpen(false)
    qc.invalidateQueries({ queryKey: ['currencies'] })
  }
  const toggleCur = async (c: any) => {
    const { error } = await supabase.from('currencies').update({ is_active: !c.is_active }).eq('code', c.code)
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['currencies'] })
  }
  const runReval = async () => {
    if (!(await askConfirm({ title: `إعادة تقييم الأرصدة بالعملات الأجنبية في ${revalDate}؟`,
      description: 'يُرحَّل قيد بفروق العملة غير المحققة لأرصدة الموردين والعملاء والصناديق الأجنبية بسعر هذا التاريخ، ويُعكس تلقائياً في اليوم التالي.',
      confirmLabel: 'ترحيل إعادة التقييم', tone: 'brand' }))) return
    setBusy(true)
    const { data, error } = await supabase.rpc('fn_fx_revaluation', { p_date: revalDate, p_auto_reverse: true })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    const d = data as any
    toast.success(d?.lines ? `تم: ربح ${fmtMoney(d.gain)} — خسارة ${fmtMoney(d.loss)}` : 'لا توجد فروق تحتاج إعادة تقييم')
    ;['fx_revaluations', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const curName = (code: string) => currencies?.find((c) => c.code === code)?.name ?? code
  const rateCols: Column<any>[] = [
    { key: 'currency_code', header: 'العملة', render: (r) => <b>{curName(r.currency_code)} <span className="font-mono text-xs text-brand-300">{r.currency_code}</span></b> },
    { key: 'rate_date', header: 'التاريخ', render: (r) => fmtDate(r.rate_date) },
    { key: 'rate', header: `السعر (${base?.symbol ?? ''} لكل وحدة)`, render: (r) => <span className="font-mono" dir="ltr">{Number(r.rate).toFixed(6)}</span> },
    { key: 'inverse', header: 'المقابل', render: (r) => <span className="text-xs text-brand-400" dir="ltr">1 {base?.code} = {(1 / Number(r.rate)).toFixed(4)} {r.currency_code}</span> },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note ?? '—' },
    ...(can('currencies', 'delete') ? [{ key: '_d', header: '', className: 'w-12', render: (r: any) => <Button size="sm" variant="ghost" className="text-red-600" onClick={() => delRate(r)}><Trash2 className="h-4 w-4" /></Button> }] : []),
  ]
  const curCols: Column<any>[] = [
    { key: 'code', header: 'الرمز', render: (r) => <span className="font-mono">{r.code}</span> },
    { key: 'name', header: 'العملة', render: (r) => <>{r.name} {r.is_base && <Badge tone="purple">الأساسية</Badge>}</> },
    { key: 'symbol', header: 'الرمز المختصر' },
    { key: 'decimals', header: 'الخانات العشرية' },
    { key: 'is_active', header: 'الحالة', render: (r) => (
      <button disabled={r.is_base || !can('currencies', 'update')} onClick={() => toggleCur(r)}><Badge tone={r.is_active ? 'green' : 'gray'}>{r.is_active ? 'نشطة' : 'موقوفة'}</Badge></button>) },
  ]
  const revalCols: Column<any>[] = [
    { key: 'reval_date', header: 'التاريخ', render: (r) => fmtDate(r.reval_date) },
    { key: 'total_gain', header: 'أرباح', render: (r) => <span className="text-emerald-700">{fmtMoney(r.total_gain)}</span> },
    { key: 'total_loss', header: 'خسائر', render: (r) => <span className="text-red-600">{fmtMoney(r.total_loss)}</span> },
    { key: 'lines', header: 'أرصدة مُقيَّمة', render: (r) => (r.details ?? []).length },
  ]

  return (
    <>
      <PageHeader title="العملات وأسعار الصرف" subtitle={`العملة الأساسية: ${base?.name ?? '...'} — كل المبالغ في الدفاتر بها، والعملات الأجنبية تُحوَّل بسعر يوم المستند`}
        actions={<>
          {tab === 'rates' && can('currencies', 'create') && <Button onClick={() => { setRate({ currency_code: foreign[0]?.code ?? '', rate_date: toISODate(new Date()), rate: '', note: '' }); setRateOpen(true) }}><Plus className="h-4 w-4" /> سعر صرف</Button>}
          {tab === 'currencies' && can('currencies', 'create') && <Button onClick={() => { setCur({ code: '', name: '', symbol: '', decimals: '2' }); setCurOpen(true) }}><Plus className="h-4 w-4" /> عملة</Button>}
        </>} />
      <Tabs tabs={[['rates', 'أسعار الصرف'], ['currencies', 'العملات'], ['reval', 'إعادة التقييم']] as const} value={tab} onChange={setTab} />

      {tab === 'rates' && <DataTable columns={rateCols} rows={rates} loading={ratesLoading} empty="لا توجد أسعار صرف" />}
      {tab === 'currencies' && <DataTable columns={curCols} rows={(currencies ?? []).map((c) => ({ ...c, id: c.code }))} loading={isLoading} />}
      {tab === 'reval' && (
        <>
          <div className="card mb-4 flex flex-wrap items-end gap-3 p-4">
            <Field label="تاريخ إعادة التقييم (عادةً آخر يوم في الشهر)"><Input type="date" value={revalDate} onChange={(e) => setRevalDate(e.target.value)} /></Field>
            {can('accounting', 'approve') && <Button loading={busy} onClick={runReval}><RefreshCw className="h-4 w-4" /> ترحيل إعادة التقييم</Button>}
            <p className="text-xs text-brand-400">الفروق المحققة (عند السداد والتحصيل) تُرحَّل تلقائياً مع كل سند. إعادة التقييم تُظهر الفروق غير المحققة في نهاية الفترة.</p>
          </div>
          <DataTable columns={revalCols} rows={revals} empty="لم تُرحَّل أي إعادة تقييم بعد" />
        </>
      )}

      <Modal open={rateOpen} onClose={() => setRateOpen(false)} title="سعر صرف"
        footer={<><Button variant="secondary" onClick={() => setRateOpen(false)}>إلغاء</Button><Button loading={busy} onClick={saveRate}>حفظ</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="العملة"><Select value={rate.currency_code} onChange={(e) => setRate((s) => ({ ...s, currency_code: e.target.value }))}>
            <option value="">— اختر —</option>{foreign.map((c) => <option key={c.code} value={c.code}>{c.name} ({c.code})</option>)}</Select></Field>
          <Field label="التاريخ"><Input type="date" value={rate.rate_date} onChange={(e) => setRate((s) => ({ ...s, rate_date: e.target.value }))} /></Field>
          <Field label={`كم ${base?.name ?? 'وحدة أساسية'} = 1 ${curName(rate.currency_code)}`} className="sm:col-span-2"
            hint={Number(rate.rate) > 0 ? `أي 1 ${base?.code} = ${(1 / Number(rate.rate)).toFixed(4)} ${rate.currency_code}` : 'مثال: الدولار = 0.3845 ريال عماني'}>
            <Input type="number" min={0} step="any" dir="ltr" value={rate.rate} onChange={(e) => setRate((s) => ({ ...s, rate: e.target.value }))} /></Field>
          <Field label="ملاحظة" className="sm:col-span-2"><Input value={rate.note} onChange={(e) => setRate((s) => ({ ...s, note: e.target.value }))} /></Field>
        </div>
      </Modal>

      <Modal open={curOpen} onClose={() => setCurOpen(false)} title="عملة جديدة"
        footer={<><Button variant="secondary" onClick={() => setCurOpen(false)}>إلغاء</Button><Button onClick={saveCur}>حفظ</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="الرمز الدولي (ISO)"><Input dir="ltr" maxLength={3} placeholder="AED" value={cur.code} onChange={(e) => setCur((s) => ({ ...s, code: e.target.value }))} /></Field>
          <Field label="الاسم"><Input placeholder="درهم إماراتي" value={cur.name} onChange={(e) => setCur((s) => ({ ...s, name: e.target.value }))} /></Field>
          <Field label="الرمز المختصر"><Input placeholder="د.إ" value={cur.symbol} onChange={(e) => setCur((s) => ({ ...s, symbol: e.target.value }))} /></Field>
          <Field label="الخانات العشرية"><Select value={cur.decimals} onChange={(e) => setCur((s) => ({ ...s, decimals: e.target.value }))}>
            <option value="0">0</option><option value="2">2</option><option value="3">3</option></Select></Field>
        </div>
      </Modal>
    </>
  )
}
