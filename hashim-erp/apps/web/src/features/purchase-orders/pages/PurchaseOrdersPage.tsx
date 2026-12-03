import { useMemo, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Check, PackageCheck, Pencil, Plus, Printer, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useCompany, useCurrencyInfo, useMainWarehouse, useSuppliers } from '@/hooks/useLookups'
import { fmtDate, fmtFc, fmtMoney, fmtNum, round2, toISODate } from '@/lib/formatters'
import { PO_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'

interface Line { product_id: string; name: string; qty: number; unit_cost: number; discount: number; tax_rate: number }

/** أوامر الشراء: إنشاء ← اعتماد ← استلام (كلي/جزئي) يولّد فاتورة الشراء ويُدخل البضاعة */
export default function PurchaseOrdersPage() {
  const qc = useQueryClient()
  const nav = useNavigate()
  const { can } = usePermission()
  const { data: suppliers } = useSuppliers()
  const { data: main } = useMainWarehouse()
  const { data: company } = useCompany()
  const { byCode, isForeign } = useCurrencyInfo()
  const [status, setStatus] = useState('open')
  const [open, setOpen] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const [h, setH] = useState({ id: '', supplier_id: '', order_date: toISODate(new Date()), expected_date: '', discount: '', note: '' })
  const [lines, setLines] = useState<Line[]>([])

  const { data, isLoading } = useQuery({
    queryKey: ['purchase_orders', status],
    queryFn: async () => {
      let q = supabase.from('purchase_orders').select('*, supplier:suppliers(name), branch:branches(name), items:purchase_order_items(*, product:products(name,sku))')
        .order('order_date', { ascending: false }).order('created_at', { ascending: false }).limit(300)
      if (status === 'open') q = q.in('status', ['draft', 'approved', 'partially_received'])
      else if (status !== 'all') q = q.eq('status', status)
      const { data, error } = await q
      if (error) throw error
      return data ?? []
    },
  })

  const sup = suppliers?.find((s: any) => s.id === h.supplier_id)
  const ci = byCode(sup?.currency_code)
  const money = (n: number, code?: string | null) => (isForeign(code) ? fmtFc(n, byCode(code)?.symbol ?? '', byCode(code)?.decimals) : fmtMoney(n))
  const totals = useMemo(() => {
    let sub = 0, disc = 0, tax = 0
    lines.forEach((l) => { const net = l.qty * l.unit_cost - l.discount; sub += l.qty * l.unit_cost; disc += l.discount; tax += round2((net * l.tax_rate) / 100) })
    const hd = Number(h.discount) || 0
    return { sub: round2(sub), tax: round2(tax), total: round2(sub - disc - hd + tax) }
  }, [lines, h.discount])

  const add = (p: PickedProduct) => {
    if (lines.some((l) => l.product_id === p.id)) return toast.info('المنتج مضاف مسبقاً')
    setLines([...lines, { product_id: p.id, name: p.name, qty: 1, unit_cost: isForeign(sup?.currency_code) ? 0 : Number(p.cost_price), discount: 0, tax_rate: 0 }])
  }
  const upd = (i: number, patch: Partial<Line>) => setLines(lines.map((l, k) => (k === i ? { ...l, ...patch } : l)))
  const openEdit = (o?: any) => {
    if (o) {
      setH({ id: o.id, supplier_id: o.supplier_id, order_date: o.order_date, expected_date: o.expected_date ?? '', discount: '', note: o.note ?? '' })
      setLines((o.items ?? []).map((i: any) => ({ product_id: i.product_id, name: i.product?.name, qty: Number(i.qty), unit_cost: Number(i.unit_cost), discount: Number(i.discount), tax_rate: Number(i.tax_rate) })))
    } else { setH({ id: '', supplier_id: '', order_date: toISODate(new Date()), expected_date: '', discount: '', note: '' }); setLines([]) }
    setView(null); setOpen(true)
  }
  const save = async () => {
    if (!h.supplier_id || !lines.length) return toast.error('اختر المورد وأضف منتجاً واحداً على الأقل')
    if (lines.some((l) => !(l.qty > 0))) return toast.error('الكميات يجب أن تكون أكبر من صفر')
    setBusy(true)
    const p: Record<string, unknown> = { ...h, branch_id: main?.id, discount: Number(h.discount) || 0,
      items: lines.map((l) => ({ product_id: l.product_id, qty: l.qty, unit_cost: l.unit_cost, discount: l.discount, tax_rate: l.tax_rate })) }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    const { data: res, error } = await supabase.rpc('fn_save_purchase_order', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(`تم الحفظ ${(res as any)?.po_no ?? ''}`); setOpen(false)
    qc.invalidateQueries({ queryKey: ['purchase_orders'] })
  }
  const act = async (o: any, st: string) => {
    if (st === 'cancelled' && !(await askConfirm({ title: `إلغاء أمر الشراء ${o.po_no}؟`, confirmLabel: 'إلغاء الأمر', tone: 'danger', hold: true }))) return
    if (st === 'received' && !(await askConfirm({ title: 'إقفال الأمر دون استلام الباقي؟', confirmLabel: 'إقفال', tone: 'brand' }))) return
    const { error } = await supabase.rpc('fn_set_purchase_order_status', { p_id: o.id, p_status: st })
    if (error) return toast.error(errMsg(error))
    toast.success('تم'); setView(null); qc.invalidateQueries({ queryKey: ['purchase_orders'] })
  }

  const cols: Column<any>[] = [
    { key: 'po_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.po_no}</span> },
    { key: 'order_date', header: 'التاريخ', render: (r) => fmtDate(r.order_date) },
    { key: 'supplier', header: 'المورد', render: (r) => r.supplier?.name },
    { key: 'expected_date', header: 'الوصول المتوقع', render: (r) => fmtDate(r.expected_date) },
    { key: 'progress', header: 'المستلم', render: (r) => { const q = (r.items ?? []).reduce((s: number, i: any) => s + Number(i.qty), 0); const rc = (r.items ?? []).reduce((s: number, i: any) => s + Number(i.received_qty), 0); return `${fmtNum(rc)} / ${fmtNum(q)}` } },
    { key: 'total', header: 'الإجمالي', render: (r) => <b>{money(Number(r.total), r.currency_code)}</b> },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={PO_STATUS} value={r.status} /> },
  ]

  return (
    <>
      <PageHeader title="أوامر الشراء" subtitle="اطلب من المورد، اعتمد الأمر، ثم استلم البضاعة (كلياً أو على دفعات) فتُنشأ فاتورة الشراء تلقائياً"
        actions={<>
          <Select value={status} onChange={(e) => setStatus(e.target.value)} className="w-40">
            <option value="open">المفتوحة</option><option value="received">المستلمة</option><option value="cancelled">الملغاة</option><option value="all">الكل</option></Select>
          {can('purchase_orders', 'create') && <Button onClick={() => openEdit()}><Plus className="h-4 w-4" /> أمر شراء</Button>}
        </>} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد أوامر شراء" />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title={h.id ? 'تعديل أمر الشراء' : 'أمر شراء جديد'}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>حفظ كمسودة</Button></>}>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="المورد *"><Select value={h.supplier_id} onChange={(e) => setH((s) => ({ ...s, supplier_id: e.target.value }))}>
            <option value="">— اختر —</option>{(suppliers ?? []).map((s: any) => <option key={s.id} value={s.id}>{s.name}{s.currency_code ? ` (${s.currency_code})` : ''}</option>)}</Select></Field>
          <Field label="التاريخ"><Input type="date" value={h.order_date} onChange={(e) => setH((s) => ({ ...s, order_date: e.target.value }))} /></Field>
          <Field label="الوصول المتوقع"><Input type="date" value={h.expected_date} onChange={(e) => setH((s) => ({ ...s, expected_date: e.target.value }))} /></Field>
        </div>
        <Field label="إضافة منتج" className="mt-4"><ProductPicker onPick={add} maxHeight="max-h-40" /></Field>
        <div className="mt-3 overflow-x-auto rounded-lg border border-cream-300">
          <table className="w-full text-sm"><thead className="bg-cream-200 text-xs"><tr><th className="p-2 text-start">المنتج</th><th className="p-2 text-start">الكمية</th><th className="p-2 text-start">سعر الشراء{ci && !ci.is_base ? ` (${ci.symbol})` : ''}</th><th className="p-2 text-start">الخصم</th><th className="p-2 text-start">ضريبة %</th><th /></tr></thead>
            <tbody className="divide-y divide-cream-200">
              {!lines.length && <tr><td colSpan={6} className="p-6 text-center text-stone-400">لم تُضف منتجات</td></tr>}
              {lines.map((l, i) => (
                <tr key={l.product_id}>
                  <td className="p-2 font-semibold">{l.name}</td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-20" value={l.qty} onChange={(e) => upd(i, { qty: Number(e.target.value) })} /></td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-24" value={l.unit_cost} onChange={(e) => upd(i, { unit_cost: Number(e.target.value) })} /></td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-20" value={l.discount} onChange={(e) => upd(i, { discount: Number(e.target.value) })} /></td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-16" value={l.tax_rate} onChange={(e) => upd(i, { tax_rate: Number(e.target.value) })} /></td>
                  <td className="p-2"><button className="p-1 text-red-500" onClick={() => setLines(lines.filter((_, k) => k !== i))}><Trash2 className="h-4 w-4" /></button></td>
                </tr>))}
            </tbody></table>
        </div>
        <div className="mt-3 grid gap-4 lg:grid-cols-2">
          <Field label="ملاحظات للمورد"><Textarea value={h.note} onChange={(e) => setH((s) => ({ ...s, note: e.target.value }))} /></Field>
          <div className="space-y-2 rounded-xl bg-cream-100 p-4 text-sm">
            <div className="flex justify-between"><span>المجموع</span><span>{money(totals.sub, sup?.currency_code)}</span></div>
            <div className="flex items-center justify-between"><span>خصم إضافي</span><Input type="number" min={0} step="any" className="!w-28 text-end" value={h.discount} onChange={(e) => setH((s) => ({ ...s, discount: e.target.value }))} /></div>
            <div className="flex justify-between"><span>الضريبة</span><span>{money(totals.tax, sup?.currency_code)}</span></div>
            <div className="flex justify-between border-t border-cream-300 pt-2 text-lg font-bold text-brand-700"><span>الإجمالي</span><span>{money(totals.total, sup?.currency_code)}</span></div>
          </div>
        </div>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`أمر الشراء ${view?.po_no ?? ''}`}
        footer={view && <>
          {view.status === 'draft' && can('purchase_orders', 'update') && <Button variant="secondary" onClick={() => openEdit(view)}><Pencil className="h-4 w-4" /> تعديل</Button>}
          {view.status === 'draft' && can('purchase_orders', 'approve') && <Button variant="success" onClick={() => act(view, 'approved')}><Check className="h-4 w-4" /> اعتماد</Button>}
          {['approved', 'partially_received'].includes(view.status) && can('purchases', 'create') && <Button variant="gold" onClick={() => nav(`/purchases/new?po=${view.id}`)}><PackageCheck className="h-4 w-4" /> استلام البضاعة</Button>}
          {view.status === 'partially_received' && can('purchase_orders', 'approve') && <Button variant="secondary" onClick={() => act(view, 'received')}>إقفال دون الباقي</Button>}
          {['draft', 'approved', 'partially_received'].includes(view.status) && can('purchase_orders', 'cancel') && <Button variant="danger" onClick={() => act(view, 'cancelled')}><Ban className="h-4 w-4" /></Button>}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>}>
        {view && (
          <div id="report-print" className="space-y-3 text-sm">
            <div className="text-center"><div className="text-lg font-bold text-brand-800">{company?.name}</div><div className="font-bold">أمر شراء</div><div className="font-mono text-xs" dir="ltr">{view.po_no}</div></div>
            <div className="grid grid-cols-2 gap-2">
              <div><span className="text-brand-400">المورد: </span><b>{view.supplier?.name}</b></div>
              <div><span className="text-brand-400">التاريخ: </span>{fmtDate(view.order_date)}</div>
              <div><span className="text-brand-400">الوصول المتوقع: </span>{fmtDate(view.expected_date)}</div>
              <div><span className="text-brand-400">المستلم: </span>{view.branch?.name}</div>
            </div>
            <table className="w-full text-xs"><thead className="bg-cream-100"><tr><th className="p-2 text-start">المنتج</th><th className="p-2 text-start">المطلوب</th><th className="p-2 text-start">المستلم</th><th className="p-2 text-start">السعر</th><th className="p-2 text-start">الإجمالي</th></tr></thead>
              <tbody>{(view.items ?? []).map((i: any) => <tr key={i.id} className="border-t border-cream-200"><td className="p-2">{i.product?.name}</td><td className="p-2">{fmtNum(i.qty)}</td><td className={`p-2 ${Number(i.received_qty) < Number(i.qty) ? 'text-amber-700' : 'text-emerald-700'}`}>{fmtNum(i.received_qty)}</td><td className="p-2">{Number(i.unit_cost)}</td><td className="p-2">{money(Number(i.line_total), view.currency_code)}</td></tr>)}</tbody></table>
            <div className="text-end text-base font-bold">الإجمالي: {money(Number(view.total), view.currency_code)}</div>
            {view.note && <div className="rounded-lg bg-cream-50 p-2 text-xs">{view.note}</div>}
          </div>
        )}
      </Modal>
    </>
  )
}
