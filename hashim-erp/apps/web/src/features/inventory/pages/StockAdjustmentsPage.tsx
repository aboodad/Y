import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Plus, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtMoney, fmtNum, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { ProductPicker } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import type { Tone } from '@/lib/status'
import { handlePendingApproval } from '@/lib/approvals'

const KIND: Record<string, [string, Tone]> = { opening: ['رصيد أول المدة', 'blue'], increase: ['تسوية بالزيادة', 'green'], decrease: ['تسوية بالعجز', 'red'] }
type Item = { product_id: string; name: string; qty: string; unit_cost: string }

/** تسويات المخزون: إدخال أرصدة أول المدة، وإضافة/خصم كميات بسبب موثّق — كلها بقيد محاسبي تلقائي */
export default function StockAdjustmentsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const [branch, setBranch] = useState('')
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [f, setF] = useState({ branch_id: myBranch, adj_date: toISODate(new Date()), kind: 'increase', reason: '', account_id: '' })
  const [items, setItems] = useState<Item[]>([])

  const { data, isLoading } = useQuery({
    queryKey: ['stock-adjustments', branch],
    queryFn: async () => {
      let q = supabase.from('v_stock_adjustments').select('*').order('created_at', { ascending: false }).limit(300)
      if (branch) q = q.eq('branch_id', branch)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })
  const { data: vitems } = useQuery({
    queryKey: ['stock-adjustment-items', view?.id], enabled: !!view,
    queryFn: async () => (await supabase.from('stock_adjustment_items').select('*, product:products(name,sku)').eq('adjustment_id', view.id)).data ?? [],
  })

  const add = (p: { id: string; name: string; cost_price: number }) => {
    if (items.some((i) => i.product_id === p.id)) return
    setItems((s) => [...s, { product_id: p.id, name: p.name, qty: '1', unit_cost: f.kind === 'decrease' ? '' : String(p.cost_price || '') }])
  }
  const setItem = (i: number, k: keyof Item, v: string) => setItems((s) => s.map((x, j) => (j === i ? { ...x, [k]: v } : x)))
  const save = async () => {
    const list = items.filter((i) => Number(i.qty) > 0)
    if (!list.length) return toast.error('أضف منتجاً واحداً على الأقل')
    if (f.kind !== 'opening' && !f.reason.trim()) return toast.error('اذكر سبب التسوية')
    setBusy(true)
    const { data: r, error } = await supabase.rpc('fn_post_stock_adjustment', { p: {
      branch_id: f.branch_id || myBranch, adj_date: f.adj_date, kind: f.kind, reason: f.reason || null, account_id: f.account_id || null,
      items: list.map((i) => ({ product_id: i.product_id, qty: Number(i.qty), ...(f.kind !== 'decrease' && i.unit_cost !== '' ? { unit_cost: Number(i.unit_cost) } : {}) })),
    } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    if (!handlePendingApproval(r)) toast.success(`تم ترحيل التسوية ${(r as any)?.adj_no ?? ''}`)
    setOpen(false)
    ;['stock-adjustments', 'stock', 'journal', 'acc-report', 'product-picker'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  }

  const cols: Column<any>[] = [
    { key: 'adj_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.adj_no}</span> },
    { key: 'adj_date', header: 'التاريخ', render: (r) => fmtDate(r.adj_date) },
    { key: 'kind', header: 'النوع', render: (r) => <StatusBadge map={KIND} value={r.kind} /> },
    { key: 'branch', header: 'الموقع', render: (r) => r.branch_name },
    { key: 'reason', header: 'السبب', render: (r) => r.reason ?? '—' },
    { key: 'account', header: 'الحساب المقابل', render: (r) => (r.account_code ? `${r.account_code} — ${r.account_name}` : '—') },
    { key: 'items_count', header: 'البنود', render: (r) => r.items_count },
    { key: 'total_value', header: 'القيمة', render: (r) => <b>{fmtMoney(r.total_value)}</b> },
  ]

  return (
    <>
      <PageHeader title="تسويات المخزون" subtitle="أرصدة أول المدة وتسويات الزيادة والعجز بسبب موثّق (بقيد تلقائي)"
        actions={<>
          {seesAllBranches && <BranchSelect includeAll value={branch} onChange={setBranch} className="w-44" />}
          {can('stock_adjustments', 'create') && <Button onClick={() => { setItems([]); setF({ branch_id: myBranch, adj_date: toISODate(new Date()), kind: 'increase', reason: '', account_id: '' }); setOpen(true) }}><Plus className="h-4 w-4" /> تسوية جديدة</Button>}
        </>} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title="تسوية مخزون"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>ترحيل التسوية</Button></>}>
        <div className="mb-4 grid gap-3 sm:grid-cols-4">
          <Field label="النوع"><Select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}>
            {Object.entries(KIND).map(([k, [l]]) => <option key={k} value={k}>{l}</option>)}</Select></Field>
          <Field label="الموقع"><BranchSelect value={f.branch_id} onChange={(v) => setF({ ...f, branch_id: v })} /></Field>
          <Field label="التاريخ"><Input type="date" value={f.adj_date} onChange={(e) => setF({ ...f, adj_date: e.target.value })} /></Field>
          <Field label={f.kind === 'opening' ? 'ملاحظة' : 'السبب *'}><Input value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} /></Field>
          {f.kind !== 'opening' && <Field label="الحساب المقابل" hint="فارغ = حساب «تسويات المخزون» في إعدادات الترحيل" className="sm:col-span-2"><AccountSelect value={f.account_id} onChange={(v) => setF({ ...f, account_id: v })} /></Field>}
        </div>
        {f.kind === 'decrease' && <p className="mb-3 text-xs text-brand-400">تكلفة الخصم تُحتسب تلقائياً من دفعات المخزون حسب ترتيب الصرف (FIFO/LIFO).</p>}
        <div className="grid gap-4 lg:grid-cols-2">
          <ProductPicker onPick={add} />
          <div className="space-y-2">
            {items.map((it, i) => (
              <div key={it.product_id} className="grid grid-cols-12 items-center gap-2 rounded-xl border border-cream-300 p-2">
                <div className="col-span-12 truncate text-sm font-semibold sm:col-span-5">{it.name}</div>
                <Input className="col-span-5 sm:col-span-3" type="number" inputMode="decimal" min={0} step="any" placeholder="الكمية" value={it.qty} onChange={(e) => setItem(i, 'qty', e.target.value)} />
                {f.kind !== 'decrease' ? <Input className="col-span-5 sm:col-span-3" type="number" inputMode="decimal" min={0} step="any" placeholder="تكلفة الوحدة" value={it.unit_cost} onChange={(e) => setItem(i, 'unit_cost', e.target.value)} /> : <span className="col-span-5 text-xs text-brand-300 sm:col-span-3">تكلفة تلقائية</span>}
                <button className="col-span-2 flex h-10 items-center justify-center rounded-lg text-red-500 hover:bg-red-50 sm:col-span-1" onClick={() => setItems((s) => s.filter((_, j) => j !== i))}><Trash2 className="mx-auto h-4 w-4" /></button>
              </div>
            ))}
            {!items.length && <div className="rounded-xl border border-dashed border-cream-400 p-8 text-center text-sm text-brand-300">اختر المنتجات من القائمة</div>}
          </div>
        </div>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`${view?.adj_no ?? ''} — ${view ? KIND[view.kind]?.[0] : ''}`}>
        <p className="mb-3 text-sm text-brand-500">{fmtDate(view?.adj_date)} · {view?.branch_name} · {view?.reason ?? ''}</p>
        <div className="overflow-x-auto"><table className="w-full text-sm"><thead className="bg-cream-100 text-xs text-brand-700"><tr><th className="p-2 text-start">المنتج</th><th className="p-2 text-start">الكمية</th><th className="p-2 text-start">تكلفة الوحدة</th><th className="p-2 text-start">القيمة</th></tr></thead>
          <tbody className="divide-y divide-cream-200">{(vitems ?? []).map((i: any) => (
            <tr key={i.id}><td className="p-2">{i.product?.name}</td><td className="p-2">{fmtNum(i.qty)}</td><td className="p-2">{fmtMoney(i.unit_cost, false)}</td><td className="p-2 font-bold">{fmtMoney(i.line_value, false)}</td></tr>))}</tbody></table></div>
      </Modal>
    </>
  )
}
