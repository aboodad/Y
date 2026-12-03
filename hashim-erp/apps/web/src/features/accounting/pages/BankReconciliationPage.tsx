import { useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Save } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { fmtDate, fmtDateTime, fmtMoney, round2, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { StatCard } from '@/components/shared/StatCard'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { Field, Input, Select } from '@/components/ui/Field'
import { useAccounts } from '../hooks'
import { TableSkeleton } from '@/components/ui/Skeleton'

/** التسوية البنكية: مطابقة حركات حساب البنك في الأستاذ مع كشف البنك */
export default function BankReconciliationPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const { data: accounts } = useAccounts()
  const [account, setAccount] = useState('')
  const [date, setDate] = useState(toISODate(new Date()))
  const [stmt, setStmt] = useState('')
  const [note, setNote] = useState('')
  const [picked, setPicked] = useState<Set<number>>(new Set())
  const [busy, setBusy] = useState(false)

  // الحسابات المرشّحة: حسابات طرق الدفع غير النقدية + كل حسابات الأصول المتداولة الفرعية
  const { data: methodAccounts } = useQuery({
    queryKey: ['method-accounts'],
    queryFn: async () => (await supabase.from('payment_methods').select('account_id,name,type').eq('is_active', true)).data ?? [],
  })
  const options = useMemo(() => {
    const ids = new Set((methodAccounts ?? []).filter((m: any) => m.type !== 'cash' && m.account_id).map((m: any) => m.account_id as string))
    return (accounts ?? []).filter((a) => !a.is_group && a.account_type === 'asset' && (ids.has(a.id) || a.code.startsWith('110')))
  }, [accounts, methodAccounts])

  const { data: lines, isLoading } = useQuery({
    queryKey: ['bank-unreconciled', account, date], enabled: !!account,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('fn_bank_unreconciled', { p_account: account, p_as_of: date })
      if (error) throw error
      return (data ?? []) as any[]
    },
  })
  const { data: cleared } = useQuery({
    queryKey: ['bank-cleared', account], enabled: !!account,
    queryFn: async () => {
      const { data } = await supabase.from('bank_recon_lines').select('line:journal_lines!inner(debit,credit,account_id)').eq('line.account_id', account)
      return (data ?? []).reduce((s: number, r: any) => s + Number(r.line?.debit ?? 0) - Number(r.line?.credit ?? 0), 0)
    },
  })
  const { data: history } = useQuery({
    queryKey: ['bank-recons', account], enabled: !!account,
    queryFn: async () => (await supabase.from('bank_reconciliations').select('*').eq('account_id', account).order('created_at', { ascending: false }).limit(20)).data ?? [],
  })

  const pickedSum = (lines ?? []).filter((l) => picked.has(l.line_id)).reduce((s, l) => s + Number(l.debit) - Number(l.credit), 0)
  const book = (cleared ?? 0) + (lines ?? []).reduce((s, l) => s + Number(l.debit) - Number(l.credit), 0)
  const clearedAfter = round2((cleared ?? 0) + pickedSum)
  const diff = stmt === '' ? null : round2(Number(stmt) - clearedAfter)

  const toggle = (id: number) => { const s = new Set(picked); s.has(id) ? s.delete(id) : s.add(id); setPicked(s) }
  const save = async () => {
    if (stmt === '') return toast.error('أدخل رصيد كشف البنك')
    setBusy(true)
    const { error } = await supabase.rpc('fn_save_bank_reconciliation', { p: { account_id: account, statement_date: date, statement_balance: Number(stmt), line_ids: [...picked], note } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success(diff === 0 ? 'تمت التسوية ومطابقة الرصيد' : 'تم حفظ التسوية (يوجد فرق)')
    setPicked(new Set()); setNote('')
    qc.invalidateQueries({ queryKey: ['bank-unreconciled'] }); qc.invalidateQueries({ queryKey: ['bank-cleared'] }); qc.invalidateQueries({ queryKey: ['bank-recons'] })
  }

  const cols: Column<any>[] = [
    { key: '_c', header: '', className: 'w-10', render: (r) => <input type="checkbox" className="h-4 w-4 accent-brand-700" checked={picked.has(r.line_id)} onChange={() => toggle(r.line_id)} onClick={(e) => e.stopPropagation()} /> },
    { key: 'entry_date', header: 'التاريخ', render: (r) => fmtDate(r.entry_date) },
    { key: 'entry_no', header: 'رقم القيد', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.entry_no}</span> },
    { key: 'description', header: 'البيان', render: (r) => <>{r.description}{r.memo && <span className="text-xs text-brand-300"> — {r.memo}</span>}</> },
    { key: 'debit', header: 'إيداع (مدين)', render: (r) => (Number(r.debit) ? fmtMoney(r.debit, false) : '') },
    { key: 'credit', header: 'سحب (دائن)', render: (r) => (Number(r.credit) ? fmtMoney(r.credit, false) : '') },
  ]
  const hcols: Column<any>[] = [
    { key: 'statement_date', header: 'تاريخ الكشف', render: (r) => fmtDate(r.statement_date) },
    { key: 'statement_balance', header: 'رصيد الكشف', render: (r) => fmtMoney(r.statement_balance) },
    { key: 'cleared_balance', header: 'المطابَق', render: (r) => fmtMoney(r.cleared_balance) },
    { key: 'book_balance', header: 'رصيد الدفاتر', render: (r) => fmtMoney(r.book_balance) },
    { key: 'difference', header: 'الفرق', render: (r) => <b className={Number(r.difference) === 0 ? 'text-emerald-700' : 'text-red-600'}>{fmtMoney(r.difference)}</b> },
    { key: 'created_at', header: 'وقت الحفظ', render: (r) => fmtDateTime(r.created_at) },
  ]

  return (
    <>
      <PageHeader title="التسوية البنكية" subtitle="حدّد الحركات الظاهرة في كشف البنك حتى يتطابق الرصيد"
        actions={<>
          <Select value={account} onChange={(e) => { setAccount(e.target.value); setPicked(new Set()) }} className="w-72">
            <option value="">— اختر حساب البنك —</option>
            {options.map((a) => <option key={a.id} value={a.id}>{a.code} — {a.name}</option>)}
          </Select>
          <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} className="w-40" />
        </>} />
      {!account ? <div className="card p-16 text-center text-brand-400">اختر حساب البنك</div> : (<>
        <div className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
          <StatCard label="رصيد الدفاتر حتى التاريخ" value={fmtMoney(book)} />
          <StatCard label="المطابَق بعد التحديد" value={fmtMoney(clearedAfter)} tone="blue" />
          <div className="card p-4"><Field label="رصيد كشف البنك"><Input type="number" step="any" value={stmt} onChange={(e) => setStmt(e.target.value)} /></Field></div>
          <StatCard label="الفرق" value={diff === null ? '—' : fmtMoney(diff)} tone={diff === 0 ? 'green' : 'red'} />
        </div>
        {isLoading ? <TableSkeleton rows={6} cols={6} /> : <DataTable columns={cols} rows={(lines ?? []).map((l) => ({ ...l, id: l.line_id }))} onRowClick={(r: any) => toggle(r.line_id)} empty="لا توجد حركات غير مطابقة" />}
        {can('accounting', 'approve') && (
          <div className="card mt-4 flex flex-wrap items-end gap-3 p-4">
            <Field label="ملاحظة" className="min-w-[240px] flex-1"><Input value={note} onChange={(e) => setNote(e.target.value)} /></Field>
            <Button loading={busy} onClick={save}><Save className="h-4 w-4" /> حفظ التسوية</Button>
          </div>)}
        {!!history?.length && <><h3 className="mb-3 mt-8 font-bold text-brand-800">التسويات السابقة</h3><DataTable columns={hcols} rows={history} /></>}
      </>)}
    </>
  )
}
