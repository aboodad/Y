import { ScanLine } from 'lucide-react'
import { scanBarcode } from '@/lib/platform'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'

/** زر مسح باركود بجانب حقل: الجوال بكاميرا ML Kit، والويب/سطح المكتب بالكاميرا عبر المتصفح */
export function ScanButton({ onScan, title = 'مسح الباركود', className = '' }: { onScan: (code: string) => void; title?: string; className?: string }) {
  return (
    <button type="button" title={title} aria-label={title}
      className={`inline-flex shrink-0 items-center justify-center rounded-lg border border-cream-300 bg-white px-3 text-brand-700 hover:bg-brand-50 active:bg-brand-100 ${className}`}
      onClick={async (e) => {
        e.preventDefault(); e.stopPropagation()
        try { const c = await scanBarcode(title); if (c) onScan(c) } catch (err) { toast.error(errMsg(err)) }
      }}>
      <ScanLine className="h-5 w-5" />
    </button>
  )
}
