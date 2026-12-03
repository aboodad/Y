import { useEffect, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Plus, Trash2, UserPlus } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { useCurrencyInfo, useLatestRates, usePaymentMethods, useSetting } from '@/hooks/useLookups'
import { useDebounce } from '@/hooks/useDebounce'
import { useCart } from '@/store/cart.store'
import { fmtFc, fmtMoney, round2 } from '@/lib/formatters'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Input, Select } from '@/components/ui/Field'

/** amount بالعملة الأساسية دائماً؛ لطريقة دفع بعملة أجنبية يُرسل amount_fc وسعر الصرف أيضاً */
export interface PaymentLine { payment_method_id: string; amount: number; received_amount: number; currency_code?: string | null; amount_fc?: number | null; exchange_rate?: number | null }

export function PaymentDialog({ total, onClose, onConfirm, busy }: {
  total: number; onClose: () => void; onConfirm: (payments: PaymentLine[]) => void; busy: boolean
}) {
  const { data: methods } = usePaymentMethods()
  const { data: creditCfg } = useSetting<{ value: boolean }>('sales.allow_credit', { value: true })
  const customer = useCart((s) => s.customer)
  const setCustomer = useCart((s) => s.setCustomer)
  const [lines, setLines] = useState<PaymentLine[]>([])
  const { byCode, isForeign } = useCurrencyInfo()
  const { data: rates = {} as Record<string, number> } = useLatestRates()
  const curOf = (methodId: string) => { const c = methods?.find((m) => m.id === methodId)?.currency_code; return isForeign(c) ? c! : null }
  // تحويل سطر بعملة أجنبية: المبلغ الأجنبي × السعر = المبلغ الأساسي
  const withFc = (l: PaymentLine, fc: number): PaymentLine => {
    const c = curOf(l.payment_method_id); const r = c ? rates[c] ?? 0 : 0
    if (!c || !(r > 0)) return l
    const amt = round2(fc * r)
    return { ...l, currency_code: c, amount_fc: fc, exchange_rate: r, amount: amt, received_amount: amt }
  }
  const [cq, setCq] = useState('')
  const dcq = useDebounce(cq.trim(), 250)

  useEffect(() => {
    if (methods?.length && lines.length === 0) {
      const cash = methods.find((m) => m.is_cash && !isForeign(m.currency_code)) ?? methods[0]
      setLines([{ payment_method_id: cash.id, amount: total, received_amount: total }])
    }
  }, [methods]) // eslint-disable-line

  const { data: customers } = useQuery({
    queryKey: ['pos-customers', dcq],
    enabled: dcq.length >= 2,
    queryFn: async () => {
      const { data } = await supabase.from('customers').select('id,name,phone').eq('is_active', true)
        .or(`name.ilike.%${dcq}%,phone.ilike.%${dcq}%`).order('name').limit(20)
      return data ?? []
    },
  })
  // عميل جديد: الاسم والرقم (يُنشئه الخادم تلقائياً برقمه عند البيع، ويعمل دون اتصال)
  const [newName, setNewName] = useState('')
  const [newPhone, setNewPhone] = useState('')
  const [phoneFix, setPhoneFix] = useState('')
  const cleanPhone = (v: string) => v.replace(/[^0-9+]/g, '')
  const phoneOk = (v: string) => cleanPhone(v).replace('+', '').length >= 7

  const paid = round2(lines.reduce((s, l) => s + (Number(l.amount) || 0), 0))
  const received = round2(lines.reduce((s, l) => s + (Number(l.received_amount) || 0), 0))
  const remaining = round2(total - paid)
  const change = Math.max(round2(received - paid), 0)
  const overpaid = paid > total
  const creditBlocked = remaining > 0 && creditCfg?.value === false
  const creditNeedsCustomer = remaining > 0 && !customer
  // patch_29: الاسم والرقم إلزاميان للشبكة والتحويل والآجل؛ النقدي وحده اختياري (نفس قاعدة الخادم)
  const customerRequired = remaining > 0.0005 || lines.some((l) => ['transfer', 'bank'].includes(methods?.find((m) => m.id === l.payment_method_id)?.type ?? ''))
  const customerMissing = customerRequired && (!customer || !customer.phone)

  const update = (i: number, patch: Partial<PaymentLine>) => setLines(lines.map((l, k) => (k === i ? { ...l, ...patch } : l)))

  return (
    <Modal open onClose={onClose} title="إتمام الدفع" size="md"
      footer={<><Button variant="secondary" onClick={onClose}>رجوع</Button>
        <Button variant="success" size="lg" loading={busy} disabled={overpaid || customerMissing || creditNeedsCustomer || creditBlocked || lines.some((l) => !(l.amount > 0) || (!!curOf(l.payment_method_id) && !(l.exchange_rate! > 0)))} onClick={() => onConfirm(lines)}>إتمام البيع</Button></>}>
      <div className="mb-4 rounded-xl bg-brand-50 p-4 text-center">
        <div className="text-xs text-stone-500">المطلوب</div>
        <div className="text-3xl font-bold text-brand-700">{fmtMoney(total)}</div>
      </div>

      <div className="space-y-2">
        {lines.map((l, i) => (
          <div key={i} className="grid grid-cols-[1fr_1fr_1fr_auto] items-center gap-2">
            <Select value={l.payment_method_id} onChange={(e) => {
              const id = e.target.value; const c = curOf(id); const r = c ? rates[c] ?? 0 : 0
              update(i, c && r > 0 ? { payment_method_id: id, currency_code: c, exchange_rate: r, amount_fc: round2(l.amount / r), received_amount: l.amount }
                : { payment_method_id: id, currency_code: null, amount_fc: null, exchange_rate: null })
            }}>
              {methods?.map((m) => <option key={m.id} value={m.id}>{m.name}{isForeign(m.currency_code) ? ` (${m.currency_code})` : ''}</option>)}
            </Select>
            {curOf(l.payment_method_id) ? <>
              <Input type="number" min={0} step="any" placeholder={`المبلغ ${byCode(curOf(l.payment_method_id))?.symbol ?? ''}`} value={l.amount_fc || ''}
                onChange={(e) => setLines(lines.map((x, k) => (k === i ? withFc(x, Number(e.target.value)) : x)))} />
              <div className="text-xs text-stone-500">{rates[curOf(l.payment_method_id)!] ? `= ${fmtMoney(l.amount)} (سعر ${rates[curOf(l.payment_method_id)!]})` : <span className="text-red-600">لا يوجد سعر صرف</span>}</div>
            </> : <>
              <Input type="number" min={0} step="any" placeholder="المبلغ" value={l.amount || ''}
                onChange={(e) => { const v = Number(e.target.value); update(i, { amount: v, received_amount: Math.max(v, l.received_amount) }) }} />
              <Input type="number" min={0} step="any" placeholder="المستلم" value={l.received_amount || ''} onChange={(e) => update(i, { received_amount: Number(e.target.value) })} />
            </>}
            <button className="rounded p-2 text-red-500 hover:bg-red-50" onClick={() => setLines(lines.filter((_, k) => k !== i))}><Trash2 className="h-4 w-4" /></button>
          </div>
        ))}
        <div className="flex items-center gap-2 text-[11px] text-stone-400"><span className="flex-1">طريقة الدفع</span><span className="flex-1">المبلغ المحتسب</span><span className="flex-1">المبلغ المستلم</span><span className="w-8" /></div>
        <Button size="sm" variant="secondary" onClick={() => setLines([...lines, { payment_method_id: methods?.[0]?.id ?? '', amount: Math.max(remaining, 0), received_amount: Math.max(remaining, 0) }])}>
          <Plus className="h-4 w-4" /> إضافة طريقة دفع
        </Button>
      </div>

      <div className="mt-4 space-y-1 rounded-lg bg-cream-100 p-3 text-sm">
        <div className="flex justify-between"><span>المدفوع</span><b>{fmtMoney(paid)}</b></div>
        {lines.filter((l) => l.amount_fc && l.currency_code).map((l, k) => <div key={k} className="flex justify-between text-xs text-brand-500"><span>منها بعملة أجنبية</span><span>{fmtFc(l.amount_fc!, byCode(l.currency_code)?.symbol ?? l.currency_code!, byCode(l.currency_code)?.decimals)}</span></div>)}
        <div className="flex justify-between text-emerald-700"><span>الباقي للعميل</span><b>{fmtMoney(change)}</b></div>
        {remaining > 0 && <div className="flex justify-between text-red-600"><span>المتبقي (آجل)</span><b>{fmtMoney(remaining)}</b></div>}
        {creditBlocked && <div className="text-red-600">البيع الآجل غير مسموح — يجب سداد كامل المبلغ</div>}
        {overpaid && <div className="text-red-600">المبلغ المحتسب أكبر من الإجمالي — اجعل الزيادة في خانة «المستلم» فقط</div>}
      </div>

      <div className="mt-4">
        <div className="mb-1 flex items-center gap-1 text-xs font-semibold text-stone-600"><UserPlus className="h-4 w-4" /> العميل {customerRequired ? <span className="text-red-600">* الاسم والرقم مطلوبان للشبكة والتحويل والآجل</span> : <span className="text-stone-400">(اختياري للدفع النقدي)</span>}</div>
        {customer ? (
          <div className="rounded-lg border border-cream-300 p-2 text-sm">
            <div className="flex items-center justify-between">
              <span><b>{customer.name}</b> {customer.phone && <span className="text-xs text-stone-500" dir="ltr">{customer.phone}</span>}{!customer.id && <span className="ms-1 rounded bg-emerald-50 px-1.5 text-[11px] text-emerald-700">جديد</span>}</span>
              <button className="text-xs text-red-600" onClick={() => setCustomer(null)}>تغيير</button>
            </div>
            {!customer.phone && (
              <div className="mt-2 flex gap-2">
                <Input dir="ltr" inputMode="tel" placeholder="رقم الجوال" value={phoneFix} onChange={(e) => setPhoneFix(e.target.value)} />
                <Button size="sm" disabled={!phoneOk(phoneFix)} onClick={() => setCustomer({ ...customer, phone: cleanPhone(phoneFix) })}>حفظ الرقم</Button>
              </div>
            )}
          </div>
        ) : (
          <div className="space-y-2">
            <Input placeholder="ابحث برقم الجوال أو الاسم" value={cq} onChange={(e) => setCq(e.target.value)} />
            {dcq.length >= 2 && customers && (
              <div className="max-h-40 overflow-y-auto rounded-lg border border-cream-300 bg-white">
                {customers.map((c) => <button key={c.id} className="block w-full px-3 py-2 text-start text-sm hover:bg-brand-50" onClick={() => { setCustomer({ id: c.id, name: c.name, phone: c.phone }); setCq('') }}>{c.name} <span className="text-xs text-stone-400" dir="ltr">{c.phone}</span></button>)}
                {!customers.length && <div className="p-3 text-center text-xs text-stone-400">لا يوجد عميل بهذا الرقم — أضفه بالأسفل</div>}
              </div>
            )}
            <div className="rounded-lg bg-cream-100 p-2">
              <div className="mb-1 text-[11px] text-stone-500">عميل جديد</div>
              <div className="grid grid-cols-[1fr_1fr_auto] gap-2">
                <Input placeholder="الاسم" value={newName} onChange={(e) => setNewName(e.target.value)} />
                <Input dir="ltr" inputMode="tel" placeholder="رقم الجوال" value={newPhone || (/^[0-9+\s]+$/.test(cq) ? cq : '')} onChange={(e) => setNewPhone(e.target.value)} />
                <Button size="sm" disabled={!newName.trim() || !phoneOk(newPhone || cq)} onClick={() => {
                  const ph = cleanPhone(newPhone || cq)
                  setCustomer({ id: null, name: newName.trim(), phone: ph }); setNewName(''); setNewPhone(''); setCq('')
                }}>إضافة</Button>
              </div>
            </div>
          </div>
        )}
      </div>
    </Modal>
  )
}
