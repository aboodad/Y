import clsx from 'clsx'
import { fmtMoney } from '@/lib/formatters'

export type StmtRow = { label: string; value?: number; prev?: number; kind?: 'head' | 'item' | 'sub' | 'total'; indent?: number }

/** جدول قائمة مالية: عناوين، بنود، مجاميع */
export function StatementTable({ rows, compare }: { rows: StmtRow[]; compare?: [string, string] }) {
  return (
    <div className="card mx-auto max-w-2xl divide-y divide-cream-200">
      {compare && <div className="flex justify-end gap-6 py-2 pe-5 text-xs font-semibold text-brand-400"><span className="w-28 text-end">{compare[0]}</span><span className="w-28 text-end">{compare[1]}</span></div>}
      {rows.map((r, i) => (
        <div key={i} style={{ paddingInlineStart: 20 + (r.indent ?? 0) * 18 }}
          className={clsx('flex items-center justify-between py-2.5 pe-5 text-sm',
            r.kind === 'head' && 'bg-cream-100 font-bold text-brand-800', r.kind === 'sub' && 'bg-cream-50 font-bold',
            r.kind === 'total' && 'bg-brand-50 text-base font-bold')}>
          <span>{r.label}</span>
          {r.value !== undefined && <span className="flex gap-6">
            <span dir="ltr" className={clsx(compare && 'w-28 text-end', r.value < 0 && 'text-red-600', r.kind === 'total' && r.value > 0 && 'text-emerald-700')}>{fmtMoney(r.value)}</span>
            {compare && <span dir="ltr" className={clsx('w-28 text-end text-brand-400', (r.prev ?? 0) < 0 && 'text-red-500')}>{fmtMoney(r.prev ?? 0)}</span>}
          </span>}
        </div>
      ))}
    </div>
  )
}
