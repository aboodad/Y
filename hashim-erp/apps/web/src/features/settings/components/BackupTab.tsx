import { useEffect, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Download, FolderOpen, HardDriveDownload, History, RotateCcw, Save, Trash2, Upload } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { askConfirm } from '@/store/confirm.store'
import { useAuth } from '@/store/auth.store'
import { fmtDateTime } from '@/lib/formatters'
import {
  backupStore, createBackup, desktop, downloadBytes, getConfig, getLastBackup, nextDue, restoreBackup, setConfig,
  type BackupConfig, type BackupFile,
} from '@/lib/backup'
import { Button } from '@/components/ui/Button'
import { Field, Input, Select } from '@/components/ui/Field'

const size = (b: number) => (b > 1048576 ? `${(b / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`)

/** النسخ الاحتياطي في الجهاز: يدوي، تلقائي (يومي/كل مدة)، قائمة النسخ المحفوظة واستعادتها، أو استعادة من ملف */
export function BackupTab() {
  const isAdmin = useAuth((s) => s.profile?.role.code === 'super_admin')
  const store = backupStore()
  const [files, setFiles] = useState<BackupFile[]>([])
  const [folder, setFolder] = useState('')
  const [cfg, setCfg] = useState<BackupConfig>(getConfig())
  const [last, setLast] = useState(getLastBackup())
  const [busy, setBusy] = useState<'' | 'backup' | 'restore'>('')
  const [progress, setProgress] = useState(0)
  const fileRef = useRef<HTMLInputElement>(null)

  const refresh = async () => {
    try { setFiles((await store.list()).sort((a, b) => b.name.localeCompare(a.name))) } catch (e) { toast.error(errMsg(e)) }
    if (store.folder) setFolder(await store.folder().catch(() => ''))
    setLast(getLastBackup())
  }
  useEffect(() => { if (isAdmin) void refresh() }, [isAdmin]) // eslint-disable-line

  const { data: log } = useQuery({
    queryKey: ['backup-log', last], enabled: isAdmin,
    queryFn: async () => (await supabase.from('backup_log').select('*').order('created_at', { ascending: false }).limit(8)).data ?? [],
  })

  if (!isAdmin) return <div className="card p-8 text-center text-sm text-brand-400">النسخ الاحتياطي والاستعادة متاحان لمدير النظام فقط.</div>

  const backupNow = async () => {
    setBusy('backup')
    try { const f = await createBackup({ keep: cfg.keep }); toast.success(`تم حفظ النسخة ${f.name} (${size(f.size)})`); await refresh() }
    catch (e) { toast.error(errMsg(e)) } finally { setBusy('') }
  }
  const doRestore = async (label: string, load: () => Promise<Uint8Array>) => {
    if (!(await askConfirm({ title: `استعادة ${label}؟`, tone: 'danger', hold: true, confirmLabel: 'استعادة',
      description: 'ستُستبدل كل بيانات النظام الحالية ببيانات النسخة لجميع الفروع والمستخدمين. يُنصح بأخذ نسخة الآن قبل الاستعادة. حسابات الدخول وكلمات المرور والصور لا تتغير.' }))) return
    setBusy('restore'); setProgress(0)
    try {
      const bytes = await load()
      const r = await restoreBackup(bytes, (d, t) => setProgress(Math.round((d / t) * 100)))
      toast.success(`تمت الاستعادة: ${r.rows} سجل — سيُعاد تحميل النظام`)
      setTimeout(() => location.reload(), 1500)
    } catch (e) { toast.error(errMsg(e)) } finally { setBusy('') }
  }
  const remove = async (f: BackupFile) => {
    if (!(await askConfirm({ title: `حذف ${f.name}؟`, tone: 'danger', confirmLabel: 'حذف' }))) return
    await store.remove(f.name).catch((e) => toast.error(errMsg(e))); void refresh()
  }
  const saveCfg = (c: BackupConfig) => { setCfg(c); setConfig(c); toast.success('تم حفظ إعدادات النسخ التلقائي') }
  const due = cfg.enabled ? nextDue(cfg, last) : null

  return (
    <div className="space-y-5">
      <div className="card space-y-4 p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h3 className="font-bold text-brand-800">نسخة احتياطية في هذا الجهاز</h3>
            <p className="text-xs text-brand-400">مكان الحفظ: {store.label}{folder && <> — <span dir="ltr" className="font-mono">{folder}</span></>}</p>
            <p className="text-xs text-brand-400">آخر نسخة: {last ? fmtDateTime(last) : 'لا توجد'}</p>
          </div>
          <div className="flex flex-wrap gap-2">
            {store.chooseFolder && <Button variant="secondary" onClick={async () => { const d = await store.chooseFolder!(); if (d) { setFolder(d); void refresh() } }}><FolderOpen className="h-4 w-4" /> تغيير المجلد</Button>}
            {store.openFolder && <Button variant="ghost" onClick={() => store.openFolder!()}>فتح المجلد</Button>}
            <Button size="lg" loading={busy === 'backup'} disabled={!!busy} onClick={backupNow}><HardDriveDownload className="h-5 w-5" /> نسخ احتياطي الآن</Button>
          </div>
        </div>
        {busy === 'restore' && <div className="rounded-lg bg-amber-50 p-3 text-sm text-amber-800">جارٍ الاستعادة {progress}% — لا تغلق البرنامج
          <div className="mt-2 h-2 rounded bg-amber-100"><div className="h-2 rounded bg-amber-500 transition-all" style={{ width: `${progress}%` }} /></div></div>}
      </div>

      <div className="card space-y-4 p-5">
        <h3 className="font-bold text-brand-800">النسخ التلقائي</h3>
        <label className="flex items-center gap-3 text-sm"><input type="checkbox" className="h-5 w-5 accent-brand-700" checked={cfg.enabled}
          onChange={(e) => setCfg({ ...cfg, enabled: e.target.checked })} /> تفعيل النسخ التلقائي على هذا الجهاز</label>
        <div className="grid gap-4 sm:grid-cols-4">
          <Field label="التكرار"><Select value={cfg.mode} onChange={(e) => setCfg({ ...cfg, mode: e.target.value as BackupConfig['mode'] })}>
            <option value="daily">كل يوم في ساعة محددة</option><option value="hours">كل عدد من الساعات</option><option value="days">كل عدد من الأيام</option></Select></Field>
          {cfg.mode === 'daily'
            ? <Field label="الساعة"><Input type="time" value={cfg.time} onChange={(e) => setCfg({ ...cfg, time: e.target.value })} /></Field>
            : <Field label={cfg.mode === 'hours' ? 'كل (ساعة)' : 'كل (يوم)'}><Input type="number" min={1} value={cfg.every} onChange={(e) => setCfg({ ...cfg, every: Math.max(1, Number(e.target.value)) })} /></Field>}
          <Field label="الاحتفاظ بآخر" hint="النسخ الأقدم تُحذف تلقائياً"><Input type="number" min={1} value={cfg.keep} onChange={(e) => setCfg({ ...cfg, keep: Math.max(1, Number(e.target.value)) })} /></Field>
          <div className="flex items-end"><Button className="w-full" onClick={() => saveCfg(cfg)}><Save className="h-4 w-4" /> حفظ</Button></div>
        </div>
        {due && <p className="text-xs text-brand-500">النسخة التالية: {due <= new Date() ? 'خلال دقيقة' : fmtDateTime(due.toISOString())}</p>}
        <p className="text-xs text-brand-300">تعمل النسخ التلقائية والبرنامج مفتوح بحساب مدير النظام. إذا فات موعد والبرنامج مغلق تؤخذ النسخة فور فتحه.
          {store.kind === 'web' && ' في المتصفح تُحفظ النسخ داخل المتصفح على هذا الجهاز؛ نزّل نسخة دورياً كملف لحفظها خارجه.'}</p>
      </div>

      <div className="card p-5">
        <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
          <h3 className="font-bold text-brand-800">النسخ المحفوظة في الجهاز ({files.length})</h3>
          <Button variant="secondary" disabled={!!busy} onClick={() => fileRef.current?.click()}><Upload className="h-4 w-4" /> استعادة من ملف</Button>
          <input ref={fileRef} type="file" accept=".hbk,.gz,.json" className="hidden" onChange={(e) => {
            const f = e.target.files?.[0]; e.target.value = ''
            if (f) void doRestore(f.name, async () => new Uint8Array(await f.arrayBuffer()))
          }} />
        </div>
        {!files.length && <div className="p-6 text-center text-sm text-stone-400">لا توجد نسخ محفوظة في هذا الجهاز بعد</div>}
        <div className="divide-y divide-cream-200">
          {files.map((f) => (
            <div key={f.name} className="flex flex-wrap items-center justify-between gap-2 py-2 text-sm">
              <div><div className="font-mono text-xs" dir="ltr">{f.name}</div><div className="text-xs text-stone-500">{fmtDateTime(f.date)} · {size(f.size)}</div></div>
              <div className="flex gap-1">
                <Button size="sm" variant="secondary" disabled={!!busy} onClick={() => doRestore(f.name, () => store.read(f.name))}><RotateCcw className="h-4 w-4" /> استعادة</Button>
                {!desktop() && <Button size="sm" variant="ghost" title="تنزيل كملف" onClick={async () => downloadBytes(f.name, await store.read(f.name))}><Download className="h-4 w-4" /></Button>}
                <Button size="sm" variant="ghost" className="text-red-600" onClick={() => remove(f)}><Trash2 className="h-4 w-4" /></Button>
              </div>
            </div>))}
        </div>
      </div>

      <div className="card p-5">
        <h3 className="mb-2 flex items-center gap-2 font-bold text-brand-800"><History className="h-4 w-4" /> سجل النسخ والاستعادة (كل الأجهزة)</h3>
        <div className="divide-y divide-cream-200 text-xs">
          {(log ?? []).map((l: any) => <div key={l.id} className="flex justify-between gap-2 py-1.5">
            <span><b className={l.kind === 'restore' ? 'text-amber-700' : 'text-emerald-700'}>{l.kind === 'restore' ? 'استعادة' : 'نسخ'}</b> · {l.rows_count} سجل · {l.device}</span>
            <span className="text-stone-500">{fmtDateTime(l.created_at)}</span></div>)}
          {!log?.length && <div className="py-3 text-center text-stone-400">لا يوجد</div>}
        </div>
        <p className="mt-3 text-xs text-brand-300">النسخة تشمل كل بيانات النظام (المنتجات، المخزون، المبيعات، المشتريات، القيود، الموظفين، الإعدادات...). لا تشمل حسابات الدخول وكلمات المرور ولا الصور والمرفقات (محفوظة في Supabase Storage). يُنصح أيضاً بتفعيل النسخ الاحتياطي في Supabase.</p>
      </div>
    </div>
  )
}
