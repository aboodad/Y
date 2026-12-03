import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Lock, LockOpen, Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtDateTime, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { askConfirm } from '@/store/confirm.store'
import type { Tone } from '@/lib/status'

const STATE: Record<string, [string, Tone]> = {
  open: ['مفتوح', 'green'], scheduled: ['مجدول (لم يبدأ)', 'blue'], expired: ['انتهت الفترة — مقفل', 'amber'],
  closed: ['مقفل', 'red'], none: ['بلا إذن — مقفل', 'gray'],
}
const addDays = (d: string, n: number) => { const x = new Date(d); x.setDate(x.getDate() + n); return toISODate(x) }

/** أذونات الكشك والمهرجانات: تفتحها الإدارة الرئيسية ومدير النظام بفترة محددة، ويُقفل الكشك تلقائياً بانتهائها */
export default function KioskPermitsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const canOpen = can('kiosk_permits', 'create') && seesAllBranches
  const canSet = can('kiosk_permits', 'update') && seesAllBranches
  const today = toISODate(new Date())
  const [form, setForm] = useState<{ kiosk: string; from: string; to: string; note: string } | null>(null)
  const [extend, setExtend] = useState<{ permit: string; name: string; to: string } | null>(null)
  const [busy, setBusy] = useState(false)

  const status = useQuery({
    queryKey: ['kiosk-permits', 'status'],
    queryFn: async () => {
      const { data, error } = await supabase.from('v_kiosk_status').select('*').order('kiosk_name')
      if (error) throw error
      return data ?? []
    },
  })
  const hist = useQuery({
    queryKey: ['kiosk-permits', 'history'],
    queryFn: async () => {
      const { data, error } = await supabase.from('kiosk_permits')
        .select('id,permit_no,branch_id,starts_on,ends_on,status,note,closed_at,created_at, kiosk:branches(name), opener:profiles!created_by(full_name)')
        .order('created_at', { ascending: false }).limit(200)
      if (error) throw error
      return data ?? []
    },
  })
  const refresh = () => { qc.invalidateQueries({ queryKey: ['kiosk-permits'] }); qc.invalidateQueries({ queryKey: ['branches'] }) }

  const open = async () => {
    if (!form?.kiosk) return toast.error('اختر الكشك')
    if (form.to < form.from) return toast.error('تاريخ النهاية قبل البداية')
    setBusy(true)
    const { error } = await supabase.rpc('fn_kiosk_permit_open', { p_kiosk: form.kiosk, p_from: form.from, p_to: form.to, p_note: form.note || null })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم إصدار الإذن وفتح الكشك'); setForm(null); refresh()
  }
  const setStatus = async (permit: string, s: 'open' | 'closed', to?: string) => {
    if (s === 'closed' && !(await askConfirm({ title: 'إقفال الكشك؟', description: 'لن يتمكن الكشك من فتح وردية أو البيع حتى يُفتح من جديد.', confirmLabel: 'أقفل الكشك', tone: 'danger' }))) return
    setBusy(true)
    const { error } = await supabase.rpc('fn_kiosk_permit_set', { p_permit: permit, p_status: s, p_to: to ?? null })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(s === 'open' ? 'تم فتح الكشك' : 'تم إقفال الكشك'); setExtend(null); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'kiosk_name', header: 'الكشك / المهرجان', render: (r) => <b>{r.kiosk_name}</b> },
    { key: 'parent_name', header: 'يتبع فرع', render: (r) => r.parent_name ?? '—' },
    { key: 'state', header: 'الحالة', render: (r) => <Badge tone={STATE[r.state]?.[1]}>{STATE[r.state]?.[0] ?? r.state}</Badge> },
    { key: 'period', header: 'فترة الإذن', render: (r) => (r.starts_on ? `${fmtDate(r.starts_on)} ← ${fmtDate(r.ends_on)}` : '—') },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note ?? '' },
    ...(canOpen || canSet ? [{ key: 'act', header: '', render: (r: any) => (
      <div className="flex flex-wrap gap-1.5">
        {r.state === 'open' && canSet && <Button size="sm" variant="danger" loading={busy} onClick={() => setStatus(r.permit_id, 'closed')}><Lock className="h-3.5 w-3.5" /> إقفال</Button>}
        {r.permit_id && canSet && <Button size="sm" variant="secondary" onClick={() => setExtend({ permit: r.permit_id, name: r.kiosk_name, to: r.ends_on && r.ends_on >= today ? r.ends_on : addDays(today, 7) })}><LockOpen className="h-3.5 w-3.5" /> {r.state === 'open' ? 'تمديد' : 'فتح'}</Button>}
        {canOpen && <Button size="sm" onClick={() => setForm({ kiosk: r.branch_id, from: today, to: addDays(today, 7), note: '' })}>إذن جديد</Button>}
      </div>) }] : []),
  ]
  const hcols: Column<any>[] = [
    { key: 'permit_no', header: 'رقم الإذن', render: (r) => <span dir="ltr" className="text-xs">{r.permit_no}</span> },
    { key: 'kiosk', header: 'الكشك', render: (r) => r.kiosk?.name },
    { key: 'period', header: 'الفترة', render: (r) => `${fmtDate(r.starts_on)} ← ${fmtDate(r.ends_on)}` },
    { key: 'status', header: 'الحالة', render: (r) => (r.status === 'open' ? (r.ends_on < today ? 'منتهي' : 'مفتوح') : 'مقفل') },
    { key: 'opener', header: 'أصدره', render: (r) => `${r.opener?.full_name ?? '—'} · ${fmtDateTime(r.created_at)}` },
    { key: 'closed_at', header: 'أُقفل في', render: (r) => (r.closed_at ? fmtDateTime(r.closed_at) : '—') },
  ]

  return (
    <>
      <PageHeader title="أذونات الأكشاك والمهرجانات" subtitle="الكشك يعمل فقط خلال فترة إذن مفتوح، ويُقفل تلقائياً بانتهائها"
        actions={canOpen && <Button onClick={() => setForm({ kiosk: '', from: today, to: addDays(today, 7), note: '' })}><Plus className="h-4 w-4" /> إصدار إذن</Button>} />
      <div className="mb-6"><DataTable columns={cols} rows={(status.data ?? []).map((r: any) => ({ ...r, id: r.branch_id }))} loading={status.isLoading} /></div>
      <h3 className="mb-2 text-sm font-bold text-brand-700">سجل الأذونات</h3>
      <DataTable columns={hcols} rows={hist.data} loading={hist.isLoading} />

      <Modal open={!!form} onClose={() => setForm(null)} title="إصدار إذن تشغيل كشك"
        footer={<><Button variant="secondary" onClick={() => setForm(null)}>إلغاء</Button><Button loading={busy} onClick={open}>إصدار وفتح</Button></>}>
        {form && <div className="space-y-4">
          <Field label="الكشك / المهرجان *">
            <Select value={form.kiosk} onChange={(e) => setForm({ ...form, kiosk: e.target.value })}>
              <option value="">— اختر —</option>
              {(status.data ?? []).map((k: any) => <option key={k.branch_id} value={k.branch_id}>{k.kiosk_name}{k.parent_name ? ` (${k.parent_name})` : ''}</option>)}
            </Select>
          </Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="من تاريخ *"><Input type="date" value={form.from} onChange={(e) => setForm({ ...form, from: e.target.value })} /></Field>
            <Field label="إلى تاريخ *"><Input type="date" value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} /></Field>
          </div>
          <Field label="ملاحظة (اسم المهرجان، الموقع...)"><Textarea value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></Field>
          <p className="text-xs text-brand-400">أي إذن مفتوح سابق لنفس الكشك يُقفل تلقائياً. لإنشاء كشك جديد استخدم صفحة الفروع.</p>
        </div>}
      </Modal>

      <Modal open={!!extend} onClose={() => setExtend(null)} title={`فتح / تمديد: ${extend?.name ?? ''}`}
        footer={<><Button variant="secondary" onClick={() => setExtend(null)}>إلغاء</Button><Button loading={busy} onClick={() => extend && setStatus(extend.permit, 'open', extend.to)}>حفظ وفتح</Button></>}>
        {extend && <Field label="ينتهي الإذن في"><Input type="date" min={today} value={extend.to} onChange={(e) => setExtend({ ...extend, to: e.target.value })} /></Field>}
      </Modal>
    </>
  )
}
