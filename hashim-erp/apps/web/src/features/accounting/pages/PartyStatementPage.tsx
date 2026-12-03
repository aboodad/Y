import { useState } from 'react'
import { Printer } from 'lucide-react'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { PageHeader } from '@/components/shared/PageHeader'
import { PartySelect, type PartyType } from '@/components/shared/PartySelect'
import { DataTable, type Column } from '@/components/data/DataTable'
import { Button } from '@/components/ui/Button'
import { Input, Select } from '@/components/ui/Field'
import { useReportRpc } from '../hooks'
import { TableSkeleton } from '@/components/ui/Skeleton'

/** كشف حساب طرف (عميل/مورد/موظف) من الأستاذ العام: كل القيود التي تخصه مع الرصيد الجاري */
export default function PartyStatementPage() {
  const [type, setType] = useState<PartyType>('customer')
  const [party, setParty] = useState('')
  const [from, setFrom] = useState(toISODate(new Date(new Date().getFullYear(), 0, 1)))
  const [to, setTo] = useState(toISODate(new Date()))
  const { data, isLoading } = useReportRpc<any>([type, party, from, to], 'fn_party_statement',
    { p_party_type: type, p_party: party, p_from: from, p_to: to }, !!party)
  const rows = (data ?? []).map((r: any, i: number) => ({ ...r, id: i }))
  const cols: Column<any>[] = [
    { key: 'entry_date', header: 'التاريخ', render: (r) => fmtDate(r.entry_date) },
    { key: 'entry_no', header: 'رقم القيد', render: (r) => <span className="font-mono text-xs" dir="ltr">{r.entry_no ?? ''}</span> },
    { key: 'description', header: 'البيان', render: (r) => <>{r.description}{r.account_name && <span className="text-xs text-brand-300"> — {r.account_name}</span>}</> },
    { key: 'debit', header: 'مدين', render: (r) => (Number(r.debit) ? fmtMoney(r.debit, false) : '') },
    { key: 'credit', header: 'دائن', render: (r) => (Number(r.credit) ? fmtMoney(r.credit, false) : '') },
    { key: 'balance', header: 'الرصيد (مدين + / دائن −)', render: (r) => <b className={Number(r.balance) < 0 ? 'text-red-600' : ''} dir="ltr">{fmtMoney(r.balance, false)}</b> },
  ]
  return (
    <>
      <PageHeader title="كشف حساب طرف" subtitle="حركات العميل أو المورد أو الموظف في الأستاذ العام ورصيده الجاري"
        actions={<>
          <Select value={type} onChange={(e) => { setType(e.target.value as PartyType); setParty('') }} className="w-32">
            <option value="customer">عميل</option><option value="supplier">مورد</option><option value="employee">موظف</option>
          </Select>
          <PartySelect type={type} value={party} onChange={setParty} className="w-56" />
          <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} className="w-40" />
          <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} className="w-40" />
          <Button variant="secondary" onClick={() => window.print()}><Printer className="h-4 w-4" /></Button>
        </>} />
      {!party ? <div className="card p-16 text-center text-brand-400">اختر الطرف لعرض كشف حسابه</div> : isLoading ? <TableSkeleton rows={8} cols={cols.length} /> : <DataTable columns={cols} rows={rows} />}
    </>
  )
}
