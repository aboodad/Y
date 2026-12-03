import { useTaxInclusive } from '@/hooks/useTaxMode'
import { useMemo, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Ban, Check, Pencil, Plus, Printer, Send, ShoppingCart, Trash2, X } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { useCart } from '@/store/cart.store'
import { usePermission } from '@/hooks/usePermission'
import { useCompany } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, round2, toISODate } from '@/lib/formatters'
import { ORDER_STATUS } from '@/lib/status'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { PartySelect } from '@/components/shared/PartySelect'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { StatusBadge } from '@/components/ui/Badge'
import { Field, Input, Textarea } from '@/components/ui/Field'
import { Tabs } from '@/components/ui/Tabs'

interface Line { product_id: string; name: string; qty: number; unit_price: number; discount: number; tax_rate: number }

/** عروض الأسعار وأوامر البيع: عرض ← قبول ← أمر بيع ← بيع في نقطة البيع (يُغلق الأمر تلقائياً) */
export default function SalesOrdersPage() {
  const qc = useQueryClient()
  const nav = useNavigate()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const loadOrder = useCart((s) => s.loadOrder)
  const { data: company } = useCompany()
  const [kind, setKind] = useState<'quote' | 'order'>('quote')
  const [open, setOpen] = useState(false)
  const [view, setView] = useState<any | null>(null)
  const [busy, setBusy] = useState(false)
  const blank = (k: 'quote' | 'order') => ({ id: '', doc_kind: k, customer_id: '', customer_name: '', order_date: toISODate(new Date()),
    valid_until: k === 'quote' ? toISODate(new Date(Date.now() + 14 * 86400000)) : '', delivery_date: '', discount: '', note: '', terms: '' })
  const [h, setH] = useState(blank('quote'))
  const [lines, setLines] = useState<Line[]>([])

  const { data, isLoading } = useQuery({
    queryKey: ['sales_orders', kind],
    queryFn: async () => {
      const { data, error } = await supabase.from('sales_orders')
        .select('*, customer:customers(name,phone), branch:branches(name), items:sales_order_items(*, product:products(name,barcode,tax:tax_rates(rate)))')
        .eq('doc_kind', kind).order('order_date', { ascending: false }).order('created_at', { ascending: false }).limit(300)
      if (error) throw error
      return data ?? []
    },
  })
  const { data: taxes } = useQuery({
    queryKey: ['product-tax-rates'], staleTime: 30 * 60_000,
    queryFn: async () => {
      const { data } = await supabase.from('products').select('id,tax:tax_rates(rate)').eq('is_active', true)
      const m: Record<string, number> = {}; (data ?? []).forEach((p: any) => { m[p.id] = Number(p.tax?.rate ?? 0) }); return m
    },
  })

  const incl = useTaxInclusive()
  const totals = useMemo(() => {
    let sub = 0, disc = 0, tax = 0
    // patch_27: شاملة أو مضافة حسب إعداد مدير النظام (نفس معادلة fn_save_sales_order)
    lines.forEach((l) => { const net = l.qty * l.unit_price - l.discount; sub += l.qty * l.unit_price; disc += l.discount; tax += incl ? (net * l.tax_rate) / (100 + l.tax_rate) : round2((net * l.tax_rate) / 100) })
    const hd = Number(h.discount) || 0
    if (!incl) return { sub: round2(sub), disc: round2(disc + hd), tax: round2(tax), total: round2(sub - disc - hd + tax) }
    if (hd > 0 && sub - disc > 0) tax = (tax * (sub - disc - hd)) / (sub - disc)
    return { sub: round2(sub), disc: round2(disc + hd), tax: round2(tax), total: round2(sub - disc - hd) }
  }, [lines, h.discount, incl])

  const add = (p: PickedProduct) => {
    if (lines.some((l) => l.product_id === p.id)) return toast.info('المنتج مضاف مسبقاً')
    setLines([...lines, { product_id: p.id, name: p.name, qty: 1, unit_price: Number(p.retail_price), discount: 0, tax_rate: taxes?.[p.id] ?? 0 }])
  }
  const upd = (i: number, patch: Partial<Line>) => setLines(lines.map((l, k) => (k === i ? { ...l, ...patch } : l)))
  const openNew = () => { setH(blank(kind)); setLines([]); setOpen(true) }
  const openEdit = (o: any) => {
    setH({ id: o.id, doc_kind: o.doc_kind, customer_id: o.customer_id ?? '', customer_name: o.customer_name ?? '', order_date: o.order_date, valid_until: o.valid_until ?? '',
      delivery_date: o.delivery_date ?? '', discount: String(Number(o.discount) - (o.items ?? []).reduce((s: number, i: any) => s + Number(i.discount), 0) || ''), note: o.note ?? '', terms: o.terms ?? '' })
    setLines((o.items ?? []).map((i: any) => ({ product_id: i.product_id, name: i.product?.name, qty: Number(i.qty), unit_price: Number(i.unit_price), discount: Number(i.discount), tax_rate: Number(i.tax_rate) })))
    setView(null); setOpen(true)
  }
  const save = async () => {
    if (!lines.length) return toast.error('أضف منتجاً واحداً على الأقل')
    if (h.doc_kind === 'order' && !h.customer_id) return toast.error('أمر البيع يحتاج عميلاً مسجلاً')
    if (h.doc_kind === 'quote' && !h.customer_id && !h.customer_name.trim()) return toast.error('اختر عميلاً أو اكتب اسمه')
    setBusy(true)
    const p: Record<string, unknown> = { ...h, branch_id: myBranch || undefined, discount: Number(h.discount) || 0,
      items: lines.map((l) => ({ product_id: l.product_id, qty: l.qty, unit_price: l.unit_price, discount: l.discount })) }
    Object.keys(p).forEach((k) => { if (p[k] === '') delete p[k] })
    const { data: res, error } = await supabase.rpc('fn_save_sales_order', { p })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(`تم الحفظ ${(res as any)?.order_no ?? ''}`); setOpen(false)
    qc.invalidateQueries({ queryKey: ['sales_orders'] })
  }
  const setStatus = async (o: any, st: string, title: string) => {
    if (st === 'cancelled' || st === 'rejected') { if (!(await askConfirm({ title, confirmLabel: 'تأكيد', tone: 'danger' }))) return }
    const { error } = await supabase.rpc('fn_set_sales_order_status', { p_id: o.id, p_status: st })
    if (error) return toast.error(errMsg(error))
    setView(null); qc.invalidateQueries({ queryKey: ['sales_orders'] })
  }
  const toOrder = async (o: any) => {
    const { data: res, error } = await supabase.rpc('fn_convert_quote_to_order', { p_id: o.id })
    if (error) return toast.error(errMsg(error))
    toast.success(`أُنشئ أمر البيع ${(res as any)?.order_no ?? ''}`); setView(null); setKind('order')
    qc.invalidateQueries({ queryKey: ['sales_orders'] })
  }
  const toPos = (o: any) => {
    const itemDisc = (o.items ?? []).reduce((s: number, i: any) => s + Number(i.discount), 0)
    loadOrder({
      id: o.id, no: o.order_no, customer: o.customer_id ? { id: o.customer_id, name: o.customer?.name ?? '', phone: o.customer?.phone ?? null } : o.customer_name ? { id: null, name: o.customer_name, phone: null } : null,
      headerDiscount: Math.max(round2(Number(o.discount) - itemDisc), 0),
      items: (o.items ?? []).map((i: any) => ({ product_id: i.product_id, name: i.product?.name, barcode: i.product?.barcode ?? null,
        unit_price: Number(i.unit_price), qty: Number(i.qty), discount: Number(i.discount), tax_rate: Number(i.tax_rate) })),
    })
    toast.info(`حُمّل ${o.order_no} في نقطة البيع`); nav('/pos')
  }

  const cols: Column<any>[] = [
    { key: 'order_no', header: 'الرقم', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.order_no}</span> },
    { key: 'order_date', header: 'التاريخ', render: (r) => fmtDate(r.order_date) },
    { key: 'customer', header: 'العميل', render: (r) => r.customer?.name ?? r.customer_name ?? '—' },
    { key: 'items', header: 'الأصناف', render: (r) => (r.items ?? []).length },
    { key: 'total', header: 'الإجمالي', render: (r) => <b>{fmtMoney(r.total)}</b> },
    { key: kind === 'quote' ? 'valid_until' : 'delivery_date', header: kind === 'quote' ? 'صالح حتى' : 'التسليم', render: (r) => fmtDate(kind === 'quote' ? r.valid_until : r.delivery_date) },
    { key: 'status', header: 'الحالة', render: (r) => <StatusBadge map={ORDER_STATUS} value={r.status} /> },
  ]
  const editable = (o: any) => ['draft', 'sent'].includes(o.status) && can('sales_orders', 'update')

  return (
    <>
      <PageHeader title="عروض الأسعار وأوامر البيع" subtitle="عرض سعر للعميل ← قبوله ← أمر بيع ← إتمام البيع من نقطة البيع"
        actions={can('sales_orders', 'create') && <Button onClick={openNew}><Plus className="h-4 w-4" /> {kind === 'quote' ? 'عرض سعر' : 'أمر بيع'}</Button>} />
      <Tabs tabs={[['quote', 'عروض الأسعار'], ['order', 'أوامر البيع']] as const} value={kind} onChange={setKind} />
      <DataTable columns={cols} rows={data} loading={isLoading} onRowClick={setView} empty="لا توجد مستندات" />

      <Modal open={open} onClose={() => setOpen(false)} size="xl" title={`${h.id ? 'تعديل' : 'إنشاء'} ${h.doc_kind === 'quote' ? 'عرض سعر' : 'أمر بيع'}`}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>إلغاء</Button><Button loading={busy} onClick={save}>حفظ</Button></>}>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="العميل"><PartySelect type="customer" value={h.customer_id} onChange={(v) => setH((s) => ({ ...s, customer_id: v }))} placeholder="— عميل غير مسجل —" /></Field>
          {h.doc_kind === 'quote' && !h.customer_id && <Field label="اسم العميل"><Input value={h.customer_name} onChange={(e) => setH((s) => ({ ...s, customer_name: e.target.value }))} /></Field>}
          <Field label="التاريخ"><Input type="date" value={h.order_date} onChange={(e) => setH((s) => ({ ...s, order_date: e.target.value }))} /></Field>
          {h.doc_kind === 'quote'
            ? <Field label="صالح حتى"><Input type="date" value={h.valid_until} onChange={(e) => setH((s) => ({ ...s, valid_until: e.target.value }))} /></Field>
            : <Field label="تاريخ التسليم"><Input type="date" value={h.delivery_date} onChange={(e) => setH((s) => ({ ...s, delivery_date: e.target.value }))} /></Field>}
        </div>
        <Field label="إضافة منتج" className="mt-4"><ProductPicker onPick={add} priceField="retail_price" maxHeight="max-h-40" /></Field>
        <div className="mt-3 overflow-x-auto rounded-lg border border-cream-300">
          <table className="w-full text-sm"><thead className="bg-cream-200 text-xs"><tr><th className="p-2 text-start">المنتج</th><th className="p-2 text-start">الكمية</th><th className="p-2 text-start">السعر</th><th className="p-2 text-start">الخصم</th><th className="p-2 text-start">الإجمالي</th><th /></tr></thead>
            <tbody className="divide-y divide-cream-200">
              {!lines.length && <tr><td colSpan={6} className="p-6 text-center text-stone-400">لم تُضف منتجات</td></tr>}
              {lines.map((l, i) => (
                <tr key={l.product_id}>
                  <td className="p-2 font-semibold">{l.name}{l.tax_rate > 0 && <span className="text-[11px] text-brand-300"> {incl ? 'شامل' : '+'}{l.tax_rate}%</span>}</td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-20" value={l.qty} onChange={(e) => upd(i, { qty: Number(e.target.value) })} /></td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-24" value={l.unit_price} onChange={(e) => upd(i, { unit_price: Number(e.target.value) })} /></td>
                  <td className="p-2"><Input type="number" min={0} step="any" className="!w-20" value={l.discount} onChange={(e) => upd(i, { discount: Number(e.target.value) })} /></td>
                  <td className="p-2">{fmtMoney(l.qty * l.unit_price - l.discount, false)}</td>
                  <td className="p-2"><button className="p-1 text-red-500" onClick={() => setLines(lines.filter((_, k) => k !== i))}><Trash2 className="h-4 w-4" /></button></td>
                </tr>))}
            </tbody></table>
        </div>
        <div className="mt-3 grid gap-4 lg:grid-cols-2">
          <div className="space-y-3">
            <Field label="ملاحظات"><Textarea value={h.note} onChange={(e) => setH((s) => ({ ...s, note: e.target.value }))} /></Field>
            <Field label="الشروط (تظهر في الطباعة)"><Textarea value={h.terms} onChange={(e) => setH((s) => ({ ...s, terms: e.target.value }))} placeholder="الأسعار شاملة الضريبة. التوصيل خلال 3 أيام." /></Field>
          </div>
          <div className="space-y-2 rounded-xl bg-cream-100 p-4 text-sm">
            <div className="flex justify-between"><span>المجموع</span><span>{fmtMoney(totals.sub)}</span></div>
            <div className="flex items-center justify-between"><span>خصم إضافي</span><Input type="number" min={0} step="any" className="!w-28 text-end" value={h.discount} onChange={(e) => setH((s) => ({ ...s, discount: e.target.value }))} /></div>
            <div className="flex justify-between text-stone-500"><span>{incl ? 'منها ضريبة القيمة المضافة' : 'ضريبة القيمة المضافة'}</span><span>{fmtMoney(totals.tax)}</span></div>
            <div className="flex justify-between border-t border-cream-300 pt-2 text-lg font-bold text-brand-700"><span>الإجمالي</span><span>{fmtMoney(totals.total)}</span></div>
          </div>
        </div>
      </Modal>

      <Modal open={!!view} onClose={() => setView(null)} size="lg" title={`${view?.doc_kind === 'quote' ? 'عرض سعر' : 'أمر بيع'} ${view?.order_no ?? ''}`}
        footer={view && <>
          {editable(view) && <Button variant="secondary" onClick={() => openEdit(view)}><Pencil className="h-4 w-4" /> تعديل</Button>}
          {view.status === 'draft' && can('sales_orders', 'update') && view.doc_kind === 'quote' && <Button variant="secondary" onClick={() => setStatus(view, 'sent', '')}><Send className="h-4 w-4" /> أُرسل للعميل</Button>}
          {['draft', 'sent'].includes(view.status) && view.doc_kind === 'quote' && can('sales_orders', 'update') && <>
            <Button variant="success" onClick={() => setStatus(view, 'accepted', '')}><Check className="h-4 w-4" /> قبول</Button>
            <Button variant="secondary" onClick={() => setStatus(view, 'rejected', 'تسجيل رفض العميل؟')}><X className="h-4 w-4" /> رفض</Button></>}
          {view.doc_kind === 'quote' && ['draft', 'sent', 'accepted'].includes(view.status) && view.customer_id && can('sales_orders', 'create') &&
            <Button variant="gold" onClick={() => toOrder(view)}>تحويل لأمر بيع</Button>}
          {['draft', 'sent', 'accepted'].includes(view.status) && can('pos', 'create') && <Button onClick={() => toPos(view)}><ShoppingCart className="h-4 w-4" /> بيع في نقطة البيع</Button>}
          {['draft', 'sent', 'accepted'].includes(view.status) && can('sales_orders', 'cancel') && <Button variant="danger" onClick={() => setStatus(view, 'cancelled', `إلغاء ${view.order_no}؟`)}><Ban className="h-4 w-4" /></Button>}
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>}>
        {view && (
          <div id="report-print" className="space-y-3 text-sm">
            <div className="text-center">
              {company?.logo_url && <img src={company.logo_url} alt="" className="mx-auto mb-2 h-14 object-contain" />}
              <div className="text-lg font-bold text-brand-800">{company?.name}</div>
              <div className="text-base font-bold">{view.doc_kind === 'quote' ? 'عرض سعر' : 'أمر بيع'}</div>
              <div className="font-mono text-xs" dir="ltr">{view.order_no}</div>
            </div>
            <div className="grid grid-cols-2 gap-2">
              <div><span className="text-brand-400">العميل: </span><b>{view.customer?.name ?? view.customer_name}</b></div>
              <div><span className="text-brand-400">التاريخ: </span>{fmtDate(view.order_date)}</div>
              {view.valid_until && <div><span className="text-brand-400">صالح حتى: </span>{fmtDate(view.valid_until)}</div>}
              {view.delivery_date && <div><span className="text-brand-400">التسليم: </span>{fmtDate(view.delivery_date)}</div>}
            </div>
            <table className="w-full text-xs"><thead className="bg-cream-100"><tr><th className="p-2 text-start">المنتج</th><th className="p-2 text-start">الكمية</th><th className="p-2 text-start">السعر</th><th className="p-2 text-start">الخصم</th><th className="p-2 text-start">الإجمالي</th></tr></thead>
              <tbody>{(view.items ?? []).map((i: any) => <tr key={i.id} className="border-t border-cream-200"><td className="p-2">{i.product?.name}</td><td className="p-2">{Number(i.qty)}</td><td className="p-2">{fmtMoney(i.unit_price, false)}</td><td className="p-2">{fmtMoney(i.discount, false)}</td><td className="p-2">{fmtMoney(i.line_total, false)}</td></tr>)}</tbody></table>
            <div className="ms-auto max-w-xs space-y-1">
              <div className="flex justify-between"><span>المجموع قبل الضريبة</span><span>{fmtMoney(view.subtotal)}</span></div>
              <div className="flex justify-between"><span>الخصم</span><span>{fmtMoney(view.discount)}</span></div>
              <div className="flex justify-between"><span>ضريبة القيمة المضافة</span><span>{fmtMoney(view.tax_amount)}</span></div>
              <div className="flex justify-between border-t border-cream-300 pt-1 text-base font-bold"><span>الإجمالي</span><span>{fmtMoney(view.total)}</span></div>
            </div>
            {view.terms && <div className="rounded-lg bg-cream-50 p-2 text-xs"><b>الشروط: </b>{view.terms}</div>}
            {view.note && <div className="text-xs text-brand-500 print:hidden">{view.note}</div>}
          </div>
        )}
      </Modal>
    </>
  )
}
