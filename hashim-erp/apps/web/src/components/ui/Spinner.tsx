import { PageSkeleton } from './Skeleton'

/** للتوافق: أي استخدام قديم لمؤشر التحميل يعرض هيكل الصفحة بدل الدوران */
export function Spinner(_: { label?: string }) {
  return <PageSkeleton />
}
