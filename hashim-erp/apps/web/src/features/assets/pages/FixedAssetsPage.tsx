import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { CalendarClock, Plus, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, sumBy, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { CrudPage } from '@/components/shared/CrudPage'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import { CostCenterSelect } from '@/features/accounting/components/CostCenterSelect'
import type { Tone } from '@/lib/status'

const STATUS: Record<string, [string, Tone]> = { active: ['قيد الاستخدام', 'green'], fully_depreciated: ['مُهلَك بالكامل', 'amber'], disposed: ['مُستبعَد', 'gray'] }
const METHOD: Record<string, string> = { straight_line: 'قسط ثابت', declining: 'متناقص مضاعف' }

/** الأصول الثابتة: سجل الأصول، الإهلاك الشهري بقيد تلقائي، البيع والاستبعاد مع احتساب الربح/الخسارة */
export default function FixedAssetsPage() {
  const [tab, setTab] = useState<'assets' | 'categories'>('assets')
  return (
    <>
      <Tabs tabs={[['assets', 'سجل الأصول'], ['categories', 'فئات الأصول']] as const} value={tab} onChange={setTab} />
      {tab === 'assets' ? <AssetsList /> : <CategoriesTab />}
    </>
  )
}

function CategoriesTab() {
  return (
    <CrudPage title="فئات الأصول" table="asset_categories" module="fixed_assets" orderBy="name" ascending canDelete
      subtitle="لكل فئة حساب الأصل ومجمع الإهلاك ومصروف الإهلاك والعمر الافتراضي (الفارغ = إعدادات الترحيل العامة)"
      select="*, asset:accounts!asset_account_id(code,name), accum:accounts!accum_account_id(code,name), expense:accounts!expense_account_id(code,name)"
      columns={[
        { key: 'name', label: 'الفئة' },
        { key: 'asset', label: 'حساب الأصل', render: (r) => (r.asset ? `${r.asset.code} — ${r.asset.name}` : 'افتراضي') },
        { key: 'expense', label: 'مصروف الإهلاك', render: (r) => (r.expense ? `${r.expense.code} — ${r.expense.name}` : 'افتراضي') },
        { key: 'default_life_months', label: 'العمر (شهر)' },
        { key: 'default_method', label: 'الطريقة', render: (r) => METHOD[r.default_method] },
        { key: 'is_active', label: 'الحالة' },
      ]}
      fields={[
        { name: 'name', label: 'اسم الفئة', required: true },
        { name: 'default_life_months', label: 'العمر الافتراضي (بالأشهر)', type: 'number', default: 60, required: true },
        { name: 'default_method', label: 'طريقة الإهلاك', type: 'select', options: [{ value: 'straight_line', label: 'قسط ثابت' }, { value: 'declining', label: 'متناقص مضاعف' }], default: 'straight_line', required: true },
        { name: 'asset_account_id', label: 'حساب الأصل', type: 'select', optionsFrom: { table: 'accounts', label: 'name', filter: { account_type: 'asset', is_group: false } } },
        { name: 'accum_account_id', label: 'حساب مجمع الإهلاك', type: 'select', optionsFrom: { table: 'accounts', label: 'name', filter: { account_type: 'asset', is_group: false } } },
        { name: 'expense_account_id', label: 'حساب مصروف الإهلاك', type: 'select', optionsFrom: { table: 'accounts', label: 'name', filter: { account_type: 'expense', is_group: false } } },
        { name: 'is_active', label: 'نشطة', type: 'checkbox', default: true },
      ]} />
  )
}

function AssetsList() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const [branch, setBranch] = useState('')
  const [status, setStatus] = useState('')
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [disp, setDisp] = useState({ date: toISODate(new Date()), amount: '', method: '' })
  const [depMonth, setDepMonth] = useState(toISODate(new Date()).slice(0, 7))
  const blank = () => ({ name: '', category_id: '', branch_id: myBranch, cost_center_id: '', acquisition_date: toISODate(new Date()), depreciation_start: '',
    cost: '', salvage_value: '', useful_life_months: '', method: '', funding: 'method', payment_method_id: '', funding_account_id: '',
    opening_accumulated: '', opening_months: '', serial_no: '', location: '', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data: cats } = useQuery({ queryKey: ['asset_categories', 'list'], queryFn: async () => (await supabase.from('asset_categories').select('*').eq('is_active', true).order('name')).data ?? [] })
  const { data, isLoading } = useQuery({
    queryKey: ['fixed-assets', branch, status],
    queryFn: async () => {
      let q = supabase.from('v_fixed_assets').select('*').order('asset_no')
      if (branch) q = q.eq('branch_id', branch)
      if (status) q = q.eq('status', status)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const { data: schedule } = useQuery({
    queryKey: ['asset-dep', view?.id], enabled: !!view,
    queryFn: async () => (await supabase.from('asset_depreciation').select('id,period,amount,entry:journal_entries(entry_no)').eq('asset_id', view.id).order('period')).data ?? [],
  })
  const refresh = () => ['fixed-assets', 'asset-dep', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))

  const save = async () => {
    if (!f.name.trim() || !(Number(f.cost) > 0)) return toast.error('أدخل اسم الأصل وتكلفته')
    const cost = Number(f.cost), salvage = Number(f.salvage_value || 0), openAcc = Number(f.opening_accumulated || 0)
    const life = Number(f.useful_life_months || (cats ?? []).find((c: any) => c.id === f.category_id)?.default_life_months || 60)
    if (salvage < 0 || salvage >= cost) return toast.error(errMsg('ASSET_SALVAGE_TOO_HIGH'))
    if (f.funding !== 'method' && openAcc > cost - salvage) return toast.error(errMsg('ASSET_OPENING_TOO_HIGH'))
    if (f.funding !== 'method' && Number(f.opening_months || 0) >= life) return toast.error(errMsg('ASSET_OPENING_MONTHS_TOO_HIGH'))
    if (f.funding === 'method' && !f.payment_method_id) return toast.error('اختر طريقة الدفع (دُفع من)')
    const p: Record<string, unknown> = { ...f }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    setBusy(true)
    const { error } = await supabase.rpc('fn_create_fixed_asset', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم تسجيل الأصل وترحيل قيده'); setOpen(false); refresh()
  }
  const runDep = async () => {
    if (!(await askConfirm({ title: `ترحيل إهلاك شهر ${depMonth}؟`, description: 'يُنشأ قيد إهلاك لكل أصل فعّال لم يُهلَك عن هذا الشهر.', confirmLabel: 'ترحيل الإهلاك' }))) return
    const { data: r, error } = await supabase.rpc('fn_run_depreciation', { p_month: `${depMonth}-01` })
    if (error) return toast.error(errMsg(error))
    const res = r as any
    toast.success(res?.count ? `تم إهلاك ${res.count} أصل بإجمالي ${fmtMoney(res.total)}` : 'لا توجد أصول مستحقة الإهلاك لهذا الشهر'); refresh()
  }
  const dispose = async () => {
    if (Number(disp.amount) > 0 && !disp.method) return toast.error('اختر طريقة استلام متحصلات البيع')
    if (!(await askConfirm({ title: 'استبعاد الأصل؟', description: 'يُقفل الأصل ومجمع إهلاكه ويُحتسب الربح أو الخسارة.', confirmLabel: 'استبعاد', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_dispose_fixed_asset', { p_id: view.id, p_date: disp.date, p_amount: Number(disp.amount || 0), p_method: disp.method || null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم استبعاد الأصل'); setView(null); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'asset_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.asset_no}</span> },
    { key: 'name', header: 'الأصل', render: (r) => <><b>{r.name}</b>{r.category_name && <div className="text-xs text-brand-300">{r.category_name}</div>}</> },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch_name },
    { key: 'acquisition_date', header: 'تاريخ الاقتناء', render: (r) => fmtDate(r.acquisition_date) },
    { key: 'cost', header: 'التكلفة', render: (r) => fmtMoney(r.cost) },
    { key: 'accumulated', header: 'مجمع الإهلاك', render: (r) => fmtMoney(r.accumulated) },
    { key: 'book_value', header: 'القيمة الدفترية', render: (r) => <b>{fmtMoney(r.book_value)}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={STATUS} value={r.status} /> },
  ]
  const active = (data ?? []).filter((r: any) => r.status !== 'disposed')

  return (
    <>
      <PageHeader title="الأصول الثابتة" subtitle="الاقتناء والإهلاك والاستبعاد — كل حركة بقيد محاسبي تلقائي"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-40">
            <option value="">كل الحالات</option>{Object.entries(STATUS).map(([k, [l]]) => <option key={k} value={k}>{l}</option>)}
          </Select>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('fixed_assets', 'approve') && <><Input type="month" value={depMonth} onChange={(e) => setDepMonth(e.target.value)} className="w-40" />
            <Button variant="gold" onClick={runDep}><CalendarClock className="h-4 w-4" /> ترحيل الإهلاك</Button></>}
          {can('fixed_assets', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> أصل جديد</Button>}
        </>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="تكلفة الأصول القائمة" value={fmtMoney(sumBy(active, 'cost'))} />
        <StatCard label="مجمع الإهلاك" value={fmtMoney(sumBy(active, 'accumulated'))} tone="red" />
        <StatCard label="صافي القيمة الدفترية" value={fmtMoney(sumBy(active, 'book_value'))} variant="hero" />
        <StatCard label="عدد الأصول" value={String(active.length)} tone="blue" />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={(r) => { setView(r); setDisp({ date: toISODate(new Date()), amount: '', method: '' }) }} />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title="تسجيل أصل ثابت"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>تسجيل وترحيل</Button></>}>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="اسم الأصل *" className="sm:col-span-2"><Input value={f.name} onChange={(e) => set('name', e.target.value)} /></Field>
          <Field label="الفئة"><Select value={f.category_id} onChange={(e) => set('category_id', e.target.value)}>
            <option value="">— بدون فئة —</option>{(cats ?? []).map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</Select></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label="مركز التكلفة"><CostCenterSelect value={f.cost_center_id} onChange={(v) => set('cost_center_id', v)} /></Field>
          <Field label="تاريخ الاقتناء"><Input type="date" value={f.acquisition_date} onChange={(e) => set('acquisition_date', e.target.value)} /></Field>
          <Field label="التكلفة *"><Input type="number" min={0} step="any" value={f.cost} onChange={(e) => set('cost', e.target.value)} /></Field>
          <Field label="القيمة التخريدية" hint="قيمة الأصل المتوقعة في نهاية عمره، وأقل من التكلفة (غالباً 0)"
            error={Number(f.salvage_value) > 0 && Number(f.cost) > 0 && Number(f.salvage_value) >= Number(f.cost) ? 'يجب أن تكون أقل من التكلفة' : undefined}><Input type="number" inputMode="decimal" min={0} step="any" value={f.salvage_value} onChange={(e) => set('salvage_value', e.target.value)} /></Field>
          <Field label="العمر الإنتاجي (أشهر)" hint="فارغ = عمر الفئة"><Input type="number" min={1} value={f.useful_life_months} onChange={(e) => set('useful_life_months', e.target.value)} /></Field>
          <Field label="طريقة الإهلاك"><Select value={f.method} onChange={(e) => set('method', e.target.value)}>
            <option value="">حسب الفئة</option><option value="straight_line">قسط ثابت</option><option value="declining">متناقص مضاعف</option></Select></Field>
          <Field label="بداية الإهلاك" hint="فارغ = تاريخ الاقتناء"><Input type="date" value={f.depreciation_start} onChange={(e) => set('depreciation_start', e.target.value)} /></Field>
          <Field label="طريقة التمويل"><Select value={f.funding} onChange={(e) => set('funding', e.target.value)}>
            <option value="method">شراء مدفوع (نقد/بنك)</option><option value="account">مقابل حساب (قرض، جاري شريك...)</option><option value="opening">أصل قائم (رصيد افتتاحي)</option></Select></Field>
          {f.funding === 'method' && <Field label="دُفع من"><Select value={f.payment_method_id} onChange={(e) => set('payment_method_id', e.target.value)}>
            <option value="">— اختر —</option>{(methods ?? []).map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>}
          {f.funding === 'account' && <Field label="الحساب المقابل"><AccountSelect value={f.funding_account_id} onChange={(v) => set('funding_account_id', v)} /></Field>}
          {f.funding !== 'method' && <>
            <Field label="مجمع إهلاك سابق"><Input type="number" min={0} step="any" value={f.opening_accumulated} onChange={(e) => set('opening_accumulated', e.target.value)} /></Field>
            <Field label="أشهر مُهلَكة سابقاً"><Input type="number" min={0} value={f.opening_months} onChange={(e) => set('opening_months', e.target.value)} /></Field>
          </>}
          <Field label="الرقم التسلسلي"><Input value={f.serial_no} onChange={(e) => set('serial_no', e.target.value)} /></Field>
          <Field label="الموقع"><Input value={f.location} onChange={(e) => set('location', e.target.value)} /></Field>
          <Field label="ملاحظات" className="sm:col-span-3"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`${view?.asset_no ?? ''} — ${view?.name ?? ''}`}>
        {view && (<div className="space-y-5">
          <div className="grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
            <div><div className="text-xs text-brand-400">التكلفة</div><b>{fmtMoney(view.cost)}</b></div>
            <div><div className="text-xs text-brand-400">مجمع الإهلاك</div><b>{fmtMoney(view.accumulated)}</b></div>
            <div><div className="text-xs text-brand-400">القيمة الدفترية</div><b>{fmtMoney(view.book_value)}</b></div>
            <div><div className="text-xs text-brand-400">الطريقة / العمر</div><b>{METHOD[view.method]} / {view.useful_life_months} شهر</b></div>
          </div>
          <div>
            <h4 className="mb-2 text-sm font-bold text-brand-800">جدول الإهلاك المرحّل</h4>
            <div className="overflow-x-auto"><table className="w-full text-sm"><thead className="bg-cream-100 text-xs text-brand-700"><tr><th className="p-2 text-start">الشهر</th><th className="p-2 text-start">القسط</th><th className="p-2 text-start">القيد</th></tr></thead>
              <tbody className="divide-y divide-cream-200">
                {(schedule ?? []).map((s: any) => <tr key={s.id}><td className="p-2">{String(s.period).slice(0, 7)}</td><td className="p-2">{fmtMoney(s.amount)}</td><td className="p-2 font-mono text-xs" dir="ltr">{s.entry?.entry_no}</td></tr>)}
                {!schedule?.length && <tr><td colSpan={3} className="p-4 text-center text-brand-300">لم يُرحَّل إهلاك بعد</td></tr>}
              </tbody></table></div>
          </div>
          {view.status !== 'disposed' && can('fixed_assets', 'approve') && (
            <div className="rounded-xl border border-cream-300 p-4">
              <h4 className="mb-3 text-sm font-bold text-brand-800">بيع / استبعاد الأصل</h4>
              <div className="grid gap-3 sm:grid-cols-3">
                <Field label="التاريخ"><Input type="date" value={disp.date} onChange={(e) => setDisp({ ...disp, date: e.target.value })} /></Field>
                <Field label="متحصلات البيع (0 = استبعاد)"><Input type="number" min={0} step="any" value={disp.amount} onChange={(e) => setDisp({ ...disp, amount: e.target.value })} /></Field>
                <Field label="استُلمت في"><Select value={disp.method} onChange={(e) => setDisp({ ...disp, method: e.target.value })}>
                  <option value="">—</option>{(methods ?? []).map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
              </div>
              <Button variant="danger" className="mt-3" onClick={dispose}><Trash2 className="h-4 w-4" /> استبعاد</Button>
            </div>)}
          {view.status === 'disposed' && <p className="text-sm text-brand-500">استُبعد بتاريخ {fmtDate(view.disposed_at)} بمبلغ {fmtMoney(view.disposal_amount)}</p>}
        </div>)}
      </Modal>
    </>
  )
}
