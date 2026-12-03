import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowLeftRight, Ban, Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { useCurrencyInfo, useLatestRates, usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtFc, fmtMoney, toISODate } from '@/lib/formatters'
import { POSTED_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { Attachments } from '@/components/shared/Attachments'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { handlePendingApproval } from '@/lib/approvals'

/** التحويل بين الصناديق والبنوك: إيداع نقدية الفرع في البنك، تحويل بين صندوقين أو فرعين، أو صرف عملة */
export default function FundTransfersPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const { byCode, baseCode } = useCurrencyInfo()
  const { data: rates } = useLatestRates()
  const [open, setOpen] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const blank = () => ({ transfer_date: toISODate(new Date()), from_branch_id: myBranch, to_branch_id: myBranch, from_method_id: '', to_method_id: '', amount_from: '', amount_to: '', fees: '', ref_no: '', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data, isLoading } = useQuery({
    queryKey: ['fund_transfers'],
    queryFn: async () => {
      const { data, error } = await supabase.from('fund_transfers')
        .select('*, fm:payment_methods!from_method_id(name,currency_code), tm:payment_methods!to_method_id(name,currency_code), fb:branches!from_branch_id(name), tb:branches!to_branch_id(name)')
        .order('transfer_date', { ascending: false }).order('created_at', { ascending: false }).limit(500)
      if (error) throw error
      return data ?? []
    },
  })

  const fm = methods?.find((m) => m.id === f.from_method_id)
  const tm = methods?.find((m) => m.id === f.to_method_id)
  const fcur = fm?.currency_code ?? baseCode
  const tcur = tm?.currency_code ?? baseCode
  const cross = !!fm && !!tm && fcur !== tcur
  const rateOf = (c: string) => (c === baseCode ? 1 : rates?.[c] ?? 0)
  const suggestedTo = cross && Number(f.amount_from) > 0 && rateOf(tcur) ? (Number(f.amount_from) * rateOf(fcur)) / rateOf(tcur) : 0

  const save = async () => {
    if (!f.from_method_id || !f.to_method_id || !(Number(f.amount_from) > 0)) return toast.error('اختر المصدر والوجهة وأدخل المبلغ')
    if (cross && !(Number(f.amount_to) > 0)) return toast.error('أدخل المبلغ المستلم بعملة الوجهة')
    setBusy(true)
    const { data: res, error } = await supabase.rpc('fn_create_fund_transfer', { p: {
      ...f, amount_from: Number(f.amount_from), amount_to: cross ? Number(f.amount_to) : null, fees: Number(f.fees) || 0,
      to_branch_id: f.to_branch_id || f.from_branch_id,
    } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    const r = res as any
    if (!handlePendingApproval(r)) toast.success(`تم التحويل ${r?.transfer_no ?? ''}${Number(r?.fx_diff) ? ` — فرق عملة ${fmtMoney(r.fx_diff)}` : ''}`); setOpen(false)
    ;['fund_transfers', 'journal', 'acc-report', 'cashbox'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء التحويل ${r.transfer_no}؟`, description: 'يُعكس القيد وحركتا الصندوقين.', confirmLabel: 'إلغاء التحويل', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_fund_transfer', { p_id: r.id, p_reason: null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم الإلغاء'); setView(null)
    ;['fund_transfers', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const amt = (n: any, code: string | null) => (code && code !== baseCode ? fmtFc(n, byCode(code)?.symbol ?? code, byCode(code)?.decimals) : fmtMoney(n))
  const cols: Column<any>[] = [
    { key: 'transfer_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.transfer_no}</span> },
    { key: 'transfer_date', header: 'التاريخ', render: (r) => fmtDate(r.transfer_date) },
    { key: 'from', header: 'من', render: (r) => <>{r.fm?.name} <span className="text-xs text-brand-300">({r.fb?.name})</span></> },
    { key: 'to', header: 'إلى', render: (r) => <>{r.tm?.name} <span className="text-xs text-brand-300">({r.tb?.name})</span></> },
    { key: 'amount_from', header: 'المحوَّل', render: (r) => amt(r.amount_from, r.fm?.currency_code) },
    { key: 'amount_to', header: 'المستلَم', render: (r) => amt(r.amount_to, r.tm?.currency_code) },
    { key: 'fees', header: 'الرسوم', render: (r) => (Number(r.fees) ? amt(r.fees, r.fm?.currency_code) : '—') },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={POSTED_STATUS} value={r.status} /> },
  ]

  return (
    <>
      <PageHeader title="التحويل بين الصناديق والبنوك" subtitle="إيداع نقدية في البنك، سحب من البنك، تحويل بين صندوقين أو فرعين، أو صرف عملة — بقيد تلقائي وحركة صندوق"
        actions={can('fund_transfers', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> تحويل جديد</Button>} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد تحويلات" />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title="تحويل بين الصناديق"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}><ArrowLeftRight className="h-4 w-4" /> ترحيل التحويل</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="التاريخ"><Input type="date" value={f.transfer_date} onChange={(e) => set('transfer_date', e.target.value)} /></Field>
          <Field label="رقم مرجعي (إيصال الإيداع)"><Input value={f.ref_no} onChange={(e) => set('ref_no', e.target.value)} /></Field>
          <div className="space-y-3 rounded-xl border border-red-200 bg-red-50/40 p-3">
            <div className="text-sm font-bold text-red-700">من</div>
            {seesAllBranches && <BranchSelect value={f.from_branch_id} onChange={(v) => set('from_branch_id', v)} />}
            <Select value={f.from_method_id} onChange={(e) => set('from_method_id', e.target.value)}>
              <option value="">— الصندوق / الحساب —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}{m.currency_code ? ` (${m.currency_code})` : ''}</option>)}</Select>
            <Input type="number" min={0} step="any" placeholder={`المبلغ (${byCode(fcur)?.symbol ?? ''})`} value={f.amount_from} onChange={(e) => set('amount_from', e.target.value)} />
            <Input type="number" min={0} step="any" placeholder="رسوم التحويل (اختياري)" value={f.fees} onChange={(e) => set('fees', e.target.value)} />
          </div>
          <div className="space-y-3 rounded-xl border border-emerald-200 bg-emerald-50/40 p-3">
            <div className="text-sm font-bold text-emerald-700">إلى</div>
            {seesAllBranches && <BranchSelect value={f.to_branch_id} onChange={(v) => set('to_branch_id', v)} />}
            <Select value={f.to_method_id} onChange={(e) => set('to_method_id', e.target.value)}>
              <option value="">— الصندوق / الحساب —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}{m.currency_code ? ` (${m.currency_code})` : ''}</option>)}</Select>
            {cross && <>
              <Input type="number" min={0} step="any" placeholder={`المستلم (${byCode(tcur)?.symbol ?? ''})`} value={f.amount_to} onChange={(e) => set('amount_to', e.target.value)} />
              {suggestedTo > 0 && <button className="text-xs text-brand-500 underline" onClick={() => set('amount_to', suggestedTo.toFixed(3))}>بسعر اليوم ≈ {suggestedTo.toFixed(3)}</button>}
            </>}
          </div>
          <Field label="ملاحظات" className="sm:col-span-2"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
        {cross && <p className="mt-2 text-xs text-brand-400">صرف عملة: الفرق بين القيمتين بالعملة الأساسية يُرحَّل تلقائياً لأرباح/خسائر فروق العملة.</p>}
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} title={`تحويل ${view?.transfer_no ?? ''}`}
        footer={view?.status === 'posted' && can('fund_transfers', 'cancel') ? <Button variant="danger" onClick={() => cancel(view)}><Ban className="h-4 w-4" /> إلغاء التحويل</Button> : undefined}>
        {view && (
          <div className="space-y-3 text-sm">
            <div>{view.fm?.name} ({view.fb?.name}) ← {view.tm?.name} ({view.tb?.name})</div>
            <div>المحوَّل: <b>{amt(view.amount_from, view.fm?.currency_code)}</b> — المستلَم: <b>{amt(view.amount_to, view.tm?.currency_code)}</b></div>
            {Number(view.fx_diff) !== 0 && <div>فرق العملة: {fmtMoney(view.fx_diff)}</div>}
            {view.note && <div className="text-brand-500">{view.note}</div>}
            <Attachments entityType="fund_transfers" entityId={view.id} readOnly={!can('fund_transfers', 'create')} />
          </div>
        )}
      </Modal>
    </>
  )
}
