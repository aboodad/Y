import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Gift, Plus, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDateTime, fmtNum, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { StatCard } from '@/components/shared/StatCard'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Textarea } from '@/components/ui/Field'

interface Bal { id?: string; branch_id: string; branch_name: string; monthly_qty: number; is_active: boolean; allocated: number; used: number; balance: number; used_this_month: number; carried_over: number }

/** الهدايا: حصة شهرية لكل فرع وكشك (افتراضياً 5)، وغير المستخدم يُرحَّل للشهر التالي */
export default function GiftsPage() {
  const qc = useQueryClient()
  const { can, seesAllBranches } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const canQuota = can('gifts', 'update') && seesAllBranches
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), new Date().getMonth(), 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const [filterBranch, setFilterBranch] = useState('')
  const [open, setOpen] = useState(false)
  const [branch, setBranch] = useState(myBranch)
  const [product, setProduct] = useState<PickedProduct | null>(null)
  const [f, setF] = useState({ qty: '1', recipient_name: '', recipient_phone: '', note: '' })
  const [saving, setSaving] = useState(false)
  const [edit, setEdit] = useState<Record<string, string>>({})

  const bal = useQuery({
    queryKey: ['gifts', 'balance'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('fn_gift_balance', { p_branch: null })
      if (error) throw error
      return (data ?? []) as Bal[]
    },
  })
  const hist = useQuery({
    queryKey: ['gifts', 'list', from, to, filterBranch],
    queryFn: async () => {
      let q = supabase.from('gift_issues')
        .select('id,gift_no,branch_id,product_id,qty,recipient_name,recipient_phone,note,issued_at,issued_by, product:products(name), branch:branches(name), issuer:profiles!issued_by(full_name)')
        .gte('issued_at', `${from}T00:00:00`).lte('issued_at', `${to}T23:59:59`).order('issued_at', { ascending: false }).limit(500)
      if (filterBranch) q = q.eq('branch_id', filterBranch)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })

  const refresh = () => { qc.invalidateQueries({ queryKey: ['gifts'] }); qc.invalidateQueries({ queryKey: ['stock-status'] }); qc.invalidateQueries({ queryKey: ['pos-stock'] }) }
  const cur = (bal.data ?? []).find((b) => b.branch_id === (branch || myBranch))
  const mine = (bal.data ?? []).find((b) => b.branch_id === myBranch)

  const issue = async () => {
    if (!product || !(Number(f.qty) > 0)) return toast.error('اختر المنتج وأدخل الكمية')
    setSaving(true)
    const { data, error } = await supabase.rpc('fn_issue_gift', { p: { branch_id: branch || myBranch, product_id: product.id, ...f, qty: Number(f.qty) } })
    setSaving(false)
    if (error) return toast.error(errMsg(error))
    toast.success(`تم صرف الهدية ${data.gift_no} · المتبقي ${fmtNum(data.balance)}`)
    setOpen(false); setProduct(null); setF({ qty: '1', recipient_name: '', recipient_phone: '', note: '' }); refresh()
  }

  const saveQuota = async (b: Bal, active = b.is_active) => {
    const v = Number(edit[b.branch_id] ?? b.monthly_qty)
    if (!(v >= 0)) return toast.error('عدد غير صحيح')
    const { error } = await supabase.rpc('fn_set_gift_quota', { p_branch: b.branch_id, p_monthly: v, p_active: active })
    if (error) return toast.error(errMsg(error))
    toast.success(`تم تحديث حصة ${b.branch_name}`)
    setEdit((e) => { const n = { ...e }; delete n[b.branch_id]; return n }); refresh()
  }

  const balCols: Column<Bal>[] = [
    { key: 'branch_name', header: 'الفرع / الكشك', render: (b) => <b>{b.branch_name}</b> },
    { key: 'monthly_qty', header: 'الحصة الشهرية', render: (b) => canQuota
      ? <div className="flex items-center gap-2"><Input type="number" min={0} className="!w-20" value={edit[b.branch_id] ?? String(Number(b.monthly_qty))}
          onChange={(e) => setEdit({ ...edit, [b.branch_id]: e.target.value })} />
          {edit[b.branch_id] != null && <Button size="sm" onClick={() => saveQuota(b)}>حفظ</Button>}</div>
      : fmtNum(b.monthly_qty) },
    { key: 'carried_over', header: 'مرحَّل من أشهر سابقة', render: (b) => fmtNum(b.carried_over) },
    { key: 'used_this_month', header: 'المصروف هذا الشهر', render: (b) => fmtNum(b.used_this_month) },
    { key: 'balance', header: 'الرصيد المتاح', render: (b) => <Badge tone={Number(b.balance) > 0 ? 'green' : 'red'}>{fmtNum(b.balance)}</Badge> },
    { key: 'is_active', header: 'الحالة', render: (b) => canQuota
      ? <button className="text-xs underline" onClick={() => saveQuota(b, !b.is_active)}>{b.is_active ? 'مفعّلة (إيقاف)' : 'موقوفة (تفعيل)'}</button>
      : (b.is_active ? 'مفعّلة' : 'موقوفة') },
  ]
  const cols: Column<any>[] = [
    { key: 'gift_no', header: 'الرقم', render: (r) => <span dir="ltr" className="text-xs">{r.gift_no}</span> },
    { key: 'issued_at', header: 'التاريخ', render: (r) => fmtDateTime(r.issued_at) },
    { key: 'branch', header: 'الفرع / الكشك', render: (r) => r.branch?.name },
    { key: 'product', header: 'المنتج', render: (r) => <b>{r.product?.name}</b> },
    { key: 'qty', header: 'العدد', render: (r) => fmtNum(r.qty) },
    { key: 'recipient', header: 'المستلم', render: (r) => [r.recipient_name, r.recipient_phone].filter(Boolean).join(' · ') || '—' },
    { key: 'issuer', header: 'صرفها', render: (r) => r.issuer?.full_name ?? '—' },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note ?? '' },
  ]

  return (
    <>
      <PageHeader title="الهدايا" subtitle="حصة شهرية لكل فرع وكشك ومهرجان — أي منتج، والرصيد غير المستخدم يُرحَّل للشهر التالي"
        actions={can('gifts', 'create') && <Button onClick={() => { setBranch(myBranch); setOpen(true) }}><Plus className="h-4 w-4" /> صرف هدية</Button>} />

      {!seesAllBranches && mine && (
        <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="الرصيد المتاح" value={fmtNum(mine.balance)} icon={Gift} tone="green" />
          <StatCard label="الحصة الشهرية" value={fmtNum(mine.monthly_qty)} />
          <StatCard label="مرحَّل من أشهر سابقة" value={fmtNum(mine.carried_over)} tone="blue" />
          <StatCard label="المصروف هذا الشهر" value={fmtNum(mine.used_this_month)} tone="red" />
        </div>
      )}
      <h3 className="mb-2 text-sm font-bold text-brand-700">أرصدة الهدايا</h3>
      <div className="mb-6"><DataTable columns={balCols} rows={(bal.data ?? []).map((b) => ({ ...b, id: b.branch_id }))} loading={bal.isLoading} /></div>

      <h3 className="mb-2 text-sm font-bold text-brand-700">الهدايا المصروفة</h3>
      <div className="mb-3 grid gap-3 sm:grid-cols-3">
        <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
        <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} />
        <BranchSelect includeAll value={filterBranch} onChange={setFilterBranch} />
      </div>
      <DataTable columns={cols} rows={hist.data} loading={hist.isLoading} />

      <Modal open={open} onClose={() => setOpen(false)} title="صرف هدية"
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={saving} onClick={issue}>صرف الهدية</Button></>}>
        <div className="space-y-4">
          <Field label="الفرع / الكشك"><BranchSelect onlyBranches value={branch} onChange={setBranch} /></Field>
          <div className="rounded-xl bg-cream-100 p-3 text-sm">الرصيد المتاح: <b>{fmtNum(cur?.balance ?? 0)}</b> هدية</div>
          <Field label="المنتج *">
            {product ? <div className="flex items-center justify-between rounded-xl border border-cream-400 p-2.5 text-sm"><b>{product.name}</b><button className="text-red-600" onClick={() => setProduct(null)}><Trash2 className="h-4 w-4" /></button></div>
              : <ProductPicker onPick={setProduct} priceField="retail_price" />}
          </Field>
          <Field label="العدد *"><Input type="number" min={1} step="1" value={f.qty} onChange={(e) => setF({ ...f, qty: e.target.value })} /></Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="اسم المستلم"><Input value={f.recipient_name} onChange={(e) => setF({ ...f, recipient_name: e.target.value })} /></Field>
            <Field label="جوال المستلم"><Input dir="ltr" inputMode="tel" value={f.recipient_phone} onChange={(e) => setF({ ...f, recipient_phone: e.target.value })} /></Field>
          </div>
          <Field label="ملاحظة"><Textarea value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></Field>
          <p className="text-xs text-brand-400">تُخصم الهدية من مخزون الفرع وتُسجَّل مصروف «هدايا ترويجية» لا مبيعاً.</p>
        </div>
      </Modal>
    </>
  )
}
