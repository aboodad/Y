import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Check, Pencil, Plus, Trash2, X } from 'lucide-react'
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
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { LinesEditor, blankLine, lineTotals, linesFromJson, linesPayload, type JLine } from '../components/LinesEditor'
import type { Tone } from '@/lib/status'
import { t } from '@/lib/i18n'

const STATUS: Record<string, [string, Tone]> = { draft: ['بانتظار الاعتماد', 'amber'], posted: ['مُرحّلة', 'green'], rejected: ['مرفوضة', 'red'] }

/** مسودات القيود: المحاسب يُعدّ القيد، والمعتمد يرحّله أو يرفضه (فصل الإعداد عن الاعتماد) */
export default function JournalDraftsPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: main } = useMainWarehouse()
  const [status, setStatus] = useState('draft')
  const [open, setOpen] = useState(false)
  const [editing, setEditing] = useState<any | null>(null)
  const [form, setForm] = useState({ entry_date: toISODate(new Date()), branch_id: '', description: '' })
  const [lines, setLines] = useState<JLine[]>([blankLine(), blankLine()])
  const [busy, setBusy] = useState(false)

  const { data, isLoading } = useQuery({
    queryKey: ['journal-drafts', status],
    queryFn: async () => {
      let q = supabase.from('journal_drafts').select('*, branch:branches(name), entry:journal_entries!posted_entry_id(entry_no)').order('entry_date', { ascending: false }).limit(300)
      if (status) q = q.eq('status', status)
      const { data, error } = await q
      if (error) throw error
      return (data ?? []).map((r: any) => ({ ...r, total: (r.lines ?? []).reduce((s: number, l: any) => s + Number(l.debit || 0), 0) }))
    },
  })

  const openForm = (row?: any) => {
    setEditing(row ?? null)
    setForm({ entry_date: row?.entry_date ?? toISODate(new Date()), branch_id: row?.branch_id ?? main?.id ?? myBranch, description: row?.description ?? '' })
    setLines(row ? linesFromJson(row.lines) : [blankLine(), blankLine()])
    setOpen(true)
  }
  const refresh = () => { qc.invalidateQueries({ queryKey: ['journal-drafts'] }); qc.invalidateQueries({ queryKey: ['journal'] }); qc.invalidateQueries({ queryKey: ['acc-report'] }) }

  const save = async () => {
    const payload = linesPayload(lines)
    if (payload.length < 2) return toast.error('أدخل سطرين على الأقل')
    if (!lineTotals(lines).balanced) return toast.error('القيد غير متوازن')
    setBusy(true)
    const row = { entry_date: form.entry_date, branch_id: form.branch_id || main?.id || myBranch, description: form.description || null, lines: payload }
    const res = editing ? await supabase.from('journal_drafts').update(row).eq('id', editing.id) : await supabase.from('journal_drafts').insert(row)
    setBusy(false)
    if (res.error) return toast.error(errMsg(res.error))
    toast.success('تم حفظ المسودة'); setOpen(false); refresh()
  }
  const post = async (r: any) => {
    if (!(await askConfirm({ title: 'اعتماد وترحيل القيد؟', description: `${r.draft_no} — ${fmtMoney(r.total)}`, confirmLabel: 'اعتماد وترحيل' }))) return
    const { error } = await supabase.rpc('fn_post_journal_draft', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    toast.success('تم ترحيل القيد'); refresh()
  }
  const reject = async (r: any) => {
    const note = window.prompt(t('سبب الرفض (اختياري)')) ?? undefined
    const { error } = await supabase.rpc('fn_reject_journal_draft', { p_id: r.id, p_note: note || null })
    if (error) return toast.error(errMsg(error))
    toast.success('تم رفض المسودة'); refresh()
  }
  const remove = async (r: any) => {
    if (!(await askConfirm({ title: 'حذف المسودة؟', tone: 'danger', hold: true, confirmLabel: 'احذف' }))) return
    const { error } = await supabase.from('journal_drafts').delete().eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    toast.success('تم الحذف'); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'draft_no', header: 'رقم المسودة', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.draft_no}</span> },
    { key: 'entry_date', header: 'التاريخ', render: (r) => fmtDate(r.entry_date) },
    { key: 'description', header: 'البيان', render: (r) => <>{r.description ?? '—'}{r.review_note && <div className="text-xs text-red-600">{r.review_note}</div>}</> },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name },
    { key: 'total', header: 'المبلغ', render: (r) => <b>{fmtMoney(r.total)}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <><StatusBadge map={STATUS} value={r.status} />{r.entry?.entry_no && <span className="ms-1 font-mono text-xs text-brand-400" dir="ltr">{r.entry.entry_no}</span>}</> },
    { key: '_a', header: '', className: 'w-40 text-end', render: (r) => r.status === 'draft' && (
      <div className="flex justify-end gap-1" onClick={(e) => e.stopPropagation()}>
        {can('accounting', 'approve') && <Button size="sm" variant="success" onClick={() => post(r)}><Check className="h-4 w-4" /></Button>}
        {can('accounting', 'approve') && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => reject(r)}><X className="h-4 w-4" /></Button>}
        {can('accounting', 'create') && <Button size="sm" variant="ghost" onClick={() => openForm(r)}><Pencil className="h-4 w-4" /></Button>}
        {can('accounting', 'create') && <Button size="sm" variant="ghost" className="text-red-600" onClick={() => remove(r)}><Trash2 className="h-4 w-4" /></Button>}
      </div>) },
  ]

  return (
    <>
      <PageHeader title="مسودات القيود" subtitle="إعداد القيد ثم اعتماده من صاحب الصلاحية قبل ترحيله للأستاذ"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-44">
            <option value="draft">بانتظار الاعتماد</option><option value="posted">المُرحّلة</option><option value="rejected">المرفوضة</option><option value="">الكل</option>
          </Select>
          {can('accounting', 'create') && <Button onClick={() => openForm()}><Plus className="h-4 w-4" /> مسودة قيد</Button>}
        </>} />
      <DataTable columns={cols} rows={data} loading={isLoading} />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title={editing ? `تعديل ${editing.draft_no}` : 'مسودة قيد جديدة'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} disabled={!lineTotals(lines).balanced} onClick={save}>حفظ المسودة</Button></>}>
        <div className="mb-4 grid gap-3 sm:grid-cols-3">
          <Field label="التاريخ"><Input type="date" value={form.entry_date} onChange={(e) => setForm({ ...form, entry_date: e.target.value })} /></Field>
          <Field label="الفرع"><BranchSelect value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v })} /></Field>
          <Field label="البيان"><Input value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></Field>
        </div>
        <LinesEditor lines={lines} onChange={setLines} />
      </Modal>
    </>
  )
}
