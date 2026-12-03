import { Plus, Trash2 } from 'lucide-react'
import { fmtMoney } from '@/lib/formatters'
import { Button } from '@/components/ui/Button'
import { Input } from '@/components/ui/Field'
import { AccountSelect } from './AccountSelect'
import { CostCenterSelect, useHasCostCenters } from './CostCenterSelect'

export interface JLine { account_id: string; debit: string; credit: string; memo: string; cost_center_id: string }
export const blankLine = (): JLine => ({ account_id: '', debit: '', credit: '', memo: '', cost_center_id: '' })

export const lineTotals = (lines: JLine[]) => {
  const d = lines.reduce((s, l) => s + Number(l.debit || 0), 0)
  const c = lines.reduce((s, l) => s + Number(l.credit || 0), 0)
  return { d, c, balanced: d > 0 && Math.round(d * 1000) === Math.round(c * 1000) }
}

/** الأسطر المكتملة بصيغة دوال القيود */
export const linesPayload = (lines: JLine[]) =>
  lines.filter((l) => l.account_id && (Number(l.debit) > 0 || Number(l.credit) > 0))
    .map((l) => ({
      account_id: l.account_id, debit: Number(l.debit || 0), credit: Number(l.credit || 0),
      ...(l.memo ? { memo: l.memo } : {}), ...(l.cost_center_id ? { cost_center_id: l.cost_center_id } : {}),
    }))

/** تحويل أسطر محفوظة (JSON) إلى أسطر قابلة للتحرير */
export const linesFromJson = (arr: any[] | null | undefined): JLine[] => {
  const out = (arr ?? []).map((l) => ({
    account_id: l.account_id ?? '', debit: Number(l.debit) ? String(l.debit) : '', credit: Number(l.credit) ? String(l.credit) : '',
    memo: l.memo ?? '', cost_center_id: l.cost_center_id ?? '',
  }))
  while (out.length < 2) out.push(blankLine())
  return out
}

/** محرر أسطر القيد (مدين/دائن) — نفس تصميم شاشة القيد اليدوي */
export function LinesEditor({ lines, onChange, minLines = 2, balanceRequired = true }: {
  lines: JLine[]; onChange: (l: JLine[]) => void; minLines?: number; balanceRequired?: boolean
}) {
  const hasCC = useHasCostCenters()
  const set = (i: number, k: keyof JLine, v: string) => onChange(lines.map((l, j) => (j === i
    ? { ...l, [k]: v, ...(k === 'debit' && v ? { credit: '' } : {}), ...(k === 'credit' && v ? { debit: '' } : {}) } : l)))
  const { d, c, balanced } = lineTotals(lines)
  return (
    <div>
      <div className="space-y-2.5 sm:space-y-2">
        {lines.map((l, i) => (
          <div key={i} className="grid grid-cols-12 gap-2 rounded-xl border border-cream-300 p-2 sm:rounded-none sm:border-0 sm:p-0">
            <div className={hasCC ? 'col-span-12 sm:col-span-4' : 'col-span-12 sm:col-span-5'}><AccountSelect value={l.account_id} onChange={(v) => set(i, 'account_id', v)} /></div>
            <Input className="col-span-6 sm:col-span-2" type="number" inputMode="decimal" min={0} step="any" placeholder="مدين" value={l.debit} onChange={(e) => set(i, 'debit', e.target.value)} />
            <Input className="col-span-6 sm:col-span-2" type="number" inputMode="decimal" min={0} step="any" placeholder="دائن" value={l.credit} onChange={(e) => set(i, 'credit', e.target.value)} />
            {hasCC && <div className="col-span-12 sm:col-span-2"><CostCenterSelect placeholder="مركز التكلفة" value={l.cost_center_id} onChange={(v) => set(i, 'cost_center_id', v)} /></div>}
            <Input className={hasCC ? 'col-span-10 sm:col-span-1' : 'col-span-10 sm:col-span-2'} placeholder="ملاحظة" value={l.memo} onChange={(e) => set(i, 'memo', e.target.value)} />
            <button type="button" className="col-span-2 flex h-10 items-center justify-center rounded-lg text-red-500 hover:bg-red-50 sm:col-span-1" onClick={() => lines.length > minLines && onChange(lines.filter((_, j) => j !== i))}><Trash2 className="mx-auto h-4 w-4" /></button>
          </div>
        ))}
      </div>
      <div className="mt-3 flex flex-wrap items-center justify-between gap-2">
        <Button variant="secondary" size="sm" onClick={() => onChange([...lines, blankLine()])}><Plus className="h-4 w-4" /> سطر</Button>
        <span className={`text-sm font-bold ${!balanceRequired || balanced ? 'text-emerald-700' : 'text-red-600'}`}>
          مدين {fmtMoney(d, false)} · دائن {fmtMoney(c, false)}{balanceRequired && !balanced && d + c > 0 ? ` · الفرق ${fmtMoney(Math.abs(d - c), false)}` : ''}
        </span>
      </div>
    </div>
  )
}
