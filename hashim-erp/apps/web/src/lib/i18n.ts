/**
 * الواجهة الإنجليزية بجانب العربية.
 *
 * الكود والنصوص مكتوبة بالعربية؛ عند اختيار الإنجليزية يُحمَّل قاموس (i18n/en.json) مرة واحدة،
 * ويُترجم كل نص يظهر في الصفحة (نصوص، placeholder، title، aria-label) لحظياً عبر MutationObserver.
 *  • مطابقة كاملة للنص، ثم قوالب بمتغيرات ({0}…)، ثم تجزئة عند الفواصل (· : — ،) وترجمة كل جزء
 *  • البيانات التي يُدخلها المستخدم (أسماء المنتجات والعملاء...) تبقى كما أُدخلت
 *  • الاتجاه يصبح LTR والأرقام والتواريخ بتنسيق إنجليزي
 * لتحديث القاموس بعد إضافة نصوص جديدة: scripts/i18n-extract.py ثم ترجمة المفاتيح الناقصة.
 */
export type Lang = 'ar' | 'en'
const KEY = 'hashim-erp:lang'

export function getLang(): Lang {
  try { return localStorage.getItem(KEY) === 'en' ? 'en' : 'ar' } catch { return 'ar' }
}
export const LANG: Lang = getLang()
export const isEn = LANG === 'en'
/** لغة تنسيق الأرقام والتواريخ */
export const LOCALE = isEn ? 'en-GB' : 'ar-u-nu-latn'

export function setLang(l: Lang) {
  try { localStorage.setItem(KEY, l) } catch { /* ignore */ }
  location.reload()   // أبسط وأضمن: تعود كل النصوص لأصلها أو تُترجم من البداية
}

const CUR_EN: Record<string, string> = { 'ر.ع.': 'OMR', 'ر.س': 'SAR', 'د.إ': 'AED', 'ر.ي': 'YER', 'د.ك': 'KWD', 'ر.ق': 'QAR', 'د.ب': 'BHD' }
export const currencyLabel = (s: string) => (isEn ? CUR_EN[s] ?? s : s)

type Dict = { keys: Record<string, string>; patterns: Record<string, string> }
let keys = new Map<string, string>()
let patterns: { re: RegExp; order: number[]; out: string }[] = []
const cache = new Map<string, string | null>()
const AR = /[؀-ۿ]/
const SEPS = /(\s+·\s+|:\s+|\s+—\s+|،\s*|\s+\|\s+|\s+-\s+|\s+←\s+|\s+→\s+)/

const norm = (s: string) => s.replace(/\s+/g, ' ').trim()
const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

function load(d: Dict) {
  keys = new Map(Object.entries(d.keys).map(([k, v]) => [norm(k), v]))
  patterns = Object.entries(d.patterns)
    .map(([k, out]) => {
      const order: number[] = []
      const src = norm(k).split(/(\{\d+\})/).map((part) => {
        const m = /^\{(\d+)\}$/.exec(part)
        if (m) { order.push(Number(m[1])); return '(.+?)' }
        return esc(part)
      }).join('')
      return { re: new RegExp(`^${src}$`), order, out, lit: k.replace(/\{\d+\}/g, '').length }
    })
    // الأطول نصاً ثابتاً أولاً (أدق تطابقاً)
    .sort((a, b) => b.lit - a.lit)
    .map(({ re, order, out }) => ({ re, order, out }))
}

function core(s: string, depth = 0): string | null {
  const t = norm(s)
  if (!t || !AR.test(t)) return t
  if (cache.has(t)) return cache.get(t)!
  let r: string | null = keys.get(t) ?? null
  if (r == null) {
    for (const p of patterns) {
      const m = p.re.exec(t)
      if (!m) continue
      let out = p.out
      p.order.forEach((idx, i) => {
        const g = m[i + 1]
        out = out.replace(`{${idx}}`, depth < 2 ? core(g, depth + 1) ?? g : g)
      })
      r = out; break
    }
  }
  if (r == null && depth < 2) {
    // تجزئة عند الفواصل: تُقبل فقط إن تُرجم كل جزء عربي
    const parts = t.split(SEPS)
    if (parts.length > 1) {
      let ok = true
      const outParts = parts.map((p, i) => {
        if (i % 2 === 1) return p.replace('،', ',').replace('←', '→')
        if (!AR.test(p)) return p
        const x = core(p, depth + 1)
        if (x == null || AR.test(x)) { ok = false; return p }
        return x
      })
      if (ok) r = outParts.join('')
      else {
        // تقسيم ثنائي: الجزء الأيسر كاملاً (قد يحتوي فواصل) + الباقي
        for (let k = parts.length - 2; k >= 1 && r == null; k -= 2) {
          const left = parts.slice(0, k).join(''); const right = parts.slice(k + 1).join('')
          const L = keys.get(left) ?? null
          if (L == null) continue
          const R = AR.test(right) ? core(right, depth + 1) : right
          if (R != null && !AR.test(R)) r = L + parts[k].replace('،', ',') + R
        }
      }
    }
  }
  if (r == null) {
    // نص منتهٍ بنجمة الإلزام أو نقطتين
    const m = /^(.*?)(\s*[*:؟?]+)$/.exec(t)
    if (m && m[1] && keys.has(m[1])) r = keys.get(m[1])! + m[2].replace('؟', '?')
  }
  cache.set(t, r)
  return r
}

/** ترجمة نص واحد (يحافظ على المسافات المحيطة) */
export function t(s: string): string {
  if (!isEn || !s || !AR.test(s)) return s
  const r = core(s)
  if (r == null) return s
  const lead = /^\s*/.exec(s)![0]; const trail = /\s*$/.exec(s)![0]
  return lead + r + trail
}

const SKIP = new Set(['SCRIPT', 'STYLE', 'TEXTAREA', 'CODE', 'PRE'])
const ATTRS = ['placeholder', 'title', 'aria-label']

function skipEl(el: Element | null) {
  return !el || SKIP.has(el.tagName) || !!el.closest('[data-no-i18n],[contenteditable="true"]')
}
function doText(n: Text) {
  const v = n.nodeValue
  if (!v || !AR.test(v) || skipEl(n.parentElement)) return
  const r = t(v)
  if (r !== v) n.nodeValue = r
}
function doEl(el: Element) {
  if (skipEl(el)) return
  for (const a of ATTRS) {
    const v = el.getAttribute(a)
    if (v && AR.test(v)) { const r = t(v); if (r !== v) el.setAttribute(a, r) }
  }
  if (el instanceof HTMLInputElement && (el.type === 'button' || el.type === 'submit') && AR.test(el.value)) el.value = t(el.value)
}
function walk(root: Node) {
  if (root.nodeType === Node.TEXT_NODE) return doText(root as Text)
  if (root.nodeType !== Node.ELEMENT_NODE) return
  doEl(root as Element)
  const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
  let n: Node | null
  while ((n = w.nextNode())) n.nodeType === Node.TEXT_NODE ? doText(n as Text) : doEl(n as Element)
}

/** يُستدعى قبل عرض التطبيق: يحمّل القاموس ويضبط الاتجاه ويبدأ المراقبة */
export async function initI18n() {
  const html = document.documentElement
  if (!isEn) { html.lang = 'ar'; html.dir = 'rtl'; return }
  html.lang = 'en'; html.dir = 'ltr'
  const d = (await import('@/i18n/en.json')).default as unknown as Dict
  load(d)
  document.title = t(document.title)
  const start = () => {
    walk(document.body)
    new MutationObserver((muts) => {
      for (const m of muts) {
        if (m.type === 'characterData') doText(m.target as Text)
        else if (m.type === 'attributes') doEl(m.target as Element)
        else m.addedNodes.forEach(walk)
      }
    }).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS })
    const title = document.querySelector('title')
    if (title) new MutationObserver(() => { const r = t(document.title); if (r !== document.title) document.title = r }).observe(title, { childList: true, characterData: true, subtree: true })
  }
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start)
}

/** للاختبار فقط */
export const __test = { load }
