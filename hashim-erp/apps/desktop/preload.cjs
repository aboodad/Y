// جسر آمن بين الواجهة ونظام الملفات (لا وصول مباشر لـ Node من الصفحة)
const { contextBridge, ipcRenderer } = require('electron')

contextBridge.exposeInMainWorld('hashimDesktop', {
  isDesktop: true,
  version: ipcRenderer.sendSync('app:version'),
  backup: {
    folder: () => ipcRenderer.invoke('backup:folder'),
    chooseFolder: () => ipcRenderer.invoke('backup:choose'),
    openFolder: () => ipcRenderer.invoke('backup:open'),
    list: () => ipcRenderer.invoke('backup:list'),
    write: (name, data) => ipcRenderer.invoke('backup:write', name, data),
    read: (name) => ipcRenderer.invoke('backup:read', name),
    remove: (name) => ipcRenderer.invoke('backup:remove', name),
  },
})
