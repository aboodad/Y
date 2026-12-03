import { t } from './i18n'
import { Capacitor } from '@capacitor/core'

export const isNative = () => Capacitor.isNativePlatform()

/** مسح باركود بالكاميرا: الجوال ML Kit الأصلية، والويب وسطح المكتب نافذة كاميرا داخل التطبيق */
export async function scanBarcode(title?: string): Promise<string | null> {
  if (!isNative()) {
    const { openWebScanner } = await import('@/store/scanner.store')
    return openWebScanner(title)
  }
  const { BarcodeScanner } = await import('@capacitor-mlkit/barcode-scanning')
  const perm = await BarcodeScanner.requestPermissions()
  if (perm.camera !== 'granted' && perm.camera !== 'limited') throw new Error('تم رفض إذن الكاميرا — فعّله من إعدادات الهاتف')
  const { barcodes } = await BarcodeScanner.scan()
  return barcodes[0]?.rawValue ?? null
}

/** مشاركة نص (الويب: navigator.share إن توفر، الجوال: Capacitor Share) */
export async function shareText(title: string, text: string) {
  if (isNative()) {
    const { Share } = await import('@capacitor/share')
    await Share.share({ title, text, dialogTitle: title })
  } else if (navigator.share) {
    await navigator.share({ title, text })
  } else {
    await navigator.clipboard.writeText(text)
    alert(t('تم نسخ الفاتورة إلى الحافظة'))
  }
}
