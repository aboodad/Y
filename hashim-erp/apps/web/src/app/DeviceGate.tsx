import { useState } from 'react'
import { LogOut, RefreshCw, ShieldAlert, ShieldX } from 'lucide-react'
import { useAuth } from '@/store/auth.store'
import { deviceLabel, getDeviceId } from '@/lib/device'
import { Button } from '@/components/ui/Button'

/** يظهر بدل النظام عندما يكون هذا الجهاز بانتظار موافقة الإدارة أو محظوراً */
export function DeviceGate({ status }: { status: 'pending' | 'blocked' }) {
  const { registerSession, signOut, profile } = useAuth()
  const [busy, setBusy] = useState(false)
  const blocked = status === 'blocked'
  return (
    <div className="flex min-h-screen items-center justify-center bg-cream-100 p-4">
      <div className="card w-full max-w-md space-y-4 p-8 text-center">
        {blocked ? <ShieldX className="mx-auto h-14 w-14 text-red-500" /> : <ShieldAlert className="mx-auto h-14 w-14 text-amber-500" />}
        <h1 className="text-lg font-bold text-brand-800">{blocked ? 'تم حظر هذا الجهاز' : 'جهاز جديد بانتظار موافقة الإدارة'}</h1>
        <p className="text-sm leading-7 text-brand-500">
          {blocked
            ? 'لا يمكن استخدام حسابك من هذا الجهاز. إن كان هذا جهازك تواصل مع الإدارة العامة.'
            : `مرحباً ${profile?.full_name ?? ''}. هذا أول دخول لحسابك من هذا الجهاز، وقد أُرسل تنبيه للإدارة للتحقق منك. بعد الموافقة اضغط «تحقق مجدداً».`}
        </p>
        <div className="rounded-lg bg-cream-50 p-3 text-xs text-brand-400">
          <div>{deviceLabel()}</div>
          <div className="font-mono" dir="ltr">{getDeviceId().slice(0, 8).toUpperCase()}</div>
        </div>
        <div className="flex justify-center gap-2">
          {!blocked && <Button loading={busy} onClick={async () => { setBusy(true); await registerSession('resume'); setBusy(false) }}><RefreshCw className="h-4 w-4" /> تحقق مجدداً</Button>}
          <Button variant="secondary" onClick={() => signOut()}><LogOut className="h-4 w-4" /> تسجيل الخروج</Button>
        </div>
      </div>
    </div>
  )
}
