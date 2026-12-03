import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { useCurrencyInfo, useLatestRates, useSuppliers } from '@/hooks/useLookups'
import { fmtDate, fmtFc, fmtMoney, sumBy, toISODate } from '@/lib/formatters'
import { PAY_STATUS, POSTED_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { Attachments } from '@/components/shared/Attachments'
import { AccountLines, acctLinesPayload, acctLinesTotals, blankAcctLine, type AcctLine } from '@/components/shared/AccountLines'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { handlePendingApproval } from '@/lib/approvals'

/** فواتير الخدمات والمصروفات الآجلة: إيجار، كهرباء، شحن، صيانة... على مورد وتُسدَّد لاحقاً بسند صرف */
export default function SupplierBillsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: suppliers } = useSuppliers()
  const { byCode, isForeign } = useCurrencyInfo()
  const { data: rates } = useLatestRates()
  const [branch, setBranch] = useState('')
  const [status, setStatus] = useState('open')
  const [open, setOpen] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const [h, setH] = useState({ supplier_id: '', branch_id: myBranch, bill_date: toISODate(new Date()), due_date: '', supplier_ref: '', exchange_rate: '', note: '' })
  const [lines, setLines] = useState<AcctLine[]>([blankAcctLine()])

  const { data, isLoading } = useQuery({
    queryKey: ['supplier_bills', branch, status],
    queryFn: async () => {
      let q = supabase.from('supplier_bills').select('*, supplier:suppliers(name), branch:branches(name), lines:supplier_bill_lines(*, account:accounts(code,name))')
        .order('bill_date', { ascending: false }).limit(500)
      if (branch) q = q.eq('branch_id', branch)
      if (status === 'open') q = q.eq('status', 'posted').gt('remaining', 0)
      else if (status === 'cancelled') q = q.eq('status', 'cancelled')
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })

  const sup = suppliers?.find((s: any) => s.id === h.supplier_id)
  const cur = sup?.currency_code ?? null
  const fc = isForeign(cur)
  const curInfo = byCode(cur)
  const totals = acctLinesTotals(lines)

  const openForm = () => {
    setH({ supplier_id: '', branch_id: myBranch, bill_date: toISODate(new Date()), due_date: '', supplier_ref: '', exchange_rate: '', note: '' })
    setLines([blankAcctLine()]); setOpen(true)
  }
  const save = async () => {
    const payload = acctLinesPayload(lines)
    if (!h.supplier_id || !h.branch_id || !payload.length) return toast.error('اختر المورد والفرع وأدخل سطراً واحداً على الأقل')
    setBusy(true)
    const { data: res, error } = await supabase.rpc('fn_create_supplier_bill', { p: {
      ...h, due_date: h.due_date || null, exchange_rate: fc && h.exchange_rate ? Number(h.exchange_rate) : null, lines: payload,
    } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    if (!handlePendingApproval(res)) toast.success(`تم ترحيل الفاتورة ${(res as any)?.bill_no ?? ''}`)
    setOpen(false)
    ;['supplier_bills', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء الفاتورة ${r.bill_no}؟`, description: 'يُعكس قيدها. لا يمكن إلغاء فاتورة عليها دفعات.', confirmLabel: 'إلغاء الفاتورة', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_supplier_bill', { p_id: r.id, p_reason: null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم الإلغاء'); setView(null)
    ;['supplier_bills', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const overdue = (r: any) => r.status === 'posted' && Number(r.remaining) > 0 && r.due_date && r.due_date < toISODate(new Date())
  const cols: Column<any>[] = [
    { key: 'bill_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.bill_no}</span> },
    { key: 'bill_date', header: 'التاريخ', render: (r) => fmtDate(r.bill_date) },
    { key: 'supplier', header: 'المورد', render: (r) => <>{r.supplier?.name}{r.supplier_ref && <span className="text-xs text-brand-300"> ({r.supplier_ref})</span>}</> },
    { key: 'desc', header: 'البنود', render: (r) => <span className="text-xs">{(r.lines ?? []).map((l: any) => l.account?.name).join('، ')}</span> },
    { key: 'total', header: 'الإجمالي', render: (r) => <>{fmtMoney(r.total)}{r.total_fc != null && <div className="text-xs text-brand-400">{fmtFc(r.total_fc, byCode(r.currency_code)?.symbol ?? r.currency_code)}</div>}</> },
    { key: 'remaining', header: 'المتبقي', render: (r) => <b className={Number(r.remaining) > 0 ? 'text-red-600' : ''}>{fmtMoney(r.remaining)}</b> },
    { key: 'due_date', header: 'الاستحقاق', render: (r) => <span className={overdue(r) ? 'font-bold text-red-600' : ''}>{fmtDate(r.due_date)}</span> },
    { key: 'status', header: 'الحالة', render: (r) => r.status === 'cancelled' ? <StatusBadge map={POSTED_STATUS} value="cancelled" /> : <StatusBadge map={PAY_STATUS} value={r.payment_status} /> },
  ]

  return (
    <>
      <PageHeader title="فواتير الخدمات الآجلة" subtitle="مصروفات وخدمات على الموردين (إيجار، شحن، صيانة...) تُرحَّل للذمم وتُسدَّد لاحقاً من سندات الصرف"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-40">
            <option value="open">غير المسددة</option><option value="all">الكل</option><option value="cancelled">الملغاة</option></Select>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('supplier_bills', 'create') && <Button onClick={openForm}><Plus className="h-4 w-4" /> فاتورة خدمات</Button>}
        </>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="إجمالي المتبقي" value={fmtMoney(sumBy((data ?? []).filter((r: any) => r.status === 'posted'), 'remaining'))} tone="red" />
        <StatCard label="متأخرة السداد" value={String((data ?? []).filter(overdue).length)} tone="gold" />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد فواتير" />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title="فاتورة خدمات جديدة"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>ترحيل الفاتورة</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="المورد *"><Select value={h.supplier_id} onChange={(e) => setH((s) => ({ ...s, supplier_id: e.target.value }))}>
            <option value="">— اختر —</option>{(suppliers ?? []).map((s: any) => <option key={s.id} value={s.id}>{s.name}{s.currency_code ? ` (${s.currency_code})` : ''}</option>)}</Select></Field>
          <Field label="الفرع"><BranchSelect value={h.branch_id} onChange={(v) => setH((s) => ({ ...s, branch_id: v }))} /></Field>
          <Field label="تاريخ الفاتورة"><Input type="date" value={h.bill_date} onChange={(e) => setH((s) => ({ ...s, bill_date: e.target.value }))} /></Field>
          <Field label="تاريخ الاستحقاق" hint={sup?.payment_terms_days ? `افتراضياً بعد ${sup.payment_terms_days} يوماً` : 'افتراضياً تاريخ الفاتورة'}>
            <Input type="date" value={h.due_date} onChange={(e) => setH((s) => ({ ...s, due_date: e.target.value }))} /></Field>
          <Field label="رقم فاتورة المورد"><Input value={h.supplier_ref} onChange={(e) => setH((s) => ({ ...s, supplier_ref: e.target.value }))} /></Field>
          {fc && <Field label={`سعر الصرف (${curInfo?.name})`} hint={`آخر سعر: ${rates?.[cur!] ?? '—'} — اتركه فارغاً لاستخدام سعر يوم الفاتورة`}>
            <Input type="number" step="any" dir="ltr" value={h.exchange_rate} onChange={(e) => setH((s) => ({ ...s, exchange_rate: e.target.value }))} /></Field>}
        </div>
        <div className="mt-4"><div className="mb-2 text-sm font-semibold text-brand-700">البنود (حساب المصروف أو الأصل){fc && ` — بعملة المورد ${curInfo?.symbol}`}</div>
          <AccountLines lines={lines} onChange={setLines} /></div>
        <div className="mt-3 space-y-1 rounded-xl bg-cream-100 p-3 text-sm">
          <div className="flex justify-between"><span>قبل الضريبة</span><span>{fc ? fmtFc(totals.sub, curInfo?.symbol ?? '', curInfo?.decimals) : fmtMoney(totals.sub)}</span></div>
          <div className="flex justify-between"><span>الضريبة</span><span>{fc ? fmtFc(totals.tax, curInfo?.symbol ?? '', curInfo?.decimals) : fmtMoney(totals.tax)}</span></div>
          <div className="flex justify-between border-t border-cream-300 pt-1 text-base font-bold"><span>الإجمالي</span><span>{fc ? fmtFc(totals.total, curInfo?.symbol ?? '', curInfo?.decimals) : fmtMoney(totals.total)}</span></div>
          {fc && <div className="text-xs text-brand-400">≈ {fmtMoney(totals.total * (Number(h.exchange_rate) || rates?.[cur!] || 0))}</div>}
        </div>
        <Field label="ملاحظات" className="mt-3"><Textarea value={h.note} onChange={(e) => setH((s) => ({ ...s, note: e.target.value }))} /></Field>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`فاتورة خدمات ${view?.bill_no ?? ''}`}
        footer={view?.status === 'posted' && Number(view?.paid_amount) === 0 && can('supplier_bills', 'cancel')
          ? <Button variant="danger" onClick={() => cancel(view)}><Ban className="h-4 w-4" /> إلغاء الفاتورة</Button> : undefined}>
        {view && (
          <div className="space-y-3 text-sm">
            <div className="grid grid-cols-2 gap-2">
              <div><span className="text-brand-400">المورد: </span><b>{view.supplier?.name}</b></div>
              <div><span className="text-brand-400">الفرع: </span>{view.branch?.name}</div>
              <div><span className="text-brand-400">التاريخ: </span>{fmtDate(view.bill_date)}</div>
              <div><span className="text-brand-400">الاستحقاق: </span>{fmtDate(view.due_date)}</div>
              <div><span className="text-brand-400">المدفوع: </span>{fmtMoney(view.paid_amount)}</div>
              <div><span className="text-brand-400">المتبقي: </span><b>{fmtMoney(view.remaining)}</b></div>
            </div>
            <table className="w-full text-xs"><thead className="bg-cream-100"><tr><th className="p-2 text-start">الحساب</th><th className="p-2 text-start">البيان</th><th className="p-2 text-start">المبلغ</th><th className="p-2 text-start">الضريبة</th></tr></thead>
              <tbody>{(view.lines ?? []).map((l: any) => <tr key={l.id} className="border-t border-cream-200"><td className="p-2">{l.account?.code} — {l.account?.name}</td><td className="p-2">{l.description ?? '—'}</td><td className="p-2">{Number(l.amount).toFixed(3)}</td><td className="p-2">{Number(l.tax_amount).toFixed(3)}</td></tr>)}</tbody></table>
            {view.note && <div className="text-brand-500">{view.note}</div>}
            <Attachments entityType="supplier_bills" entityId={view.id} readOnly={!can('supplier_bills', 'create')} />
          </div>
        )}
      </Modal>
    </>
  )
}
