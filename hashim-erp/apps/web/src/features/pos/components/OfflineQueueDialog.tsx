import { useEffect, useState } from 'react'
import { RefreshCw, Trash2, WifiOff } from 'lucide-react'
import { listQueue, removeQueued, syncQueue, useOffline, type QueuedSale } from '@/lib/offline'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { askConfirm } from '@/store/confirm.store'
import { fmtDateTime, fmtMoney } from '@/lib/formatters'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'

/** المبيعات المحفوظة دون اتصال: رفع يدوي، وعرض سبب رفض الخادم مع إمكانية الحذف */
export function OfflineQueueDialog({ onClose }: { onClose: () => void }) {
  const off = useOffline()
  const [rows, setRows] = useState<QueuedSale[]>([])
  const load = () => listQueue().then((r) => setRows(r.sort((a, b) => a.created_at.localeCompare(b.created_at))))
  useEffect(() => { void load() }, [off.pending, off.failed])

  const sync = async () => {
    const r = await syncQueue({ includeFailed: true })
    toast.info(`رُفعت ${r.synced}${r.failed ? ` — رُفضت ${r.failed}` : ''}`)
    void load()
  }
  const drop = async (q: QueuedSale) => {
    if (!(await askConfirm({ title: 'حذف هذا البيع نهائياً؟', description: 'لن يُسجَّل في النظام. استرجع البضاعة أو المبلغ من العميل يدوياً.', confirmLabel: 'حذف', tone: 'danger', hold: true }))) return
    await removeQueued(q.client_ref); void load()
  }

  return (
    <Modal open onClose={onClose} title="مبيعات دون اتصال" size="md"
      footer={<><Button variant="secondary" onClick={onClose}>إغلاق</Button>
        <Button disabled={!off.online || !rows.length} loading={off.syncing} onClick={sync}><RefreshCw className="h-4 w-4" /> رفع الآن</Button></>}>
      {!off.online && <div className="mb-3 flex items-center gap-2 rounded-lg bg-amber-50 p-3 text-sm text-amber-800"><WifiOff className="h-4 w-4" /> لا يوجد اتصال. البيع النقدي مستمر وسيُرفع تلقائياً عند عودة الإنترنت.</div>}
      {!rows.length && <div className="p-6 text-center text-sm text-stone-400">لا توجد مبيعات معلّقة</div>}
      <div className="divide-y divide-cream-200">
        {rows.map((q) => (
          <div key={q.client_ref} className="flex items-start justify-between gap-3 py-2 text-sm">
            <div>
              <div className="font-mono text-xs" dir="ltr">OFF-{q.client_ref.slice(0, 8).toUpperCase()}</div>
              <div className="text-xs text-stone-500">{fmtDateTime(q.created_at)} · {(q.payload.items as any[])?.length ?? 0} صنف</div>
              {q.error && <div className="mt-1 text-xs text-red-600">رُفض: {errMsg({ message: q.error })}</div>}
            </div>
            <div className="flex items-center gap-2"><b>{fmtMoney(q.total)}</b>
              {q.error && <button className="p-1 text-red-500" onClick={() => drop(q)}><Trash2 className="h-4 w-4" /></button>}</div>
          </div>
        ))}
      </div>
    </Modal>
  )
}
