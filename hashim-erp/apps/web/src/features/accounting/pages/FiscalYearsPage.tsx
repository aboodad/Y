import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Lock, LockOpen, Plus, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useSetting } from '@/hooks/useLookups'
import { fmtDate, fmtDateTime } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input } from '@/components/ui/Field'

/**
 * السنوات المالية: إقفال السنة يصفّر الإيرادات والمصروفات ويرحّل صافي الربح/الخسارة إلى «الأرباح المبقاة»
 * ثم يقفل الفترة فلا تُقبل قيود يدوية أو مستندات مالية بتاريخها. يمكن إعادة فتح آخر سنة مقفلة.
 */
export default function FiscalYearsPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const y = new Date().getFullYear()
  const [open, setOpen] = useState(false)
  const [form, setForm] = useState({ name: String(y), start_date: `${y}-01-01`, end_date: `${y}-12-31` })
  const [busy, setBusy] = useState(false)
  const { data: lock } = useSetting<{ value?: string }>('accounting.lock_date', {})

  const { data, isLoading } = useQuery({
    queryKey: ['fiscal-years'],
    queryFn: async () => {
      const { data, error } = await supabase.from('fiscal_years').select('*, entry:journal_entries!closing_entry_id(entry_no)').order('start_date', { ascending: false })
      if (error) throw error
      return data ?? []
    },
  })
  const refresh = () => { qc.invalidateQueries({ queryKey: ['fiscal-years'] }); qc.invalidateQueries({ queryKey: ['setting', 'accounting.lock_date'] }); qc.invalidateQueries({ queryKey: ['journal'] }); qc.invalidateQueries({ queryKey: ['acc-report'] }) }

  const create = async () => {
    if (!form.name.trim() || form.end_date <= form.start_date) return toast.error('أدخل اسماً وتواريخ صحيحة')
    setBusy(true)
    const { error } = await supabase.from('fiscal_years').insert({ name: form.name.trim(), start_date: form.start_date, end_date: form.end_date })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تمت إضافة السنة المالية'); setOpen(false); refresh()
  }
  const close = async (r: any) => {
    if (!(await askConfirm({ title: `إقفال السنة المالية ${r.name}؟`,
      description: 'سيُنشأ قيد إقفال يصفّر حسابات الإيرادات والمصروفات ويرحّل الصافي إلى الأرباح المبقاة، وتُقفل الفترة حتى ' + fmtDate(r.end_date) + '.',
      confirmLabel: 'إقفال السنة', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_close_fiscal_year', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    toast.success('تم إقفال السنة'); refresh()
  }
  const reopen = async (r: any) => {
    if (!(await askConfirm({ title: `إعادة فتح ${r.name}؟`, description: 'يُعكس قيد الإقفال وتُفتح الفترة من بداية السنة.', confirmLabel: 'إعادة الفتح', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_reopen_fiscal_year', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    toast.success('تمت إعادة فتح السنة'); refresh()
  }
  const remove = async (r: any) => {
    if (!(await askConfirm({ title: 'حذف السنة المالية؟', tone: 'danger', hold: true, confirmLabel: 'احذف' }))) return
    const { error } = await supabase.from('fiscal_years').delete().eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    toast.success('تم الحذف'); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'name', header: 'السنة', render: (r) => <b>{r.name}</b> },
    { key: 'start_date', header: 'من', render: (r) => fmtDate(r.start_date) },
    { key: 'end_date', header: 'إلى', render: (r) => fmtDate(r.end_date) },
    { key: 'status', header: 'الحالة', render: (r) => <Badge tone={r.status === 'closed' ? 'purple' : 'green'}>{r.status === 'closed' ? 'مقفلة' : 'مفتوحة'}</Badge> },
    { key: 'entry', header: 'قيد الإقفال', render: (r) => (r.entry?.entry_no ? <span className="font-mono text-xs" dir="ltr">{r.entry.entry_no}</span> : '—') },
    { key: 'closed_at', header: 'تاريخ الإقفال', render: (r) => (r.closed_at ? fmtDateTime(r.closed_at) : '—') },
    { key: '_a', header: '', className: 'w-44 text-end', render: (r) => can('accounting', 'approve') && (
      <div className="flex justify-end gap-1">
        {r.status === 'open' && <Button size="sm" variant="secondary" onClick={() => close(r)}><Lock className="h-4 w-4" /> إقفال</Button>}
        {r.status === 'closed' && <Button size="sm" variant="ghost" onClick={() => reopen(r)}><LockOpen className="h-4 w-4" /> إعادة فتح</Button>}
        {r.status === 'open' && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => remove(r)}><Trash2 className="h-4 w-4" /></Button>}
      </div>) },
  ]

  return (
    <>
      <PageHeader title="السنوات المالية والإقفال" subtitle={`تاريخ قفل الفترة الحالي: ${lock?.value ? fmtDate(lock.value) : 'غير محدد'}`}
        actions={can('accounting', 'approve') && <Button onClick={() => setOpen(true)}><Plus className="h-4 w-4" /> سنة مالية</Button>} />
      <DataTable columns={cols} rows={data} loading={isLoading} />
      <p className="mt-3 text-xs text-brand-300">الإقفال يتم بالترتيب (الأقدم أولاً)، ويُشترط اعتماد أو رفض كل مسودات القيود داخل السنة. قائمة الدخل لا تتأثر بقيد الإقفال.</p>

      <Modal open={open} onClose={() => setOpen(false)} title="سنة مالية جديدة"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={create}>إضافة</Button></>}>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="الاسم"><Input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
          <Field label="من"><Input type="date" value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></Field>
          <Field label="إلى"><Input type="date" value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></Field>
        </div>
      </Modal>
    </>
  )
}
