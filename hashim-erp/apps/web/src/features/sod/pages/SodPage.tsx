import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ShieldCheck } from 'lucide-react'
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
import { Input } from '@/components/ui/Field'

type Tab = 'policies' | 'conflicts' | 'exceptions'
const KIND: Record<string, string> = { approval: 'اعتماد فوق حد', same_user: 'لا يعتمد ما أنشأه', limit: 'حد أقصى' }

/** إعدادات فصل المهام: الحدود، تعارض الصلاحيات، سجل الاستثناءات */
export default function SodPage() {
  const qc = useQueryClient()
  // التفعيل والإيقاف وتعديل الحدود لمدير النظام فقط (مفروض من الخادم)
  const canEdit = useAuth((s) => s.profile?.role.code === 'super_admin')
  const [allBusy, setAllBusy] = useState(false)
  const [tab, setTab] = useState<Tab>('policies')
  const [edit, setEdit] = useState<Record<string, string>>({})

  const pol = useQuery({
    queryKey: ['sod-policies', 'all'],
    queryFn: async () => {
      const { data, error } = await supabase.from('sod_policies').select('*').order('sort')
      if (error) throw error
      return (data ?? []).map((p: any) => ({ ...p, id: p.key }))
    },
  })
  const conf = useQuery({
    queryKey: ['sod-conflicts'], enabled: tab === 'conflicts',
    queryFn: async () => {
      const { data, error } = await supabase.rpc('fn_sod_conflicts')
      if (error) throw error
      return (data ?? []).map((r: any, i: number) => ({ ...r, id: `${r.user_id}-${i}` }))
    },
  })
  const exc = useQuery({
    queryKey: ['sod-exceptions'], enabled: tab === 'exceptions',
    queryFn: async () => {
      const { data, error } = await supabase.from('sod_exceptions').select('id,rule,ref_table,note,created_at, user:profiles!user_id(full_name)').order('created_at', { ascending: false }).limit(300)
      if (error) throw error
      return data ?? []
    },
  })

  const save = async (p: any, enabled = p.enabled) => {
    const t = Number(edit[p.key] ?? p.threshold)
    if (!(t >= 0)) return toast.error('قيمة غير صحيحة')
    const { error } = await supabase.rpc('fn_set_sod_policy', { p_key: p.key, p_enabled: enabled, p_threshold: t })
    if (error) return toast.error(errMsg(error))
    toast.success(`تم تحديث «${p.label}»`)
    setEdit((e) => { const n = { ...e }; delete n[p.key]; return n })
    qc.invalidateQueries({ queryKey: ['sod-policies'] })
  }

  const setAll = async (enabled: boolean) => {
    setAllBusy(true)
    const { data, error } = await supabase.rpc('fn_set_sod_all', { p_enabled: enabled })
    setAllBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(enabled ? `تم تفعيل فصل المهام (${data} قاعدة)` : `تم إيقاف فصل المهام (${data} قاعدة)`)
    qc.invalidateQueries({ queryKey: ['sod-policies'] })
  }
  const active = (pol.data ?? []).filter((p: any) => p.enabled).length
  const total = (pol.data ?? []).length

  const pcols: Column<any>[] = [
    { key: 'label', header: 'القاعدة', render: (p) => <div><b>{p.label}</b>{p.description && <div className="text-[11px] text-brand-400">{p.description}</div>}</div> },
    { key: 'kind', header: 'النوع', render: (p) => <Badge tone={p.kind === 'approval' ? 'blue' : p.kind === 'limit' ? 'purple' : 'gray'}>{KIND[p.kind]}</Badge> },
    { key: 'threshold', header: 'الحد', render: (p) => p.unit === 'none' ? '—' : canEdit
      ? <div className="flex items-center gap-2"><Input type="number" min={0} step="any" className="!w-28" value={edit[p.key] ?? String(Number(p.threshold))}
          onChange={(e) => setEdit({ ...edit, [p.key]: e.target.value })} /><span className="text-xs text-brand-400">{p.unit === 'percent' ? '٪' : ''}</span>
          {edit[p.key] != null && <Button size="sm" onClick={() => save(p)}>حفظ</Button>}</div>
      : p.unit === 'percent' ? `${Number(p.threshold)}٪` : fmtMoney(p.threshold) },
    { key: 'enabled', header: 'الحالة', render: (p) => canEdit
      ? <button className={`rounded-full px-3 py-1 text-xs font-bold ${p.enabled ? 'bg-emerald-100 text-emerald-800' : 'bg-cream-200 text-brand-500'}`} onClick={() => save(p, !p.enabled)}>{p.enabled ? 'مفعّلة' : 'موقوفة'}</button>
      : (p.enabled ? 'مفعّلة' : 'موقوفة') },
  ]
  const ccols: Column<any>[] = [
    { key: 'full_name', header: 'المستخدم', render: (r) => <b>{r.full_name}</b> },
    { key: 'role_name', header: 'الدور', render: (r) => r.role_name },
    { key: 'branch_name', header: 'الفرع', render: (r) => r.branch_name ?? '—' },
    { key: 'conflict', header: 'التعارض', render: (r) => r.conflict },
    { key: 'mitigated', header: 'المعالجة', render: (r) => r.mitigated
      ? <Badge tone="green">مخفَّف: النظام يمنع اعتماده لنفسه</Badge>
      : <Badge tone="amber">راجِعه: افصل الصلاحيتين أو راقب</Badge> },
  ]
  const ecols: Column<any>[] = [
    { key: 'created_at', header: 'الوقت', render: (r) => fmtDateTime(r.created_at) },
    { key: 'user', header: 'المستخدم', render: (r) => r.user?.full_name ?? '—' },
    { key: 'rule', header: 'القاعدة', render: (r) => pol.data?.find((p: any) => p.key === r.rule)?.label ?? r.rule },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note },
  ]

  return (
    <>
      <PageHeader title="فصل المهام" subtitle="من يُنشئ لا يعتمد، ومن يستلم لا يدفع — بحدود تحددها الإدارة حتى لا يتأثر العمل اليومي" />
      <div className="card mb-5 flex items-start gap-3 p-4 text-sm text-brand-600">
        <ShieldCheck className="mt-0.5 h-5 w-5 shrink-0 text-emerald-700" />
        <div>العمليات تحت الحد تُنفَّذ فوراً كالمعتاد. فوق الحد تُرسل لصفحة <b>الاعتمادات</b> وتُنفَّذ عند موافقة شخص آخر باسم من أنشأها.
          البيع اليومي لا يتأثر إلا بحد الخصم. المدير العام معفى، وكل إعفاء يُسجَّل في «الاستثناءات».</div>
      </div>
      <div className="card mb-5 flex flex-wrap items-center justify-between gap-3 p-4">
        <div className="text-sm">
          <b className="text-brand-800">حالة فصل المهام: </b>
          <Badge tone={active === 0 ? 'gray' : active === total ? 'green' : 'blue'}>{active === 0 ? 'موقوف' : active === total ? 'مفعّل بالكامل' : `مفعّل جزئياً (${active} من ${total})`}</Badge>
          <div className="mt-1 text-xs text-brand-400">{canEdit ? 'يمكنك تفعيل أو إيقاف كل قاعدة على حدة من الجدول، أو الكل دفعة واحدة.' : 'التفعيل والإيقاف وتعديل الحدود متاح لمدير النظام فقط.'}</div>
        </div>
        {canEdit && <div className="flex gap-2">
          <Button size="sm" loading={allBusy} disabled={active === total} onClick={() => setAll(true)}>تفعيل الكل</Button>
          <Button size="sm" variant="secondary" loading={allBusy} disabled={active === 0} onClick={() => setAll(false)}>إيقاف الكل</Button>
        </div>}
      </div>
      <Tabs value={tab} onChange={setTab} tabs={[['policies', 'القواعد والحدود'], ['conflicts', 'تعارض الصلاحيات'], ['exceptions', 'الاستثناءات']] as const} />
      {tab === 'policies' && <DataTable columns={pcols} rows={pol.data} loading={pol.isLoading} />}
      {tab === 'conflicts' && <>
        <p className="mb-3 text-xs text-brand-400">مستخدمون يملكون صلاحيتين متعارضتين. أغلبها مخفَّف تلقائياً بقواعد الاعتماد؛ عدّل الصلاحيات من «الأدوار والصلاحيات» عند الحاجة.</p>
        <DataTable columns={ccols} rows={conf.data} loading={conf.isLoading} />
      </>}
      {tab === 'exceptions' && <DataTable columns={ecols} rows={exc.data} loading={exc.isLoading} />}
    </>
  )
}
