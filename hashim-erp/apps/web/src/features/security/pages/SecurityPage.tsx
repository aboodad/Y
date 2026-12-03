import { useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Check, RotateCcw, ShieldCheck } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { askConfirm } from '@/store/confirm.store'
import { getDeviceId } from '@/lib/device'
import { fmtDateTime, toISODate } from '@/lib/formatters'
import { saveSetting, useSetting } from '@/hooks/useLookups'
import { usePermission } from '@/hooks/usePermission'
import { PageHeader } from '@/components/shared/PageHeader'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Badge } from '@/components/ui/Badge'
import { Button } from '@/components/ui/Button'
import { Input, Select } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'

const DEV: Record<string, [string, any]> = { trusted: ['معتمد', 'green'], pending: ['بانتظار الموافقة', 'amber'], blocked: ['محظور', 'red'] }
const EVT: Record<string, [string, any]> = {
  login: ['دخول', 'blue'], resume: ['فتح التطبيق', 'gray'], logout: ['خروج', 'gray'],
  pending: ['جهاز غير معتمد', 'amber'], blocked: ['جهاز محظور', 'red'], denied: ['مرفوض', 'red'],
}

/** الأجهزة وسجل الدخول: كل دخول بعنوان IP والجهاز، والتحقق من الأجهزة الجديدة (اعتماد/حظر) */
export default function SecurityPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const [tab, setTab] = useState<'devices' | 'logins' | 'policy'>('devices')
  const [devStatus, setDevStatus] = useState('')
  const [from, setFrom] = useState(toISODate(new Date(Date.now() - 6 * 86400000)))
  const [user, setUser] = useState('')
  const { data: policy } = useSetting<{ value: string }>('security.new_device_policy', { value: 'alert' })

  const { data: users } = useQuery({
    queryKey: ['user-names-list'], staleTime: 10 * 60_000,
    queryFn: async () => ((await supabase.rpc('fn_user_names')).data ?? []) as { id: string; full_name: string; role_name: string }[],
  })
  const uName = useMemo(() => new Map((users ?? []).map((u) => [u.id, `${u.full_name} — ${u.role_name ?? ''}`])), [users])

  const { data: devices, isLoading } = useQuery({
    queryKey: ['user_devices', devStatus, user],
    queryFn: async () => {
      let q = supabase.from('user_devices').select('*').order('status', { ascending: false }).order('last_seen', { ascending: false }).limit(500)
      if (devStatus) q = q.eq('status', devStatus)
      if (user) q = q.eq('user_id', user)
      return (await q).data ?? []
    },
  })
  const { data: events, isLoading: evLoading } = useQuery({
    queryKey: ['login_events', from, user], enabled: tab === 'logins',
    queryFn: async () => {
      let q = supabase.from('login_events').select('*').gte('created_at', `${from}T00:00:00`).order('created_at', { ascending: false }).limit(500)
      if (user) q = q.eq('user_id', user)
      return (await q).data ?? []
    },
  })

  const setStatus = async (d: any, status: string) => {
    const label = status === 'trusted' ? 'اعتماد' : status === 'blocked' ? 'حظر' : 'إرجاع للمراجعة'
    if (status === 'blocked' && !(await askConfirm({ title: `حظر جهاز ${uName.get(d.user_id) ?? ''}؟`, description: 'سيفقد هذا الجهاز كل الصلاحيات فوراً حتى لو كانت كلمة المرور صحيحة.', confirmLabel: 'حظر', tone: 'danger', hold: true }))) return
    const { error } = await supabase.rpc('fn_set_device_status', { p_id: d.id, p_status: status, p_note: null })
    if (error) return toast.error(errMsg(error))
    toast.success(`تم ${label} الجهاز`)
    qc.invalidateQueries({ queryKey: ['user_devices'] })
  }
  const setPolicy = async (v: string) => {
    if (v === 'approve' && !(await askConfirm({ title: 'تفعيل «موافقة الإدارة» للأجهزة الجديدة؟', confirmLabel: 'تفعيل', tone: 'brand',
      description: 'أي دخول من جهاز جديد سيُمنع حتى توافق عليه الإدارة. الأجهزة المسجلة حالياً تبقى معتمدة. مدير النظام مستثنى حتى لا يُغلق النظام.' }))) return
    try { await saveSetting('security.new_device_policy', { value: v }); toast.success('تم الحفظ'); qc.invalidateQueries({ queryKey: ['setting', 'security.new_device_policy'] }) }
    catch (e) { toast.error(errMsg(e)) }
  }

  const pending = (devices ?? []).filter((d: any) => d.status === 'pending').length
  const mine = getDeviceId()
  const devCols: Column<any>[] = [
    { key: 'user', header: 'المستخدم', render: (r) => <b>{uName.get(r.user_id) ?? '—'}</b> },
    { key: 'label', header: 'الجهاز', render: (r) => <div>{r.label ?? r.platform}{r.device_id === mine && <Badge tone="blue">هذا الجهاز</Badge>}<div className="font-mono text-[10px] text-stone-400" dir="ltr">{String(r.device_id).slice(0, 8).toUpperCase()}</div></div> },
    { key: 'ip', header: 'آخر IP', render: (r) => <span dir="ltr" className="text-xs">{r.last_ip ?? '—'}{r.first_ip && r.first_ip !== r.last_ip && <div className="text-[10px] text-stone-400">أول: {r.first_ip}</div>}</span> },
    { key: 'first_seen', header: 'أول دخول', render: (r) => <span className="text-xs">{fmtDateTime(r.first_seen)}</span> },
    { key: 'last_seen', header: 'آخر نشاط', render: (r) => <span className="text-xs">{fmtDateTime(r.last_seen)}</span> },
    { key: 'status', header: 'الحالة', render: (r) => <div><Badge tone={DEV[r.status]?.[1]}>{DEV[r.status]?.[0]}</Badge>{r.decided_by && <div className="text-[10px] text-stone-400">بواسطة {uName.get(r.decided_by)?.split(' — ')[0]}</div>}</div> },
    ...(can('users', 'update') ? [{ key: '_a', header: '', render: (r: any) => <div className="flex gap-1">
      {r.status !== 'trusted' && <Button size="sm" variant="success" onClick={() => setStatus(r, 'trusted')}><Check className="h-4 w-4" /> اعتماد</Button>}
      {r.status !== 'blocked' && r.device_id !== mine && <Button size="sm" variant="danger" onClick={() => setStatus(r, 'blocked')}><Ban className="h-4 w-4" /></Button>}
      {r.status === 'blocked' && <Button size="sm" variant="ghost" title="إرجاع للمراجعة" onClick={() => setStatus(r, 'pending')}><RotateCcw className="h-4 w-4" /></Button>}
    </div> }] : []),
  ]
  const evCols: Column<any>[] = [
    { key: 'created_at', header: 'الوقت', render: (r) => <span className="text-xs">{fmtDateTime(r.created_at)}</span> },
    { key: 'user', header: 'المستخدم', render: (r) => <b>{uName.get(r.user_id) ?? '—'}</b> },
    { key: 'event', header: 'الحدث', render: (r) => <div><Badge tone={EVT[r.event]?.[1]}>{EVT[r.event]?.[0] ?? r.event}</Badge>{r.new_device && <Badge tone="red">جهاز جديد</Badge>}</div> },
    { key: 'ip', header: 'IP', render: (r) => <span dir="ltr" className="font-mono text-xs">{r.ip ?? '—'}</span> },
    { key: 'device', header: 'الجهاز', render: (r) => <span className="text-xs">{(devices ?? []).find((d: any) => d.device_id === r.device_id && d.user_id === r.user_id)?.label ?? r.platform ?? '—'}</span> },
  ]

  return (
    <>
      <PageHeader title="الأجهزة وسجل الدخول" subtitle="كل دخول يُسجَّل بعنوان IP والجهاز، ويصل تنبيه للإدارة عند الدخول من جهاز جديد" />
      <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label="بانتظار الموافقة" value={String(pending)} tone={pending ? 'red' : undefined} />
        <StatCard label="الأجهزة المسجلة" value={String(devices?.length ?? 0)} />
        <StatCard label="سياسة الأجهزة الجديدة" value={policy?.value === 'approve' ? 'موافقة الإدارة' : 'تنبيه فقط'} tone="gold" />
      </div>
      <Tabs tabs={[['devices', `الأجهزة${pending ? ` (${pending})` : ''}`], ['logins', 'سجل الدخول'], ['policy', 'الإعداد']] as const} value={tab} onChange={setTab} />
      {tab !== 'policy' && <div className="mb-4 grid gap-3 sm:grid-cols-3">
        <Select value={user} onChange={(e) => setUser(e.target.value)}><option value="">كل المستخدمين</option>{(users ?? []).map((u) => <option key={u.id} value={u.id}>{u.full_name} — {u.role_name}</option>)}</Select>
        {tab === 'devices'
          ? <Select value={devStatus} onChange={(e) => setDevStatus(e.target.value)}><option value="">كل الحالات</option>{Object.entries(DEV).map(([k, [l]]) => <option key={k} value={k}>{l}</option>)}</Select>
          : <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />}
      </div>}
      {tab === 'devices' && <DataTable columns={devCols} rows={devices} loading={isLoading} empty="لا توجد أجهزة" />}
      {tab === 'logins' && <DataTable columns={evCols} rows={events} loading={evLoading} empty="لا يوجد دخول في هذه الفترة" />}
      {tab === 'policy' && (
        <div className="card max-w-2xl space-y-4 p-5 text-sm">
          <h3 className="flex items-center gap-2 font-bold text-brand-800"><ShieldCheck className="h-5 w-5" /> عند الدخول من جهاز جديد</h3>
          {[['alert', 'تنبيه فقط', 'يُسمح بالدخول ويصل إشعار للإدارة العامة ومدير النظام بالاسم والفرع والجهاز وعنوان IP، ويمكن حظر الجهاز فوراً من هنا.'],
            ['approve', 'موافقة الإدارة (الأكثر أماناً)', 'يُمنع الدخول من أي جهاز جديد حتى تعتمده الإدارة بعد التحقق من صاحب الحساب. الأجهزة المعتمدة حالياً تستمر بالعمل. مدير النظام مستثنى.']].map(([k, t, d]) => (
            <label key={k} className={`flex cursor-pointer gap-3 rounded-xl border p-4 ${policy?.value === k ? 'border-brand-500 bg-brand-50' : 'border-cream-300'}`}>
              <input type="radio" name="pol" className="mt-1 h-4 w-4 accent-brand-700" checked={policy?.value === k} disabled={!can('settings', 'update')} onChange={() => setPolicy(k)} />
              <span><b>{t}</b><span className="mt-1 block text-xs leading-6 text-brand-500">{d}</span></span>
            </label>))}
          <p className="text-xs text-brand-300">الجهاز المحظور يفقد كل الصلاحيات من الخادم مباشرة في أي وضع. عنوان IP يُسجَّل لكل عملية في «سجل العمليات».</p>
        </div>
      )}
    </>
  )
}
