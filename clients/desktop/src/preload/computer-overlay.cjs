const {contextBridge,ipcRenderer} = require('electron')
// The launch argument is fixed for the life of the window, so a saved language change is
// kept in this tab's session storage across the reload it triggers.
function interfaceLanguage() {
  try {
    const saved = globalThis.sessionStorage?.getItem('nova-language')
    if (saved === 'en' || saved === 'zh-CN') return saved
  } catch { /* storage unavailable: the launch argument decides */ }
  return process.argv.includes('--nova-language=en') ? 'en' : 'zh-CN'
}
ipcRenderer.on('nova:language:changed', (_event, value) => {
  if (value !== 'en' && value !== 'zh-CN') return
  try { globalThis.sessionStorage.setItem('nova-language', value) } catch { return }
  globalThis.location.reload()
})
contextBridge.exposeInMainWorld('computerOverlay',Object.freeze({
  language:interfaceLanguage(),
  snapshot:()=>ipcRenderer.invoke('nova:computer-overlay:get'),
  stop:()=>ipcRenderer.invoke('nova:computer-overlay:stop'),
  onChanged:callback=>{const listener=(_event,value)=>callback(value);ipcRenderer.on('nova:computer-overlay:changed',listener);return ()=>ipcRenderer.removeListener('nova:computer-overlay:changed',listener)},
}))
