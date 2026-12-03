import { Plus, Trash2 } from 'lucide-react'
import { round2 } from '@/lib/formatters'
import { Input } from '@/components/ui/Field'
import { Button } from '@/components/ui/Button'
import { AccountSelect } from '@/features/accounting/components/AccountSelect'
import { CostCenterSelect, useHasCostCenters } from '@/features/accounting/components/CostCenterSelect'

export interface AcctLine { account_id: string; amount: string; tax_rate: string; cost_center_id: string; description: string }
export const blankAcctLine = (): AcctLine => ({ account_id: '', amount: '', tax_rate: '', cost_center_id: '', description: '' })

export const acctLinesTotals = (lines: AcctLine[]) => {
  let sub = 0, tax = 0
  lines.forEach((l) => {
    const a = Number(l.amount) || 0
    sub += a; tax += round2((a * (Number(l.tax_rate) || 0)) / 100)
  })
  return { sub: round2(sub), tax: round2(tax), total: round2(sub + tax) }
}

export const acctLinesPayload = (lines: AcctLine[], withTax = true) =>
  lines.filter((l) => l.account_id && Number(l.amount) > 0).map((l) => ({
    account_id: l.account_id, amount: Number(l.amount), cost_center_id: l.cost_center_id || undefined,
    description: l.description || undefined, ...(withTax ? { tax_rate: Number(l.tax_rate) || 0 } : {}),
  }))

/** أسطر حسابات (مصروف/أصل) بمبلغ وضريبة اختيارية ومركز تكلفة — لفواتير الخدمات وتسوية العُهد */
export function AccountLines({ lines, onChange, showTax = true }: { lines: AcctLine[]; onChange: (l: AcctLine[]) => void; showTax?: boolean }) {
  const hasCC = useHasCostCenters()
  const upd = (i: number, patch: Partial<AcctLine>) => onChange(lines.map((l, k) => (k === i ? { ...l, ...patch } : l)))
  return (
    <div className="space-y-2">
      {lines.map((l, i) => (
        <div key={i} className="grid gap-2 rounded-xl border border-cream-300 p-2 sm:grid-cols-[2fr_1fr_auto]">
          <AccountSelect value={l.account_id} onChange={(v) => upd(i, { account_id: v })} types={['expense', 'asset']} />
          <div className="flex gap-2">
            <Input type="number" min={0} step="any" placeholder="المبلغ" value={l.amount} onChange={(e) => upd(i, { amount: e.target.value })} />
            {showTax && <Input type="number" min={0} step="any" placeholder="ضريبة %" className="!w-24" value={l.tax_rate} onChange={(e) => upd(i, { tax_rate: e.target.value })} />}
          </div>
          <button className="justify-self-end rounded p-2 text-red-500 hover:bg-red-50" onClick={() => onChange(lines.filter((_, k) => k !== i))} disabled={lines.length <= 1}>
            <Trash2 className="h-4 w-4" />
          </button>
          <Input className="sm:col-span-2" placeholder="البيان (اختياري)" value={l.description} onChange={(e) => upd(i, { description: e.target.value })} />
          {hasCC && <CostCenterSelect value={l.cost_center_id} onChange={(v) => upd(i, { cost_center_id: v })} />}
        </div>
      ))}
      <Button size="sm" variant="secondary" onClick={() => onChange([...lines, blankAcctLine()])}><Plus className="h-4 w-4" /> سطر</Button>
    </div>
  )
}
