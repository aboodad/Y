import { createClient } from '@supabase/supabase-js'
import { env, envReady } from './env'
import { getDeviceId } from './device'

// عند غياب المفاتيح نستخدم قيماً مؤقتة حتى لا ينهار التطبيق، وتظهر شاشة تعليمات الإعداد (EnvMissing)
export const supabase = createClient(
  envReady ? env.supabaseUrl : 'http://localhost:54321',
  envReady ? env.supabaseAnonKey : 'missing-anon-key',
  {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    // معرّف الجهاز مع كل طلب: يسجله الخادم في سجل التدقيق ويتحقق منه (الأجهزة المحظورة/غير المعتمدة)
    global: { headers: { 'x-device-id': getDeviceId() } },
  },
)

// لتفعيل الأنواع الكاملة: npm run gen:types ثم createClient<Database>(...)
