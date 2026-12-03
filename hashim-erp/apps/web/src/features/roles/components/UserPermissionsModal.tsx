import { useEffect, useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Check, Minus, Plus, RotateCcw, X } from 'lucide-react'
import clsx from 'clsx'
import { supabase } from '@/lib/supabase'
import { errMsg } from '@/lib/errors'
import { toast } from '@/store/toast.store'
import { useAuth } from '@/store/auth.store'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'

type Eff = 'grant' | 'deny'

/**
 * صلاحيات مستخدم بعينه: كل خانة = صلاحية الدور + استثناء المستخدم.
 * الضغط يبدّل: موروثة ← (منع إن كانت من الدور | منح إن لم تكن) ← موروثة
 */
export function UserPermissionsModal({ user, roleName, rolePerms, perms, modules, actions, onClose }: {
  user: { id: string; full_name: string; branch?: { name: string } | null }
  roleName: string
  rolePerms: Set<string>
  perms: { id: string; module: string; action: string }[]
  modules: Record<string, string>
  actions: [string, string][]
  onClose: () => void
}) {
  const qc = useQueryClient()
  const me = useAuth((s) => s.session?.user.id)
  const isSuper = useAuth((s) => s.profile?.role.code === 'super_admin')
  const myPerms = useAuth((s) => s.permissions)
  const [over, setOver] = useState<Map<string, Eff>>(new Map())
  const [orig, setOrig] = useState<Map<string, Eff>>(new Map())
  const [busy, setBusy] = useState(false)
  const [onlyChanged, setOnlyChanged] = useState(false)

  const { data, isLoading } = useQuery({
    queryKey: ['user-permissions', user.id],
    queryFn: async () => (await supabase.from('user_permissions').select('permission_id,effect').eq('user_id', user.id)).data ?? [],
  })
  useEffect(() => {
    const m = new Map<string, Eff>((data ?? []).map((r: any) => [r.permission_id, r.effect]))
    setOver(m); setOrig(new Map(m))
  }, [data])

  const idOf = useMemo(() => { const m = new Map<string, string>(); perms.forEach((p) => m.set(`${p.module}:${p.action}`, p.id)); return m }, [perms])
  const self = user.id === me && !isSuper
  // لا يمنح المستخدم غيره صلاحية لا يملكها هو (مطابق لفحص الخادم)
  const canGrant = (m: string, a: string) => isSuper || myPerms.has(`${m}:${a}`)

  const cycle = (id: string, inRole: boolean, m: string, a: string) => {
    if (self) return
    const n = new Map(over); const cur = n.get(id)
    if (!cur) {
      if (inRole) n.set(id, 'deny')
      else if (canGrant(m, a)) n.set(id, 'grant')
      else return toast.error('لا يمكنك منح صلاحية لا تملكها')
    } else n.delete(id)
    setOver(n)
  }
  const changes = useMemo(() => {
    const ids = new Set([...over.keys(), ...orig.keys()])
    return [...ids].filter((i) => over.get(i) !== orig.get(i)).map((i) => ({ permission_id: i, effect: over.get(i) ?? 'inherit' }))
  }, [over, orig])

  const save = async () => {
    setBusy(true)
    const { error } = await supabase.rpc('fn_set_user_permissions', { p_user: user.id, p_items: changes })
    setBusy(false)
    if (error) return toast.error(errMsg(error))
    toast.success('تم حفظ صلاحيات المستخدم — تسري فوراً في الخادم، والقوائم بعد إعادة دخوله')
    qc.invalidateQueries({ queryKey: ['user-permissions', user.id] }); qc.invalidateQueries({ queryKey: ['user-permission-counts'] })
    onClose()
  }

  const grants = [...over.values()].filter((e) => e === 'grant').length, denies = [...over.values()].filter((e) => e === 'deny').length
  const rows = Object.entries(modules).filter(([m]) => !onlyChanged || actions.some(([a]) => { const id = idOf.get(`${m}:${a}`); return id && over.has(id) }))

  return (
    <Modal open onClose={onClose} size="xl" title={`صلاحيات ${user.full_name}`}
      footer={<>
        <span className="me-auto text-xs text-brand-400">{changes.length ? `${changes.length} تغيير غير محفوظ` : ''}</span>
        {over.size > 0 && !self && <Button variant="ghost" onClick={() => setOver(new Map())}><RotateCcw className="h-4 w-4" /> مثل الدور تماماً</Button>}
        <Button variant="secondary" onClick={onClose}>إلغاء</Button>
        {!self && <Button loading={busy} disabled={!changes.length} onClick={save}>حفظ</Button>}
      </>}>
      <div className="mb-3 flex flex-wrap items-center gap-3 text-xs">
        <span className="rounded-lg bg-cream-100 px-2 py-1">الدور: <b>{roleName}</b>{user.branch?.name && <> · الفرع: <b>{user.branch.name}</b></>}</span>
        <span className="flex items-center gap-1"><span className="flex h-5 w-5 items-center justify-center rounded bg-brand-100 text-brand-700"><Check className="h-3 w-3" /></span> من الدور</span>
        <span className="flex items-center gap-1"><span className="flex h-5 w-5 items-center justify-center rounded bg-emerald-500 text-white"><Plus className="h-3 w-3" /></span> ممنوحة له خاصة ({grants})</span>
        <span className="flex items-center gap-1"><span className="flex h-5 w-5 items-center justify-center rounded bg-red-500 text-white"><X className="h-3 w-3" /></span> ممنوعة عنه رغم الدور ({denies})</span>
        <label className="ms-auto flex items-center gap-1"><input type="checkbox" checked={onlyChanged} onChange={(e) => setOnlyChanged(e.target.checked)} /> الاستثناءات فقط</label>
      </div>
      {self && <div className="mb-3 rounded-lg bg-amber-50 p-2 text-xs text-amber-800">لا يمكنك تعديل صلاحياتك الخاصة.</div>}
      <p className="mb-2 text-xs text-brand-400">اضغط على الخانة: صلاحية من الدور ← تُمنع عن هذا المستخدم فقط، وصلاحية ليست في الدور ← تُمنح له فقط. اضغط مرة أخرى للرجوع لصلاحية الدور.</p>
      <div className="max-h-[60vh] overflow-auto rounded-xl border border-cream-300">
        <table className="w-full text-sm">
          <thead className="sticky top-0 bg-cream-200 text-xs text-brand-700"><tr>
            <th className="px-3 py-2 text-start">القسم</th>{actions.map(([a, l]) => <th key={a} className="px-2 py-2 text-center">{l}</th>)}</tr></thead>
          <tbody className="divide-y divide-cream-200">
            {isLoading && <tr><td colSpan={actions.length + 1} className="p-6 text-center text-stone-400">…</td></tr>}
            {rows.map(([m, label]) => (
              <tr key={m} className="hover:bg-cream-50">
                <td className="px-3 py-1.5 font-semibold text-brand-700">{label}</td>
                {actions.map(([a]) => {
                  const id = idOf.get(`${m}:${a}`)
                  if (!id) return <td key={a} className="text-center text-brand-200">—</td>
                  const inRole = rolePerms.has(id), o = over.get(id), effective = o === 'grant' || (inRole && o !== 'deny')
                  return (
                    <td key={a} className="px-2 py-1.5 text-center">
                      <button type="button" disabled={self} onClick={() => cycle(id, inRole, m, a)}
                        title={o === 'grant' ? 'ممنوحة خاصة' : o === 'deny' ? 'ممنوعة رغم الدور' : inRole ? 'من الدور' : 'غير مسموحة'}
                        className={clsx('mx-auto flex h-7 w-7 items-center justify-center rounded-lg border transition',
                          o === 'grant' ? 'border-emerald-600 bg-emerald-500 text-white' : o === 'deny' ? 'border-red-600 bg-red-500 text-white'
                            : inRole ? 'border-brand-200 bg-brand-100 text-brand-700' : 'border-cream-300 bg-white text-cream-300 hover:border-brand-300',
                          over.get(id) !== orig.get(id) && 'ring-2 ring-gold-400')}>
                        {o === 'grant' ? <Plus className="h-4 w-4" /> : o === 'deny' ? <X className="h-4 w-4" /> : effective ? <Check className="h-4 w-4" /> : <Minus className="h-3 w-3" />}
                      </button>
                    </td>
                  )
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Modal>
  )
}
