import clsx from 'clsx'

/**
 * هياكل التحميل (Skeleton screens): بدل مؤشر الدوران تظهر أشكال رمادية بنفس تخطيط الشاشة
 * (عناوين، صور، أسطر، جداول) مع وميض خفيف، فيبدو التحميل أسرع ولا تقفز الصفحة عند ظهور البيانات.
 */
export const Skeleton = ({ className, circle }: { className?: string; circle?: boolean }) => (
  <div aria-hidden className={clsx('skeleton', circle && '!rounded-full', className)} />
)

/** أسطر نص بأطوال متفاوتة (آخر سطر أقصر) */
export function SkeletonText({ lines = 2, className }: { lines?: number; className?: string }) {
  return (
    <div className={clsx('space-y-2', className)}>
      {Array.from({ length: lines }).map((_, i) => (
        <Skeleton key={i} className={clsx('h-3', i === lines - 1 && lines > 1 ? 'w-3/5' : 'w-full')} />
      ))}
    </div>
  )
}

const widths = ['w-24', 'w-32', 'w-20', 'w-28', 'w-16', 'w-24', 'w-36', 'w-20']
const maxW = ['max-w-[6rem]', 'max-w-[9rem]', 'max-w-[5rem]', 'max-w-[8rem]', 'max-w-[7rem]', 'max-w-[10rem]']

/** جدول: رأس + صفوف، بعدد أعمدة الجدول الحقيقي */
export function TableSkeleton({ rows = 6, cols = 5, card = true }: { rows?: number; cols?: number; card?: boolean }) {
  const c = Math.max(2, Math.min(cols, 8))
  const body = (
    <div role="status" aria-label="جارٍ التحميل" className="overflow-hidden">
      <div className="flex items-center gap-4 border-b border-cream-300 bg-cream-100 px-4 py-3.5">
        {Array.from({ length: c }).map((_, i) => <Skeleton key={i} className={clsx('h-3', i === 0 ? 'w-20 shrink-0' : 'max-w-[7rem] flex-1')} />)}
      </div>
      {Array.from({ length: rows }).map((_, r) => (
        <div key={r} className="flex items-center gap-4 border-b border-cream-200 px-4 py-3.5 last:border-0">
          {Array.from({ length: c }).map((_, i) => (
            <Skeleton key={i} className={clsx('h-3.5', i === 0 ? 'w-20 shrink-0' : clsx('flex-1', maxW[(r + i) % maxW.length]))} />
          ))}
        </div>
      ))}
    </div>
  )
  return card ? <div className="card">{body}</div> : body
}

/** بطاقات أرقام (مثل لوحة التحكم) */
export function StatCardsSkeleton({ count = 4 }: { count?: number }) {
  return (
    <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 sm:gap-4 xl:grid-cols-4">
      {Array.from({ length: count }).map((_, i) => (
        <div key={i} className="card flex items-center gap-3 p-4">
          <div className="min-w-0 flex-1 space-y-2.5"><Skeleton className="h-3 w-24" /><Skeleton className="h-6 w-32" /></div>
          <Skeleton className="h-11 w-11 shrink-0 !rounded-xl" />
        </div>
      ))}
    </div>
  )
}

/** عنوان الصفحة وأزرارها */
export function HeaderSkeleton({ actions = 2 }: { actions?: number }) {
  return (
    <div className="mb-5 flex flex-wrap items-end justify-between gap-3 sm:mb-6">
      <div className="flex items-center gap-3">
        <Skeleton className="h-10 w-1.5 !rounded-full" />
        <div className="space-y-2"><Skeleton className="h-5 w-44" /><Skeleton className="h-3 w-64 max-w-[60vw]" /></div>
      </div>
      <div className="flex gap-2">{Array.from({ length: actions }).map((_, i) => <Skeleton key={i} className="h-10 w-28 !rounded-xl" />)}</div>
    </div>
  )
}

/** صفحة قائمة عامة: عنوان + شريط فلاتر + جدول (يُستخدم أثناء تحميل الشاشة نفسها) */
export function PageSkeleton() {
  return (
    <div role="status" aria-label="جارٍ التحميل">
      <HeaderSkeleton />
      <div className="mb-4 flex flex-wrap gap-2"><Skeleton className="h-11 w-full max-w-sm !rounded-xl" /><Skeleton className="h-11 w-36 !rounded-xl" /></div>
      <TableSkeleton rows={7} cols={5} />
    </div>
  )
}

/** صفحة تفاصيل مستند/طرف: عنوان + بطاقات معلومات + جدول بنود */
export function DetailSkeleton({ stats = 3, rows = 5 }: { stats?: number; rows?: number }) {
  return (
    <div role="status" aria-label="جارٍ التحميل">
      <HeaderSkeleton actions={2} />
      <div className={clsx('mb-5 grid gap-3 sm:gap-4', stats >= 4 ? 'sm:grid-cols-2 xl:grid-cols-4' : 'sm:grid-cols-3')}>
        {Array.from({ length: stats }).map((_, i) => (
          <div key={i} className="card space-y-2.5 p-4"><Skeleton className="h-3 w-20" /><Skeleton className="h-5 w-28" /></div>
        ))}
      </div>
      <div className="card mb-5 grid gap-4 p-4 sm:grid-cols-2 sm:p-5">
        {Array.from({ length: 4 }).map((_, i) => <div key={i} className="space-y-2"><Skeleton className="h-3 w-16" /><Skeleton className="h-4 w-40 max-w-full" /></div>)}
      </div>
      <TableSkeleton rows={rows} cols={5} />
    </div>
  )
}

/** تقرير مالي: أقسام بعناوين وأسطر (اسم الحساب ← المبلغ) */
export function ReportSkeleton({ sections = 3, lines = 4 }: { sections?: number; lines?: number }) {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="space-y-4">
      {Array.from({ length: sections }).map((_, s) => (
        <div key={s} className="card overflow-hidden">
          <div className="flex items-center justify-between border-b border-cream-300 bg-cream-100 px-4 py-3"><Skeleton className="h-4 w-32" /><Skeleton className="h-4 w-20" /></div>
          {Array.from({ length: lines }).map((_, l) => (
            <div key={l} className="flex items-center justify-between gap-4 border-b border-cream-200 px-4 py-3 last:border-0">
              <div className="flex items-center gap-3"><Skeleton className="h-3 w-12" /><Skeleton className={clsx('h-3.5', widths[(s + l) % widths.length])} /></div>
              <Skeleton className="h-3.5 w-20" />
            </div>
          ))}
        </div>
      ))}
    </div>
  )
}

/** قائمة عناصر بصورة دائرية وسطرين (الإشعارات، نتائج البحث) */
export function ListSkeleton({ rows = 5, compact }: { rows?: number; compact?: boolean }) {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="divide-y divide-cream-200">
      {Array.from({ length: rows }).map((_, i) => (
        <div key={i} className={clsx('flex items-center gap-3', compact ? 'px-3 py-2.5' : 'px-4 py-3.5')}>
          <Skeleton circle className={compact ? 'h-8 w-8 shrink-0' : 'h-10 w-10 shrink-0'} />
          <div className="min-w-0 flex-1 space-y-2"><Skeleton className={clsx('h-3.5', widths[i % widths.length])} /><Skeleton className="h-3 w-2/5" /></div>
          {!compact && <Skeleton className="h-3.5 w-16 shrink-0" />}
        </div>
      ))}
    </div>
  )
}

/** بطاقات منشورات/عناصر بصورة كبيرة (مثل الصورة المرجعية) */
export function FeedSkeleton({ items = 2 }: { items?: number }) {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="space-y-5">
      {Array.from({ length: items }).map((_, i) => (
        <div key={i} className="card space-y-4 p-4">
          <div className="flex items-center gap-3"><Skeleton circle className="h-11 w-11 shrink-0" /><div className="flex-1 space-y-2"><Skeleton className="h-3.5 w-2/5" /><Skeleton className="h-3 w-1/4" /></div></div>
          <Skeleton className="h-44 w-full !rounded-2xl" />
          <SkeletonText lines={2} />
        </div>
      ))}
    </div>
  )
}

/** نقطة البيع: شبكة منتجات + سلة */
export function PosSkeleton() {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="grid h-full gap-4 p-3 lg:grid-cols-[1fr_380px] lg:p-4">
      <div className="space-y-3">
        <Skeleton className="h-12 w-full !rounded-2xl" />
        <div className="flex gap-2 overflow-hidden">{Array.from({ length: 6 }).map((_, i) => <Skeleton key={i} className="h-9 w-24 shrink-0 !rounded-full" />)}</div>
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 xl:grid-cols-4">
          {Array.from({ length: 12 }).map((_, i) => (
            <div key={i} className="card space-y-2.5 p-3"><Skeleton className="h-24 w-full !rounded-xl" /><Skeleton className="h-3.5 w-4/5" /><Skeleton className="h-3 w-1/2" /></div>
          ))}
        </div>
      </div>
      <div className="card hidden flex-col gap-3 p-4 lg:flex">
        <Skeleton className="h-5 w-32" />
        {Array.from({ length: 4 }).map((_, i) => <div key={i} className="flex items-center gap-3"><Skeleton className="h-12 w-12 !rounded-xl" /><div className="flex-1 space-y-2"><Skeleton className="h-3.5 w-3/4" /><Skeleton className="h-3 w-1/3" /></div></div>)}
        <div className="mt-auto space-y-2.5 border-t border-cream-200 pt-4"><Skeleton className="h-4 w-full" /><Skeleton className="h-4 w-2/3" /><Skeleton className="h-12 w-full !rounded-xl" /></div>
      </div>
    </div>
  )
}

/** هيكل التطبيق كاملاً أثناء التحقق من الجلسة: قائمة جانبية + شريط علوي + صفحة */
export function AppShellSkeleton() {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="flex min-h-screen w-full bg-cream-50">
      <aside className="hidden w-64 shrink-0 flex-col gap-3 bg-brand-950 p-4 lg:flex">
        <div className="mb-4 flex items-center gap-3"><div className="h-10 w-10 rounded-xl bg-white/10" /><div className="h-4 w-28 rounded bg-white/10" /></div>
        {Array.from({ length: 9 }).map((_, i) => <div key={i} className="flex items-center gap-3 px-2 py-1.5"><div className="h-5 w-5 rounded bg-white/10" /><div className={clsx('h-3.5 rounded bg-white/10', widths[i % widths.length])} /></div>)}
      </aside>
      <div className="min-w-0 flex-1">
        <div className="flex items-center justify-between border-b border-cream-300 bg-white/70 px-4 py-3">
          <Skeleton className="h-9 w-9 !rounded-xl lg:invisible" /><div className="flex items-center gap-3"><Skeleton circle className="h-9 w-9" /><Skeleton className="h-10 w-28 !rounded-2xl" /></div>
        </div>
        <div className="px-3 py-4 sm:p-4 lg:p-6"><Skeleton className="mb-5 h-40 w-full !rounded-3xl" /><StatCardsSkeleton count={4} /></div>
      </div>
    </div>
  )
}

/** بطاقة نموذج: عنوان + حقول + زر حفظ (الإعدادات ونحوها) */
export function FormCardSkeleton({ fields = 4 }: { fields?: number }) {
  return (
    <div role="status" aria-label="جارٍ التحميل" className="card space-y-5 p-6">
      <Skeleton className="h-5 w-40" />
      {Array.from({ length: fields }).map((_, i) => <div key={i} className="space-y-2"><Skeleton className="h-3 w-28" /><Skeleton className="h-11 w-full !rounded-xl" /></div>)}
      <Skeleton className="h-10 w-28 !rounded-xl" />
    </div>
  )
}
