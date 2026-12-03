import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, CheckCircle2, Plus, Undo2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { usePaymentMethods } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { PartySelect } from '@/components/shared/PartySelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge, StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import type { Tone } from '@/lib/status'

const STATUS: Record<string, [string, Tone]> = { pending: ['قيد التحصيل', 'amber'], collected: ['تم الصرف/التحصيل', 'green'], bounced: ['مرتد', 'red'], cancelled: ['ملغى', 'gray'] }

/** الشيكات الواردة (من العملاء) والصادرة (للموردين): تسجيل، تحصيل/صرف من البنك، ارتداد، إلغاء */
export default function ChequesPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: methods } = usePaymentMethods()
  const [dir, setDir] = useState<'in' | 'out'>('in')
  const [status, setStatus] = useState('pending')
  const [branch, setBranch] = useState('')
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [settle, setSettle] = useState<any | null>(null)
  const [sf, setSf] = useState({ method: '', date: toISODate(new Date()) })
  const blank = () => ({ cheque_no: '', bank_name: '', cheque_date: toISODate(new Date()), due_date: toISODate(new Date()), amount: '', branch_id: myBranch,
    party_type: dir === 'in' ? 'customer' : 'supplier', customer_id: '', supplier_id: '', counter_account_id: '', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))
  const today = toISODate(new Date())

  const { data, isLoading } = useQuery({
    queryKey: ['cheques', dir, status, branch],
    queryFn: async () => {
      let q = supabase.from('cheques').select('*, branch:branches(name), customer:customers(name), supplier:suppliers(name), account:accounts!counter_account_id(code,name), bank:payment_methods!bank_method_id(name)')
        .eq('direction', dir).order('due_date').limit(500)
      if (status) q = q.eq('status', status)
      if (branch) q = q.eq('branch_id', branch)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const pending = (data ?? []).filter((r: any) => r.status === 'pending')
  const overdue = pending.filter((r: any) => r.due_date <= today)
  const partyName = (r: any) => r.customer?.name ?? r.supplier?.name ?? (r.account ? `${r.account.code} — ${r.account.name}` : '—')
  const refresh = () => ['cheques', 'journal', 'acc-report'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))

  const save = async () => {
    const amount = Number(f.amount)
    if (!f.cheque_no.trim() || !(amount > 0) || !f.due_date) return toast.error('أدخل رقم الشيك والمبلغ وتاريخ الاستحقاق')
    const p: Record<string, unknown> = { ...f, amount, direction: dir }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    setBusy(true)
    const { error } = await supabase.rpc('fn_register_cheque', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم تسجيل الشيك'); setOpen(false); refresh()
  }
  const collect = async () => {
    if (!sf.method) return toast.error('اختر الحساب البنكي')
    const { error } = await supabase.rpc('fn_settle_cheque', { p_id: settle.id, p_status: 'collected', p_method: sf.method, p_date: sf.date })
    if (error) return toast.error(errMsg(error))
    toast.success(dir === 'in' ? 'تم تحصيل الشيك' : 'تم صرف الشيك'); setSettle(null); refresh()
  }
  const reverse = async (r: any, st: 'bounced' | 'cancelled') => {
    if (!(await askConfirm({ title: st === 'bounced' ? 'تسجيل ارتداد الشيك؟' : 'إلغاء الشيك؟', description: 'يُعكس قيد تسجيل الشيك ويعود الرصيد على الطرف.', confirmLabel: 'تأكيد', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_settle_cheque', { p_id: r.id, p_status: st, p_method: null, p_date: today })
    if (error) return toast.error(errMsg(error))
    toast.success('تم'); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'cheque_no', header: 'رقم الشيك', render: (r) => <span className="font-mono" dir="ltr">{r.cheque_no}</span> },
    { key: 'bank_name', header: 'البنك', render: (r) => r.bank_name ?? '—' },
    { key: 'party', header: dir === 'in' ? 'من' : 'إلى', render: (r) => partyName(r) },
    { key: 'due_date', header: 'الاستحقاق', render: (r) => <>{fmtDate(r.due_date)} {r.status === 'pending' && r.due_date <= today && <Badge tone="red">مستحق</Badge>}</> },
    { key: 'amount', header: 'المبلغ', render: (r) => <b>{fmtMoney(r.amount)}</b> },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name },
    { key: 'status', header: 'الحالة', render: (r) => <><StatusBadge map={STATUS} value={r.status} />{r.bank?.name && <span className="ms-1 text-xs text-brand-300">{r.bank.name}</span>}</> },
    { key: '_a', header: '', className: 'w-36 text-end', render: (r) => r.status === 'pending' && can('cheques', 'approve') && (
      <div className="flex justify-end gap-1">
        <Button size="sm" variant="success" onClick={() => { setSettle(r); setSf({ method: '', date: today }) }}><CheckCircle2 className="h-4 w-4" /></Button>
        <Button size="sm" variant="ghost" className="text-red-600" onClick={() => reverse(r, 'bounced')}><Undo2 className="h-4 w-4" /></Button>
        <Button size="sm" variant="ghost" onClick={() => reverse(r, 'cancelled')}><Ban className="h-4 w-4" /></Button>
      </div>) },
  ]

  return (
    <>
      <PageHeader title="الشيكات" subtitle="الشيك الوارد يخفّض ذمة العميل فور استلامه، ويدخل البنك عند تحصيله"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-40">
            <option value="pending">قيد التحصيل</option><option value="collected">تم الصرف/التحصيل</option><option value="bounced">المرتدة</option><option value="cancelled">الملغاة</option><option value="">الكل</option>
          </Select>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('cheques', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> {dir === 'in' ? 'شيك وارد' : 'شيك صادر'}</Button>}
        </>} />
      <Tabs tabs={[['in', 'الشيكات الواردة'], ['out', 'الشيكات الصادرة']] as const} value={dir} onChange={setDir} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="قيد التحصيل (المعروض)" value={fmtMoney(pending.reduce((s: number, r: any) => s + Number(r.amount), 0))} tone="gold" />
        <StatCard label="مستحقة اليوم أو متأخرة" value={fmtMoney(overdue.reduce((s: number, r: any) => s + Number(r.amount), 0))} tone="red" sub={`${overdue.length} شيك`} />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} />

      <Modal open={open} onClose={() => setOpen(false)} size="lg" title={dir === 'in' ? 'تسجيل شيك وارد' : 'تسجيل شيك صادر'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>تسجيل</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="رقم الشيك *"><Input dir="ltr" value={f.cheque_no} onChange={(e) => set('cheque_no', e.target.value)} /></Field>
          <Field label="البنك المسحوب عليه"><Input value={f.bank_name} onChange={(e) => set('bank_name', e.target.value)} /></Field>
          <Field label="تاريخ الاستلام/الإصدار"><Input type="date" value={f.cheque_date} onChange={(e) => set('cheque_date', e.target.value)} /></Field>
          <Field label="تاريخ الاستحقاق *"><Input type="date" value={f.due_date} onChange={(e) => set('due_date', e.target.value)} /></Field>
          <Field label="المبلغ *"><Input type="number" min={0} step="any" value={f.amount} onChange={(e) => set('amount', e.target.value)} /></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          <Field label={dir === 'in' ? 'مستلَم من' : 'صادر إلى'}>
            <Select value={f.party_type} onChange={(e) => set('party_type', e.target.value)}>
              {dir === 'in' ? <option value="customer">عميل</option> : <option value="supplier">مورد</option>}<option value="account">حساب عام</option>
            </Select>
          </Field>
          {f.party_type === 'customer' && <Field label="العميل"><PartySelect type="customer" value={f.customer_id} onChange={(v) => set('customer_id', v)} /></Field>}
          {f.party_type === 'supplier' && <Field label="المورد"><PartySelect type="supplier" value={f.supplier_id} onChange={(v) => set('supplier_id', v)} /></Field>}
          {f.party_type === 'account' && <Field label="الحساب"><AccountSelect value={f.counter_account_id} onChange={(v) => set('counter_account_id', v)} /></Field>}
          <Field label="ملاحظات" className="sm:col-span-2"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
      </Modal>

      <Modal open={!!settle} onClose={() => setSettle(null)} size="sm" title={dir === 'in' ? `تحصيل الشيك ${settle?.cheque_no ?? ''}` : `صرف الشيك ${settle?.cheque_no ?? ''}`}
        footer={<><Button variant="secondary" onClick={() => setSettle(null)}>إلغاء</Button><Button onClick={collect}>تأكيد</Button></>}>
        <div className="space-y-4">
          <p className="text-sm">المبلغ: <b>{fmtMoney(settle?.amount)}</b></p>
          <Field label="الحساب البنكي"><Select value={sf.method} onChange={(e) => setSf({ ...sf, method: e.target.value })}>
            <option value="">— اختر —</option>{(methods ?? []).map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          <Field label="التاريخ"><Input type="date" value={sf.date} onChange={(e) => setSf({ ...sf, date: e.target.value })} /></Field>
        </div>
      </Modal>
    </>
  )
}
