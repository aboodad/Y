import { useEffect, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowLeftRight, Globe, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useBranches, useMainWarehouse } from '@/hooks/useLookups'
import { fmtDateTime, fmtNum } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { StatCard } from '@/components/shared/StatCard'
import { ProductPicker, type PickedProduct } from '@/components/shared/ProductPicker'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { Badge } from '@/components/ui/Badge'
import { Field, Input, Select } from '@/components/ui/Field'

interface Line { product: PickedProduct; qty: number }

/** الفرع الأونلاين: كمية مخصصة له تُخصم من المخزن الرئيسي، ويمكن إعادتها */
export default function OnlineStockPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const { data: branches } = useBranches()
  const { data: main } = useMainWarehouse()
  const onlines = (branches ?? []).filter((b: any) => b.is_online && b.is_active)
  const [online, setOnline] = useState('')
  const [dir, setDir] = useState<'to_online' | 'to_main'>('to_online')
  const [lines, setLines] = useState<Line[]>([])
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  useEffect(() => { if (!online && onlines[0]) setOnline(onlines[0].id) }, [onlines, online])

  const bal = useQuery({
    queryKey: ['online-stock', 'balances', online, main?.id], enabled: !!online && !!main,
    queryFn: async () => {
      const { data, error } = await supabase.from('stock_balances').select('branch_id,product_id,qty_on_hand,qty_reserved, product:products(name,barcode)').in('branch_id', [online, main!.id])
      if (error) throw error
      const m: Record<string, { name: string; main: number; online: number }> = {}
      ;(data ?? []).forEach((r: any) => {
        const x = (m[r.product_id] ??= { name: r.product?.name, main: 0, online: 0 })
        const avail = Number(r.qty_on_hand) - Number(r.qty_reserved)
        if (r.branch_id === online) x.online = avail; else x.main = avail
      })
      return m
    },
  })
  const hist = useQuery({
    queryKey: ['online-stock', 'history', online], enabled: !!online,
    queryFn: async () => {
      const { data, error } = await supabase.from('online_allocations')
        .select('id,alloc_no,direction,note,created_at, creator:profiles!created_by(full_name), items:online_allocation_items(qty, product:products(name))')
        .eq('branch_id', online).order('created_at', { ascending: false }).limit(200)
      if (error) throw error
      return data ?? []
    },
  })

  const avail = (pid: string) => (dir === 'to_online' ? bal.data?.[pid]?.main : bal.data?.[pid]?.online) ?? 0
  const add = (p: PickedProduct) => { if (!lines.some((l) => l.product.id === p.id)) setLines([...lines, { product: p, qty: 1 }]) }
  const save = async () => {
    const items = lines.filter((l) => l.qty > 0).map((l) => ({ product_id: l.product.id, qty: l.qty }))
    if (!online) return toast.error('لا يوجد فرع أونلاين')
    if (!items.length) return toast.error('أضف منتجاً واحداً على الأقل')
    const over = lines.find((l) => l.qty > avail(l.product.id))
    if (over) return toast.error(`الكمية المتاحة من ${over.product.name}: ${fmtNum(avail(over.product.id))}`)
    setBusy(true)
    const { data, error } = await supabase.rpc('fn_online_allocate', { p: { branch_id: online, direction: dir, note: note || null, items } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(`تم ${dir === 'to_online' ? 'التخصيص' : 'الإرجاع'}: ${data.alloc_no}`)
    setLines([]); setNote('')
    qc.invalidateQueries({ queryKey: ['online-stock'] }); qc.invalidateQueries({ queryKey: ['stock-status'] })
  }

  const rows = Object.entries(bal.data ?? {}).filter(([, v]) => v.online > 0).map(([id, v]) => ({ id, ...v }))
  const totalOnline = rows.reduce((s, r) => s + r.online, 0)
  const hcols: Column<any>[] = [
    { key: 'alloc_no', header: 'الرقم', render: (r) => <span dir="ltr" className="text-xs">{r.alloc_no}</span> },
    { key: 'created_at', header: 'التاريخ', render: (r) => fmtDateTime(r.created_at) },
    { key: 'direction', header: 'الاتجاه', render: (r) => (r.direction === 'to_online' ? <Badge tone="blue">من الرئيسي للأونلاين</Badge> : <Badge tone="amber">إعادة للرئيسي</Badge>) },
    { key: 'items', header: 'المنتجات', render: (r) => r.items?.map((i: any) => `${i.product?.name} × ${fmtNum(i.qty)}`).join('، ') },
    { key: 'creator', header: 'بواسطة', render: (r) => r.creator?.full_name ?? '—' },
    { key: 'note', header: 'ملاحظة', render: (r) => r.note ?? '' },
  ]

  if (!onlines.length) return (
    <>
      <PageHeader title="مخزون الأونلاين" />
      <div className="card p-8 text-center text-sm text-brand-500">لا يوجد فرع أونلاين بعد. من صفحة <b>الفروع</b> أنشئ فرعاً وفعّل خيار «فرع أونلاين».</div>
    </>
  )

  return (
    <>
      <PageHeader title="مخزون الأونلاين" subtitle="كمية مخصصة للبيع أونلاين تُخصم من المخزن الرئيسي، ويمكن إعادتها إليه"
        actions={onlines.length > 1 && <Select value={online} onChange={(e) => setOnline(e.target.value)} className="w-52">{onlines.map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}</Select>} />
      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="أصناف في الأونلاين" value={fmtNum(rows.length)} icon={Globe} />
        <StatCard label="إجمالي الكمية المخصصة" value={fmtNum(totalOnline)} tone="blue" />
      </div>

      <div className="grid gap-4 lg:grid-cols-[1fr_360px]">
        {can('online_stock', 'create') && (
          <div className="card p-4">
            <div className="mb-3 flex flex-wrap gap-2">
              <Button variant={dir === 'to_online' ? 'primary' : 'secondary'} onClick={() => { setDir('to_online'); setLines([]) }}>تخصيص من الرئيسي</Button>
              <Button variant={dir === 'to_main' ? 'primary' : 'secondary'} onClick={() => { setDir('to_main'); setLines([]) }}><ArrowLeftRight className="h-4 w-4" /> إعادة للرئيسي</Button>
            </div>
            <Field label="إضافة منتج"><ProductPicker onPick={add} priceField="retail_price" /></Field>
            <table className="mt-3 w-full text-sm">
              <thead className="bg-cream-200 text-xs text-brand-700"><tr><th className="px-3 py-2 text-start">المنتج</th><th className="px-3 text-start">{dir === 'to_online' ? 'متاح بالرئيسي' : 'متاح بالأونلاين'}</th><th className="px-3 text-start">الكمية</th><th /></tr></thead>
              <tbody className="divide-y divide-cream-200">
                {lines.map((l, i) => (
                  <tr key={l.product.id}>
                    <td className="px-3 py-2 font-semibold">{l.product.name}</td>
                    <td className="px-3 text-brand-500">{fmtNum(avail(l.product.id))}</td>
                    <td className="px-3"><Input type="number" min={0} step="any" className="!w-24" value={l.qty} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, qty: Number(e.target.value) } : x)))} /></td>
                    <td className="px-2"><button className="text-red-600" onClick={() => setLines(lines.filter((_, j) => j !== i))}><Trash2 className="h-4 w-4" /></button></td>
                  </tr>
                ))}
                {!lines.length && <tr><td colSpan={4} className="p-6 text-center text-brand-300">أضف المنتجات</td></tr>}
              </tbody>
            </table>
            <div className="mt-3 flex flex-wrap items-end gap-3">
              <Field label="ملاحظة" className="flex-1"><Input value={note} onChange={(e) => setNote(e.target.value)} /></Field>
              <Button loading={busy} onClick={save}>{dir === 'to_online' ? 'تخصيص للأونلاين' : 'إعادة للمخزن الرئيسي'}</Button>
            </div>
          </div>
        )}
        <div className="card p-4">
          <h3 className="mb-2 text-sm font-bold">الكمية الحالية في الأونلاين</h3>
          <ul className="divide-y divide-cream-200 text-sm">
            {rows.map((r) => <li key={r.id} className="flex justify-between py-1.5"><span>{r.name}</span><b>{fmtNum(r.online)}</b></li>)}
            {!rows.length && <li className="py-4 text-center text-brand-300">لا توجد كميات مخصصة</li>}
          </ul>
        </div>
      </div>

      <h3 className="mb-2 mt-6 text-sm font-bold text-brand-700">سجل التخصيص والإرجاع</h3>
      <DataTable columns={hcols} rows={hist.data} loading={hist.isLoading} />
    </>
  )
}
