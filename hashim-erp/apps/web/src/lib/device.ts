import { isNative } from './platform'

/** معرّف ثابت لهذا الجهاز/المتصفح يُرسل مع كل طلب (x-device-id) لتمييز الأجهزة المعروفة */
const KEY = 'hashim.device.id'
export function getDeviceId(): string {
  try {
    let id = localStorage.getItem(KEY)
    if (!id) { id = crypto.randomUUID(); localStorage.setItem(KEY, id) }
    return id
  } catch { return 'no-storage' }
}

export function devicePlatform(): string {
  if ((window as any).hashimDesktop) return 'windows-app'
  if (isNative()) return /iphone|ipad|ios/i.test(navigator.userAgent) ? 'ios-app' : 'android-app'
  return 'web'
}

/** وصف مقروء للجهاز: «Chrome على Windows»، «تطبيق Android — SM-S911B»... */
export function deviceLabel(): string {
  const ua = navigator.userAgent
  const os = /windows/i.test(ua) ? 'Windows' : /android/i.test(ua) ? 'Android' : /iphone|ipad/i.test(ua) ? 'iOS' : /mac os/i.test(ua) ? 'macOS' : /linux/i.test(ua) ? 'Linux' : 'جهاز'
  const model = /android/i.test(ua) ? (ua.match(/Android [\d.]+; ([^;)]+)/)?.[1] ?? '').replace(/ Build.*/, '').trim() : ''
  const br = /edg\//i.test(ua) ? 'Edge' : /opr\//i.test(ua) ? 'Opera' : /samsungbrowser/i.test(ua) ? 'Samsung Internet' : /chrome|crios/i.test(ua) ? 'Chrome' : /firefox|fxios/i.test(ua) ? 'Firefox' : /safari/i.test(ua) ? 'Safari' : 'متصفح'
  const p = devicePlatform()
  const app = p === 'windows-app' ? 'تطبيق Windows' : p === 'android-app' ? 'تطبيق Android' : p === 'ios-app' ? 'تطبيق iOS' : `${br} على ${os}`
  return model ? `${app} — ${model}` : app
}
