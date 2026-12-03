import { Outlet, Link } from 'react-router-dom'
import { ArrowRight, Gift } from 'lucide-react'
import { usePermission } from '@/hooks/usePermission'
import { useAuth } from '@/store/auth.store'
import { RealtimeSync } from './RealtimeSync'

// واجهة البيع: بدون سايدبار، بأزرار كبيرة وشاشة كاملة
export function PosLayout() {
  const profile = useAuth((s) => s.profile)
  const { can } = usePermission()
  return (
    <div className="flex h-screen flex-col bg-cream-100">
      <RealtimeSync />
      <header className="flex items-center justify-between border-b-2 border-gold-500 bg-gradient-to-l from-brand-900 to-brand-800 px-4 py-2.5 text-cream-100">
        <Link to="/" className="flex items-center gap-1 text-sm text-gold-300 hover:text-gold-100"><ArrowRight className="h-4 w-4" /> الرئيسية</Link>
        <div className="flex items-center gap-4 text-sm">
          {can('gifts', 'create') && <Link to="/gifts" className="flex items-center gap-1 rounded-lg border border-gold-500/60 px-2.5 py-1 text-gold-300 hover:text-gold-100"><Gift className="h-4 w-4" /> صرف هدية</Link>}
          <span><b className="text-gold-300">{profile?.branch.name}</b> · البائع: {profile?.full_name}</span>
        </div>
      </header>
      <main className="min-h-0 flex-1"><Outlet /></main>
    </div>
  )
}
