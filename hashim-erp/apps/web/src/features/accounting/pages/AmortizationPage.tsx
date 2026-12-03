import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus, RefreshCw } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { AMORT_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { AccountSelect } from '../components/AccountSelect'
import { CostCenterSelect, useHasCostCenters } from '../components/CostCenterSelect'

/** المصروفات المدفوعة مقدماً والإيرادات المقبوضة مقدماً: توزيع شهري تلقائي على المصروف/الإيراد */
export default function AmortizationPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const hasCC = useHasCostCenters()
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const blank = () => ({ kind: 'prepaid_expense', name: '', branch_id: myBranch, total_amount: '', start_month: toISODate(new Date()).slice(0, 7), months: '12',
    target_account_id: '', cost_center_id: '', fund_method_id: '', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data, isLoading } = useQuery({
    queryKey: ['amortization_schedules'],
    queryFn: async () => {
      const { data, error } = await supabase.from('amortization_schedules').select('*, target:accounts!target_account_id(code,name), branch:branches(name)').order('created_at', { ascending: false })
      if (error) throw error
      return data ?? []
    },
  })

  const save = async () => {
    if (!f.name.trim() || !(Number(f.total_amount) > 0) || !f.target_account_id) return toast.error('أدخل الاسم والمبلغ وحساب التوزيع')
    setBusy(true)
    const p: Record<string, unknown> = { ...f, total_amount: Number(f.total_amount), months: Number(f.months), start_month: `${f.start_month}-01` }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    const { error } = await supabase.rpc('fn_create_amortization', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم إنشاء جدول التوزيع'); setOpen(false)
    ;['amortization_schedules', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const run = async () => {
    setBusy(true)
    const { data: n, error } = await supabase.rpc('fn_run_amortization', { p_upto: toISODate(new Date()) })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(Number(n) ? `تم ترحيل ${n} قسطاً شهرياً` : 'لا توجد أقساط مستحقة')
    ;['amortization_schedules', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إيقاف جدول «${r.name}»؟`, description: 'تبقى الأقساط المرحّلة كما هي، ولا تُرحَّل أقساط جديدة.', confirmLabel: 'إيقاف', tone: 'danger' }))) return
    const { error } = await supabase.rpc('fn_cancel_amortization', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['amortization_schedules'] })
  }

  const prepaid = f.kind === 'prepaid_expense'
  const cols: Column<any>[] = [
    { key: 'sched_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.sched_no}</span> },
    { key: 'name', header: 'البند', render: (r) => <b>{r.name}</b> },
    { key: 'kind', header: 'النوع', render: (r) => (r.kind === 'prepaid_expense' ? 'مصروف مقدم' : 'إيراد مقدم') },
    { key: 'target', header: 'يُوزَّع على', render: (r) => `${r.target?.code} — ${r.target?.name}` },
    { key: 'total_amount', header: 'الإجمالي', render: (r) => fmtMoney(r.total_amount) },
    { key: 'progress', header: 'المرحّل', render: (r) => <>{r.posted_months} / {r.months} <span className="text-xs text-brand-300">({fmtMoney(r.posted_amount)})</span></> },
    { key: 'start_month', header: 'من شهر', render: (r) => fmtDate(r.start_month) },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={AMORT_STATUS} value={r.status} /> },
    ...(can('amortization', 'cancel') ? [{ key: '_c', header: '', render: (r: any) => r.status === 'active' && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => cancel(r)}><Ban className="h-4 w-4" /></Button> }] : []),
  ]

  return (
    <>
      <PageHeader title="المصروفات والإيرادات المقدمة" subtitle="إيجار سنوي مدفوع مقدماً أو اشتراك مقبوض مقدماً يُوزَّع شهرياً على المصروف/الإيراد بقيد تلقائي"
        actions={<>
          {can('amortization', 'create') && <Button variant="secondary" loading={busy} onClick={run}><RefreshCw className="h-4 w-4" /> ترحيل المستحق حتى اليوم</Button>}
          {can('amortization', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> جدول جديد</Button>}
        </>} />
      <DataTable columns={cols} rows={data} loading={isLoading} empty="لا توجد جداول توزيع" />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title="جدول توزيع جديد"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>حفظ</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="النوع"><Select value={f.kind} onChange={(e) => setF((s) => ({ ...s, kind: e.target.value, target_account_id: '' }))}>
            <option value="prepaid_expense">مصروف مدفوع مقدماً</option><option value="deferred_revenue">إيراد مقبوض مقدماً</option></Select></Field>
          <Field label="الاسم *"><Input value={f.name} onChange={(e) => set('name', e.target.value)} placeholder={prepaid ? 'إيجار المحل 2027' : 'اشتراك سنوي'} /></Field>
          <Field label="المبلغ الإجمالي *"><Input type="number" min={0} step="any" value={f.total_amount} onChange={(e) => set('total_amount', e.target.value)} /></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label="شهر البداية"><Input type="month" value={f.start_month} onChange={(e) => set('start_month', e.target.value)} /></Field>
          <Field label="عدد الأشهر" hint={Number(f.total_amount) > 0 && Number(f.months) > 0 ? `القسط الشهري ≈ ${fmtMoney(Number(f.total_amount) / Number(f.months))}` : undefined}>
            <Input type="number" min={1} value={f.months} onChange={(e) => set('months', e.target.value)} /></Field>
          <Field label={prepaid ? 'حساب المصروف *' : 'حساب الإيراد *'}><AccountSelect value={f.target_account_id} onChange={(v) => set('target_account_id', v)} types={[prepaid ? 'expense' : 'revenue']} /></Field>
          {hasCC && <Field label="مركز التكلفة"><CostCenterSelect value={f.cost_center_id} onChange={(v) => set('cost_center_id', v)} /></Field>}
          <Field label={prepaid ? 'دُفع من (اختياري)' : 'قُبض في (اختياري)'} hint="اختره ليُرحَّل الدفع/القبض الآن؛ أو اتركه إن سجّلته بسند على حساب «مصروفات مدفوعة مقدماً/إيرادات مقبوضة مقدماً»">
            <Select value={f.fund_method_id} onChange={(e) => set('fund_method_id', e.target.value)}>
              <option value="">— مسجّل مسبقاً —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="ملاحظات" className="sm:col-span-2"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
      </Modal>
    </>
  )
}
