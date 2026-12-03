import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Check, Plus, X } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtNum, toISODate } from '@/lib/formatters'
import { LEAVE_STATUS } from '@/lib/status'
import { CrudPage } from '@/components/shared/CrudPage'
import { PageHeader } from '@/components/shared/PageHeader'
import { PartySelect } from '@/components/shared/PartySelect'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge, StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'

/** الإجازات: طلب (الموظف لنفسه أو المدير لموظفيه) ← اعتماد/رفض، مع أرصدة سنوية وأنواع قابلة للتعديل */
export default function LeavesPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const employeeId = useAuth((s) => s.profile?.employee_id)
  const [tab, setTab] = useState<'requests' | 'balances' | 'types'>('requests')
  const [status, setStatus] = useState('pending')
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [f, setF] = useState({ employee_id: '', leave_type_id: '', from_date: toISODate(new Date()), to_date: toISODate(new Date()), reason: '' })

  const { data: types } = useQuery({ queryKey: ['leave_types'], queryFn: async () => (await supabase.from('leave_types').select('*').eq('is_active', true).order('name')).data ?? [] })
  const { data, isLoading } = useQuery({
    queryKey: ['leave_requests', status],
    queryFn: async () => {
      let q = supabase.from('leave_requests').select('*, employee:employees(full_name), type:leave_types(name,is_paid)').order('from_date', { ascending: false }).limit(300)
      if (status !== 'all') q = q.eq('status', status)
      return (await q).data ?? []
    },
  })
  const { data: balances } = useQuery({
    queryKey: ['leave-balances'], enabled: tab === 'balances',
    queryFn: async () => (await supabase.from('v_leave_balance').select('*').order('full_name')).data ?? [],
  })

  const days = Math.max(Math.round((new Date(f.to_date).getTime() - new Date(f.from_date).getTime()) / 86400000) + 1, 0)
  const save = async () => {
    if (!f.leave_type_id || !(days > 0)) return toast.error('اختر نوع الإجازة وتواريخ صحيحة')
    setBusy(true)
    const { error } = await supabase.rpc('fn_request_leave', { p: { ...f, employee_id: f.employee_id || null } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم إرسال الطلب'); setOpen(false)
    qc.invalidateQueries({ queryKey: ['leave_requests'] })
  }
  const decide = async (r: any, approve: boolean) => {
    const { error } = await supabase.rpc('fn_decide_leave', { p_id: r.id, p_approve: approve, p_note: null })
    if (error) return toast.error(errMsg(error))
    toast.success(approve ? 'تم اعتماد الإجازة' : 'تم الرفض')
    ;['leave_requests', 'leave-balances', 'attendance'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }
  const cancelMine = async (r: any) => {
    const { error } = await supabase.from('leave_requests').update({ status: 'cancelled' }).eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    qc.invalidateQueries({ queryKey: ['leave_requests'] })
  }

  const cols: Column<any>[] = [
    { key: 'employee', header: 'الموظف', render: (r) => <b>{r.employee?.full_name}</b> },
    { key: 'type', header: 'النوع', render: (r) => <>{r.type?.name} {!r.type?.is_paid && <Badge tone="red">بدون راتب</Badge>}</> },
    { key: 'from', header: 'من', render: (r) => fmtDate(r.from_date) },
    { key: 'to', header: 'إلى', render: (r) => fmtDate(r.to_date) },
    { key: 'days', header: 'الأيام', render: (r) => fmtNum(r.days) },
    { key: 'reason', header: 'السبب', render: (r) => r.reason ?? '—' },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={LEAVE_STATUS} value={r.status} /> },
    { key: '_a', header: '', render: (r) => r.status === 'pending' && <div className="flex gap-1">
      {can('leaves', 'approve') && <><Button size="sm" variant="success" onClick={() => decide(r, true)}><Check className="h-4 w-4" /></Button>
        <Button size="sm" variant="secondary" onClick={() => decide(r, false)}><X className="h-4 w-4" /></Button></>}
      {r.employee_id === employeeId && !can('leaves', 'approve') && <Button size="sm" variant="ghost" onClick={() => cancelMine(r)}>سحب الطلب</Button>}
    </div> },
  ]
  const balCols: Column<any>[] = [
    { key: 'full_name', header: 'الموظف' }, { key: 'leave_type', header: 'النوع' },
    { key: 'annual_days', header: 'الرصيد السنوي', render: (r) => (r.is_paid ? fmtNum(r.annual_days) : '—') },
    { key: 'used_days', header: 'المستخدم هذا العام', render: (r) => fmtNum(r.used_days) },
    { key: 'remaining_days', header: 'المتبقي', render: (r) => (r.is_paid ? <b className={Number(r.remaining_days) < 0 ? 'text-red-600' : ''}>{fmtNum(r.remaining_days)}</b> : '—') },
  ]

  return (
    <>
      {tab !== 'types' && <PageHeader title="الإجازات" subtitle="الإجازة المعتمدة تُسجَّل في الحضور تلقائياً، والإجازة بدون راتب تُخصم من الراتب عند احتساب «خصم الغياب»"
        actions={<>
          {tab === 'requests' && <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-40">
            <option value="pending">بانتظار الاعتماد</option><option value="approved">المعتمدة</option><option value="rejected">المرفوضة</option><option value="all">الكل</option></Select>}
          {(employeeId || can('leaves', 'create')) && <Button onClick={() => { setF({ employee_id: '', leave_type_id: types?.[0]?.id ?? '', from_date: toISODate(new Date()), to_date: toISODate(new Date()), reason: '' }); setOpen(true) }}><Plus className="h-4 w-4" /> طلب إجازة</Button>}
        </>} />}
      <Tabs tabs={[['requests', 'الطلبات'], ['balances', 'الأرصدة'], ...(can('leaves', 'update') ? [['types', 'أنواع الإجازات'] as const] : [])] as any} value={tab} onChange={setTab} />
      {tab === 'requests' && <DataTable columns={cols} rows={data} loading={isLoading} empty="لا توجد طلبات" />}
      {tab === 'balances' && <DataTable columns={balCols} rows={(balances ?? []).map((b: any) => ({ ...b, id: `${b.employee_id}-${b.leave_type_id}` }))} empty="لا توجد أرصدة" />}
      {tab === 'types' && <CrudPage title="أنواع الإجازات" table="leave_types" module="leaves" orderBy="name" ascending canDelete
        columns={[{ key: 'name', label: 'النوع' }, { key: 'annual_days', label: 'الرصيد السنوي' }, { key: 'is_paid', label: 'مدفوعة', render: (r) => <Badge tone={r.is_paid ? 'green' : 'red'}>{r.is_paid ? 'نعم' : 'بدون راتب'}</Badge> }, { key: 'is_active', label: 'الحالة' }]}
        fields={[{ name: 'name', label: 'الاسم', required: true }, { name: 'annual_days', label: 'الرصيد السنوي (أيام)', type: 'number', default: 0 },
          { name: 'is_paid', label: 'مدفوعة الراتب', type: 'checkbox', default: true }, { name: 'is_active', label: 'نشط', type: 'checkbox' }]} />}

      <Modal open={open} onClose={() => setOpen(false)} title="طلب إجازة"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>إرسال الطلب</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          {can('leaves', 'create') && <Field label="الموظف" className="sm:col-span-2" hint="اتركه فارغاً لطلب إجازة لنفسك"><PartySelect type="employee" value={f.employee_id} onChange={(v) => setF((s) => ({ ...s, employee_id: v }))} placeholder="— أنا —" /></Field>}
          <Field label="النوع" className="sm:col-span-2"><Select value={f.leave_type_id} onChange={(e) => setF((s) => ({ ...s, leave_type_id: e.target.value }))}>
            {(types ?? []).map((t: any) => <option key={t.id} value={t.id}>{t.name}{!t.is_paid ? ' (بدون راتب)' : ''}</option>)}</Select></Field>
          <Field label="من"><Input type="date" value={f.from_date} onChange={(e) => setF((s) => ({ ...s, from_date: e.target.value, to_date: s.to_date < e.target.value ? e.target.value : s.to_date }))} /></Field>
          <Field label="إلى" hint={days > 0 ? `${days} يوم` : undefined}><Input type="date" value={f.to_date} onChange={(e) => setF((s) => ({ ...s, to_date: e.target.value }))} /></Field>
          <Field label="السبب" className="sm:col-span-2"><Textarea value={f.reason} onChange={(e) => setF((s) => ({ ...s, reason: e.target.value }))} /></Field>
        </div>
      </Modal>
    </>
  )
}
