import { useEffect, useRef, useState } from 'react'
import { CameraOff, SwitchCamera } from 'lucide-react'
import { useScanner } from '@/store/scanner.store'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'
import { Input } from '@/components/ui/Field'

const FORMATS = ['ean_13', 'ean_8', 'upc_a', 'upc_e', 'code_128', 'code_39', 'code_93', 'itf', 'codabar', 'qr_code', 'data_matrix']

function beep() {
  try {
    const ctx = new (window.AudioContext || (window as any).webkitAudioContext)()
    const o = ctx.createOscillator(); o.frequency.value = 1100; o.connect(ctx.destination); o.start(); o.stop(ctx.currentTime + 0.12)
  } catch { /* بدون صوت */ }
  try { navigator.vibrate?.(80) } catch { /* */ }
}

/**
 * فتح الكاميرا الخلفية أولاً بشكل مؤكد:
 * 1) طلب «الخلفية حصراً» (exact) — بعض متصفحات أندرويد تتجاهل الطلب العادي وتفتح الأمامية
 * 2) إن تعذّر: البحث في الكاميرات بالاسم (back/rear/خلف) واختيار الرئيسية
 * 3) أخيراً: أي كاميرا متاحة (حواسيب بكاميرا واحدة)
 */
async function openCamera(facing: 'environment' | 'user'): Promise<MediaStream> {
  const base = { width: { ideal: 1280 }, height: { ideal: 720 } }
  try {
    return await navigator.mediaDevices.getUserMedia({ video: { ...base, facingMode: { exact: facing } }, audio: false })
  } catch (e: any) {
    if (e?.name === 'NotAllowedError') throw e
  }
  // الأسماء لا تظهر إلا بعد منح الإذن: نفتح أي كاميرا مؤقتاً ثم نختار
  const tmp = await navigator.mediaDevices.getUserMedia({ video: true, audio: false })
  const cams = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'videoinput')
  const isBack = (c: MediaDeviceInfo) => /back|rear|environment|خلف|後|후면/i.test(c.label)
  const backs = cams.filter(isBack)
  // الكاميرا الخلفية الرئيسية عادة أول «back» بلا wide/ultra/macro/tele
  const main = backs.find((c) => !/ultra|wide|macro|tele|depth/i.test(c.label)) ?? backs[0]
  const pick = facing === 'environment' ? main : cams.find((c) => !isBack(c))
  if (!pick || tmp.getVideoTracks()[0]?.getSettings().deviceId === pick.deviceId) return tmp
  tmp.getTracks().forEach((t) => t.stop())
  return navigator.mediaDevices.getUserMedia({ video: { ...base, deviceId: { exact: pick.deviceId } }, audio: false })
}

/** نافذة المسح بالكاميرا (تُركَّب مرة واحدة في التطبيق) */
export function ScannerHost() {
  const req = useScanner((s) => s.req)
  const close = useScanner((s) => s.close)
  if (!req) return null
  return <ScannerModal title={req.title} onResult={close} />
}

function ScannerModal({ title, onResult }: { title?: string; onResult: (v: string | null) => void }) {
  const video = useRef<HTMLVideoElement>(null)
  const [err, setErr] = useState('')
  const [manual, setManual] = useState('')
  const [facing, setFacing] = useState<'environment' | 'user'>('environment')

  useEffect(() => {
    let stopped = false
    let stream: MediaStream | null = null
    let zx: { stop(): void } | null = null
    let raf = 0
    const done = (code: string) => { if (stopped) return; stopped = true; beep(); onResult(code.trim()) }

    ;(async () => {
      try {
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('الكاميرا غير متاحة في هذا المتصفح (تحتاج اتصالاً آمناً https)')
        stream = await openCamera(facing)
        if (!video.current || stopped) { stream.getTracks().forEach((t) => t.stop()); return }
        const BD = (window as any).BarcodeDetector
        const supported: string[] = BD ? await BD.getSupportedFormats().catch(() => []) : []
        if (BD && supported.includes('ean_13')) {
          video.current.srcObject = stream
          await video.current.play()
          const det = new BD({ formats: FORMATS.filter((f) => supported.includes(f)) })
          let last = 0
          const loop = async (t: number) => {
            if (stopped || !video.current) return
            if (t - last > 120 && video.current.readyState >= 2) {
              last = t
              try { const r = await det.detect(video.current); if (r?.[0]?.rawValue) return done(r[0].rawValue) } catch { /* إطار غير صالح */ }
            }
            raf = requestAnimationFrame(loop)
          }
          raf = requestAnimationFrame(loop)
        } else {
          // Windows / Firefox / Safari القديم: مكتبة ZXing على نفس بث الكاميرا الخلفية
          const { BrowserMultiFormatReader } = await import('@zxing/browser')
          if (stopped || !video.current) return
          const reader = new BrowserMultiFormatReader()
          zx = await reader.decodeFromStream(stream, video.current, (result) => { if (result) done(result.getText()) })
        }
      } catch (e: any) {
        setErr(e?.name === 'NotAllowedError' ? 'تم رفض إذن الكاميرا — اسمح بالوصول للكاميرا من إعدادات المتصفح/النظام' : e?.message ?? String(e))
      }
    })()
    return () => {
      stopped = true
      cancelAnimationFrame(raf)
      zx?.stop()
      stream?.getTracks().forEach((t) => t.stop())
      const v = video.current; if (v?.srcObject) { (v.srcObject as MediaStream).getTracks().forEach((t) => t.stop()); v.srcObject = null }
    }
  }, [facing]) // eslint-disable-line

  return (
    <Modal open onClose={() => onResult(null)} title={title ?? 'مسح الباركود'} size="md"
      footer={<Button variant="secondary" onClick={() => onResult(null)}>إلغاء</Button>}>
      {err ? (
        <div className="flex flex-col items-center gap-2 rounded-xl bg-cream-100 p-6 text-center text-sm text-brand-600"><CameraOff className="h-8 w-8" />{err}
          <span className="text-xs text-brand-400">يمكنك أيضاً استخدام قارئ باركود USB أو كتابة الرقم يدوياً.</span></div>
      ) : (
        <div className="relative overflow-hidden rounded-xl bg-black">
          <video ref={video} className="aspect-[4/3] w-full object-cover" muted playsInline />
          <div className="pointer-events-none absolute inset-x-8 top-1/2 h-0.5 -translate-y-1/2 animate-pulse bg-red-500/80" />
          <div className="pointer-events-none absolute inset-6 rounded-lg border-2 border-white/60" />
          <button type="button" className="absolute bottom-2 start-2 rounded-full bg-black/50 p-2 text-white" title="تبديل الكاميرا"
            onClick={() => setFacing(facing === 'environment' ? 'user' : 'environment')}><SwitchCamera className="h-5 w-5" /></button>
        </div>
      )}
      <form className="mt-3 flex gap-2" onSubmit={(e) => { e.preventDefault(); if (manual.trim()) onResult(manual.trim()) }}>
        <Input dir="ltr" autoFocus={!!err} placeholder="أو اكتب/امسح بقارئ USB ثم Enter" value={manual} onChange={(e) => setManual(e.target.value)} />
        <Button type="submit" variant="secondary">تم</Button>
      </form>
    </Modal>
  )
}
