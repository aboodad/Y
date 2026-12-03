import { useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { ChevronLeft, Search, Zap, X } from 'lucide-react'
import clsx from 'clsx'
import { PageHeader } from '@/components/shared/PageHeader'
import { usePermission } from '@/hooks/usePermission'
import { ACTION_GROUPS, KIND_LABEL, type ActionKind } from '../catalog'

const TONE: Record<ActionKind, { tile: string; chip: string }> = {
  create: { tile: 'tile-gold', chip: 'bg-gold-100 text-gold-800' },
  approve: { tile: 'tile-brown', chip: 'bg-brand-100 text-brand-700' },
  view: { tile: 'bg-sky-100 text-sky-700', chip: 'bg-sky-50 text-sky-700' },
  report: { tile: 'tile-green', chip: 'bg-emerald-50 text-emerald-700' },
}

type Filter = 'all' | ActionKind
const FILTERS: [Filter, string][] = [['all', 'الكل'], ['create', 'إنشاء'], ['approve', 'اعتماد'], ['view', 'متابعة'], ['report', 'تقارير']]

// تطبيع بسيط للبحث بالعربية (الهمزات والتاء المربوطة والألف المقصورة)
const norm = (s: string) => s.toLowerCase().replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي').replace(/[ً-ْ]/g, '')

export default function AllActionsPage() {
  const { can, profile } = usePermission()
  const [q, setQ] = useState('')
  const [filter, setFilter] = useState<Filter>('all')

  // كل الإجراءات التي يملك الدور صلاحيتها
  const allowed = useMemo(
    () => ACTION_GROUPS.map((g) => ({ ...g, items: g.items.filter((i) => i.module === '*' || can(i.module, i.action)) })).filter((g) => g.items.length),
    [can],
  )
  const counts = useMemo(() => {
    const c: Record<Filter, number> = { all: 0, create: 0, approve: 0, view: 0, report: 0 }
    allowed.forEach((g) => g.items.forEach((i) => { c.all++; c[i.kind]++ }))
    return c
  }, [allowed])

  const groups = useMemo(() => {
    const s = norm(q.trim())
    return allowed
      .map((g) => ({ ...g, items: g.items.filter((i) => (filter === 'all' || i.kind === filter) && (!s || norm(`${i.label} ${i.desc} ${g.title}`).includes(s))) }))
      .filter((g) => g.items.length)
  }, [allowed, q, filter])

  return (
    <>
      <PageHeader title="جميع الإجراءات" subtitle={`العمليات المتاحة لدور «${profile?.role.name ?? ''}» حسب صلاحياته`} />

      {/* شريط البحث والتصنيف */}
      <div className="fade-up mb-5 space-y-3">
        <div className="relative">
          <Search className="pointer-events-none absolute start-3.5 top-1/2 h-[18px] w-[18px] -translate-y-1/2 text-brand-300" />
          <input className="input h-12 !rounded-2xl ps-11 pe-10 text-[15px] shadow-soft" placeholder="ابحث عن إجراء... (مثال: قيد، شيك، تحويل)"
            value={q} onChange={(e) => setQ(e.target.value)} />
          {q && <button aria-label="مسح" className="absolute end-3 top-1/2 -translate-y-1/2 rounded-lg p-1 text-brand-300 hover:bg-cream-200" onClick={() => setQ('')}><X className="h-4 w-4" /></button>}
        </div>
        <div className="seg w-full sm:w-auto">
          {FILTERS.filter(([k]) => k === 'all' || counts[k]).map(([k, l]) => (
            <button key={k} className="flex-1 sm:flex-none" data-on={filter === k} onClick={() => setFilter(k)}>
              {l} <span className="ms-1 text-[11px] opacity-70 tabular-nums">{counts[k]}</span>
            </button>
          ))}
        </div>
      </div>

      {!allowed.length ? (
        <Empty text="لا توجد إجراءات متاحة لدورك. تواصل مع مدير النظام لمنحك الصلاحيات." />
      ) : !groups.length ? (
        <Empty text="لا يوجد إجراء مطابق للبحث" />
      ) : (
        <div className="space-y-6">
          {groups.map((g, gi) => (
            <section key={g.title} className="fade-up" style={{ animationDelay: `${Math.min(gi, 6) * 40}ms` }}>
              <div className="mb-2.5 flex items-center gap-2">
                <span className="h-4 w-1 rounded-full bg-gradient-to-b from-gold-300 to-gold-600" />
                <h2 className="text-[15px] font-bold text-brand-800">{g.title}</h2>
                <span className="rounded-full bg-cream-200 px-2 py-0.5 text-[11px] font-semibold tabular-nums text-brand-500">{g.items.length}</span>
              </div>
              <ul className="grid gap-2.5 sm:grid-cols-2 xl:grid-cols-3">
                {g.items.map((i) => (
                  <li key={`${i.label}-${i.to}`}>
                    <Link to={i.to}
                      className="group flex h-full items-center gap-3 rounded-2xl border border-cream-300/80 bg-white p-3 shadow-soft transition hover:-translate-y-0.5 hover:border-gold-300 hover:shadow-gold active:scale-[.99]">
                      <span className={clsx('flex h-11 w-11 shrink-0 items-center justify-center rounded-xl', TONE[i.kind].tile)}><i.icon className="h-5 w-5" /></span>
                      <span className="min-w-0 flex-1">
                        <span className="flex items-center gap-2">
                          <span className="truncate text-[14px] font-bold text-brand-800">{i.label}</span>
                          <span className={clsx('shrink-0 rounded-full px-2 py-0.5 text-[10.5px] font-semibold', TONE[i.kind].chip)}>{KIND_LABEL[i.kind]}</span>
                        </span>
                        <span className="mt-0.5 block truncate text-xs text-brand-400">{i.desc}</span>
                      </span>
                      <ChevronLeft className="h-4 w-4 shrink-0 text-brand-200 transition group-hover:-translate-x-0.5 group-hover:text-gold-600" />
                    </Link>
                  </li>
                ))}
              </ul>
            </section>
          ))}
        </div>
      )}
    </>
  )
}

function Empty({ text }: { text: string }) {
  return (
    <div className="card flex flex-col items-center gap-2 px-6 py-14 text-center">
      <span className="flex h-12 w-12 items-center justify-center rounded-2xl bg-cream-200 text-brand-300"><Zap className="h-6 w-6" /></span>
      <p className="text-sm text-brand-400">{text}</p>
    </div>
  )
}
