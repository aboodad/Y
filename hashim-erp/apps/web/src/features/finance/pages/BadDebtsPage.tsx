import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { POSTED_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { PartySelect } from '@/components/shared/PartySelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'

const KIND: Record<string, string> = { provision: 'تكوين مخصص', release: 'رد مخصص (لم يعد مطلوباً)', write_off: 'شطب دين معدوم' }

/** الديون المعدومة: مخصص الديون المشكوك فيها وشطب الديون غير القابلة للتحصيل */
export default function BadDebtsPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const blank = () => ({ kind: 'write_off', entry_date: toISODate(new Date()), branch_id: myBranch, customer_id: '', amount: '', use_provision: 'true', note: '' })
  const [f, setF] = useState(blank())
  const set = (k: string, v: string) => setF((s) => ({ ...s, [k]: v }))

  const { data, isLoading } = useQuery({
    queryKey: ['bad_debt_entries'],
    queryFn: async () => {
      const { data, error } = await supabase.from('bad_debt_entries').select('*, customer:customers(name), branch:branches(name)')
        .order('entry_date', { ascending: false }).limit(500)
      if (error) throw error
      return data ?? []
    },
  })
  const { data: custBal } = useQuery({
    queryKey: ['customer-balance', f.customer_id], enabled: open && !!f.customer_id,
    queryFn: async () => (await supabase.from('v_customer_balance').select('balance_due,balance_fc,currency_code').eq('customer_id', f.customer_id).maybeSingle()).data,
  })
  const posted = (data ?? []).filter((r: any) => r.status === 'posted')
  const provBalance = posted.reduce((s: number, r: any) => s + (r.kind === 'provision' ? 1 : r.kind === 'release' || (r.kind === 'write_off' && r.use_provision) ? -1 : 0) * Number(r.amount), 0)

  const save = async () => {
    if (!(Number(f.amount) > 0)) return toast.error('أدخل المبلغ')
    if (f.kind === 'write_off' && !f.customer_id) return toast.error('اختر العميل')
    setBusy(true)
    const { error } = await supabase.rpc('fn_create_bad_debt', { p: { ...f, amount: Number(f.amount), use_provision: f.use_provision === 'true', customer_id: f.customer_id || null } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم الترحيل'); setOpen(false)
    ;['bad_debt_entries', 'journal', 'acc-report', 'customer-balance'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancel = async (r: any) => {
    if (!(await askConfirm({ title: `إلغاء ${r.entry_no}؟`, confirmLabel: 'إلغاء', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_cancel_bad_debt', { p_id: r.id, p_reason: null })
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['bad_debt_entries'] })
  }

  const cols: Column<any>[] = [
    { key: 'entry_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.entry_no}</span> },
    { key: 'entry_date', header: 'التاريخ', render: (r) => fmtDate(r.entry_date) },
    { key: 'kind', header: 'النوع', render: (r) => KIND[r.kind] },
    { key: 'customer', header: 'العميل', render: (r) => r.customer?.name ?? '—' },
    { key: 'amount', header: 'المبلغ', render: (r) => <b>{fmtMoney(r.amount)}</b> },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note ?? '—' },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={POSTED_STATUS} value={r.status} /> },
    ...(can('bad_debts', 'cancel') ? [{ key: '_c', header: '', render: (r: any) => r.status === 'posted' && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => cancel(r)}><Ban className="h-4 w-4" /></Button> }] : []),
  ]

  return (
    <>
      <PageHeader title="الديون المعدومة والمشكوك فيها" subtitle="تكوين مخصص للديون المتأخرة، وشطب الدين الذي ثبت عدم تحصيله من ذمة العميل"
        actions={can('bad_debts', 'create') && <Button onClick={() => { setF(blank()); setOpen(true) }}><Plus className="h-4 w-4" /> قيد جديد</Button>} />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="رصيد المخصص الحالي" value={fmtMoney(provBalance)} tone="gold" />
        <StatCard label="إجمالي المشطوب" value={fmtMoney(posted.filter((r: any) => r.kind === 'write_off').reduce((s: number, r: any) => s + Number(r.amount), 0))} tone="red" />
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} empty="لا توجد قيود" />

      <Modal open={open} onClose={() => setOpen(false)} title="قيد ديون معدومة"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>ترحيل</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="النوع" className="sm:col-span-2"><Select value={f.kind} onChange={(e) => set('kind', e.target.value)}>
            {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</Select></Field>
          {f.kind === 'write_off' && <Field label="العميل" className="sm:col-span-2" hint={custBal ? `الرصيد المستحق: ${fmtMoney(custBal.balance_due)}${custBal.balance_fc != null ? ` (${custBal.balance_fc} ${custBal.currency_code})` : ''}` : undefined}>
            <PartySelect type="customer" value={f.customer_id} onChange={(v) => set('customer_id', v)} /></Field>}
          <Field label={f.kind === 'write_off' && custBal?.balance_fc != null ? `المبلغ (${custBal.currency_code})` : 'المبلغ'}><Input type="number" min={0} step="any" value={f.amount} onChange={(e) => set('amount', e.target.value)} /></Field>
          <Field label="التاريخ"><Input type="date" value={f.entry_date} onChange={(e) => set('entry_date', e.target.value)} /></Field>
          <Field label="الفرع"><BranchSelect value={f.branch_id} onChange={(v) => set('branch_id', v)} /></Field>
          {f.kind === 'write_off' && <Field label="يُحمَّل على"><Select value={f.use_provision} onChange={(e) => set('use_provision', e.target.value)}>
            <option value="true">المخصص المكوَّن سابقاً</option><option value="false">مصروف مباشر</option></Select></Field>}
          <Field label="ملاحظة" className="sm:col-span-2"><Textarea value={f.note} onChange={(e) => set('note', e.target.value)} /></Field>
        </div>
      </Modal>
    </>
  )
}
