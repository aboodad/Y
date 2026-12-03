export type Tone = 'gray' | 'blue' | 'green' | 'amber' | 'red' | 'purple'

export const REQUEST_STATUS: Record<string, [string, Tone]> = {
  new: ['جديد', 'blue'], under_review: ['قيد المراجعة', 'amber'], approved: ['معتمد', 'green'],
  partially_approved: ['معتمد جزئياً', 'amber'], rejected: ['مرفوض', 'red'], issued: ['تم الصرف', 'purple'],
  in_transit: ['قيد النقل', 'purple'], received: ['تم الاستلام', 'green'],
}
export const TRANSFER_STATUS: Record<string, [string, Tone]> = {
  created: ['تم الإنشاء', 'blue'], issued: ['تم الصرف', 'purple'], in_transit: ['قيد النقل', 'amber'],
  received: ['تم الاستلام', 'green'], has_difference: ['يوجد اختلاف', 'red'],
}
export const SALE_STATUS: Record<string, [string, Tone]> = {
  completed: ['مكتملة', 'green'], partially_returned: ['مرتجع جزئي', 'amber'],
  returned: ['مرتجعة', 'red'], cancelled: ['ملغاة', 'gray'],
}
export const DOC_STATUS: Record<string, [string, Tone]> = {
  draft: ['مسودة', 'gray'], posted: ['مرحّلة', 'green'], cancelled: ['ملغاة', 'red'],
}
export const PAY_STATUS: Record<string, [string, Tone]> = {
  unpaid: ['غير مدفوعة', 'red'], partial: ['مدفوعة جزئياً', 'amber'], paid: ['مدفوعة', 'green'],
}
export const APPROVAL_STATUS: Record<string, [string, Tone]> = {
  pending: ['بانتظار الاعتماد', 'amber'], approved: ['معتمد', 'green'], rejected: ['مرفوض', 'red'],
}

// ── المستندات الجديدة
export const POSTED_STATUS: Record<string, [string, Tone]> = { posted: ['مرحّل', 'green'], cancelled: ['ملغى', 'red'] }
export const ORDER_STATUS: Record<string, [string, Tone]> = {
  draft: ['مسودة', 'gray'], sent: ['مُرسل للعميل', 'blue'], accepted: ['مؤكد', 'green'], rejected: ['مرفوض', 'red'],
  expired: ['منتهي', 'amber'], converted: ['مُحوَّل', 'purple'], cancelled: ['ملغى', 'red'],
}
export const PO_STATUS: Record<string, [string, Tone]> = {
  draft: ['مسودة', 'gray'], approved: ['معتمد', 'blue'], partially_received: ['مستلم جزئياً', 'amber'],
  received: ['مستلم', 'green'], cancelled: ['ملغى', 'red'],
}
export const LOAN_STATUS: Record<string, [string, Tone]> = { active: ['قائم', 'blue'], closed: ['مسدَّد', 'green'], cancelled: ['ملغى', 'red'] }
export const CUSTODY_STATUS: Record<string, [string, Tone]> = { open: ['مفتوحة', 'amber'], settled: ['مُسوّاة', 'green'], cancelled: ['ملغاة', 'red'] }
export const AMORT_STATUS: Record<string, [string, Tone]> = { active: ['جارٍ', 'blue'], completed: ['مكتمل', 'green'], cancelled: ['ملغى', 'red'] }
export const LEAVE_STATUS: Record<string, [string, Tone]> = {
  pending: ['بانتظار الاعتماد', 'amber'], approved: ['معتمدة', 'green'], rejected: ['مرفوضة', 'red'], cancelled: ['ملغاة', 'gray'],
}
export const ATTENDANCE_STATUS: Record<string, [string, Tone]> = {
  present: ['حاضر', 'green'], late: ['متأخر', 'amber'], absent: ['غائب', 'red'], leave: ['إجازة', 'blue'], holiday: ['عطلة', 'gray'],
}
