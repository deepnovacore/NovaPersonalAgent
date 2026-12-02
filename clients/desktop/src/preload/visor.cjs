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
contextBridge.exposeInMainWorld('visor',Object.freeze({
  language:interfaceLanguage(),
  snapshot:()=>ipcRenderer.invoke('nova:visor:get'),
  configure:patch=>ipcRenderer.invoke('nova:visor:configure',patch),
  orb:()=>ipcRenderer.invoke('nova:visor:orb'),
  onChanged:callback=>{const listener=(_event,value)=>callback(value);ipcRenderer.on('nova:visor:changed',listener);return ()=>ipcRenderer.removeListener('nova:visor:changed',listener)},
}))
