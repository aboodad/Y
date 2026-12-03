import { useEffect, useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowRight, CheckCircle2, Plus, RotateCcw, Save, Trash2 } from 'lucide-react'
import clsx from 'clsx'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useBranches } from '@/hooks/useLookups'
import { fmtMoney, round2 } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import { CostCenterSelect, useHasCostCenters } from '@/features/accounting/components/CostCenterSelect'
import { useAccounts, useCostCenters, useReportRpc } from '@/features/accounting/hooks'
import { TableSkeleton } from '@/components/ui/Skeleton'
import { t } from '@/lib/i18n'

const MONTHS = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر']
const MK = ['m01', 'm02', 'm03', 'm04', 'm05', 'm06', 'm07', 'm08', 'm09', 'm10', 'm11', 'm12'] as const
type Line = { id?: string; account_id: string; cost_center_id: string; m: string[] }

/** الموازنات التقديرية: مبالغ شهرية لكل حساب (ومركز تكلفة) ومقارنتها بالفعلي من القيود */
export default function BudgetsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const { data: branches } = useBranches()
  const [selected, setSelected] = useState<any | null>(null)
  const [open, setOpen] = useState(false)
  const [nf, setNf] = useState({ name: '', year: String(new Date().getFullYear()), branch_id: '', note: '' })

  const { data, isLoading } = useQuery({
    queryKey: ['budgets'],
    queryFn: async () => (await supabase.from('budgets').select('*, branch:branches(name)').order('year', { ascending: false }).order('created_at', { ascending: false })).data ?? [],
  })
  const create = async () => {
    if (!nf.name.trim()) return toast.error('أدخل اسم الموازنة')
    const { data: b, error } = await supabase.from('budgets').insert({ name: nf.name.trim(), year: Number(nf.year), branch_id: nf.branch_id || null, note: nf.note || null }).select('*, branch:branches(name)').single()
    if (error) return toast.error(errMsg(error))
    toast.success('تم إنشاء الموازنة'); setOpen(false); qc.invalidateQueries({ queryKey: ['budgets'] }); setSelected(b)
  }

  if (selected) return <BudgetDetail budget={selected} onBack={() => { setSelected(null); qc.invalidateQueries({ queryKey: ['budgets'] }) }} />

  const cols: Column<any>[] = [
    { key: 'name', header: 'الموازنة', render: (r) => <b>{r.name}</b> },
    { key: 'year', header: 'السنة', render: (r) => r.year },
    { key: 'branch', header: 'النطاق', render: (r) => r.branch?.name ?? 'كل الفروع' },
    { key: 'status', header: 'الحالة', render: (r) => <Badge tone={r.status === 'approved' ? 'green' : 'amber'}>{r.status === 'approved' ? 'معتمدة' : 'مسودة'}</Badge> },
    { key: 'note', header: 'ملاحظات', render: (r) => r.note ?? '—' },
  ]
  return (
    <>
      <PageHeader title="الموازنات التقديرية" subtitle="خطة الإيرادات والمصروفات الشهرية ومقارنتها بالفعلي"
        actions={can('budgets', 'create') && <Button onClick={() => { setNf({ name: '', year: String(new Date().getFullYear()), branch_id: '', note: '' }); setOpen(true) }}><Plus className="h-4 w-4" /> موازنة جديدة</Button>} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setSelected} />
      <Modal open={open} onClose={() => setOpen(false)} title="موازنة جديدة"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button onClick={create}>إنشاء</Button></>}>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="الاسم"><Input value={nf.name} onChange={(e) => setNf({ ...nf, name: e.target.value })} /></Field>
          <Field label="السنة"><Input type="number" value={nf.year} onChange={(e) => setNf({ ...nf, year: e.target.value })} /></Field>
          <Field label="النطاق"><Select value={nf.branch_id} onChange={(e) => setNf({ ...nf, branch_id: e.target.value })}>
            {seesAllBranches && <option value="">كل الفروع</option>}
            {(branches ?? []).filter((b) => b.is_active).map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</Select></Field>
          <Field label="ملاحظات"><Input value={nf.note} onChange={(e) => setNf({ ...nf, note: e.target.value })} /></Field>
        </div>
      </Modal>
    </>
  )
}

function BudgetDetail({ budget, onBack }: { budget: any; onBack: () => void }) {
  const qc = useQueryClient()
  const { can } = usePermission()
  const hasCC = useHasCostCenters()
  const { data: accounts } = useAccounts()
  const { data: ccs } = useCostCenters()
  const [tab, setTab] = useState<'plan' | 'actual'>('plan')
  const [status, setStatus] = useState<string>(budget.status)
  const [lines, setLines] = useState<Line[]>([])
  const [removed, setRemoved] = useState<string[]>([])
  const [busy, setBusy] = useState(false)
  const [range, setRange] = useState({ from: 1, to: 12 })
  const editable = status === 'draft' && can('budgets', 'update')

  const { data: saved, isLoading } = useQuery({
    queryKey: ['budget-lines', budget.id],
    queryFn: async () => (await supabase.from('budget_lines').select('*').eq('budget_id', budget.id)).data ?? [],
  })
  useEffect(() => {
    if (saved) setLines(saved.map((l: any) => ({ id: l.id, account_id: l.account_id, cost_center_id: l.cost_center_id ?? '', m: MK.map((k) => (Number(l[k]) ? String(l[k]) : '')) })))
  }, [saved])
  const vs = useReportRpc<any>([budget.id, range.from, range.to, status], 'fn_budget_vs_actual', { p_budget: budget.id, p_from_month: range.from, p_to_month: range.to }, tab === 'actual')

  const accName = useMemo(() => new Map((accounts ?? []).map((a) => [a.id, `${a.code} — ${a.name}`])), [accounts])
  const ccName = useMemo(() => new Map((ccs ?? []).map((c) => [c.id, c.name])), [ccs])
  const setCell = (i: number, j: number, v: string) => setLines((ls) => ls.map((l, k) => (k === i ? { ...l, m: l.m.map((x, n) => (n === j ? v : x)) } : l)))
  const spread = (i: number) => {
    const total = Number(window.prompt(t('المبلغ السنوي يوزَّع بالتساوي على 12 شهراً')) ?? '')
    if (!(total > 0)) return
    const each = round2(total / 12); const last = round2(total - each * 11)
    setLines((ls) => ls.map((l, k) => (k === i ? { ...l, m: MK.map((_, n) => String(n === 11 ? last : each)) } : l)))
  }
  const rowTotal = (l: Line) => l.m.reduce((s, x) => s + Number(x || 0), 0)

  const save = async () => {
    if (lines.some((l) => !l.account_id)) return toast.error('اختر الحساب لكل سطر')
    setBusy(true)
    try {
      if (removed.length) { const r = await supabase.from('budget_lines').delete().in('id', removed); if (r.error) throw r.error }
      for (const l of lines) {
        const row: Record<string, unknown> = { budget_id: budget.id, account_id: l.account_id, cost_center_id: l.cost_center_id || null }
        MK.forEach((k, n) => { row[k] = Number(l.m[n] || 0) })
        const r = l.id ? await supabase.from('budget_lines').update(row).eq('id', l.id) : await supabase.from('budget_lines').insert(row)
        if (r.error) throw r.error
      }
      toast.success('تم حفظ الموازنة'); setRemoved([]); qc.invalidateQueries({ queryKey: ['budget-lines', budget.id] })
    } catch (e) { toast.error(errMsg(e)) }
    setBusy(false)
  }
  const setBudgetStatus = async (s: 'approved' | 'draft') => {
    if (!(await askConfirm({ title: s === 'approved' ? 'اعتماد الموازنة؟' : 'إعادة الموازنة لمسودة؟', description: s === 'approved' ? 'لن يمكن تعديل الأرقام بعد الاعتماد.' : undefined, confirmLabel: 'تأكيد' }))) return
    const { error } = await supabase.rpc('fn_set_budget_status', { p_id: budget.id, p_status: s })
    if (error) return toast.error(errMsg(error))
    setStatus(s); toast.success('تم')
  }

  const vrows = (vs.data ?? []).map((r: any) => ({ ...r, id: r.line_id }))
  const vcols: Column<any>[] = [
    { key: 'account', header: 'الحساب', render: (r) => <>{r.account_code} — {r.account_name}{r.cost_center_name && <div className="text-xs text-brand-300">{r.cost_center_name}</div>}</> },
    { key: 'budget', header: 'المخطط', render: (r) => fmtMoney(r.budget) },
    { key: 'actual', header: 'الفعلي', render: (r) => fmtMoney(r.actual) },
    { key: 'variance', header: 'الانحراف', render: (r) => {
      const bad = r.account_type === 'expense' ? Number(r.variance) > 0 : Number(r.variance) < 0
      return <b className={clsx(Number(r.variance) !== 0 && (bad ? 'text-red-600' : 'text-emerald-700'))}>{fmtMoney(r.variance)}</b>
    } },
    { key: 'pct', header: 'نسبة التنفيذ', render: (r) => (Number(r.budget) ? `${Math.round((Number(r.actual) / Number(r.budget)) * 100)}%` : '—') },
  ]

  return (
    <>
      <PageHeader title={`${budget.name} — ${budget.year}`} subtitle={budget.branch?.name ?? 'كل الفروع'}
        actions={<>
          <Badge tone={status === 'approved' ? 'green' : 'amber'}>{status === 'approved' ? 'معتمدة' : 'مسودة'}</Badge>
          {can('budgets', 'approve') && status === 'draft' && <Button variant="success" onClick={() => setBudgetStatus('approved')}><CheckCircle2 className="h-4 w-4" /> اعتماد</Button>}
          {can('budgets', 'approve') && status === 'approved' && <Button variant="secondary" onClick={() => setBudgetStatus('draft')}><RotateCcw className="h-4 w-4" /> إعادة لمسودة</Button>}
          <Button variant="secondary" onClick={onBack}><ArrowRight className="h-4 w-4" /> الموازنات</Button>
        </>} />
      <Tabs tabs={[['plan', 'الخطة الشهرية'], ['actual', 'المخطط مقابل الفعلي']] as const} value={tab} onChange={setTab} />
      {tab === 'plan' ? (isLoading ? <TableSkeleton rows={6} cols={8} /> : (
        <div className="card overflow-x-auto p-3">
          <table className="w-full min-w-[1200px] text-xs">
            <thead className="bg-cream-100 text-brand-700"><tr>
              <th className="p-2 text-start">الحساب</th>{hasCC && <th className="p-2 text-start">مركز التكلفة</th>}
              {MONTHS.map((m) => <th key={m} className="p-2 text-start">{m}</th>)}<th className="p-2 text-start">الإجمالي</th><th />
            </tr></thead>
            <tbody className="divide-y divide-cream-200">
              {lines.map((l, i) => (
                <tr key={l.id ?? `n${i}`}>
                  <td className="w-64 p-1">{editable ? <AccountSelect types={['revenue', 'expense', 'asset', 'liability', 'equity']} value={l.account_id} onChange={(v) => setLines((ls) => ls.map((x, k) => (k === i ? { ...x, account_id: v } : x)))} /> : accName.get(l.account_id)}</td>
                  {hasCC && <td className="w-40 p-1">{editable ? <CostCenterSelect value={l.cost_center_id} onChange={(v) => setLines((ls) => ls.map((x, k) => (k === i ? { ...x, cost_center_id: v } : x)))} /> : (ccName.get(l.cost_center_id) ?? '—')}</td>}
                  {l.m.map((v, j) => <td key={j} className="p-1">{editable ? <Input className="w-20 px-2" type="number" step="any" value={v} onChange={(e) => setCell(i, j, e.target.value)} /> : fmtMoney(v || 0, false)}</td>)}
                  <td className="p-1 font-bold">{fmtMoney(rowTotal(l), false)}</td>
                  <td className="p-1">{editable && <div className="flex gap-1">
                    <Button size="sm" variant="ghost" onClick={() => spread(i)}>توزيع</Button>
                    <Button size="sm" variant="ghost" className="text-red-600" onClick={() => { if (l.id) setRemoved((r) => [...r, l.id!]); setLines((ls) => ls.filter((_, k) => k !== i)) }}><Trash2 className="h-4 w-4" /></Button>
                  </div>}</td>
                </tr>
              ))}
              {!lines.length && <tr><td colSpan={16} className="p-10 text-center text-brand-300">أضف بنود الموازنة</td></tr>}
            </tbody>
          </table>
          {editable && <div className="mt-3 flex justify-between">
            <Button variant="secondary" size="sm" onClick={() => setLines((ls) => [...ls, { account_id: '', cost_center_id: '', m: MK.map(() => '') }])}><Plus className="h-4 w-4" /> بند</Button>
            <Button loading={busy} onClick={save}><Save className="h-4 w-4" /> حفظ</Button>
          </div>}
        </div>
      )) : (<>
        <div className="mb-4 flex flex-wrap items-center gap-2">
          <span className="text-sm text-brand-500">من شهر</span>
          <Select className="w-32" value={range.from} onChange={(e) => setRange({ ...range, from: Number(e.target.value) })}>{MONTHS.map((m, i) => <option key={m} value={i + 1}>{m}</option>)}</Select>
          <span className="text-sm text-brand-500">إلى</span>
          <Select className="w-32" value={range.to} onChange={(e) => setRange({ ...range, to: Number(e.target.value) })}>{MONTHS.map((m, i) => <option key={m} value={i + 1}>{m}</option>)}</Select>
        </div>
        <DataTable columns={vcols} rows={vrows} loading={vs.isLoading} empty="لا توجد بنود في الموازنة" />
        <p className="mt-3 text-xs text-brand-300">المصروفات: الانحراف الموجب (تجاوز) بالأحمر. الإيرادات: الانحراف السالب (نقص) بالأحمر.</p>
      </>)}
    </>
  )
}
