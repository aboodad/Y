import { create } from 'zustand'
import { round2 } from '@/lib/formatters'

export interface CartItem {
  product_id: string
  name: string
  barcode: string | null
  unit_price: number
  qty: number
  discount: number // خصم السطر (قيمة)
  tax_rate: number
  max_qty: number // المتاح في الفرع
}

export interface CartCustomer { id: string | null; name: string; phone: string | null }

interface CartState {
  items: CartItem[]
  headerDiscount: number
  /** العميل إلزامي في كل بيع: مسجّل (id) أو جديد بالاسم والرقم (يُنشئه الخادم برقمه) */
  customer: CartCustomer | null
  /** أمر بيع/عرض سعر محمَّل في السلة: يُغلق تلقائياً عند إتمام البيع */
  salesOrder: { id: string; no: string } | null
  loadOrder: (o: { id: string; no: string; customer: CartCustomer | null; headerDiscount: number; items: Omit<CartItem, 'max_qty'>[] }) => void
  add: (item: Omit<CartItem, 'qty' | 'discount'>) => string | null
  setQty: (id: string, qty: number) => void
  setDiscount: (id: string, d: number) => void
  setPrice: (id: string, p: number) => void
  remove: (id: string) => void
  setHeaderDiscount: (d: number) => void
  setCustomer: (c: CartState['customer']) => void
  clear: () => void
}

export const useCart = create<CartState>((set, get) => ({
  items: [],
  headerDiscount: 0,
  customer: null,
  salesOrder: null,
  loadOrder: (o) => set({
    salesOrder: { id: o.id, no: o.no }, customer: o.customer, headerDiscount: o.headerDiscount,
    items: o.items.map((i) => ({ ...i, max_qty: Number.MAX_SAFE_INTEGER })),
  }),
  add: (item) => {
    const ex = get().items.find((i) => i.product_id === item.product_id)
    const nextQty = (ex?.qty ?? 0) + 1
    if (nextQty > item.max_qty) return 'الكمية المتاحة غير كافية'
    set({
      items: ex
        ? get().items.map((i) => (i.product_id === item.product_id ? { ...i, qty: nextQty } : i))
        : [...get().items, { ...item, qty: 1, discount: 0 }],
    })
    return null
  },
  setQty: (id, qty) =>
    set({ items: get().items.map((i) => (i.product_id === id ? { ...i, qty: Math.max(0, Math.min(qty, i.max_qty)) } : i)) }),
  setDiscount: (id, d) =>
    set({ items: get().items.map((i) => (i.product_id === id ? { ...i, discount: Math.max(0, d) } : i)) }),
  setPrice: (id, p) =>
    set({ items: get().items.map((i) => (i.product_id === id ? { ...i, unit_price: Math.max(0, p) } : i)) }),
  remove: (id) => set({ items: get().items.filter((i) => i.product_id !== id) }),
  setHeaderDiscount: (d) => set({ headerDiscount: Math.max(0, d) }),
  setCustomer: (customer) => set({ customer }),
  clear: () => set({ items: [], headerDiscount: 0, customer: null, salesOrder: null }),
}))

/** نفس معادلات دالة fn_create_sale في قاعدة البيانات (patch_27)
 *  inclusive = true: الأسعار شاملة الضريبة · total = gross − الخصم، والضريبة مستخرجة منه
 *  inclusive = false: الضريبة تُضاف فوق السعر · total = gross − الخصم + الضريبة
 *  subtotal: المجموع قبل الضريبة (total + discount − tax) */
export function computeTotals(items: CartItem[], headerDiscount: number, inclusive = true) {
  let gross = 0, lineDiscount = 0, tax = 0
  for (const i of items) {
    const net = i.qty * i.unit_price - i.discount
    gross += i.qty * i.unit_price
    lineDiscount += i.discount
    tax += inclusive ? (net * i.tax_rate) / (100 + i.tax_rate) : round2((net * i.tax_rate) / 100)
  }
  const discount = lineDiscount + headerDiscount
  if (!inclusive) {
    tax = round2(tax)
    return { gross: round2(gross), subtotal: round2(gross), discount: round2(discount), tax, total: round2(gross - discount + tax), inclusive }
  }
  const total = gross - discount
  const linesNet = gross - lineDiscount
  if (headerDiscount > 0 && linesNet > 0) tax = (tax * total) / linesNet
  tax = round2(tax)
  return { gross: round2(gross), subtotal: round2(gross - tax), discount: round2(discount), tax, total: round2(total), inclusive }
}
