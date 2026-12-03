import { useEffect, type ReactNode } from 'react'
import { ScannerHost } from '@/components/shared/ScannerHost'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { useAuth } from '@/store/auth.store'
import { clearOfflineCache } from '@/lib/offline'
import { Toaster } from '@/components/ui/Toaster'
import { ConfirmHost } from '@/components/ui/ConfirmHost'

const queryClient = new QueryClient({
  defaultOptions: { queries: { retry: 1, refetchOnWindowFocus: false, staleTime: 15_000 } },
})

// تغيّر المستخدم (خروج/دخول بحساب آخر): مسح كل البيانات المحفوظة مؤقتاً حتى لا يرى المستخدم الجديد بيانات السابق
useAuth.subscribe((s, prev) => {
  const a = prev.session?.user.id, b = s.session?.user.id
  if (a && a !== b) {
    queryClient.clear()
    void clearOfflineCache()
  }
})

export function Providers({ children }: { children: ReactNode }) {
  const init = useAuth((s) => s.init)
  useEffect(() => { void init() }, [init])
  return (
    <QueryClientProvider client={queryClient}>
      {children}
      <Toaster />
      <ConfirmHost />
      <ScannerHost />
    </QueryClientProvider>
  )
}
