const {contextBridge,ipcRenderer} = require('electron')
// The language the window was launched in; later saved changes arrive through
// onLanguageChanged and are applied in place by the renderer, never by reloading.
const launchLanguage = process.argv.includes('--nova-language=en') ? 'en' : 'zh-CN'
const languageBridge = {
  interfaceLanguage: () => ipcRenderer.invoke('nova:language:get'),
  onLanguageChanged: callback => {
    const listener = (_event, value) => { if (value === 'en' || value === 'zh-CN') callback(value) }
    ipcRenderer.on('nova:language:changed', listener)
    return () => ipcRenderer.removeListener('nova:language:changed', listener)
  },
}
contextBridge.exposeInMainWorld('visor',Object.freeze({
  language:launchLanguage,
  ...languageBridge,
  snapshot:()=>ipcRenderer.invoke('nova:visor:get'),
  configure:patch=>ipcRenderer.invoke('nova:visor:configure',patch),
  orb:()=>ipcRenderer.invoke('nova:visor:orb'),
  onChanged:callback=>{const listener=(_event,value)=>callback(value);ipcRenderer.on('nova:visor:changed',listener);return ()=>ipcRenderer.removeListener('nova:visor:changed',listener)},
}))
