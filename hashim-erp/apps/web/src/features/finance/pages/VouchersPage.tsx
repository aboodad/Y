import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus, Printer } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { useCompany, useCurrencyInfo, useLatestRates, usePaymentMethods, useUserNames } from '@/hooks/useLookups'
import { fmtDate, fmtFc, fmtMoney, round2, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { OpenInvoiceSelect, PartySelect } from '@/components/shared/PartySelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import { CostCenterSelect, useHasCostCenters } from '@/features/accounting/components/CostCenterSelect'
import { handlePendingApproval } from '@/lib/approvals'

const PARTY: Record<string, string> = { customer: 'عميل', supplier: 'مورد', employee: 'موظف (سلفة)', account: 'حساب عام' }
const blank = (type: 'receipt' | 'payment', branch: string) => ({
  voucher_type: type, voucher_date: toISODate(new Date()), branch_id: branch, payment_method_id: '', amount: '',
  party_type: type === 'receipt' ? 'customer' : 'supplier', customer_id: '', supplier_id: '', employee_id: '', counter_account_id: '',
  cost_center_id: '', sales_invoice_id: '', purchase_invoice_id: '', ref_no: '', description: '', amount_fc: '', exchange_rate: '',
})

/** سندات القبض والصرف: من/إلى عميل أو مورد أو موظف أو أي حساب في الدليل، مع ترحيل وطباعة */
export default function VouchersPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const { data: company } = useCompany()
  const hasCC = useHasCostCenters()
  const [type, setType] = useState<'receipt' | 'payment'>('receipt')
  const [branch, setBranch] = useState('')
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), new Date().getMonth(), 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const [open, setOpen] = useState(false)
  const [f, setF] = useState(blank('receipt', myBranch))
  const [busy, setBusy] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))
  const { byCode, isForeign } = useCurrencyInfo()
  const who = useUserNames()
  const { data: rates = {} as Record<string, number> } = useLatestRates()

  // عملة السند = عملة الطرف (عميل/مورد)، أو عملة الصندوق للحساب العام
  const partyId = f.party_type === 'customer' ? f.customer_id : f.party_type === 'supplier' ? f.supplier_id : ''
  const { data: partyCur } = useQuery({
    queryKey: ['party-currency', f.party_type, partyId], enabled: !!partyId,
    queryFn: async () => (await supabase.from(f.party_type === 'customer' ? 'customers' : 'suppliers').select('currency_code').eq('id', partyId).maybeSingle()).data?.currency_code ?? null,
  })
  const method = (methods ?? []).find((m: any) => m.id === f.payment_method_id)
  const vCur: string | null = f.party_type === 'customer' || f.party_type === 'supplier'
    ? (isForeign(partyCur) ? partyCur : null) : (isForeign(method?.currency_code) ? method.currency_code : null)
  const vCi = byCode(vCur)
  const effRate = Number(f.exchange_rate) || (vCur ? rates[vCur] ?? 0 : 0)
  // طرق الدفع المسموحة: بالعملة الأساسية أو بعملة السند نفسها
  const allowedMethods = (methods ?? []).filter((m: any) => !isForeign(m.currency_code) || (f.party_type === 'account' ? true : m.currency_code === vCur))

  const { data, isLoading } = useQuery({
    queryKey: ['vouchers', type, branch, from, to],
    queryFn: async () => {
      let q = supabase.from('vouchers').select('*, branch:branches(name), method:payment_methods(name), customer:customers(name), supplier:suppliers(name), employee:employees(full_name), account:accounts!counter_account_id(code,name), cc:cost_centers(name)')
        .eq('voucher_type', type).gte('voucher_date', from).lte('voucher_date', to).order('voucher_date', { ascending: false }).order('created_at', { ascending: false }).limit(500)
      if (branch) q = q.eq('branch_id', branch)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const total = (data ?? []).filter((r: any) => r.status === 'posted').reduce((s: number, r: any) => s + Number(r.amount), 0)
  const partyName = (r: any) => r.customer?.name ?? r.supplier?.name ?? r.employee?.full_name ?? (r.account ? `${r.account.code} — ${r.account.name}` : '—')

  const openForm = () => { setF(blank(type, myBranch)); setOpen(true) }
  const save = async () => {
    const amount = vCur ? round2(Number(f.amount_fc) * effRate) : Number(f.amount)
    if (!(amount > 0) || !f.payment_method_id) return toast.error('أدخل المبلغ وطريقة الدفع')
    if (vCur && !(effRate > 0)) return toast.error(`لا يوجد سعر صرف لـ ${vCi?.name ?? vCur} — أدخله أو سجّله في شاشة العملات`)
    const p: Record<string, unknown> = { ...f, amount }
    if (vCur) { p.currency_code = vCur; p.amount_fc = Number(f.amount_fc) } else { delete p.amount_fc; delete p.exchange_rate }
    if (String(f.purchase_invoice_id).startsWith('bill:')) { p.supplier_bill_id = String(f.purchase_invoice_id).slice(5); delete p.purchase_invoice_id }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    setBusy(true)
    const { data: res, error } = await supabase.rpc('fn_create_voucher', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    if (!handlePendingApproval(res)) toast.success(`تم ترحيل السند ${(res as any)?.voucher_no ?? ''}`)
    setOpen(false)
    ;['vouchers', 'journal', 'acc-report', 'customer-payments', 'supplier-payments'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء السند ${r.voucher_no}؟`, description: 'يُعكس قيده وحركة الصندوق.', confirmLabel: 'إلغاء السند', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_voucher', { p_id: r.id, p_reason: null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم إلغاء السند'); setView(null)
    ;['vouchers', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const cols: Column<any>[] = [
    { key: 'voucher_no', header: 'رقم السند', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.voucher_no}</span> },
    { key: 'voucher_date', header: 'التاريخ', render: (r) => fmtDate(r.voucher_date) },
    { key: 'party', header: type === 'receipt' ? 'المستلَم منه' : 'المدفوع له', render: (r) => <>{partyName(r)} <span className="text-xs text-brand-300">({PARTY[r.party_type]})</span></> },
    { key: 'method', header: 'طريقة الدفع', render: (r) => r.method?.name },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name },
    { key: 'amount', header: 'المبلغ', render: (r) => <><b>{fmtMoney(r.amount)}</b>{r.amount_fc != null && <div className="text-[11px] text-brand-400">{fmtFc(r.amount_fc, byCode(r.currency_code)?.symbol ?? r.currency_code, byCode(r.currency_code)?.decimals)}</div>}</> },
    { key: 'created_by', header: 'بواسطة', render: (r) => <span className="text-xs">{who(r.created_by)}</span> },
    { key: 'status', header: 'الحالة', render: (r) => <Badge tone={r.status === 'posted' ? 'green' : 'red'}>{r.status === 'posted' ? 'مرحّل' : 'ملغى'}</Badge> },
  ]

  const isReceipt = f.voucher_type === 'receipt'
  return (
    <>
      <PageHeader title="سندات القبض والصرف" subtitle="كل سند يُرحَّل قيده تلقائياً ويظهر في الصندوق وكشف حساب الطرف"
        actions={<>
          <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} className="w-40" />
          <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} className="w-40" />
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('vouchers', 'create') && <Button onClick={openForm}><Plus className="h-4 w-4" /> {type === 'receipt' ? 'سند قبض' : 'سند صرف'}</Button>}
        </>} />
      <Tabs tabs={[['receipt', 'سندات القبض'], ['payment', 'سندات الصرف']] as const} value={type} onChange={setType} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label={type === 'receipt' ? 'إجمالي المقبوض' : 'إجمالي المصروف'} value={fmtMoney(total)} tone={type === 'receipt' ? 'green' : 'red'} />
        <StatCard label="عدد السندات" value={String((data ?? []).filter((r: any) => r.status === 'posted').length)} />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title={isReceipt ? 'سند قبض جديد' : 'سند صرف جديد'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>ترحيل السند</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="التاريخ"><Input type="date" value={f.voucher_date} onChange={(e) => set('voucher_date', e.target.value)} /></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label={isReceipt ? 'مستلَم من' : 'مدفوع إلى'}>
            <Select value={f.party_type} onChange={(e) => setF((s) => ({ ...s, party_type: e.target.value, sales_invoice_id: '', purchase_invoice_id: '' }))}>
              <option value="customer">عميل</option><option value="supplier">مورد</option>
              {!isReceipt && <option value="employee">موظف (سلفة)</option>}<option value="account">حساب عام من الدليل</option>
            </Select>
          </Field>
          {f.party_type === 'customer' && <Field label="العميل"><PartySelect type="customer" value={f.customer_id} onChange={(v) => setF((s) => ({ ...s, customer_id: v, sales_invoice_id: '' }))} /></Field>}
          {f.party_type === 'supplier' && <Field label="المورد"><PartySelect type="supplier" value={f.supplier_id} onChange={(v) => setF((s) => ({ ...s, supplier_id: v, purchase_invoice_id: '' }))} /></Field>}
          {f.party_type === 'employee' && <Field label="الموظف"><PartySelect type="employee" value={f.employee_id} onChange={(v) => set('employee_id', v)} /></Field>}
          {f.party_type === 'account' && <Field label="الحساب"><AccountSelect value={f.counter_account_id} onChange={(v) => set('counter_account_id', v)} /></Field>}
          {f.party_type === 'customer' && isReceipt && <Field label="تخصيص على فاتورة" className="sm:col-span-2"><OpenInvoiceSelect type="customer" partyId={f.customer_id} value={f.sales_invoice_id} onChange={(v) => set('sales_invoice_id', v)} /></Field>}
          {f.party_type === 'supplier' && !isReceipt && <Field label="تخصيص على فاتورة شراء" className="sm:col-span-2"><OpenInvoiceSelect type="supplier" includeBills partyId={f.supplier_id} value={f.purchase_invoice_id} onChange={(v) => set('purchase_invoice_id', v)} /></Field>}
          <Field label="طريقة الدفع / الصندوق"><Select value={f.payment_method_id} onChange={(e) => set('payment_method_id', e.target.value)}>
            <option value="">— اختر —</option>{allowedMethods.map((m: any) => <option key={m.id} value={m.id}>{m.name}{isForeign(m.currency_code) ? ` (${m.currency_code})` : ''}</option>)}</Select></Field>
          {vCur ? <>
            <Field label={`المبلغ بـ${vCi?.name ?? vCur}`}><Input type="number" min={0} step="any" value={f.amount_fc} onChange={(e) => set('amount_fc', e.target.value)} /></Field>
            <Field label="سعر الصرف" hint={Number(f.amount_fc) > 0 && effRate > 0 ? `= ${fmtMoney(round2(Number(f.amount_fc) * effRate))}` : rates[vCur] ? `آخر سعر: ${rates[vCur]}` : 'لا يوجد سعر مسجّل'}>
              <Input type="number" min={0} step="any" placeholder={rates[vCur] ? String(rates[vCur]) : ''} value={f.exchange_rate} onChange={(e) => set('exchange_rate', e.target.value)} /></Field>
          </> : <Field label="المبلغ"><Input type="number" min={0} step="any" value={f.amount} onChange={(e) => set('amount', e.target.value)} /></Field>}
          {f.party_type === 'account' && hasCC && <Field label="مركز التكلفة"><CostCenterSelect value={f.cost_center_id} onChange={(v) => set('cost_center_id', v)} /></Field>}
          <Field label="رقم مرجعي"><Input value={f.ref_no} onChange={(e) => set('ref_no', e.target.value)} /></Field>
          <Field label="البيان" className="sm:col-span-2"><Textarea value={f.description} onChange={(e) => set('description', e.target.value)} /></Field>
        </div>
        {f.party_type === 'customer' && !isReceipt && <p className="mt-3 text-xs text-brand-400">سند صرف لعميل = ردّ مبلغ له، ويزيد رصيده المستحق.</p>}
        {f.party_type === 'supplier' && isReceipt && <p className="mt-3 text-xs text-brand-400">سند قبض من مورد = استرداد مبلغ منه، ويزيد رصيده الدائن.</p>}
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} title={`${view?.voucher_type === 'receipt' ? 'سند قبض' : 'سند صرف'} ${view?.voucher_no ?? ''}`}
        footer={<>
          {view?.status === 'posted' && !view?.linked_table && can('vouchers', 'cancel') && <Button variant="danger" onClick={() => cancel(view)}><Ban className="h-4 w-4" /> إلغاء السند</Button>}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /> طباعة</Button>
        </>}>
        {view && (
          <div id="report-print" className="space-y-3 text-sm">
            <div className="text-center">
              {company?.logo_url && <img src={company.logo_url} alt="" className="mx-auto mb-2 h-14 object-contain" />}
              <div className="text-lg font-bold text-brand-800">{company?.name}</div>
              <div className="mt-1 text-base font-bold">{view.voucher_type === 'receipt' ? 'سند قبض' : 'سند صرف'}</div>
              <div className="font-mono text-xs" dir="ltr">{view.voucher_no}</div>
            </div>
            <table className="w-full"><tbody className="divide-y divide-cream-200">
              <tr><td className="py-2 text-brand-400">التاريخ</td><td className="py-2 font-semibold">{fmtDate(view.voucher_date)}</td></tr>
              <tr><td className="py-2 text-brand-400">{view.voucher_type === 'receipt' ? 'استلمنا من' : 'صرفنا إلى'}</td><td className="py-2 font-semibold">{partyName(view)}</td></tr>
              <tr><td className="py-2 text-brand-400">المبلغ</td><td className="py-2 text-lg font-bold">{view.amount_fc != null ? <>{fmtFc(view.amount_fc, byCode(view.currency_code)?.symbol ?? view.currency_code, byCode(view.currency_code)?.decimals)} <span className="text-xs font-normal text-brand-400">(سعر {Number(view.exchange_rate)} = {fmtMoney(view.amount)})</span></> : fmtMoney(view.amount)}</td></tr>
              <tr><td className="py-2 text-brand-400">طريقة الدفع</td><td className="py-2">{view.method?.name}</td></tr>
              {view.cc?.name && <tr><td className="py-2 text-brand-400">مركز التكلفة</td><td className="py-2">{view.cc.name}</td></tr>}
              {view.ref_no && <tr><td className="py-2 text-brand-400">المرجع</td><td className="py-2">{view.ref_no}</td></tr>}
              <tr><td className="py-2 text-brand-400">البيان</td><td className="py-2">{view.description ?? '—'}</td></tr>
              <tr><td className="py-2 text-brand-400">الفرع</td><td className="py-2">{view.branch?.name}</td></tr>
              <tr className="print:hidden"><td className="py-2 text-brand-400">بواسطة</td><td className="py-2">{who(view.created_by)}</td></tr>
              {view.status === 'cancelled' && <tr><td className="py-2 text-brand-400">الحالة</td><td className="py-2 font-bold text-red-600">ملغى</td></tr>}
            </tbody></table>
            <div className="grid grid-cols-2 gap-6 pt-8 text-center text-xs text-brand-400"><div className="border-t border-cream-400 pt-2">المستلم</div><div className="border-t border-cream-400 pt-2">المحاسب</div></div>
          </div>
        )}
      </Modal>
    </>
  )
}
