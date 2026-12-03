import { useEffect } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { toast } from '@/store/toast.store'
import { useCurrencies } from '@/hooks/useLookups'
import { useAuth } from '@/store/auth.store'
import { startBackupScheduler, stopBackupScheduler } from '@/lib/backup'
import { errMsg } from '@/lib/errors'

/** مفاتيح الاستعلامات التي تتجدد عند تغيّر كل جدول (تُطابق أول عنصر في queryKey)
 *  للتوسع (13 فرعاً+): مستخدم الفرع يشترك في تغييرات فرعه فقط، والإشعارات الموجّهة لدوره فقط،
 *  ويُدمج سيل التحديثات في تحديث واحد كل ثانيتين — فبيعٌ في فرع لا يجعل كل شاشات الفروع الأخرى تعيد التحميل. */
const KEYS: Record<string, string[]> = {
  stock_balances: ['stock-status', 'pos-stock', 'products', 'requests', 'dash-kpis', 'dash-low', 'branch-kpis', 'branch-low'],
  stock_requests: ['requests', 'dash-kpis'],
  stock_transfers: ['transfers', 'requests', 'stock-status', 'dash-kpis'],
  notifications: ['notifications'],
  sales_orders: ['sales_orders'],
  purchase_orders: ['purchase_orders'],
  leave_requests: ['leave_requests', 'leave-balances'],
}

/** اشتراك لحظي (Supabase Realtime): يحدّث الشاشات المفتوحة تلقائياً بدون إعادة تحميل، ويُظهر تنبيهاً عند وصول إشعار جديد */
export function RealtimeSync() {
  const qc = useQueryClient()
  const branchId = useAuth((s) => s.profile?.branch_id)
  const userId = useAuth((s) => s.profile?.id)
  const roleId = useAuth((s) => s.profile?.role_id)
  const allBranches = useAuth((s) => !!s.profile?.role.all_branches || s.profile?.role.code === 'super_admin')
  // تحميل العملات مرة واحدة: يضبط رمز العملة الأساسية وعدد منازلها في كل التنسيقات
  useCurrencies()
  // النسخ الاحتياطي التلقائي في الجهاز (لمدير النظام فقط)
  const isAdmin = useAuth((s) => s.profile?.role.code === 'super_admin')
  useEffect(() => {
    if (!isAdmin) return
    startBackupScheduler((f) => toast.success(`نسخة احتياطية تلقائية: ${f.name}`), (e) => toast.error(`تعذّر النسخ الاحتياطي التلقائي: ${errMsg(e)}`))
    return () => stopBackupScheduler()
  }, [isAdmin])

  useEffect(() => {
    // دمج التحديثات المتتالية (دفعة حركات مخزون مثلاً) في تحديث واحد
    const pending = new Set<string>()
    let timer: ReturnType<typeof setTimeout> | null = null
    const flush = () => {
      timer = null
      const keys = new Set<string>()
      pending.forEach((t) => KEYS[t]?.forEach((k) => keys.add(k)))
      pending.clear()
      qc.invalidateQueries({ predicate: (q) => keys.has(String(q.queryKey[0])) })
    }
    const schedule = (table: string) => {
      pending.add(table)
      if (!timer) timer = setTimeout(flush, 2000)
    }

    // الجداول التي فيها عمود الفرع تُصفّى على فرع المستخدم؛ الإدارة لا تشترك في حركة المخزون اللحظية (تتحدث شاشاتها دورياً)
    const BRANCH_COL: Record<string, string> = { stock_balances: 'branch_id', sales_orders: 'branch_id', purchase_orders: 'branch_id' }
    let ch = supabase.channel(`erp-realtime-${userId ?? 'anon'}`)
    for (const table of Object.keys(KEYS)) {
      let filter: string | undefined
      if (table === 'notifications') filter = roleId ? `role_id=eq.${roleId}` : undefined
      else if (BRANCH_COL[table] && !allBranches) filter = branchId ? `${BRANCH_COL[table]}=eq.${branchId}` : undefined
      if (table === 'stock_balances' && allBranches) continue
      ch = ch.on('postgres_changes', { event: '*', schema: 'public', table, ...(filter ? { filter } : {}) }, (payload) => {
        schedule(table)
        if (table === 'notifications' && payload.eventType === 'INSERT') {
          const n = payload.new as { title?: string }
          if (n?.title) toast.info(`🔔 ${n.title}`)
        }
      })
    }
    ch.subscribe()

    return () => {
      if (timer) clearTimeout(timer)
      supabase.removeChannel(ch)
    }
  }, [qc, branchId, userId, roleId, allBranches])

  return null
}
