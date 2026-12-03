import { useEffect, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Save } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { usePermission } from '@/hooks/usePermission'
import { useAuth } from '@/store/auth.store'
import { useMainWarehouse } from '@/hooks/useLookups'
import { fmtDate, fmtMoney, toISODate } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { PageHeader } from '@/components/shared/PageHeader'
import { BranchSelect } from '@/components/shared/BranchSelect'
import { Button } from '@/components/ui/Button'
import { Field, Input } from '@/components/ui/Field'
import { LinesEditor, blankLine, lineTotals, linesFromJson, linesPayload, type JLine } from '../components/LinesEditor'

/**
 * القيد الافتتاحي: أرصدة أول المدة لحسابات الدليل (بنوك، رأس مال، قروض، أصول...).
 * الفرق بين المدين والدائن يُرحَّل تلقائياً إلى «أرصدة افتتاحية». إعادة الحفظ تستبدل القيد السابق للفرع نفسه.
 * (أرصدة العملاء والموردين تُدخل من بطاقاتهم، ومخزون أول المدة من «تسويات المخزون».)
 */
export default function OpeningEntryPage() {
  const qc = useQueryClient()
  const { can } = usePermission()
  const myBranch = useAuth((s) => s.profile?.branch_id) ?? ''
  const { data: main } = useMainWarehouse()
  const [branch, setBranch] = useState('')
  const [date, setDate] = useState(toISODate(new Date(new Date().getFullYear(), 0, 1)))
  const [lines, setLines] = useState<JLine[]>([blankLine(), blankLine()])
  const [busy, setBusy] = useState(false)
  const b = branch || main?.id || myBranch

  const { data: current } = useQuery({
    queryKey: ['opening-entry', b], enabled: !!b,
    queryFn: async () => {
      const { data } = await supabase.from('journal_entries').select('id,entry_no,entry_date,lines:journal_lines(account_id,debit,credit,memo,cost_center_id,line_no)')
        .eq('source_type', 'opening_entry').eq('source_id', b).eq('status', 'posted').is('reversal_of', null).maybeSingle()
      return data as any
    },
  })
  const { data: equityAcc } = useQuery({
    queryKey: ['mapping-account', 'opening_equity'],
    queryFn: async () => (await supabase.from('account_mappings').select('account_id').eq('key', 'opening_equity').maybeSingle()).data?.account_id as string | undefined,
  })

  useEffect(() => {
    if (current) {
      // سطر فرق الأرصدة الافتتاحية يُعاد احتسابه تلقائياً، فلا يُعرض للتحرير
      const editable = (current.lines ?? []).filter((l: any) => !(l.account_id === equityAcc && l.memo === 'فرق القيد الافتتاحي'))
        .sort((x: any, y: any) => x.line_no - y.line_no)
      setLines(linesFromJson(editable)); setDate(current.entry_date)
    } else setLines([blankLine(), blankLine()])
  }, [current, equityAcc])

  const { d, c } = lineTotals(lines)
  const diff = Math.round((d - c) * 1000) / 1000

  const save = async () => {
    const payload = linesPayload(lines)
    if (!payload.length) return toast.error('أدخل رصيداً واحداً على الأقل')
    if (current && !(await askConfirm({ title: 'استبدال القيد الافتتاحي؟', description: `سيُعكس القيد ${current.entry_no} ويُنشأ قيد جديد بالأرصدة الحالية.`, confirmLabel: 'استبدال' }))) return
    setBusy(true)
    const { error } = await supabase.rpc('fn_post_opening_entry', { p: { entry_date: date, branch_id: b, lines: payload } })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم ترحيل القيد الافتتاحي')
    qc.invalidateQueries({ queryKey: ['opening-entry'] }); qc.invalidateQueries({ queryKey: ['journal'] }); qc.invalidateQueries({ queryKey: ['acc-report'] })
  }

  return (
    <>
      <PageHeader title="القيد الافتتاحي" subtitle="أرصدة أول المدة للحسابات — الفرق يُرحَّل تلقائياً إلى «أرصدة افتتاحية»"
        actions={<BranchSelect value={b} onChange={setBranch} className="w-48" />} />
      <div className="card space-y-5 p-6">
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label="تاريخ القيد"><Input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></Field>
          <div className="sm:col-span-2 rounded-xl bg-cream-100 p-3 text-xs leading-6 text-brand-500">
            {current ? <>القيد الحالي: <b dir="ltr">{current.entry_no}</b> بتاريخ {fmtDate(current.entry_date)} — الحفظ يستبدله.</> : 'لا يوجد قيد افتتاحي لهذا الفرع بعد.'}<br />
            أرصدة العملاء والموردين تُدخل من بطاقاتهم، ومخزون أول المدة من «تسويات المخزون».
          </div>
        </div>
        <LinesEditor lines={lines} onChange={setLines} minLines={1} balanceRequired={false} />
        <div className="flex flex-wrap items-center justify-between gap-3 border-t border-cream-200 pt-4">
          <span className="text-sm text-brand-500">يُرحَّل إلى «أرصدة افتتاحية»: <b dir="ltr" className={diff === 0 ? '' : 'text-brand-800'}>{diff > 0 ? `دائن ${fmtMoney(diff)}` : diff < 0 ? `مدين ${fmtMoney(-diff)}` : '—'}</b></span>
          {can('accounting', 'approve') && <Button loading={busy} onClick={save}><Save className="h-4 w-4" /> ترحيل القيد الافتتاحي</Button>}
        </div>
      </div>
    </>
  )
}
