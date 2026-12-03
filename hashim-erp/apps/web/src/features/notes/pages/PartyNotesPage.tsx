import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus, Printer } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { useCompany, useCurrencyInfo } from '@/hooks/useLookups'
import { fmtDate, fmtFc, fmtMoney, round2, toISODate } from '@/lib/formatters'
import { POSTED_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { OpenInvoiceSelect, PartySelect } from '@/components/shared/PartySelect'
import { Attachments } from '@/components/shared/Attachments'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import { CostCenterSelect, useHasCostCenters } from '@/features/accounting/components/CostCenterSelect'

// المعنى من وجهة نظر المنشأة
const KIND: Record<string, { label: string; hint: string; reduces: boolean }> = {
  'customer:credit': { label: 'إشعار دائن لعميل', hint: 'يخفّض ما على العميل (خصم لاحق، تعويض، فرق سعر)', reduces: true },
  'customer:debit': { label: 'إشعار مدين لعميل', hint: 'يزيد ما على العميل (فرق سعر، رسوم إضافية)', reduces: false },
  'supplier:debit': { label: 'إشعار مدين لمورد', hint: 'يخفّض ما علينا للمورد (خصم مكتسب، تعويض عن عيب)', reduces: true },
  'supplier:credit': { label: 'إشعار دائن من مورد', hint: 'يزيد ما علينا للمورد (فرق سعر، رسوم إضافية)', reduces: false },
}
const blank = (party: 'customer' | 'supplier', branch: string) => ({
  note_type: party === 'customer' ? 'credit' : 'debit', party_type: party, customer_id: '', supplier_id: '', branch_id: branch,
  note_date: toISODate(new Date()), amount: '', tax_rate: '', account_id: '', cost_center_id: '', sales_invoice_id: '', purchase_invoice_id: '', reason: '',
})

/** إشعارات دائن ومدين للعملاء والموردين (تعديل الرصيد بدون حركة بضاعة) */
export default function PartyNotesPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: company } = useCompany()
  const { byCode } = useCurrencyInfo()
  const hasCC = useHasCostCenters()
  const [party, setParty] = useState<'customer' | 'supplier'>('customer')
  const [branch, setBranch] = useState('')
  const [open, setOpen] = useState(false)
  const [f, setF] = useState(blank('customer', myBranch))
  const [busy, setBusy] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data, isLoading } = useQuery({
    queryKey: ['party_notes', party, branch],
    queryFn: async () => {
      let q = supabase.from('party_notes').select('*, customer:customers(name), supplier:suppliers(name), branch:branches(name), account:accounts(code,name), sinv:sales_invoices(invoice_no), pinv:purchase_invoices(invoice_no)')
        .eq('party_type', party).order('note_date', { ascending: false }).order('created_at', { ascending: false }).limit(500)
      if (branch) q = q.eq('branch_id', branch)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const { data: partyCur } = useQuery({
    queryKey: ['party-currency', f.party_type, f.customer_id || f.supplier_id], enabled: open && !!(f.customer_id || f.supplier_id),
    queryFn: async () => {
      const t = f.party_type === 'customer' ? 'customers' : 'suppliers'
      const { data } = await supabase.from(t).select('currency_code').eq('id', f.customer_id || f.supplier_id).maybeSingle()
      return (data?.currency_code as string | null) ?? null
    },
  })

  const kind = KIND[`${f.party_type}:${f.note_type}`]
  const amt = Number(f.amount) || 0
  const tax = round2((amt * (Number(f.tax_rate) || 0)) / 100)
  const ci = partyCur ? byCode(partyCur) : null

  const save = async () => {
    if (!(amt > 0) || !f.reason.trim()) return toast.error('أدخل المبلغ والسبب')
    const p: Record<string, unknown> = { ...f, amount: amt, tax_rate: Number(f.tax_rate) || 0 }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    setBusy(true)
    const { data: res, error } = await supabase.rpc('fn_create_party_note', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(`تم ترحيل ${kind.label} ${(res as any)?.note_no ?? ''}`); setOpen(false)
    ;['party_notes', 'journal', 'acc-report', 'open-invoices', 'sales', 'purchases'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء الإشعار ${r.note_no}؟`, description: 'يُعكس قيده ويعود المتبقي على الفاتورة المرتبطة.', confirmLabel: 'إلغاء الإشعار', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_party_note', { p_id: r.id, p_reason: null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم الإلغاء'); setView(null)
    ;['party_notes', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const cols: Column<any>[] = [
    { key: 'note_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.note_no}</span> },
    { key: 'note_date', header: 'التاريخ', render: (r) => fmtDate(r.note_date) },
    { key: 'kind', header: 'النوع', render: (r) => KIND[`${r.party_type}:${r.note_type}`]?.label },
    { key: 'party', header: party === 'customer' ? 'العميل' : 'المورد', render: (r) => r.customer?.name ?? r.supplier?.name },
    { key: 'reason', header: 'السبب' },
    { key: 'inv', header: 'الفاتورة', render: (r) => r.sinv?.invoice_no ?? r.pinv?.invoice_no ?? '—' },
    { key: 'total', header: 'الإجمالي', render: (r) => <><b>{fmtMoney(r.total)}</b>{r.total_fc != null && <div className="text-xs text-brand-400">{fmtFc(r.total_fc, byCode(r.currency_code)?.symbol ?? '')}</div>}</> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={POSTED_STATUS} value={r.status} /> },
  ]

  return (
    <>
      <PageHeader title="إشعارات الدائن والمدين" subtitle="تعديل رصيد العميل أو المورد (خصم لاحق، فرق سعر، تعويض) بقيد تلقائي وضريبة"
        actions={<>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('party_notes', 'create') && <Button onClick={() => { setF(blank(party, myBranch)); setOpen(true) }}><Plus className="h-4 w-4" /> إشعار جديد</Button>}
        </>} />
      <Tabs tabs={[['customer', 'العملاء'], ['supplier', 'الموردون']] as const} value={party} onChange={setParty} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد إشعارات" />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title={kind?.label ?? 'إشعار'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>ترحيل الإشعار</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="النوع" className="sm:col-span-2" hint={kind?.hint}>
            <Select value={`${f.party_type}:${f.note_type}`} onChange={(e) => { const [pt, nt] = e.target.value.split(':'); setF((s) => ({ ...s, party_type: pt as any, note_type: nt, customer_id: '', supplier_id: '', sales_invoice_id: '', purchase_invoice_id: '' })) }}>
              {Object.entries(KIND).filter(([k]) => k.startsWith(party)).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
            </Select></Field>
          {f.party_type === 'customer'
            ? <Field label="العميل"><PartySelect type="customer" value={f.customer_id} onChange={(v) => setF((s) => ({ ...s, customer_id: v, sales_invoice_id: '' }))} /></Field>
            : <Field label="المورد"><PartySelect type="supplier" value={f.supplier_id} onChange={(v) => setF((s) => ({ ...s, supplier_id: v, purchase_invoice_id: '' }))} /></Field>}
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label="التاريخ"><Input type="date" value={f.note_date} onChange={(e) => set('note_date', e.target.value)} /></Field>
          <Field label={`المبلغ قبل الضريبة${ci && !ci.is_base ? ` (${ci.symbol})` : ''}`}><Input type="number" min={0} step="any" value={f.amount} onChange={(e) => set('amount', e.target.value)} /></Field>
          <Field label="نسبة الضريبة %"><Input type="number" min={0} step="any" value={f.tax_rate} onChange={(e) => set('tax_rate', e.target.value)} /></Field>
          <Field label="الحساب المقابل" hint="اتركه فارغاً للحساب الافتراضي (خصم مبيعات / إيرادات أخرى / خصم مكتسب / مصروفات)">
            <AccountSelect value={f.account_id} onChange={(v) => set('account_id', v)} types={['revenue', 'expense']} placeholder="— الافتراضي —" /></Field>
          {hasCC && <Field label="مركز التكلفة"><CostCenterSelect value={f.cost_center_id} onChange={(v) => set('cost_center_id', v)} /></Field>}
          {kind?.reduces && f.party_type === 'customer' && <Field label="تخصيص على فاتورة (اختياري)" className="sm:col-span-2"><OpenInvoiceSelect type="customer" partyId={f.customer_id} value={f.sales_invoice_id} onChange={(v) => set('sales_invoice_id', v)} /></Field>}
          {kind?.reduces && f.party_type === 'supplier' && <Field label="تخصيص على فاتورة شراء (اختياري)" className="sm:col-span-2"><OpenInvoiceSelect type="supplier" partyId={f.supplier_id} value={f.purchase_invoice_id} onChange={(v) => set('purchase_invoice_id', v)} /></Field>}
          <Field label="السبب *" className="sm:col-span-2"><Textarea value={f.reason} onChange={(e) => set('reason', e.target.value)} /></Field>
        </div>
        <div className="mt-3 flex justify-between rounded-xl bg-cream-100 p-3 text-sm"><span>الإجمالي شامل الضريبة</span>
          <b>{ci && !ci.is_base ? fmtFc(amt + tax, ci.symbol, ci.decimals) : fmtMoney(amt + tax)}</b></div>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} title={`${view ? KIND[`${view.party_type}:${view.note_type}`]?.label : ''} ${view?.note_no ?? ''}`}
        footer={<>
          {view?.status === 'posted' && can('party_notes', 'cancel') && <Button variant="danger" onClick={() => cancel(view)}><Ban className="h-4 w-4" /> إلغاء</Button>}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /> طباعة</Button>
        </>}>
        {view && (
          <div className="space-y-3 text-sm">
            <div id="report-print" className="space-y-2">
              <div className="text-center"><div className="text-lg font-bold text-brand-800">{company?.name}</div>
                <div className="font-bold">{KIND[`${view.party_type}:${view.note_type}`]?.label}</div><div className="font-mono text-xs" dir="ltr">{view.note_no}</div></div>
              <table className="w-full"><tbody className="divide-y divide-cream-200">
                <tr><td className="py-1.5 text-brand-400">التاريخ</td><td>{fmtDate(view.note_date)}</td></tr>
                <tr><td className="py-1.5 text-brand-400">{view.party_type === 'customer' ? 'العميل' : 'المورد'}</td><td className="font-semibold">{view.customer?.name ?? view.supplier?.name}</td></tr>
                <tr><td className="py-1.5 text-brand-400">المبلغ</td><td>{fmtMoney(view.amount)}</td></tr>
                <tr><td className="py-1.5 text-brand-400">الضريبة</td><td>{fmtMoney(view.tax_amount)}</td></tr>
                <tr><td className="py-1.5 text-brand-400">الإجمالي</td><td className="text-base font-bold">{fmtMoney(view.total)}</td></tr>
                <tr><td className="py-1.5 text-brand-400">الحساب المقابل</td><td>{view.account?.code} — {view.account?.name}</td></tr>
                <tr><td className="py-1.5 text-brand-400">السبب</td><td>{view.reason}</td></tr>
              </tbody></table>
            </div>
            <Attachments entityType="party_notes" entityId={view.id} readOnly={!can('party_notes', 'create')} />
          </div>
        )}
      </Modal>
    </>
  )
}
