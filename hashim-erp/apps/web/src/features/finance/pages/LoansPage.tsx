import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus, Wallet } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { LOAN_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { Attachments } from '@/components/shared/Attachments'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge, StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'

/** القروض: استلام القرض، جدول أقساط (ثابت أو أصل متساوٍ)، وسداد كل قسط بأصله وفائدته */
export default function LoansPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const [open, setOpen] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [pay, setPay] = useState<{ inst: any; method: string; date: string } | null>(null)
  const [busy, setBusy] = useState(false)
  const blank = () => ({ lender: '', branch_id: myBranch, start_date: toISODate(new Date()), first_due_date: '', principal: '', annual_rate: '', months: '12',
    method: 'annuity', receive_method_id: '', liability_account_id: '', interest_account_id: '', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data, isLoading } = useQuery({
    queryKey: ['loans'],
    queryFn: async () => {
      const { data, error } = await supabase.from('loans').select('*, branch:branches(name), inst:loan_installments(*)').order('start_date', { ascending: false })
      if (error) throw error
      return (data ?? []).map((l: any) => ({ ...l, inst: (l.inst ?? []).sort((a: any, b: any) => a.seq - b.seq) }))
    },
  })
  const { data: preview } = useQuery({
    queryKey: ['loan-preview', f.principal, f.annual_rate, f.months, f.method, f.first_due_date, f.start_date],
    enabled: open && Number(f.principal) > 0 && Number(f.months) > 0,
    queryFn: async () => {
      const first = f.first_due_date || toISODate(new Date(new Date(f.start_date).setMonth(new Date(f.start_date).getMonth() + 1)))
      const { data } = await supabase.rpc('fn_loan_schedule', { p_principal: Number(f.principal), p_annual_rate: Number(f.annual_rate) || 0,
        p_months: Number(f.months), p_method: f.method, p_first_due: first })
      return (data ?? []) as any[]
    },
  })
  const viewRow = view ? data?.find((l: any) => l.id === view.id) ?? view : null
  const active = (data ?? []).filter((l: any) => l.status === 'active')
  const outstanding = active.reduce((s: number, l: any) => s + l.inst.filter((i: any) => i.status === 'pending').reduce((t: number, i: any) => t + Number(i.principal), 0), 0)
  const nextDue = active.flatMap((l: any) => l.inst.filter((i: any) => i.status === 'pending').slice(0, 1).map((i: any) => ({ ...i, loan: l })))
    .sort((a: any, b: any) => a.due_date.localeCompare(b.due_date))[0]

  const save = async () => {
    if (!f.lender.trim() || !(Number(f.principal) > 0) || !f.receive_method_id) return toast.error('أدخل الجهة المقرضة والمبلغ وحساب الاستلام')
    setBusy(true)
    const p: Record<string, unknown> = { ...f, principal: Number(f.principal), annual_rate: Number(f.annual_rate) || 0, months: Number(f.months) }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    const { error } = await supabase.rpc('fn_create_loan', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم تسجيل القرض وجدول أقساطه'); setOpen(false)
    ;['loans', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const doPay = async () => {
    if (!pay?.method) return toast.error('اختر طريقة الدفع')
    setBusy(true)
    const { error } = await supabase.rpc('fn_pay_loan_installment', { p_id: pay.inst.id, p_method: pay.method, p_date: pay.date })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم سداد القسط'); setPay(null)
    ;['loans', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancelLoan = async (l: any) => {
    if (!(await askConfirm({ title: `إلغاء القرض ${l.loan_no}؟`, description: 'متاح فقط إن لم يُسدَّد أي قسط. يُعكس قيد الاستلام.', confirmLabel: 'إلغاء القرض', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_loan', { p_id: l.id })
    if (error) return toast.error(errMsg(error))
    setView(null); qc.invalidateQueries({ queryKey: ['loans'] })
  }

  const cols: Column<any>[] = [
    { key: 'loan_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.loan_no}</span> },
    { key: 'lender', header: 'الجهة المقرضة', render: (r) => <b>{r.lender}</b> },
    { key: 'start_date', header: 'تاريخ الاستلام', render: (r) => fmtDate(r.start_date) },
    { key: 'principal', header: 'أصل القرض', render: (r) => fmtMoney(r.principal) },
    { key: 'rate', header: 'الفائدة السنوية', render: (r) => `${Number(r.annual_rate)}%` },
    { key: 'paid', header: 'الأقساط', render: (r) => `${r.inst.filter((i: any) => i.status === 'paid').length} / ${r.months}` },
    { key: 'left', header: 'المتبقي من الأصل', render: (r) => fmtMoney(r.inst.filter((i: any) => i.status === 'pending').reduce((s: number, i: any) => s + Number(i.principal), 0)) },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={LOAN_STATUS} value={r.status} /> },
  ]

  return (
    <>
      <PageHeader title="القروض" subtitle="جدول أقساط تلقائي؛ كل قسط يُسدَّد بقيد يفصل الأصل (يخفّض القرض) عن الفائدة (مصروف تمويلي)"
        actions={can('loans', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> قرض جديد</Button>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="المتبقي من أصول القروض" value={fmtMoney(outstanding)} tone="red" />
        <StatCard label="أقرب قسط مستحق" value={nextDue ? fmtMoney(nextDue.total) : '—'} sub={nextDue ? `${fmtDate(nextDue.due_date)} — ${nextDue.loan.lender}` : undefined} tone="gold" />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد قروض" />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title="قرض جديد"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>تسجيل القرض</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="الجهة المقرضة *"><Input value={f.lender} onChange={(e) => set('lender', e.target.value)} placeholder="بنك مسقط" /></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label="أصل القرض *"><Input type="number" min={0} step="any" value={f.principal} onChange={(e) => set('principal', e.target.value)} /></Field>
          <Field label="نسبة الفائدة السنوية %"><Input type="number" min={0} step="any" value={f.annual_rate} onChange={(e) => set('annual_rate', e.target.value)} /></Field>
          <Field label="عدد الأشهر"><Input type="number" min={1} value={f.months} onChange={(e) => set('months', e.target.value)} /></Field>
          <Field label="طريقة السداد"><Select value={f.method} onChange={(e) => set('method', e.target.value)}>
            <option value="annuity">قسط ثابت شهرياً</option><option value="equal_principal">أصل متساوٍ + فائدة متناقصة</option></Select></Field>
          <Field label="تاريخ الاستلام"><Input type="date" value={f.start_date} onChange={(e) => set('start_date', e.target.value)} /></Field>
          <Field label="تاريخ أول قسط" hint="افتراضياً بعد شهر من الاستلام"><Input type="date" value={f.first_due_date} onChange={(e) => set('first_due_date', e.target.value)} /></Field>
          <Field label="أُودِع في *"><Select value={f.receive_method_id} onChange={(e) => set('receive_method_id', e.target.value)}>
            <option value="">— الحساب / الصندوق —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="حساب القرض" hint="افتراضياً «قروض طويلة الأجل»"><AccountSelect value={f.liability_account_id} onChange={(v) => set('liability_account_id', v)} types={['liability']} placeholder="— الافتراضي —" /></Field>
          <Field label="ملاحظات" className="sm:col-span-2"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
        {!!preview?.length && (
          <div className="mt-4 max-h-56 overflow-y-auto rounded-xl border border-cream-300">
            <table className="w-full text-xs"><thead className="sticky top-0 bg-cream-100"><tr><th className="p-2 text-start">#</th><th className="p-2 text-start">الاستحقاق</th><th className="p-2 text-start">الأصل</th><th className="p-2 text-start">الفائدة</th><th className="p-2 text-start">القسط</th></tr></thead>
              <tbody>{preview.map((i) => <tr key={i.seq} className="border-t border-cream-200"><td className="p-2">{i.seq}</td><td className="p-2">{fmtDate(i.due_date)}</td><td className="p-2">{fmtMoney(i.principal, false)}</td><td className="p-2">{fmtMoney(i.interest, false)}</td><td className="p-2 font-semibold">{fmtMoney(i.total, false)}</td></tr>)}</tbody></table>
          </div>
        )}
      </Modal>

      <Modal open={!!viewRow} onClose={() => setView(null)} size="lg" title={`القرض ${viewRow?.loan_no ?? ''} — ${viewRow?.lender ?? ''}`}
        footer={viewRow?.status === 'active' && can('loans', 'cancel') && !viewRow.inst.some((i: any) => i.status === 'paid')
          ? <Button variant="danger" onClick={() => cancelLoan(viewRow)}><Ban className="h-4 w-4" /> إلغاء القرض</Button> : undefined}>
        {viewRow && (
          <div className="space-y-3">
            <div className="overflow-x-auto rounded-xl border border-cream-300">
              <table className="w-full text-sm"><thead className="bg-cream-100 text-xs"><tr><th className="p-2 text-start">#</th><th className="p-2 text-start">الاستحقاق</th><th className="p-2 text-start">الأصل</th><th className="p-2 text-start">الفائدة</th><th className="p-2 text-start">القسط</th><th className="p-2 text-start">الحالة</th><th /></tr></thead>
                <tbody>{viewRow.inst.map((i: any) => (
                  <tr key={i.id} className="border-t border-cream-200">
                    <td className="p-2">{i.seq}</td>
                    <td className={`p-2 ${i.status === 'pending' && i.due_date < toISODate(new Date()) ? 'font-bold text-red-600' : ''}`}>{fmtDate(i.due_date)}</td>
                    <td className="p-2">{fmtMoney(i.principal, false)}</td><td className="p-2">{fmtMoney(i.interest, false)}</td><td className="p-2 font-semibold">{fmtMoney(i.total, false)}</td>
                    <td className="p-2">{i.status === 'paid' ? <Badge tone="green">مسدَّد {fmtDate(i.paid_at)}</Badge> : <Badge tone="amber">مستحق</Badge>}</td>
                    <td className="p-2">{i.status === 'pending' && viewRow.status === 'active' && can('loans', 'update') &&
                      <Button size="sm" variant="success" onClick={() => setPay({ inst: i, method: viewRow.receive_method_id ?? '', date: toISODate(new Date()) })}><Wallet className="h-4 w-4" /> سداد</Button>}</td>
                  </tr>))}</tbody></table>
            </div>
            <Attachments entityType="loans" entityId={viewRow.id} readOnly={!can('loans', 'create')} />
          </div>
        )}
      </Modal>

      <Modal open={!!pay} onClose={() => setPay(null)} size="sm" title={`سداد القسط ${pay?.inst.seq ?? ''}`}
        footer={<><Button variant="secondary" onClick={() => setPay(null)}>إلغاء</Button><Button variant="success" loading={busy} onClick={doPay}>تأكيد السداد</Button></>}>
        {pay && <div className="space-y-3">
          <div className="text-center text-2xl font-bold text-brand-700">{fmtMoney(pay.inst.total)}</div>
          <Field label="من"><Select value={pay.method} onChange={(e) => setPay({ ...pay, method: e.target.value })}>
            <option value="">— اختر —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="تاريخ السداد"><Input type="date" value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></Field>
        </div>}
      </Modal>
    </>
  )
}
