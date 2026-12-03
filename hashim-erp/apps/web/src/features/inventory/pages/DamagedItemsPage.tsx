import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Plus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtMoney, fmtNum, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { fetchCosts, useCanViewCost } from '@/lib/costs'
import { handlePendingApproval } from '@/lib/approvals'
import { Trash2 } from 'lucide-react'

const SRC: Record<string, string> = { manual: 'يدوي', sales_return: 'مرتجع/استبدال', count: 'جرد' }
export const LOSS: Record<string, [string, 'red' | 'blue' | 'purple' | 'gray']> = {
  damaged: ['تالف', 'red'], tester: ['تستر', 'blue'], stolen: ['مسروق / مفقود', 'purple'], other: ['أخرى', 'gray'],
}

export default function DamagedItemsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [filterBranch, setFilterBranch] = useState('')
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), new Date().getMonth(), 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const [open, setOpen] = useState(false)
  const [branch, setBranch] = useState(myBranch)
  const [product, setProduct] = useState<PickedProduct | null>(null)
  const [qty, setQty] = useState('1')
  const [reason, setReason] = useState('')
  const [lossType, setLossType] = useState('damaged')
  const [filterType, setFilterType] = useState('')
  const canCost = useCanViewCost()
  const [saving, setSaving] = useState(false)

  const { data, isLoading } = useQuery({
    queryKey: ['damaged', filterBranch, from, to, filterType, canCost],
    queryFn: async () => {
      let q = supabase.from('damaged_items')
        .select('id,branch_id,product_id,qty,reason,loss_type,source_type,reported_by,damaged_at,created_at, product:products(name), branch:branches(name), reporter:profiles!reported_by(full_name)')
        .gte('damaged_at', from).lte('damaged_at', to).order('damaged_at', { ascending: false }).limit(300)
      if (filterBranch) q = q.eq('branch_id', filterBranch)
      if (filterType) q = q.eq('loss_type', filterType)
      const { data, error } = await q
      if (error) throw error
      // القيمة (بالتكلفة) لمن يملك صلاحية «تكلفة الشراء» فقط
      const costs = canCost ? await fetchCosts('damaged_items', (data ?? []).map((r: any) => r.id)) : {}
      return (data ?? []).map((r: any) => ({ ...r, total_value: costs[r.id] == null ? null : Math.round(Number(r.qty) * costs[r.id] * 1000) / 1000 }))
    },
  })
  const total = (data ?? []).reduce((s: number, r: any) => s + Number(r.total_value ?? 0), 0)
  const qtyBy = (t: string) => (data ?? []).filter((r: any) => r.loss_type === t).reduce((s: number, r: any) => s + Number(r.qty), 0)

  const save = async () => {
    if (!product || !(Number(qty) > 0)) return toast.error('اختر المنتج وأدخل كمية صحيحة')
    if (lossType === 'other' && !reason.trim()) return toast.error('اكتب سبب الصرف')
    setSaving(true)
    const { data: res, error } = await supabase.rpc('fn_sod_insert', { p: { kind: 'loss', row: { branch_id: branch, product_id: product.id, qty: Number(qty), reason: reason || null, loss_type: lossType } } })
    setSaving(false)
    if (error) return toast.error(errMsg(error))
    if (!handlePendingApproval(res)) toast.success(`تم تسجيل «${LOSS[lossType][0]}» وخصمه من المخزون`)
    setOpen(false); setProduct(null); setQty('1'); setReason(''); setLossType('damaged')
    qc.invalidateQueries({ queryKey: ['damaged'] }); qc.invalidateQueries({ queryKey: ['stock-status'] })
  }

  const cols: Column<any>[] = [
    { key: 'damaged_at', header: 'التاريخ', render: (r) => fmtDate(r.damaged_at) },
    { key: 'product', header: 'المنتج', render: (r) => <b>{r.product?.name}</b> },
    { key: 'qty', header: 'الكمية', render: (r) => fmtNum(r.qty) },
    { key: 'branch', header: 'الفرع / المخزن', render: (r) => r.branch?.name },
    { key: 'loss_type', header: 'النوع', render: (r) => <Badge tone={LOSS[r.loss_type]?.[1] ?? 'gray'}>{LOSS[r.loss_type]?.[0] ?? r.loss_type}</Badge> },
    { key: 'reason', header: 'السبب', render: (r) => r.reason ?? '—' },
    { key: 'source', header: 'المصدر', render: (r) => <Badge tone={r.source_type === 'manual' ? 'amber' : 'blue'}>{SRC[r.source_type]}</Badge> },
    { key: 'reporter', header: 'الموظف', render: (r) => r.reporter?.full_name ?? '—' },
    ...(canCost ? [{ key: 'total_value', header: 'القيمة', render: (r: any) => <b className="text-red-700">{fmtMoney(r.total_value)}</b> }] : []),
  ]

  return (
    <>
      <PageHeader title="التالف والفاقد" subtitle="مصروفات البضاعة: تالف، تستر، مسروق، وغيرها — تُخصم من المخزون"
        actions={can('damaged', 'create') && <Button onClick={() => setOpen(true)}><Plus className="h-4 w-4" /> تسجيل مصروف بضاعة</Button>} />
      <div className="mb-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
        <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} />
        {seesAllBranches ? <BranchSelect includeAll value={filterBranch} onChange={setFilterBranch} /> : <div />}
        <Select value={filterType} onChange={(e) => setFilterType(e.target.value)}><option value="">كل الأنواع</option>{Object.entries(LOSS).map(([k, v]) => <option key={k} value={k}>{v[0]}</option>)}</Select>
      </div>
      <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-5">
        {Object.entries(LOSS).map(([k, v]) => <StatCard key={k} label={v[0]} value={fmtNum(qtyBy(k))} sub="حبة" />)}
        {canCost && <StatCard label="إجمالي القيمة" value={fmtMoney(total)} tone="red" />}
      </div>
      <DataTable columns={cols} rows={data} loading={isLoading} />

      <Modal open={open} onClose={() => setOpen(false)} title="تسجيل مصروف بضاعة" footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={saving} onClick={save}>حفظ</Button></>}>
        <div className="space-y-4">
          {seesAllBranches && <Field label="الفرع / المخزن"><BranchSelect value={branch} onChange={setBranch} /></Field>}
          <Field label="المنتج *">
            {product ? <div className="flex items-center justify-between rounded-xl border border-cream-400 p-2.5 text-sm"><b>{product.name}</b><button className="text-xs text-red-600" onClick={() => setProduct(null)}><Trash2 className="h-4 w-4" /></button></div>
              : <ProductPicker onPick={setProduct} />}
          </Field>
          <Field label="النوع *">
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
              {Object.entries(LOSS).map(([k, v]) => (
                <button key={k} type="button" onClick={() => setLossType(k)}
                  className={`rounded-xl border p-2.5 text-sm font-semibold ${lossType === k ? 'border-brand-600 bg-brand-50 text-brand-800' : 'border-cream-400 bg-white text-brand-500'}`}>{v[0]}</button>
              ))}
            </div>
          </Field>
          <Field label="الكمية *"><Input type="number" min={0} step="any" value={qty} onChange={(e) => setQty(e.target.value)} /></Field>
          <Field label={lossType === 'other' ? 'السبب *' : 'السبب / التفاصيل'}><Textarea value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
          <p className="text-xs text-brand-400">تُخصم الكمية من المخزون تلقائياً وتُسجَّل في الحسابات حسب النوع (تالف، تستر، مسروقات).</p>
        </div>
      </Modal>
    </>
  )
}
