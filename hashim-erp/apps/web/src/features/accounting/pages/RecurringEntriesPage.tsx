import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Pencil, Play, Plus, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { useMainWarehouse } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { LinesEditor, blankLine, lineTotals, linesFromJson, linesPayload, type JLine } from '../components/LinesEditor'

const FREQ: Record<string, string> = { monthly: 'شهري', quarterly: 'ربع سنوي', yearly: 'سنوي' }

/** القيود الدورية: إيجار، اشتراكات، استهلاك مصروف مقدم... تُرحَّل عند حلول موعدها بضغطة واحدة */
export default function RecurringEntriesPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: main } = useMainWarehouse()
  const [open, setOpen] = useState(false)
  const [editing, setEditing] = useState<any | null>(null)
  const [form, setForm] = useState({ name: '', frequency: 'monthly', next_date: toISODate(new Date()), end_date: '', branch_id: '', description: '', is_active: true })
  const [lines, setLines] = useState<JLine[]>([blankLine(), blankLine()])
  const [busy, setBusy] = useState(false)
  const today = toISODate(new Date())

  const { data, isLoading } = useQuery({
    queryKey: ['recurring-entries'],
    queryFn: async () => {
      const { data, error } = await supabase.from('recurring_entries').select('*, branch:branches(name)').order('next_date')
      if (error) throw error
      return (data ?? []).map((r: any) => ({ ...r, total: (r.lines ?? []).reduce((s: number, l: any) => s + Number(l.debit || 0), 0) }))
    },
  })
  const due = (data ?? []).filter((r: any) => r.is_active && r.next_date <= today && (!r.end_date || r.next_date <= r.end_date)).length

  const openForm = (row?: any) => {
    setEditing(row ?? null)
    setForm({ name: row?.name ?? '', frequency: row?.frequency ?? 'monthly', next_date: row?.next_date ?? today, end_date: row?.end_date ?? '',
      branch_id: row?.branch_id ?? main?.id ?? myBranch, description: row?.description ?? '', is_active: row?.is_active ?? true })
    setLines(row ? linesFromJson(row.lines) : [blankLine(), blankLine()])
    setOpen(true)
  }
  const refresh = () => { qc.invalidateQueries({ queryKey: ['recurring-entries'] }); qc.invalidateQueries({ queryKey: ['journal'] }); qc.invalidateQueries({ queryKey: ['acc-report'] }) }

  const save = async () => {
    const payload = linesPayload(lines)
    if (!form.name.trim()) return toast.error('أدخل اسم القيد الدوري')
    if (payload.length < 2 || !lineTotals(lines).balanced) return toast.error('القيد غير متوازن')
    setBusy(true)
    const row = { name: form.name.trim(), frequency: form.frequency, next_date: form.next_date, end_date: form.end_date || null,
      branch_id: form.branch_id || main?.id || myBranch, description: form.description || null, is_active: form.is_active, lines: payload }
    const res = editing ? await supabase.from('recurring_entries').update(row).eq('id', editing.id) : await supabase.from('recurring_entries').insert(row)
    setBusy(false)
    if (res.error) return toast.error(errMsg(res.error))
    toast.success('تم الحفظ'); setOpen(false); refresh()
  }
  const run = async () => {
    const { data: n, error } = await supabase.rpc('fn_run_recurring_entries', { p_upto: today })
    if (error) return toast.error(errMsg(error))
    toast.success(n ? `تم ترحيل ${n} قيد` : 'لا توجد قيود مستحقة'); refresh()
  }
  const remove = async (r: any) => {
    if (!(await askConfirm({ title: 'حذف القيد الدوري؟', tone: 'danger', hold: true, confirmLabel: 'احذف' }))) return
    const { error } = await supabase.from('recurring_entries').delete().eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    toast.success('تم الحذف'); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'name', header: 'القيد', render: (r) => <b>{r.name}</b> },
    { key: 'frequency', header: 'التكرار', render: (r) => FREQ[r.frequency] },
    { key: 'next_date', header: 'الموعد القادم', render: (r) => <>{fmtDate(r.next_date)} {r.is_active && r.next_date <= today && <Badge tone="amber">مستحق</Badge>}</> },
    { key: 'end_date', header: 'ينتهي', render: (r) => (r.end_date ? fmtDate(r.end_date) : '—') },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name },
    { key: 'total', header: 'المبلغ', render: (r) => fmtMoney(r.total) },
    { key: 'runs_count', header: 'مرات الترحيل', render: (r) => r.runs_count },
    { key: 'is_active', header: 'الحالة', render: (r) => <Badge tone={r.is_active ? 'green' : 'gray'}>{r.is_active ? 'نشط' : 'موقوف'}</Badge> },
    { key: '_a', header: '', className: 'w-24 text-end', render: (r) => (
      <div className="flex justify-end gap-1" onClick={(e) => e.stopPropagation()}>
        {can('accounting', 'update') && <Button size="sm" variant="ghost" onClick={() => openForm(r)}><Pencil className="h-4 w-4" /></Button>}
        {can('accounting', 'delete') && !r.runs_count && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => remove(r)}><Trash2 className="h-4 w-4" /></Button>}
      </div>) },
  ]

  return (
    <>
      <PageHeader title="القيود الدورية" subtitle="قيود تتكرر شهرياً أو ربع سنوياً أو سنوياً وتُرحَّل عند موعدها"
        actions={<>
          {can('accounting', 'create') && <Button variant="gold" onClick={run}><Play className="h-4 w-4" /> ترحيل المستحق{due ? ` (${due})` : ''}</Button>}
          {can('accounting', 'create') && <Button onClick={() => openForm()}><Plus className="h-4 w-4" /> قيد دوري</Button>}
        </>} />
      <DataTable columns={cols} rows={data} loading={isLoading} />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title={editing ? `تعديل: ${editing.name}` : 'قيد دوري جديد'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} disabled={!lineTotals(lines).balanced} onClick={save}>حفظ</Button></>}>
        <div className="mb-4 grid gap-3 sm:grid-cols-3">
          <Field label="اسم القيد *"><Input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
          <Field label="التكرار"><Select value={form.frequency} onChange={(e) => setForm({ ...form, frequency: e.target.value })}>
            {Object.entries(FREQ).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</Select></Field>
          <Field label="الفرع"><BranchSelect value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v })} /></Field>
          <Field label="الموعد القادم"><Input type="date" value={form.next_date} onChange={(e) => setForm({ ...form, next_date: e.target.value })} /></Field>
          <Field label="تاريخ الانتهاء (اختياري)"><Input type="date" value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></Field>
          <Field label="البيان"><Input value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></Field>
        </div>
        <label className="mb-4 flex items-center gap-2 text-sm"><input type="checkbox" className="h-5 w-5 accent-brand-700" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> نشط</label>
        <LinesEditor lines={lines} onChange={setLines} />
      </Modal>
    </>
  )
}
