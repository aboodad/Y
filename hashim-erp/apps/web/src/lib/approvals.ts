import { toast } from '@/store/toast.store'
import { fmtMoney } from './formatters'

/** نتيجة دالة حساسة أُرسلت للاعتماد بدل التنفيذ (فصل المهام) */
export interface PendingApproval { pending_approval: true; approval_id: string; request_no: string; amount: number; threshold: number; label: string }

export const isPendingApproval = (r: unknown): r is PendingApproval => !!r && typeof r === 'object' && (r as any).pending_approval === true

/** يعرض إشعار «أُرسل للاعتماد» ويعيد true إن كانت النتيجة طلب اعتماد */
export function handlePendingApproval(r: unknown): boolean {
  if (!isPendingApproval(r)) return false
  toast.info(`أُرسل للاعتماد (${r.request_no}): ${r.label} بقيمة ${fmtMoney(r.amount)} تتجاوز الحد ${fmtMoney(r.threshold)} — يُنفَّذ بعد موافقة شخص آخر`)
  return true
}
