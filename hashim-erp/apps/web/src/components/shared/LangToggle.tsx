import { Languages } from 'lucide-react'
import { LANG, setLang } from '@/lib/i18n'

/** زر تبديل اللغة (عربي ↔ English). النص داخله لا يُترجم */
export function LangToggle({ className = '' }: { className?: string }) {
  const next = LANG === 'ar' ? 'en' : 'ar'
  return (
    <button type="button" data-no-i18n onClick={() => setLang(next)} title={next === 'en' ? 'English' : 'العربية'}
      className={`flex items-center gap-1 rounded-xl px-2.5 py-2 text-sm font-semibold text-brand-600 hover:bg-cream-200 ${className}`}>
      <Languages className="h-4 w-4" /> {next === 'en' ? 'EN' : 'ع'}
    </button>
  )
}
