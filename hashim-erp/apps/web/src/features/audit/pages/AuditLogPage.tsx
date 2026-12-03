import { useMemo, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Download, Eye, Search } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { fmtDateTime, toISODate } from '@/lib/formatters'
import { useBranches } from '@/hooks/useLookups'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Badge } from '@/components/ui/Badge'
import { Button } from '@/components/ui/Button'
import { Input, Select } from '@/components/ui/Field'
import { t } from '@/lib/i18n'

const ACTION: Record<string, [string, any]> = {
  insert: ['إضافة', 'green'], update: ['تعديل', 'amber'], delete: ['حذف', 'red'],
  login: ['تسجيل دخول', 'blue'], resume: ['فتح التطبيق', 'gray'], logout: ['تسجيل خروج', 'gray'],
  pending: ['دخول من جهاز غير معتمد', 'red'], blocked: ['محاولة من جهاز محظور', 'red'],
  device_trusted: ['اعتماد جهاز', 'green'], device_blocked: ['حظر جهاز', 'red'], device_pending: ['إرجاع جهاز للمراجعة', 'amber'],
  print: ['طباعة', 'gray'], export: ['تصدير', 'gray'], backup: ['نسخ احتياطي', 'blue'], restore: ['استعادة نسخة', 'red'],
}
const MODULE: Record<string, string> = {
  security: 'الأمان والدخول', sales: 'المبيعات', pos: 'نقطة البيع', purchases: 'المشتريات', inventory: 'المخزون', products: 'المنتجات',
  accounting: 'المحاسبة', vouchers: 'السندات', cheques: 'الشيكات', expenses: 'المصروفات', income: 'الإيرادات', cashbox: 'الصندوق',
  branches: 'الفروع', branch_accounts: 'حسابات الفروع', payroll: 'الرواتب', employees: 'الموظفون', users: 'المستخدمون', roles: 'الأدوار',
  settings: 'الإعدادات', returns: 'المرتجعات', exchanges: 'الاستبدال', damaged: 'التالف', transfers: 'التحويلات', requests: 'طلبات البضاعة',
  stock_counts: 'الجرد', customers: 'العملاء', suppliers: 'الموردون', shifts: 'الورديات', sales_orders: 'أوامر البيع', purchase_orders: 'أوامر الشراء',
  fixed_assets: 'الأصول', budgets: 'الموازنات', commissions: 'العمولات', attendance: 'الحضور', leaves: 'الإجازات', app: 'التطبيق',
}

/** التغييرات: في سجلات التعديل الجديدة old_data يحوي الحقول المتغيرة فقط */
const changed = (o: any, n: any) => Object.keys(o ?? {}).filter((k) => k !== 'updated_at' && JSON.stringify(o?.[k]) !== JSON.stringify(n?.[k]))
const shortUA = (ua?: string) => !ua ? '' : /windows/i.test(ua) ? 'Windows' : /android/i.test(ua) ? 'Android' : /iphone|ipad/i.test(ua) ? 'iOS' : /mac/i.test(ua) ? 'macOS' : 'جهاز'

export default function AuditLogPage() {
  const [from, setFrom] = useState(toISODate(new Date(Date.now() - 6 * 86400000)))
  const [to, setTo] = useState(toISODate(new Date()))
  const [module, setModule] = useState('')
  const [action, setAction] = useState('')
  const [user, setUser] = useState('')
  const [branch, setBranch] = useState('')
  const [ip, setIp] = useState('')
  const [limit, setLimit] = useState(300)
  const [sel, setSel] = useState<any | null>(null)
  const { data: branches } = useBranches()

  const { data: users } = useQuery({
    queryKey: ['user-names-list'], staleTime: 10 * 60_000,
    queryFn: async () => ((await supabase.rpc('fn_user_names')).data ?? []) as { id: string; full_name: string; role_name: string }[],
  })
  const { data, isLoading } = useQuery({
    queryKey: ['audit', from, to, module, action, user, branch, ip, limit],
    queryFn: async () => {
      let q = supabase.from('audit_logs').select('*').gte('created_at', `${from}T00:00:00`).lte('created_at', `${to}T23:59:59`)
        .order('created_at', { ascending: false }).limit(limit)
      if (module) q = q.eq('module', module)
      if (action) q = q.eq('action', action)
      if (user) q = q.eq('user_id', user)
      if (branch) q = q.eq('branch_id', branch)
      if (ip.trim()) q = q.eq('ip_address', ip.trim())
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const bName = useMemo(() => new Map((branches ?? []).map((b: any) => [b.id, b.name])), [branches])
  const uName = useMemo(() => new Map((users ?? []).map((u) => [u.id, u.full_name])), [users])
  const nameOf = (r: any) => r.user_name ?? (r.user_id ? uName.get(r.user_id) ?? '—' : 'النظام')

  const exportCsv = () => {
    const rows = [['الوقت', 'المستخدم', 'الدور', 'الفرع', 'القسم', 'الجدول', 'العملية', 'ملخص', 'IP', 'الجهاز']]
    ;(data ?? []).forEach((r: any) => rows.push([fmtDateTime(r.created_at), nameOf(r), r.role_code ?? '', bName.get(r.branch_id) ?? '', MODULE[r.module] ?? r.module,
      r.table_name ?? '', ACTION[r.action]?.[0] ?? r.action, r.summary ?? (r.action === 'update' ? changed(r.old_data, r.new_data).join(' ') : ''), r.ip_address ?? '', shortUA(r.user_agent)]))
    const csv = '﻿' + rows.map((r) => r.map((c) => `"${t(String(c)).replace(/"/g, '""')}"`).join(',')).join('\n')
    const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([csv], { type: 'text/csv' })); a.download = `audit-${from}_${to}.csv`; a.click()
    void supabase.rpc('fn_log_event', { p_action: 'export', p_module: 'security', p_summary: `تصدير سجل العمليات ${from} → ${to}` })
  }

  const cols: Column<any>[] = [
    { key: 'created_at', header: 'الوقت', render: (r) => <span className="whitespace-nowrap text-xs">{fmtDateTime(r.created_at)}</span> },
    { key: 'user', header: 'المستخدم', render: (r) => <div><b>{nameOf(r)}</b>{r.role_code && <div className="text-[11px] text-stone-400">{r.role_code}</div>}</div> },
    { key: 'branch', header: 'الفرع', render: (r) => bName.get(r.branch_id) ?? '—' },
    { key: 'module', header: 'القسم', render: (r) => <div>{MODULE[r.module] ?? r.module}{r.table_name && <div className="font-mono text-[10px] text-stone-400" dir="ltr">{r.table_name}</div>}</div> },
    { key: 'action', header: 'العملية', render: (r) => <Badge tone={ACTION[r.action]?.[1] ?? 'gray'}>{ACTION[r.action]?.[0] ?? r.action}</Badge> },
    { key: 'sum', header: 'التفاصيل', render: (r) => <span className="text-xs">{r.summary ?? (r.action === 'update' ? changed(r.old_data, r.new_data).slice(0, 4).join('، ') : r.new_data?.invoice_no ?? r.new_data?.doc_no ?? r.new_data?.name ?? '')}</span> },
    { key: 'ip', header: 'IP / الجهاز', render: (r) => <div className="text-xs" dir="ltr">{r.ip_address ?? '—'}<div className="text-[10px] text-stone-400">{shortUA(r.user_agent)}{r.device_id ? ` · ${String(r.device_id).slice(0, 6)}` : ''}</div></div> },
    { key: '_a', header: '', render: (r) => <Button size="sm" variant="ghost" onClick={() => setSel(r)}><Eye className="h-4 w-4" /></Button> },
  ]

  return (
    <>
      <PageHeader title="سجل العمليات" subtitle="كل إضافة وتعديل وحذف ودخول في النظام: من، متى، من أي فرع وجهاز وعنوان IP"
        actions={<Button variant="secondary" onClick={exportCsv} disabled={!data?.length}><Download className="h-4 w-4" /> تصدير Excel</Button>} />
      <div className="mb-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
        <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} />
        <Select value={user} onChange={(e) => setUser(e.target.value)}><option value="">كل المستخدمين</option>{(users ?? []).map((u) => <option key={u.id} value={u.id}>{u.full_name} — {u.role_name}</option>)}</Select>
        <Select value={branch} onChange={(e) => setBranch(e.target.value)}><option value="">كل الفروع</option>{(branches ?? []).map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}</Select>
        <Select value={module} onChange={(e) => setModule(e.target.value)}><option value="">كل الأقسام</option>{Object.entries(MODULE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</Select>
        <Select value={action} onChange={(e) => setAction(e.target.value)}><option value="">كل العمليات</option>{Object.entries(ACTION).map(([k, [l]]) => <option key={k} value={k}>{l}</option>)}</Select>
        <div className="relative"><Search className="pointer-events-none absolute start-3 top-2.5 h-4 w-4 text-stone-400" />
          <Input className="ps-9" dir="ltr" placeholder="عنوان IP" value={ip} onChange={(e) => setIp(e.target.value)} /></div>
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setSel} />
      {(data?.length ?? 0) >= limit && <div className="mt-3 text-center"><Button variant="secondary" onClick={() => setLimit(limit + 300)}>تحميل المزيد</Button></div>}

      <Modal open={!!sel} onClose={() => setSel(null)} title="تفاصيل العملية" size="lg">
        {sel && (<div className="space-y-4 text-sm">
          <div className="grid gap-2 sm:grid-cols-2">
            <div><span className="text-brand-300">المستخدم: </span><b>{nameOf(sel)}</b> {sel.role_code && <span className="text-xs text-stone-400">({sel.role_code})</span>}</div>
            <div><span className="text-brand-300">الوقت: </span>{fmtDateTime(sel.created_at)}</div>
            <div><span className="text-brand-300">الفرع: </span>{bName.get(sel.branch_id) ?? '—'}</div>
            <div><span className="text-brand-300">القسم: </span>{MODULE[sel.module] ?? sel.module} <span className="font-mono text-xs" dir="ltr">{sel.table_name}</span></div>
            <div><span className="text-brand-300">العملية: </span>{ACTION[sel.action]?.[0] ?? sel.action}</div>
            <div><span className="text-brand-300">IP: </span><span dir="ltr">{sel.ip_address ?? '—'}</span></div>
            <div className="sm:col-span-2 text-xs text-stone-500" dir="ltr">{sel.user_agent}{sel.device_id ? ` · device ${sel.device_id}` : ''}</div>
          </div>
          {sel.action === 'update' ? (
            <div className="overflow-x-auto"><table className="w-full"><thead className="bg-cream-200 text-xs"><tr><th className="p-2 text-start">الحقل</th><th className="p-2 text-start">قبل</th><th className="p-2 text-start">بعد</th></tr></thead>
              <tbody className="divide-y divide-cream-200">{changed(sel.old_data, sel.new_data).map((k) => (
                <tr key={k}><td className="p-2 font-semibold" dir="ltr">{k}</td><td className="p-2 text-red-700" dir="ltr">{JSON.stringify(sel.old_data?.[k])}</td><td className="p-2 text-emerald-700" dir="ltr">{JSON.stringify(sel.new_data?.[k])}</td></tr>))}</tbody></table></div>
          ) : (
            <pre dir="ltr" className="max-h-80 overflow-auto rounded-xl bg-cream-100 p-3 text-xs">{JSON.stringify(sel.new_data ?? sel.old_data, null, 2)}</pre>
          )}
        </div>)}
      </Modal>
    </>
  )
}
