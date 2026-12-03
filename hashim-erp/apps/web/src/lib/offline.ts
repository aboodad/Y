import { create } from 'zustand'
import { supabase } from './supabase'

/**
 * العمل دون اتصال لنقطة البيع:
 *  - طابور مبيعات في IndexedDB، لكل بيع client_ref ثابت فلا يتكرر عند إعادة المزامنة (الخادم يعيد نفس الفاتورة).
 *  - مخزن مفاتيح/قيم للبيانات التي تحتاجها نقطة البيع (المنتجات، المخزون، الأسعار، طرق الدفع، الوردية).
 *  - مزامنة تلقائية عند عودة الاتصال وكل 30 ثانية.
 */

const DB_NAME = 'hashim-pos'
const DB_VER = 1
let dbp: Promise<IDBDatabase> | null = null

function db(): Promise<IDBDatabase> {
  if (dbp) return dbp
  dbp = new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VER)
    req.onupgradeneeded = () => {
      const d = req.result
      if (!d.objectStoreNames.contains('queue')) d.createObjectStore('queue', { keyPath: 'client_ref' })
      if (!d.objectStoreNames.contains('kv')) d.createObjectStore('kv')
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => { dbp = null; reject(req.error) }
  })
  return dbp
}

function run<T>(store: 'queue' | 'kv', mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  return db().then((d) => new Promise<T>((resolve, reject) => {
    const t = d.transaction(store, mode)
    const r = fn(t.objectStore(store))
    r.onsuccess = () => resolve(r.result)
    r.onerror = () => reject(r.error)
  }))
}

/** مسح نسخ البيانات المحلية (المنتجات، المخزون، الوردية...) دون المساس بطابور المبيعات */
export const clearOfflineCache = () => run('kv', 'readwrite', (s) => s.clear()).catch(() => undefined)

export const kvSet = (key: string, value: unknown) => run('kv', 'readwrite', (s) => s.put(value, key)).catch(() => undefined)
export const kvGet = <T,>(key: string) => run<T | undefined>('kv', 'readonly', (s) => s.get(key) as IDBRequest<T | undefined>).catch(() => undefined)

/** خطأ شبكة (لا اتصال / انقطاع) وليس رفضاً من الخادم */
export function isNetworkError(e: unknown): boolean {
  if (typeof navigator !== 'undefined' && !navigator.onLine) return true
  const msg = String((e as any)?.message ?? e ?? '')
  return /Failed to fetch|NetworkError|Load failed|network|ERR_INTERNET|fetch failed|timeout/i.test(msg) && !(e as any)?.code
}

/**
 * تنفيذ استعلام مع نسخة احتياطية محلية: عند النجاح تُحفظ النتيجة، وعند انقطاع الشبكة تُعاد آخر نسخة محفوظة.
 * استخدمه مع networkMode: 'always' حتى لا يوقف TanStack Query الاستعلام عند انقطاع الشبكة.
 */
export async function withCache<T>(key: string, fn: () => Promise<T>): Promise<T> {
  try {
    const v = await fn()
    void kvSet(key, v)
    return v
  } catch (e) {
    if (isNetworkError(e)) {
      const cached = await kvGet<T>(key)
      if (cached !== undefined) return cached
    }
    throw e
  }
}

export interface QueuedSale {
  client_ref: string
  /** صاحب البيع: لا يُرفع إلا بجلسته (حتى لا يُنسب لكاشير آخر) */
  user_id?: string
  created_at: string
  total: number
  payload: Record<string, unknown>
  attempts: number
  error?: string
}

interface OfflineState { online: boolean; pending: number; failed: number; syncing: boolean; lastSync: string | null }
export const useOffline = create<OfflineState>(() => ({
  online: typeof navigator === 'undefined' ? true : navigator.onLine, pending: 0, failed: 0, syncing: false, lastSync: null,
}))

export const listQueue = () => run<QueuedSale[]>('queue', 'readonly', (s) => s.getAll() as IDBRequest<QueuedSale[]>).catch(() => [] as QueuedSale[])
const putQueued = (q: QueuedSale) => run('queue', 'readwrite', (s) => s.put(q))
export const removeQueued = async (ref: string) => { await run('queue', 'readwrite', (s) => s.delete(ref)); await refreshCounts() }

export async function refreshCounts() {
  const all = await listQueue()
  useOffline.setState({ pending: all.filter((q) => !q.error).length, failed: all.filter((q) => !!q.error).length })
}

/** إضافة بيع للطابور (تُضاف client_ref و offline_created_at إلى الحمولة) */
export async function enqueueSale(payload: Record<string, unknown>, total: number): Promise<QueuedSale> {
  const client_ref = (payload.client_ref as string) ?? crypto.randomUUID()
  const { data: { session } } = await supabase.auth.getSession()
  const q: QueuedSale = { client_ref, user_id: session?.user.id, created_at: new Date().toISOString(), total, attempts: 0,
    payload: { ...payload, client_ref, offline_created_at: new Date().toISOString() } }
  await putQueued(q)
  await refreshCounts()
  return q
}

let syncing = false
/** مزامنة الطابور: الأقدم أولاً. خطأ شبكة يوقف المزامنة، ورفض الخادم يُعلَّم على البيع ليراجعه المستخدم. */
export async function syncQueue(opts: { includeFailed?: boolean } = {}): Promise<{ synced: number; failed: number }> {
  if (syncing || (typeof navigator !== 'undefined' && !navigator.onLine)) return { synced: 0, failed: 0 }
  syncing = true
  useOffline.setState({ syncing: true })
  let synced = 0, failed = 0
  try {
    const { data: { session } } = await supabase.auth.getSession()
    const me = session?.user.id
    if (!me) return { synced: 0, failed: 0 }
    const all = (await listQueue()).sort((a, b) => a.created_at.localeCompare(b.created_at))
    for (const q of all) {
      if (q.user_id && q.user_id !== me) continue
      if (q.error && !opts.includeFailed) continue
      const { error } = await supabase.rpc('fn_create_sale', { p: q.payload })
      if (!error) { await run('queue', 'readwrite', (s) => s.delete(q.client_ref)); synced++; continue }
      if (isNetworkError(error)) break
      await putQueued({ ...q, attempts: q.attempts + 1, error: error.message }); failed++
    }
  } finally {
    syncing = false
    useOffline.setState({ syncing: false, lastSync: new Date().toISOString() })
    await refreshCounts()
  }
  if (synced) syncListeners.forEach((l) => l(synced))
  return { synced, failed }
}

const syncListeners = new Set<(n: number) => void>()
export const onSynced = (fn: (n: number) => void) => { syncListeners.add(fn); return () => { syncListeners.delete(fn) } }

let started = false
export function startOfflineSync() {
  if (started || typeof window === 'undefined') return
  started = true
  const setOnline = () => { useOffline.setState({ online: navigator.onLine }); if (navigator.onLine) void syncQueue() }
  window.addEventListener('online', setOnline)
  window.addEventListener('offline', setOnline)
  setInterval(() => { if (useOffline.getState().pending > 0) void syncQueue() }, 30_000)
  void refreshCounts().then(() => syncQueue())
}
