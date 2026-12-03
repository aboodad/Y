import { create } from 'zustand'

/** ماسح الباركود بالكاميرا للويب وسطح المكتب: const code = await openWebScanner() */
interface State {
  req: { title?: string; resolve: (v: string | null) => void } | null
  open: (title?: string) => Promise<string | null>
  close: (v: string | null) => void
}
export const useScanner = create<State>((set, get) => ({
  req: null,
  open: (title) => new Promise((resolve) => { get().req?.resolve(null); set({ req: { title, resolve } }) }),
  close: (v) => { get().req?.resolve(v); set({ req: null }) },
}))
export const openWebScanner = (title?: string) => useScanner.getState().open(title)
