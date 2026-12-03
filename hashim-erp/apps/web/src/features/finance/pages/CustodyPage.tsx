import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, CheckCheck, Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { CUSTODY_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { PartySelect } from '@/components/shared/PartySelect'
import { StatCard } from '@/components/shared/StatCard'
import { Attachments } from '@/components/shared/Attachments'
import { AccountLines, acctLinesPayload, acctLinesTotals, blankAcctLine, type AcctLine } from '@/components/shared/AccountLines'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'

/** العُهد: صرف مبلغ لموظف لمصروفات (مشتريات صغيرة، سفر...) ثم تسويتها بالفواتير ورد الباقي */
export default function CustodyPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const { data: methods } = usePaymentMethods()
  const [status, setStatus] = useState('open')
  const [issueOpen, setIssueOpen] = useState(false)
  const [settleFor, setSettleFor] = useState<any | null>(null)
  const [view, setView] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const [iss, setIss] = useState({ employee_id: '', amount: '', payment_method_id: '', issue_date: toISODate(new Date()), purpose: '' })
  const [lines, setLines] = useState<AcctLine[]>([blankAcctLine()])
  const [ret, setRet] = useState({ returned_amount: '', return_method_id: '', settle_date: toISODate(new Date()), note: '' })

  const { data, isLoading } = useQuery({
    queryKey: ['custodies', status],
    queryFn: async () => {
      let q = supabase.from('custodies').select('*, employee:employees(full_name), branch:branches(name), method:payment_methods(name), setts:custody_settlements(*, lines:custody_settlement_lines(*, account:accounts(code,name)))')
        .order('issue_date', { ascending: false }).limit(500)
      if (status !== 'all') q = q.eq('status', status)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const left = (c: any) => Number(c.amount) - Number(c.settled_amount) - Number(c.returned_amount)

  const issue = async () => {
    if (!iss.employee_id || !(Number(iss.amount) > 0) || !iss.payment_method_id) return toast.error('اختر الموظف والمبلغ وطريقة الصرف')
    setBusy(true)
    const { error } = await supabase.rpc('fn_issue_custody', { p: { ...iss, amount: Number(iss.amount) } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم صرف العهدة'); setIssueOpen(false)
    ;['custodies', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const settle = async () => {
    const payload = acctLinesPayload(lines, false)
    const r = Number(ret.returned_amount) || 0
    if (!payload.length && r <= 0) return toast.error('أدخل المصروفات أو المبلغ المردود')
    if (r > 0 && !ret.return_method_id) return toast.error('اختر الصندوق المستلم للمبلغ المردود')
    setBusy(true)
    const { data: res, error } = await supabase.rpc('fn_settle_custody', { p: { custody_id: settleFor.id, lines: payload, returned_amount: r,
      return_method_id: ret.return_method_id || null, settle_date: ret.settle_date, note: ret.note || null } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(Number((res as any)?.remaining) > 0 ? `تمت التسوية — المتبقي ${fmtMoney((res as any).remaining)}` : 'تمت تسوية العهدة بالكامل'); setSettleFor(null)
    ;['custodies', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (c: any) => {
    if (!(await askConfirm({ title: `إلغاء العهدة ${c.custody_no}؟`, description: 'متاح فقط قبل أي تسوية. يُعكس قيد الصرف ويعود المبلغ للصندوق.', confirmLabel: 'إلغاء العهدة', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_custody', { p_id: c.id })
    if (error) return toast.error(errMsg(error))
    setView(null); qc.invalidateQueries({ queryKey: ['custodies'] })
  }

  const exp = acctLinesTotals(lines).sub
  const cols: Column<any>[] = [
    { key: 'custody_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.custody_no}</span> },
    { key: 'issue_date', header: 'التاريخ', render: (r) => fmtDate(r.issue_date) },
    { key: 'employee', header: 'الموظف', render: (r) => <b>{r.employee?.full_name}</b> },
    { key: 'purpose', header: 'الغرض', render: (r) => r.purpose ?? '—' },
    { key: 'amount', header: 'المبلغ', render: (r) => fmtMoney(r.amount) },
    { key: 'settled', header: 'المصروف', render: (r) => fmtMoney(r.settled_amount) },
    { key: 'left', header: 'المتبقي', render: (r) => <b className={left(r) > 0 ? 'text-amber-700' : ''}>{fmtMoney(left(r))}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={CUSTODY_STATUS} value={r.status} /> },
    { key: '_a', header: '', render: (r) => r.status === 'open' && can('custody', 'approve') && (
      <Button size="sm" variant="secondary" onClick={(e) => { e.stopPropagation(); setLines([blankAcctLine()]); setRet({ returned_amount: '', return_method_id: r.payment_method_id, settle_date: toISODate(new Date()), note: '' }); setSettleFor(r) }}>
        <CheckCheck className="h-4 w-4" /> تسوية</Button>) },
  ]

  return (
    <>
      <PageHeader title="العُهد" subtitle="صرف مبلغ لموظف تحت التسوية، ثم تسويته بالمصروفات الفعلية ورد الباقي للصندوق"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-36">
            <option value="open">المفتوحة</option><option value="settled">المُسوّاة</option><option value="all">الكل</option></Select>
          {can('custody', 'create') && <Button onClick={() => { setIss({ employee_id: '', amount: '', payment_method_id: methods?.find((m) => m.is_cash)?.id ?? '', issue_date: toISODate(new Date()), purpose: '' }); setIssueOpen(true) }}><Plus className="h-4 w-4" /> صرف عهدة</Button>}
        </>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="عُهد غير مُسوّاة" value={fmtMoney((data ?? []).filter((c: any) => c.status === 'open').reduce((s: number, c: any) => s + left(c), 0))} tone="gold" />
        <StatCard label="عدد العُهد المفتوحة" value={String((data ?? []).filter((c: any) => c.status === 'open').length)} />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد عُهد" />

      <Modal open={issueOpen} onClose={() => setIssueOpen(false)} title="صرف عهدة"
        footer={<><Button variant="secondary" onClick={() => setIssueOpen(false)}>إلغاء</Button><Button loading={busy} onClick={issue}>صرف</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="الموظف" className="sm:col-span-2"><PartySelect type="employee" value={iss.employee_id} onChange={(v) => setIss((s) => ({ ...s, employee_id: v }))} /></Field>
          <Field label="المبلغ"><Input type="number" min={0} step="any" value={iss.amount} onChange={(e) => setIss((s) => ({ ...s, amount: e.target.value }))} /></Field>
          <Field label="من"><Select value={iss.payment_method_id} onChange={(e) => setIss((s) => ({ ...s, payment_method_id: e.target.value }))}>
            <option value="">— اختر —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="التاريخ"><Input type="date" value={iss.issue_date} onChange={(e) => setIss((s) => ({ ...s, issue_date: e.target.value }))} /></Field>
          <Field label="الغرض"><Input value={iss.purpose} onChange={(e) => setIss((s) => ({ ...s, purpose: e.target.value }))} /></Field>
        </div>
      </Modal>

      <Modal open={!!settleFor} onClose={() => setSettleFor(null)} size="lg" title={`تسوية العهدة ${settleFor?.custody_no ?? ''} — المتبقي ${settleFor ? fmtMoney(left(settleFor)) : ''}`}
        footer={<><Button variant="secondary" onClick={() => setSettleFor(null)}>إلغاء</Button><Button loading={busy} onClick={settle}>ترحيل التسوية</Button></>}>
        <div className="mb-2 text-sm font-semibold text-brand-700">المصروفات الفعلية</div>
        <AccountLines lines={lines} onChange={setLines} showTax={false} />
        <div className="mt-4 grid gap-4 sm:grid-cols-2">
          <Field label="المبلغ المردود نقداً"><Input type="number" min={0} step="any" value={ret.returned_amount} onChange={(e) => setRet((s) => ({ ...s, returned_amount: e.target.value }))} />
            {settleFor && <button className="mt-1 text-xs text-brand-500 underline" onClick={() => setRet((s) => ({ ...s, returned_amount: String(Math.max(left(settleFor) - exp, 0).toFixed(3)) }))}>رد كامل الباقي</button>}</Field>
          <Field label="إلى الصندوق"><Select value={ret.return_method_id} onChange={(e) => setRet((s) => ({ ...s, return_method_id: e.target.value }))}>
            <option value="">— اختر —</option>{(methods ?? []).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="التاريخ"><Input type="date" value={ret.settle_date} onChange={(e) => setRet((s) => ({ ...s, settle_date: e.target.value }))} /></Field>
          <Field label="ملاحظة"><Textarea value={ret.note} onChange={(e) => setRet((s) => ({ ...s, note: e.target.value }))} /></Field>
        </div>
        {settleFor && <div className="mt-3 rounded-xl bg-cream-100 p-3 text-sm">مصروفات {fmtMoney(exp)} + مردود {fmtMoney(Number(ret.returned_amount) || 0)} = <b>{fmtMoney(exp + (Number(ret.returned_amount) || 0))}</b> من أصل {fmtMoney(left(settleFor))}</div>}
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`العهدة ${view?.custody_no ?? ''} — ${view?.employee?.full_name ?? ''}`}
        footer={view?.status === 'open' && Number(view?.settled_amount) === 0 && Number(view?.returned_amount) === 0 && can('custody', 'cancel')
          ? <Button variant="danger" onClick={() => cancel(view)}><Ban className="h-4 w-4" /> إلغاء العهدة</Button> : undefined}>
        {view && (
          <div className="space-y-3 text-sm">
            <div>المبلغ {fmtMoney(view.amount)} — صُرف من {view.method?.name} في {fmtDate(view.issue_date)}</div>
            {(view.setts ?? []).map((s: any) => (
              <div key={s.id} className="rounded-xl border border-cream-300 p-2">
                <div className="mb-1 font-semibold">تسوية {fmtDate(s.settle_date)} — مصروفات {fmtMoney(s.expenses_total)}، مردود {fmtMoney(s.returned_amount)}</div>
                <ul className="text-xs text-brand-500">{(s.lines ?? []).map((l: any) => <li key={l.id}>{l.account?.name}: {fmtMoney(l.amount)} {l.description ? `— ${l.description}` : ''}</li>)}</ul>
              </div>
            ))}
            {!view.setts?.length && <div className="text-brand-300">لا توجد تسويات بعد</div>}
            <Attachments entityType="custodies" entityId={view.id} readOnly={!can('custody', 'create')} />
          </div>
        )}
      </Modal>
    </>
  )
}
