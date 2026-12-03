import { useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Clock, LogIn, LogOut, Pencil } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { toISODate } from '@/lib/formatters'
import { ATTENDANCE_STATUS } from '@/lib/status'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge, StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { LOCALE } from '@/lib/i18n'

const hhmm = (d?: string | null) => (d ? new Date(d).toLocaleTimeString(LOCALE, { hour: '2-digit', minute: '2-digit' }) : '—')

/** الحضور والانصراف: تسجيل ذاتي للموظف بضغطة، وكشف يومي للمدير مع التعديل اليدوي */
export default function AttendancePage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const employeeId = useAuth((s) => s.profile?.employee_id)
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [day, setDay] = useState(toISODate(new Date()))
  const [branch, setBranch] = useState(seesAllBranches ? '' : myBranch)
  const [edit, setEdit] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const manager = can('attendance', 'view')

  const { data: mine } = useQuery({
    queryKey: ['attendance', 'mine', employeeId],
    enabled: !!employeeId,
    queryFn: async () => (await supabase.from('attendance').select('*').eq('employee_id', employeeId!).order('work_date', { ascending: false }).limit(31)).data ?? [],
  })
  const today = (mine ?? []).find((a: any) => a.work_date === toISODate(new Date()))

  const { data: emps } = useQuery({
    queryKey: ['attendance-emps', branch], enabled: manager,
    queryFn: async () => {
      let q = supabase.from('employees').select('id,full_name,branch_id,branch:branches!branch_id(name)').eq('status', 'active').order('full_name')
      if (branch) q = q.eq('branch_id', branch)
      return (await q).data ?? []
    },
  })
  const { data: dayRows, isLoading } = useQuery({
    queryKey: ['attendance', 'day', day, branch], enabled: manager,
    queryFn: async () => (await supabase.from('attendance').select('*').eq('work_date', day)).data ?? [],
  })
  const sheet = useMemo(() => (emps ?? []).map((e: any) => ({ ...e, att: (dayRows ?? []).find((a: any) => a.employee_id === e.id) })), [emps, dayRows])

  const punch = async () => {
    setBusy(true)
    const { data, error } = await supabase.rpc('fn_attendance_punch')
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    const r = data as any
    toast.success(r.action === 'check_in' ? (r.late_minutes ? `تم تسجيل الحضور — تأخير ${r.late_minutes} دقيقة` : 'تم تسجيل الحضور') : `تم تسجيل الانصراف — ${Math.floor(r.worked_minutes / 60)} س ${r.worked_minutes % 60} د`)
    qc.invalidateQueries({ queryKey: ['attendance'] })
  }
  const saveEdit = async () => {
    setBusy(true)
    const toTs = (t: string) => (t ? new Date(`${day}T${t}`).toISOString() : null)
    const { error } = await supabase.rpc('fn_save_attendance', { p: { employee_id: edit.id, work_date: day, status: edit.status,
      check_in: toTs(edit.in), check_out: toTs(edit.out), late_minutes: Number(edit.late) || 0, note: edit.note || null } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم الحفظ'); setEdit(null); qc.invalidateQueries({ queryKey: ['attendance'] })
  }
  const tm = (d?: string | null) => (d ? new Date(d).toTimeString().slice(0, 5) : '')

  const counts = (st: string) => sheet.filter((r: any) => (r.att?.status ?? 'none') === st).length
  const cols: Column<any>[] = [
    { key: 'full_name', header: 'الموظف', render: (r) => <b>{r.full_name}</b> },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name },
    { key: 'in', header: 'الحضور', render: (r) => hhmm(r.att?.check_in) },
    { key: 'out', header: 'الانصراف', render: (r) => hhmm(r.att?.check_out) },
    { key: 'late', header: 'التأخير', render: (r) => (r.att?.late_minutes ? `${r.att.late_minutes} د` : '—') },
    { key: 'status', header: 'الحالة', render: (r) => (r.att ? <StatusBadge map={ATTENDANCE_STATUS} value={r.att.status} /> : <Badge tone="gray">لم يُسجَّل</Badge>) },
    ...(can('attendance', 'update') ? [{ key: '_e', header: '', render: (r: any) => <Button size="sm" variant="ghost" onClick={() => setEdit({ id: r.id, name: r.full_name, status: r.att?.status ?? 'absent', in: tm(r.att?.check_in), out: tm(r.att?.check_out), late: r.att?.late_minutes ?? '', note: r.att?.note ?? '' })}><Pencil className="h-4 w-4" /></Button> }] : []),
  ]

  return (
    <>
      <PageHeader title="الحضور والانصراف" subtitle="الغياب والإجازات بدون راتب تُخصم تلقائياً من شاشة الرواتب (زر «خصم الغياب»)" />
      {employeeId && (
        <div className="card mb-5 flex flex-wrap items-center justify-between gap-4 p-4">
          <div className="flex items-center gap-3"><Clock className="h-8 w-8 text-brand-400" />
            <div><div className="font-bold text-brand-800">اليوم</div>
              <div className="text-sm text-brand-400">حضور: {hhmm(today?.check_in)} — انصراف: {hhmm(today?.check_out)}</div></div></div>
          {!today?.check_out && <Button size="lg" variant={today?.check_in ? 'secondary' : 'success'} loading={busy} onClick={punch}>
            {today?.check_in ? <><LogOut className="h-5 w-5" /> تسجيل الانصراف</> : <><LogIn className="h-5 w-5" /> تسجيل الحضور</>}</Button>}
        </div>
      )}
      {manager && <>
        <div className="mb-4 flex flex-wrap items-center gap-2">
          <Input type="date" value={day} onChange={(e) => setDay(e.target.value)} className="w-44" />
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
        </div>
        <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-5">
          <StatCard label="حاضر" value={String(counts('present'))} tone="green" />
          <StatCard label="متأخر" value={String(counts('late'))} tone="gold" />
          <StatCard label="غائب" value={String(counts('absent'))} tone="red" />
          <StatCard label="إجازة" value={String(counts('leave'))} tone="blue" />
          <StatCard label="لم يُسجَّل" value={String(counts('none'))} />
        </div>
        <DataTable columns={cols} rows={sheet} loading={isLoading} empty="لا يوجد موظفون" />
      </>}
      {!manager && !employeeId && <div className="card p-8 text-center text-brand-400">حسابك غير مرتبط بموظف</div>}

      <Modal open={!!edit} onClose={() => setEdit(null)} title={`حضور ${edit?.name ?? ''} — ${day}`}
        footer={<><Button variant="secondary" onClick={() => setEdit(null)}>إلغاء</Button><Button loading={busy} onClick={saveEdit}>حفظ</Button></>}>
        {edit && <div className="grid gap-4 sm:grid-cols-2">
          <Field label="الحالة"><Select value={edit.status} onChange={(e) => setEdit({ ...edit, status: e.target.value })}>
            {Object.entries(ATTENDANCE_STATUS).map(([k, [l]]) => <option key={k} value={k}>{l}</option>)}</Select></Field>
          <Field label="دقائق التأخير"><Input type="number" min={0} value={edit.late} onChange={(e) => setEdit({ ...edit, late: e.target.value })} /></Field>
          <Field label="الحضور"><Input type="time" value={edit.in} onChange={(e) => setEdit({ ...edit, in: e.target.value })} /></Field>
          <Field label="الانصراف"><Input type="time" value={edit.out} onChange={(e) => setEdit({ ...edit, out: e.target.value })} /></Field>
          <Field label="ملاحظة" className="sm:col-span-2"><Textarea value={edit.note} onChange={(e) => setEdit({ ...edit, note: e.target.value })} /></Field>
        </div>}
      </Modal>
    </>
  )
}
