import { useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Paperclip, Trash2, FileText } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { fmtDateTime } from '@/lib/formatters'
import { askConfirm } from '@/store/confirm.store'
import { Button } from '@/components/ui/Button'

/**
 * مرفقات أي مستند (سند، قيد، فاتورة خدمات، إشعار، عهدة...) — تُحفظ في مخزن «attachments» الخاص
 * وتُعرض بروابط مؤقتة. الصلاحية تتبع القسم صاحب المستند (internal_entity_module في قاعدة البيانات).
 */
export function Attachments({ entityType, entityId, readOnly }: { entityType: string; entityId: string; readOnly?: boolean }) {
  const qc = useQueryClient()
  const uid = useAuth((s) => s.session?.user.id)
  const input = useRef<HTMLInputElement>(null)
  const [busy, setBusy] = useState(false)
  const key = ['attachments', entityType, entityId]

  const { data } = useQuery({
    queryKey: key,
    enabled: !!entityId,
    queryFn: async () => {
      const { data, error } = await supabase.from('document_attachments').select('*')
        .eq('entity_type', entityType).eq('entity_id', entityId).order('created_at')
      if (error) throw error
      return data ?? []
    },
  })

  const upload = async (files: FileList | null) => {
    if (!files?.length) return
    setBusy(true)
    try {
      for (const file of Array.from(files)) {
        if (file.size > 10 * 1024 * 1024) { toast.error(`الملف ${file.name} أكبر من 10 ميجابايت`); continue }
        const ext = file.name.split('.').pop() ?? 'bin'
        const path = `${entityType}/${entityId}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`
        const up = await supabase.storage.from('attachments').upload(path, file)
        if (up.error) throw up.error
        const { error } = await supabase.from('document_attachments').insert({
          entity_type: entityType, entity_id: entityId, file_path: path, file_name: file.name,
          mime_type: file.type || null, size_bytes: file.size, uploaded_by: uid,
        })
        if (error) throw error
      }
      toast.success('تم رفع المرفقات')
      qc.invalidateQueries({ queryKey: key })
    } catch (e) {
      toast.error(errMsg(e))
    } finally {
      setBusy(false)
      if (input.current) input.current.value = ''
    }
  }

  const open = async (r: any) => {
    const { data, error } = await supabase.storage.from('attachments').createSignedUrl(r.file_path, 300)
    if (error) return toast.error(errMsg(error))
    window.open(data.signedUrl, '_blank')
  }

  const remove = async (r: any) => {
    if (!(await askConfirm({ title: `حذف المرفق ${r.file_name}؟`, confirmLabel: 'احذف', tone: 'danger' }))) return
    const { error } = await supabase.from('document_attachments').delete().eq('id', r.id)
    if (error) return toast.error(errMsg(error))
    await supabase.storage.from('attachments').remove([r.file_path])
    qc.invalidateQueries({ queryKey: key })
  }

  return (
    <div className="rounded-xl border border-cream-300 p-3">
      <div className="mb-2 flex items-center justify-between">
        <span className="flex items-center gap-1.5 text-sm font-semibold text-brand-700"><Paperclip className="h-4 w-4" /> المرفقات</span>
        {!readOnly && <>
          <input ref={input} type="file" multiple className="hidden" accept="image/*,application/pdf,.doc,.docx,.xls,.xlsx"
            onChange={(e) => upload(e.target.files)} />
          <Button size="sm" variant="secondary" loading={busy} onClick={() => input.current?.click()}>إرفاق ملف</Button>
        </>}
      </div>
      {!data?.length ? <div className="text-xs text-brand-300">لا توجد مرفقات</div> : (
        <ul className="space-y-1">
          {data.map((r: any) => (
            <li key={r.id} className="flex items-center justify-between gap-2 rounded-lg bg-cream-50 px-2 py-1.5 text-sm">
              <button className="flex min-w-0 items-center gap-1.5 text-start text-brand-700 hover:underline" onClick={() => open(r)}>
                <FileText className="h-4 w-4 shrink-0" /><span className="truncate">{r.file_name}</span>
              </button>
              <span className="shrink-0 text-[11px] text-brand-300">{fmtDateTime(r.created_at)}</span>
              {!readOnly && (r.uploaded_by === uid) && <button className="shrink-0 p-1 text-red-500" onClick={() => remove(r)}><Trash2 className="h-4 w-4" /></button>}
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}
