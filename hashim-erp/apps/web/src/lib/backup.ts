import { supabase } from './supabase'
import { isNative } from './platform'

/**
 * النسخ الاحتياطي في الجهاز:
 *  - سطح المكتب (Windows exe): ملفات في مجلد يختاره المستخدم (افتراضياً: المستندات/HashimERP-Backups)
 *  - Android / iOS: ملفات في مجلد المستندات HashimBackups
 *  - المتصفح: داخل ذاكرة المتصفح على هذا الجهاز (IndexedDB) مع إمكانية تنزيل أي نسخة كملف
 * الملف: JSON مضغوط gzip بامتداد .hbk
 */

export interface BackupFile { name: string; size: number; date: string }
export interface BackupStore {
  kind: 'desktop' | 'mobile' | 'web'
  label: string
  list(): Promise<BackupFile[]>
  save(name: string, data: Uint8Array): Promise<void>
  read(name: string): Promise<Uint8Array>
  remove(name: string): Promise<void>
  folder?(): Promise<string>
  chooseFolder?(): Promise<string | null>
  openFolder?(): Promise<void>
}

/** واجهة يوفرها تطبيق سطح المكتب (preload) */
export interface DesktopBridge {
  isDesktop: true
  version: string
  backup: {
    folder(): Promise<string>
    chooseFolder(): Promise<string | null>
    openFolder(): Promise<void>
    list(): Promise<BackupFile[]>
    write(name: string, data: Uint8Array): Promise<void>
    read(name: string): Promise<Uint8Array>
    remove(name: string): Promise<void>
  }
}
export const desktop = (): DesktopBridge | undefined => (window as any).hashimDesktop

// ───────────── ضغط ─────────────
async function streamBytes(data: Uint8Array, t: TransformStream<Uint8Array, Uint8Array>) {
  const out = new Blob([data as BlobPart]).stream().pipeThrough(t)
  return new Uint8Array(await new Response(out).arrayBuffer())
}
export async function encodeBackup(obj: unknown): Promise<Uint8Array> {
  const raw = new TextEncoder().encode(JSON.stringify(obj))
  if (typeof CompressionStream === 'undefined') return raw
  return streamBytes(raw, new CompressionStream('gzip') as any)
}
export async function decodeBackup(bytes: Uint8Array): Promise<any> {
  let raw = bytes
  if (bytes[0] === 0x1f && bytes[1] === 0x8b) {
    if (typeof DecompressionStream === 'undefined') throw new Error('هذا الجهاز لا يدعم فك الضغط — افتح النسخة من جهاز أحدث')
    raw = await streamBytes(bytes, new DecompressionStream('gzip') as any)
  }
  const obj = JSON.parse(new TextDecoder().decode(raw))
  if (obj?.format !== 'hashim-erp-backup' || typeof obj.tables !== 'object') throw new Error('INVALID_BACKUP')
  return obj
}

const b64 = {
  enc(u: Uint8Array) { let s = ''; for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000)); return btoa(s) },
  dec(s: string) { const bin = atob(s); const u = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i); return u },
}

// ───────────── المخازن ─────────────
function desktopStore(d: DesktopBridge): BackupStore {
  return { kind: 'desktop', label: 'مجلد على هذا الجهاز', list: () => d.backup.list(), save: (n, x) => d.backup.write(n, x),
    read: (n) => d.backup.read(n), remove: (n) => d.backup.remove(n), folder: () => d.backup.folder(),
    chooseFolder: () => d.backup.chooseFolder(), openFolder: () => d.backup.openFolder() }
}

function mobileStore(): BackupStore {
  const DIR = 'HashimBackups'
  const fs = async () => {
    const m = await import('@capacitor/filesystem')
    try { await m.Filesystem.requestPermissions() } catch { /* iOS/Android حديث لا يحتاج */ }
    return m
  }
  return {
    kind: 'mobile', label: 'مجلد المستندات / HashimBackups',
    async list() {
      const { Filesystem, Directory } = await fs()
      try {
        const r = await Filesystem.readdir({ path: DIR, directory: Directory.Documents })
        return r.files.filter((f: any) => f.name.endsWith('.hbk'))
          .map((f: any) => ({ name: f.name, size: Number(f.size ?? 0), date: new Date(Number(f.mtime ?? Date.now())).toISOString() }))
      } catch { return [] }
    },
    async save(name, data) {
      const { Filesystem, Directory } = await fs()
      await Filesystem.writeFile({ path: `${DIR}/${name}`, data: b64.enc(data), directory: Directory.Documents, recursive: true })
    },
    async read(name) {
      const { Filesystem, Directory } = await fs()
      const r = await Filesystem.readFile({ path: `${DIR}/${name}`, directory: Directory.Documents })
      return typeof r.data === 'string' ? b64.dec(r.data) : new Uint8Array(await (r.data as Blob).arrayBuffer())
    },
    async remove(name) {
      const { Filesystem, Directory } = await fs()
      await Filesystem.deleteFile({ path: `${DIR}/${name}`, directory: Directory.Documents })
    },
    folder: async () => 'المستندات/HashimBackups',
  }
}

function webStore(): BackupStore {
  const open = () => new Promise<IDBDatabase>((res, rej) => {
    const r = indexedDB.open('hashim-backups', 1)
    r.onupgradeneeded = () => r.result.createObjectStore('files', { keyPath: 'name' })
    r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error)
  })
  const run = async <T,>(mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest<T>) => {
    const d = await open()
    return new Promise<T>((res, rej) => { const q = fn(d.transaction('files', mode).objectStore('files')); q.onsuccess = () => res(q.result); q.onerror = () => rej(q.error) })
  }
  return {
    kind: 'web', label: 'ذاكرة المتصفح على هذا الجهاز',
    async list() {
      const all = await run<any[]>('readonly', (s) => s.getAll())
      return all.map((f) => ({ name: f.name, size: f.size, date: f.date }))
    },
    save: async (name, data) => { await run('readwrite', (s) => s.put({ name, size: data.byteLength, date: new Date().toISOString(), data: new Blob([data as BlobPart]) })) },
    async read(name) {
      const f = await run<any>('readonly', (s) => s.get(name))
      if (!f) throw new Error('الملف غير موجود')
      return new Uint8Array(await (f.data as Blob).arrayBuffer())
    },
    remove: async (name) => { await run('readwrite', (s) => s.delete(name)) },
  }
}

let store: BackupStore | null = null
export function backupStore(): BackupStore {
  if (store) return store
  const d = desktop()
  store = d ? desktopStore(d) : isNative() ? mobileStore() : webStore()
  return store
}
export const deviceLabel = () => (desktop() ? 'Windows' : isNative() ? 'جوال' : 'متصفح') + ' · ' + navigator.userAgent.slice(0, 60)

// ───────────── العمليات ─────────────
const pad = (n: number) => String(n).padStart(2, '0')
export const backupFileName = (d = new Date()) =>
  `hashim-backup-${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}_${pad(d.getHours())}${pad(d.getMinutes())}.hbk`

export async function createBackup(opts: { auto?: boolean; keep?: number } = {}): Promise<BackupFile> {
  const { data, error } = await supabase.rpc('fn_backup_export', { p_device: (opts.auto ? 'تلقائي · ' : '') + deviceLabel() })
  if (error) throw error
  const bytes = await encodeBackup(data)
  const name = backupFileName()
  const s = backupStore()
  await s.save(name, bytes)
  if (opts.keep && opts.keep > 0) {
    const files = (await s.list()).filter((f) => f.name.startsWith('hashim-backup-')).sort((a, b) => b.name.localeCompare(a.name))
    for (const f of files.slice(opts.keep)) await s.remove(f.name).catch(() => {})
  }
  setLastBackup(new Date().toISOString())
  return { name, size: bytes.byteLength, date: new Date().toISOString() }
}

/** استعادة: رفع النسخة على دفعات ثم تطبيقها دفعة واحدة على الخادم (كل شيء أو لا شيء) */
export async function restoreBackup(bytes: Uint8Array, onProgress?: (done: number, total: number) => void) {
  const obj = await decodeBackup(bytes)
  const session = crypto.randomUUID()
  const tables = Object.entries(obj.tables as Record<string, any[]>)
  const chunks: [string, number, any[]][] = []
  for (const [t, rows] of tables) {
    if (!rows.length) { chunks.push([t, 0, []]); continue }
    let seq = 0, cur: any[] = [], size = 0
    for (const r of rows) {
      const len = JSON.stringify(r).length
      if (cur.length && (cur.length >= 500 || size + len > 400_000)) { chunks.push([t, seq++, cur]); cur = []; size = 0 }
      cur.push(r); size += len
    }
    chunks.push([t, seq, cur])
  }
  try {
    for (let i = 0; i < chunks.length; i++) {
      const [t, seq, rows] = chunks[i]
      const { error } = await supabase.rpc('fn_backup_restore_chunk', { p_session: session, p_table: t, p_seq: seq, p_rows: rows })
      if (error) throw error
      onProgress?.(i + 1, chunks.length + 1)
    }
    const { data, error } = await supabase.rpc('fn_backup_restore_apply', { p_session: session, p_device: deviceLabel() })
    if (error) throw error
    onProgress?.(chunks.length + 1, chunks.length + 1)
    return data as { rows: number }
  } catch (e) {
    await supabase.rpc('fn_backup_restore_cancel', { p_session: session })
    throw e
  }
}

export function downloadBytes(name: string, bytes: Uint8Array) {
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'application/octet-stream' }))
  const a = document.createElement('a'); a.href = url; a.download = name; a.click()
  setTimeout(() => URL.revokeObjectURL(url), 5000)
}

// ───────────── الجدولة ─────────────
export interface BackupConfig { enabled: boolean; mode: 'daily' | 'hours' | 'days'; time: string; every: number; keep: number }
const CFG_KEY = 'hashim.backup.config'
const LAST_KEY = 'hashim.backup.last'
export const defaultConfig: BackupConfig = { enabled: false, mode: 'daily', time: '23:00', every: 6, keep: 14 }
export function getConfig(): BackupConfig {
  try { return { ...defaultConfig, ...JSON.parse(localStorage.getItem(CFG_KEY) ?? '{}') } } catch { return defaultConfig }
}
export const setConfig = (c: BackupConfig) => localStorage.setItem(CFG_KEY, JSON.stringify(c))
export const getLastBackup = () => localStorage.getItem(LAST_KEY)
const setLastBackup = (iso: string) => localStorage.setItem(LAST_KEY, iso)

/** موعد النسخة التالية. إن فات موعد والبرنامج مغلق تُؤخذ النسخة فور فتحه */
export function nextDue(c: BackupConfig, last: string | null, now = new Date()): Date {
  const lastD = last ? new Date(last) : null
  if (c.mode === 'daily') {
    const [h, m] = c.time.split(':').map(Number)
    const today = new Date(now); today.setHours(h || 0, m || 0, 0, 0)
    // آخر موعد مستحق (اليوم إن مضى وقته، وإلا الأمس)
    const lastSlot = today <= now ? today : new Date(today.getTime() - 86400000)
    if (!lastD || lastD < lastSlot) return lastSlot
    return new Date(lastSlot.getTime() + 86400000)
  }
  const ms = Math.max(1, c.every) * (c.mode === 'hours' ? 3600000 : 86400000)
  return lastD ? new Date(lastD.getTime() + ms) : now
}

let timer: ReturnType<typeof setInterval> | null = null
let running = false
export function startBackupScheduler(onDone?: (f: BackupFile) => void, onError?: (e: unknown) => void) {
  if (timer) return
  const tick = async () => {
    const c = getConfig()
    if (!c.enabled || running || !navigator.onLine) return
    if (nextDue(c, getLastBackup()) > new Date()) return
    // قفل بين النوافذ المفتوحة حتى لا تتكرر النسخة
    const lock = Number(localStorage.getItem('hashim.backup.lock') ?? 0)
    if (Date.now() - lock < 5 * 60_000) return
    localStorage.setItem('hashim.backup.lock', String(Date.now()))
    running = true
    try {
      onDone?.(await createBackup({ auto: true, keep: c.keep }))
      localStorage.removeItem('hashim.backup.lock')
    } catch (e) {
      onError?.(e) // يبقى القفل: إعادة المحاولة بعد 5 دقائق
    } finally { running = false }
  }
  timer = setInterval(tick, 60_000)
  setTimeout(tick, 15_000)
}
export function stopBackupScheduler() { if (timer) clearInterval(timer); timer = null }
