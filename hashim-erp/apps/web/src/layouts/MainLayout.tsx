import { useState } from 'react'
import { Outlet } from 'react-router-dom'
import { Sidebar } from './Sidebar'
import { Topbar } from './Topbar'
import { RealtimeSync } from './RealtimeSync'

export function MainLayout() {
  const [open, setOpen] = useState(false)
  return (
    <div className="flex min-h-screen w-full max-w-full">
      <RealtimeSync />
      <Sidebar open={open} onClose={() => setOpen(false)} />
      <div className="flex min-w-0 flex-1 flex-col">
        <Topbar onMenu={() => setOpen(true)} />
        <main className="min-w-0 flex-1 px-3 py-4 sm:p-4 lg:p-6"><Outlet /></main>
      </div>
    </div>
  )
}
