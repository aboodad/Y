import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Check, Undo2, X } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { fmtDateTime, fmtMoney } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Tabs } from '@/components/ui/Tabs'
import { Badge } from '@/components/ui/Badge'
import { Button } from '@/components/ui/Button'
import { Modal } from '@/components/ui/Modal'
import { Field, Textarea } from '@/components/ui/Field'

type Tab = 'inbox' | 'mine' | 'history'
const STATUS: Record<string, [string, 'amber' | 'green' | 'red']> = { pending: ['بانتظار الاعتماد', 'amber'], approved: ['معتمد ومنفَّذ', 'green'], rejected: ['مرفوض', 'red'] }

/** الاعتمادات: من يُنشئ لا يعتمد — كل عملية فوق الحد تنتظر موافقة شخص آخر */
export default function ApprovalsPage() {
  const qc = useQueryClient()
  const me = useAuth((s) => s.profile?.id)
  const [tab, setTab] = useState<Tab>('inbox')
  const [decide, setDecide] = useState<{ row: any; approve: boolean } | null>(null)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)

  const q = useQuery({
    queryKey: ['approvals', tab, me],
    queryFn: async () => {
      let r = supabase.from('approval_requests')
        .select('id,request_no,module,action,amount,summary,status,note,created_at,decided_at,requested_by,approved_by,branch_id,result, branch:branches(name), requester:profiles!requested_by(full_name), approver:profiles!approved_by(full_name)')
        .order('created_at', { ascending: false }).limit(300)
      if (tab === 'inbox') r = r.eq('status', 'pending').neq('requested_by', me!)
      else if (tab === 'mine') r = r.eq('requested_by', me!)
      else r = r.neq('status', 'pending')
      const { data, error } = await r
      if (error) throw error
      return data ?? []
    },
    enabled: !!me,
  })
  const policies = useQuery({
    queryKey: ['sod-policies'],
    queryFn: async () => {
      const { data, error } = await supabase.from('sod_policies').select('key,label,threshold,enabled')
      if (error) throw error
      return Object.fromEntries((data ?? []).map((p: any) => [p.key, p]))
    },
  })

  const refresh = () => ['approvals', 'notifications', 'expenses', 'damaged', 'purchases', 'stock-adjustments', 'vouchers', 'supplier_bills', 'fund_transfers', 'stock-status']
    .forEach((k) => qc.invalidateQueries({ queryKey: [k] }))

  const submit = async () => {
    if (!decide) return
    if (!decide.approve && !note.trim()) return toast.error('اكتب سبب الرفض')
    setBusy(true)
    const { error } = await supabase.rpc('fn_approval_decide', { p_id: decide.row.id, p_approve: decide.approve, p_note: note || null })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(decide.approve ? `تم الاعتماد وتنفيذ ${decide.row.request_no}` : `تم رفض ${decide.row.request_no}`)
    setDecide(null); setNote(''); refresh()
  }
  const withdraw = async (r: any) => {
    const { error } = await supabase.rpc('fn_approval_withdraw', { p_id: r.id })
    if (error) return toast.error(errMsg(error))
    toast.success('تم سحب الطلب'); refresh()
  }

  const cols: Column<any>[] = [
    { key: 'request_no', header: 'رقم الطلب', render: (r) => <span dir="ltr" className="text-xs">{r.request_no}</span> },
    { key: 'module', header: 'النوع', render: (r) => <b>{policies.data?.[r.module]?.label ?? r.module}</b> },
    { key: 'summary', header: 'التفاصيل', render: (r) => <span className="text-sm">{r.summary}</span> },
    { key: 'amount', header: 'القيمة', render: (r) => <div><b>{fmtMoney(r.amount)}</b>{policies.data?.[r.module] && <div className="text-[11px] text-brand-400">الحد {fmtMoney(policies.data[r.module].threshold)}</div>}</div> },
    { key: 'branch', header: 'الفرع', render: (r) => r.branch?.name ?? '—' },
    { key: 'requester', header: 'مقدّم الطلب', render: (r) => <div>{r.requester?.full_name ?? '—'}<div className="text-[11px] text-brand-400">{fmtDateTime(r.created_at)}</div></div> },
    { key: 'status', header: 'الحالة', render: (r) => <div><Badge tone={STATUS[r.status]?.[1]}>{STATUS[r.status]?.[0] ?? r.status}</Badge>
        {r.status !== 'pending' && <div className="mt-0.5 text-[11px] text-brand-400">{r.approver?.full_name ?? ''} {r.decided_at ? `· ${fmtDateTime(r.decided_at)}` : ''}{r.note ? ` · ${r.note}` : ''}</div>}</div> },
    { key: 'act', header: '', render: (r) => r.status !== 'pending' ? null : r.requested_by === me
        ? <Button size="sm" variant="secondary" onClick={() => withdraw(r)}><Undo2 className="h-3.5 w-3.5" /> سحب</Button>
        : <div className="flex gap-1.5">
            <Button size="sm" variant="success" onClick={() => { setNote(''); setDecide({ row: r, approve: true }) }}><Check className="h-3.5 w-3.5" /> اعتماد</Button>
            <Button size="sm" variant="danger" onClick={() => { setNote(''); setDecide({ row: r, approve: false }) }}><X className="h-3.5 w-3.5" /> رفض</Button>
          </div> },
  ]

  return (
    <>
      <PageHeader title="الاعتمادات" subtitle="من يُنشئ لا يعتمد: العمليات فوق الحد تُنفَّذ بعد موافقة شخص آخر، وباسم من أنشأها" />
      <Tabs value={tab} onChange={setTab} tabs={[['inbox', 'بانتظار اعتمادي'], ['mine', 'طلباتي'], ['history', 'السجل']] as const} />
      <DataTable columns={cols} rows={q.data} loading={q.isLoading} />

      <Modal open={!!decide} onClose={() => setDecide(null)} title={decide?.approve ? `اعتماد ${decide?.row.request_no}` : `رفض ${decide?.row.request_no}`}
        footer={<><Button variant="secondary" onClick={() => setDecide(null)}>إلغاء</Button>
          <Button variant={decide?.approve ? 'success' : 'danger'} loading={busy} onClick={submit}>{decide?.approve ? 'اعتماد وتنفيذ' : 'رفض'}</Button></>}>
        {decide && <div className="space-y-3 text-sm">
          <div className="rounded-xl bg-cream-100 p-3">
            <div className="font-bold">{policies.data?.[decide.row.module]?.label}</div>
            <div>{decide.row.summary}</div>
            <div className="mt-1">القيمة: <b>{fmtMoney(decide.row.amount)}</b> · {decide.row.branch?.name ?? ''} · مقدّم الطلب: {decide.row.requester?.full_name}</div>
          </div>
          {decide.approve && <p className="text-xs text-brand-500">سيُنفَّذ الآن باسم مقدّم الطلب، ويُسجَّل اعتمادك في السجل. إن تغيّر شيء منذ تقديمه (رصيد، فترة مقفلة) سيظهر الخطأ ولن يُنفَّذ.</p>}
          <Field label={decide.approve ? 'ملاحظة (اختياري)' : 'سبب الرفض *'}><Textarea value={note} onChange={(e) => setNote(e.target.value)} /></Field>
        </div>}
      </Modal>
    </>
  )
}
