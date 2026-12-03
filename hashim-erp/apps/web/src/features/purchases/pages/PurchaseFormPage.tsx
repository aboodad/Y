import { useEffect, useMemo, useState } from 'react'
import { useNavigate, useSearchParams } from 'react-router-dom'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useCurrencyInfo, useLatestRates, useMainWarehouse, usePaymentMethods, useSuppliers } from '@/hooks/useLookups'
import { usePermission } from '@/hooks/usePermission'
import { fmtFc, fmtMoney, fmtNum, round2, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { Button } from '@/components/ui/Button'
import { Field, Input, Select, Textarea } from '@/components/ui/Field'
import { handlePendingApproval } from '@/lib/approvals'

interface Line { product: PickedProduct; qty: number; unit_cost: number; discount: number; tax_rate: number; batch_no: string; expiry_date: string }

export default function PurchaseFormPage() {
  const nav = useNavigate()
  const qc = useQueryClient()
  const { data: main } = useMainWarehouse()
  const { data: methods } = usePaymentMethods()
  const { can } = usePermission()
  const [supplier, setSupplier] = useState('')
  const [date, setDate] = useState(toISODate(new Date()))
  const [lines, setLines] = useState<Line[]>([])
  const [discount, setDiscount] = useState(0)
  const [extra, setExtra] = useState(0)
  const [paid, setPaid] = useState(0)
  const [method, setMethod] = useState('')
  const [note, setNote] = useState('')
  const [saving, setSaving] = useState(false)
  const [dueDate, setDueDate] = useState('')
  const [rate, setRate] = useState('')
  const [params] = useSearchParams()
  const poId = params.get('po')
  const [po, setPo] = useState<{ id: string; no: string } | null>(null)

  const { data: suppliers } = useSuppliers()
  const { byCode, isForeign } = useCurrencyInfo()
  const { data: rates = {} as Record<string, number> } = useLatestRates()
  const sup = suppliers?.find((s: any) => s.id === supplier) as any
  const cur: string | null = isForeign(sup?.currency_code) ? sup.currency_code : null
  const ci = byCode(cur)
  const effRate = cur ? Number(rate) || rates[cur] || 0 : 1
  const money = (n: number) => (cur ? fmtFc(n, ci?.symbol ?? cur, ci?.decimals) : fmtMoney(n))
  // تاريخ الاستحقاق الافتراضي = تاريخ الفاتورة + مدة سداد المورد
  const defaultDue = sup?.payment_terms_days ? toISODate(new Date(new Date(date).getTime() + sup.payment_terms_days * 86400000)) : ''

  // استلام أمر شراء: تعبئة المورد والأصناف بالكميات المتبقية
  useEffect(() => {
    if (!poId) return
    ;(async () => {
      const { data, error } = await supabase.from('purchase_orders')
        .select('id,po_no,supplier_id,status,discount,items:purchase_order_items(product_id,qty,received_qty,unit_cost,discount,tax_rate,product:products(id,name,barcode,sku,retail_price))')
        .eq('id', poId).maybeSingle()
      if (error || !data) return toast.error('أمر الشراء غير موجود')
      if (!['approved', 'partially_received'].includes(data.status)) return toast.error('أمر الشراء غير معتمد أو مستلم بالكامل')
      setPo({ id: data.id, no: data.po_no }); setSupplier(data.supplier_id)
      setLines((data.items ?? []).filter((i: any) => Number(i.qty) > Number(i.received_qty)).map((i: any) => {
        const rem = Number(i.qty) - Number(i.received_qty)
        return { product: i.product, qty: rem, unit_cost: Number(i.unit_cost), discount: Number(i.qty) > 0 ? round2(Number(i.discount) * rem / Number(i.qty)) : 0,
          tax_rate: Number(i.tax_rate), batch_no: '', expiry_date: '' }
      }))
    })()
  }, [poId])

  // دفعات المخزون الحالية للمنتجات المضافة (لتنبيه المستخدم أن السعر الجديد ينشئ دفعة مستقلة)
  const ids = lines.map((l) => l.product.id)
  const { data: tracked } = useQuery({
    queryKey: ['track-expiry', ids.join(',')], enabled: ids.length > 0,
    queryFn: async () => new Set(((await supabase.from('products').select('id').in('id', ids).eq('track_expiry', true)).data ?? []).map((r: any) => r.id as string)),
  })
  const { data: lots } = useQuery({
    queryKey: ['purchase-lots', main?.id, ids.join(',')], enabled: !!main && ids.length > 0 && can('pricing', 'view'),
    queryFn: async () => (await supabase.from('stock_layers').select('product_id,purchase_price,qty_on_hand').eq('branch_id', main!.id).in('product_id', ids).gt('qty_on_hand', 0)).data ?? [],
  })

  const add = (p: PickedProduct) => {
    if (lines.some((l) => l.product.id === p.id)) return toast.info('المنتج مضاف مسبقاً')
    setLines([...lines, { product: p, qty: 1, unit_cost: cur ? 0 : Number(p.cost_price), discount: 0, tax_rate: 0, batch_no: '', expiry_date: '' }])
  }
  const upd = (i: number, patch: Partial<Line>) => setLines(lines.map((l, k) => (k === i ? { ...l, ...patch } : l)))

  // نفس معادلات fn_post_purchase
  const totals = useMemo(() => {
    let subtotal = 0, ldisc = 0, tax = 0
    lines.forEach((l) => {
      const net = l.qty * l.unit_cost - l.discount
      subtotal += l.qty * l.unit_cost; ldisc += l.discount; tax += round2((net * l.tax_rate) / 100)
    })
    const disc = ldisc + discount
    const total = round2(subtotal - disc + tax + extra)
    return { subtotal: round2(subtotal), disc: round2(disc), tax: round2(tax), total }
  }, [lines, discount, extra])

  const submit = async () => {
    if (!supplier) return toast.error('اختر المورد')
    if (!main) return toast.error('المخزن الرئيسي غير موجود')
    if (!lines.length) return toast.error('أضف منتجاً واحداً على الأقل')
    if (paid > totals.total) return toast.error('المدفوع أكبر من قيمة الفاتورة')
    if (cur && !(effRate > 0)) return toast.error(`لا يوجد سعر صرف لـ ${ci?.name ?? cur}`)
    const missing = lines.find((l) => tracked?.has(l.product.id) && !l.expiry_date)
    if (missing) return toast.error(`أدخل تاريخ انتهاء «${missing.product.name}»`)
    setSaving(true)
    const { data, error } = await supabase.rpc('fn_post_purchase', { p: {
      supplier_id: supplier, branch_id: main.id, invoice_date: date, discount, extra_costs: extra, note: note || null,
      paid_amount: paid, payment_method_id: method || null, due_date: dueDate || null, purchase_order_id: po?.id ?? null,
      currency_code: cur, exchange_rate: cur ? effRate : null,
      items: lines.map((l) => ({ product_id: l.product.id, qty: l.qty, unit_cost: l.unit_cost, discount: l.discount, tax_rate: l.tax_rate,
        batch_no: l.batch_no || null, expiry_date: l.expiry_date || null })),
    } })
    setSaving(false)
    if (error) return toast.error(errMsg(error))
    if (!handlePendingApproval(data)) toast.success(`تم ترحيل الفاتورة ${data.invoice_no}`)
    ;['purchases', 'stock-status', 'purchase_orders', 'batch-stock'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
    nav(po ? '/purchase-orders' : '/purchases')
  }

  return (
    <>
      <PageHeader title={po ? `استلام أمر الشراء ${po.no}` : 'فاتورة شراء جديدة'} subtitle="تدخل البضاعة إلى المخزن الرئيسي عند الترحيل؛ عدّل الكميات للاستلام الجزئي" />
      <div className="card space-y-4 p-5">
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="المورد *"><Select value={supplier} disabled={!!po} onChange={(e) => { setSupplier(e.target.value); setRate(''); setMethod('') }}><option value="">— اختر —</option>{suppliers?.map((s: any) => <option key={s.id} value={s.id}>{s.name}{s.currency_code ? ` (${s.currency_code})` : ''}</option>)}</Select></Field>
          <Field label="تاريخ الفاتورة"><Input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></Field>
          <Field label="المخزن المستلم"><Input disabled value={main?.name ?? '...'} /></Field>
          <Field label="تاريخ الاستحقاق" hint={sup?.payment_terms_days ? `مدة السداد ${sup.payment_terms_days} يوم` : undefined}><Input type="date" value={dueDate || defaultDue} onChange={(e) => setDueDate(e.target.value)} /></Field>
          {cur && <Field label={`سعر صرف ${ci?.name ?? cur}`} hint={rates[cur] ? `آخر سعر مسجّل ${rates[cur]} — الأسعار أدناه بـ${ci?.symbol ?? cur}` : 'لا يوجد سعر مسجّل'}>
            <Input type="number" min={0} step="any" placeholder={rates[cur] ? String(rates[cur]) : ''} value={rate} onChange={(e) => setRate(e.target.value)} /></Field>}
        </div>

        <Field label="إضافة منتج"><ProductPicker onPick={add} priceField="cost_price" /></Field>

        <div className="overflow-x-auto rounded-lg border border-cream-300">
          <table className="w-full text-sm">
            <thead className="bg-cream-200 text-xs text-brand-700"><tr>
              <th className="px-3 py-2 text-start">المنتج</th><th className="px-2 text-start">الكمية</th><th className="px-2 text-start">سعر الشراء</th>
              <th className="px-2 text-start">الخصم</th><th className="px-2 text-start">ضريبة %</th><th className="px-2 text-start">رقم الدفعة</th><th className="px-2 text-start">الانتهاء</th><th className="px-2 text-start">الإجمالي</th><th /></tr></thead>
            <tbody className="divide-y divide-cream-200">
              {!lines.length && <tr><td colSpan={9} className="p-8 text-center text-stone-400">لم تُضف منتجات بعد</td></tr>}
              {lines.map((l, i) => (
                <tr key={l.product.id}>
                  <td className="px-3 py-2 font-semibold">{l.product.name}<LotHint lots={(lots ?? []).filter((x: any) => x.product_id === l.product.id)} price={(l.qty > 0 ? l.unit_cost - l.discount / l.qty : l.unit_cost) * effRate} /></td>
                  <td className="px-2"><Input type="number" min={0} step="any" className="!w-24" value={l.qty} onChange={(e) => upd(i, { qty: Number(e.target.value) })} /></td>
                  <td className="px-2"><Input type="number" min={0} step="any" className="!w-28" value={l.unit_cost} onChange={(e) => upd(i, { unit_cost: Number(e.target.value) })} /></td>
                  <td className="px-2"><Input type="number" min={0} step="any" className="!w-24" value={l.discount} onChange={(e) => upd(i, { discount: Number(e.target.value) })} /></td>
                  <td className="px-2"><Input type="number" min={0} step="any" className="!w-20" value={l.tax_rate} onChange={(e) => upd(i, { tax_rate: Number(e.target.value) })} /></td>
                  <td className="px-2"><Input className="!w-24" value={l.batch_no} onChange={(e) => upd(i, { batch_no: e.target.value })} /></td>
                  <td className="px-2"><Input type="date" className={`!w-36 ${tracked?.has(l.product.id) && !l.expiry_date ? 'border-red-400' : ''}`} value={l.expiry_date} onChange={(e) => upd(i, { expiry_date: e.target.value })} /></td>
                  <td className="px-2 font-semibold">{money(l.qty * l.unit_cost - l.discount)}</td>
                  <td className="px-2"><button className="p-2 text-red-500" onClick={() => setLines(lines.filter((_, k) => k !== i))}><Trash2 className="h-4 w-4" /></button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="grid gap-4 lg:grid-cols-2">
          <div className="space-y-3">
            <Field label="طريقة الدفع"><Select value={method} onChange={(e) => setMethod(e.target.value)}><option value="">— بدون دفع —</option>{methods?.filter((m: any) => !isForeign(m.currency_code) || m.currency_code === cur).map((m: any) => <option key={m.id} value={m.id}>{m.name}{isForeign(m.currency_code) ? ` (${m.currency_code})` : ''}</option>)}</Select></Field>
            <Field label={cur ? `المبلغ المدفوع (${ci?.symbol ?? cur})` : 'المبلغ المدفوع'}><Input type="number" min={0} step="any" value={paid} onChange={(e) => setPaid(Number(e.target.value))} /></Field>
            <Field label="ملاحظات"><Textarea value={note} onChange={(e) => setNote(e.target.value)} /></Field>
          </div>
          <div className="space-y-2 rounded-xl bg-cream-100 p-4 text-sm">
            <div className="flex justify-between"><span>المجموع</span><span>{money(totals.subtotal)}</span></div>
            <div className="flex items-center justify-between"><span>خصم على الفاتورة</span><Input type="number" min={0} className="!w-32 text-end" value={discount} onChange={(e) => setDiscount(Number(e.target.value))} /></div>
            <div className="flex items-center justify-between"><span>تكاليف إضافية (شحن/جمارك)</span><Input type="number" min={0} className="!w-32 text-end" value={extra} onChange={(e) => setExtra(Number(e.target.value))} /></div>
            <div className="flex justify-between"><span>الضريبة</span><span>{money(totals.tax)}</span></div>
            <div className="flex justify-between border-t border-cream-300 pt-2 text-lg font-bold text-brand-700"><span>الإجمالي</span><span>{money(totals.total)}</span></div>
            {cur && effRate > 0 && <div className="flex justify-between text-brand-500"><span>بالعملة الأساسية</span><span>{fmtMoney(round2(totals.total * effRate))}</span></div>}
            <div className="flex justify-between text-red-600"><span>المتبقي</span><b>{money(Math.max(totals.total - paid, 0))}</b></div>
          </div>
        </div>

        <div className="flex justify-end gap-2">
          <Button variant="secondary" onClick={() => nav('/purchases')}>إلغاء</Button>
          <Button size="lg" loading={saving} onClick={submit}>ترحيل الفاتورة</Button>
        </div>
      </div>
    </>
  )
}

/** تنبيه التسعيرة: هل سعر الشراء الجديد يطابق دفعة موجودة أم ينشئ دفعة جديدة؟ */
function LotHint({ lots, price }: { lots: { purchase_price: number; qty_on_hand: number }[]; price: number }) {
  if (!lots.length) return null
  const p = Math.round(price * 1000) / 1000
  const same = lots.find((l) => Math.round(Number(l.purchase_price) * 1000) / 1000 === p)
  if (same) return <div className="mt-0.5 text-[11px] font-normal text-emerald-700">يُضاف إلى دفعة بنفس السعر ({fmtNum(same.qty_on_hand)} حبة حالياً)</div>
  return (
    <div className="mt-0.5 text-[11px] font-normal text-gold-800">
      سعر جديد ← تُنشأ دفعة مستقلة · الموجود: {lots.map((l) => `${fmtNum(l.qty_on_hand)} × ${fmtMoney(l.purchase_price, false)}`).join('، ')}
    </div>
  )
}
