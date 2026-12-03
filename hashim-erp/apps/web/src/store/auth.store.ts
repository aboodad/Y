import { create } from 'zustand'
import { isNetworkError } from '@/lib/offline'
import type { Session } from '@supabase/supabase-js'
import { supabase } from '@/lib/supabase'
import { deviceLabel, devicePlatform, getDeviceId } from '@/lib/device'

export interface Profile {
  id: string
  full_name: string
  branch_id: string
  role_id: string
  employee_id: string | null
  is_active: boolean
  role: { code: string; name: string; all_branches: boolean }
  branch: { name: string; type: string }
}

interface AuthState {
  session: Session | null
  profile: Profile | null
  permissions: Set<string>
  loading: boolean
  /** حالة هذا الجهاز لدى الإدارة: trusted | pending (بانتظار الموافقة) | blocked (محظور) */
  deviceStatus: 'trusted' | 'pending' | 'blocked' | null
  registerSession: (event: 'login' | 'resume') => Promise<void>
  init: () => Promise<void>
  signIn: (identifier: string, password: string, expectedRole?: string) => Promise<void>
  signOut: () => Promise<void>
  can: (module: string, action?: string) => boolean
}

// اسم المستخدم/الهاتف يتحول إلى بريد داخلي (انظر ملاحظة ملف SQL)
const toEmail = (id: string) => (id.includes('@') ? id.trim() : `${id.trim().toLowerCase()}@hashim.local`)

let initialized = false

// نسخة محلية من الملف والصلاحيات: تسمح بفتح نقطة البيع دون اتصال بعد آخر دخول ناجح
const PKEY = (uid: string) => `hashim.profile.${uid}`
function cachedProfile(uid: string) {
  try {
    const c = JSON.parse(localStorage.getItem(PKEY(uid)) ?? 'null')
    return c ? { profile: c.profile as Profile, permissions: new Set<string>(c.perms) } : null
  } catch { return null }
}

async function loadProfile(uid: string) {
  try {
    const r = await loadProfileRemote(uid)
    try { localStorage.setItem(PKEY(uid), JSON.stringify({ profile: r.profile, perms: [...r.permissions] })) } catch { /* ممتلئ */ }
    return r
  } catch (e) {
    const c = isNetworkError(e) ? cachedProfile(uid) : null
    if (c) return c
    throw e
  }
}

async function loadProfileRemote(uid: string) {
  const { data: p, error } = await supabase
    .from('profiles')
    .select('*, role:roles(code,name,all_branches), branch:branches(name,type)')
    .eq('id', uid)
    .single()
  if (error && isNetworkError(error)) throw error
  if (error || !p) throw new Error('لا يوجد ملف مستخدم مرتبط بهذا الحساب')
  if (!p.is_active) throw new Error('هذا الحساب موقوف')

  const { data: rp } = await supabase
    .from('role_permissions')
    .select('permission:permissions(module,action)')
    .eq('role_id', p.role_id)
  const perms = new Set<string>(
    (rp ?? []).map((r: any) => `${r.permission?.module}:${r.permission?.action}`),
  )
  // صلاحيات خاصة بهذا المستخدم: grant تضيف، deny تسحب (نفس منطق has_permission في الخادم)
  const { data: up } = await supabase.from('user_permissions').select('effect, permission:permissions(module,action)').eq('user_id', uid)
  ;(up ?? []).forEach((r: any) => {
    const k = `${r.permission?.module}:${r.permission?.action}`
    if (r.effect === 'grant') perms.add(k); else perms.delete(k)
  })
  return { profile: p as Profile, permissions: perms }
}

export const useAuth = create<AuthState>((set, get) => ({
  session: null,
  profile: null,
  permissions: new Set(),
  loading: true,
  deviceStatus: null,

  registerSession: async (event) => {
    try {
      const { data, error } = await supabase.rpc('fn_register_session', { p_device_id: getDeviceId(), p_platform: devicePlatform(), p_label: deviceLabel(), p_event: event })
      if (!error && data) set({ deviceStatus: (data as any).status })
    } catch { /* دون اتصال: يُعاد التسجيل لاحقاً */ }
  },

  init: async () => {
    if (initialized) return
    initialized = true
    try {
      // مهلة 10 ثوانٍ حتى لا يبقى التطبيق معلّقاً إن تعذّر الوصول إلى Supabase
      const { data } = await Promise.race([
        supabase.auth.getSession(),
        new Promise<never>((_, rej) => setTimeout(() => rej(new Error('auth timeout')), 10000)),
      ])
      if (data.session) {
        try {
          const { profile, permissions } = await loadProfile(data.session.user.id)
          set({ session: data.session, profile, permissions })
          void get().registerSession('resume')
        } catch (e) {
          if (!isNetworkError(e)) await supabase.auth.signOut().catch(() => {})
        }
      }
    } catch (e) {
      console.error('[auth.init]', e)
    } finally {
      set({ loading: false })
    }

    supabase.auth.onAuthStateChange(async (event, session) => {
      if (event === 'SIGNED_OUT') set({ session: null, profile: null, permissions: new Set(), deviceStatus: null })
      else if (event === 'TOKEN_REFRESHED' && session) set({ session })
    })
  },

  signIn: async (identifier, password, expectedRole) => {
    const { data, error } = await supabase.auth.signInWithPassword({ email: toEmail(identifier), password })
    if (error) throw error
    try {
      const { profile, permissions } = await loadProfile(data.user.id)
      // الدخول حسب الدور: يجب أن يطابق دور الحساب الدور المختار في الشاشة
      if (expectedRole && profile.role.code !== expectedRole) {
        throw new Error(`الدور المختار لا يطابق حسابك. دور حسابك هو «${profile.role.name}». اختر الدور الصحيح.`)
      }
      set({ session: data.session, profile, permissions })
      await get().registerSession('login')
    } catch (e) {
      await supabase.auth.signOut()
      throw e
    }
  },

  signOut: async () => {
    const uid = get().session?.user.id
    if (uid) try { localStorage.removeItem(PKEY(uid)) } catch { /* */ }
    try { await supabase.rpc('fn_log_event', { p_action: 'logout', p_module: 'security' }) } catch { /* دون اتصال */ }
    await supabase.auth.signOut()
    set({ session: null, profile: null, permissions: new Set(), deviceStatus: null })
  },

  can: (module, action = 'view') => {
    const { profile, permissions } = get()
    if (!profile) return false
    if (profile.role.code === 'super_admin') return true
    return permissions.has(`${module}:${action}`)
  },
}))
