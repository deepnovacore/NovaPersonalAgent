import {t} from '../renderer/locale.mjs'
// The macOS menu bar. Every row is an extra way to reach something the window,
// the orb menu or the tray already offers; nothing here replaces those.
// Kept apart from main.mjs so the template can be checked without a native Menu.

const PRESENTATIONS = Object.freeze([['workbench', '工作台'], ['orb', '悬浮球'], ['background', '隐藏']])

/**
 * @param {{productName:string, ready:boolean, actions:{
 *   about:()=>void, settings:()=>void, newTask:()=>void, presentation:(mode:string)=>void,
 *   visor:()=>void, memoryBoard:()=>void, microphone:()=>void, sleep:()=>void}}} options
 */
export function appMenuTemplate({productName, ready, actions}) {
  return [
    {label: productName, submenu: [
      {label: t('关于 {0}', productName), click: actions.about},
      {type: 'separator'},
      {label: t('设置…'), accelerator: 'Command+,', enabled: ready, click: actions.settings},
      {type: 'separator'},
      {role: 'services'},
      {type: 'separator'},
      {role: 'hide', label: t('隐藏 {0}', productName)},
      {role: 'hideOthers'},
      {role: 'unhide'},
      {type: 'separator'},
      {role: 'quit', label: t('退出 {0}', productName)},
    ]},
    {label: t('文件'), submenu: [
      {label: t('新建任务'), accelerator: 'Command+N', enabled: ready, click: actions.newTask},
      {type: 'separator'},
      {role: 'close'},
    ]},
    {role: 'editMenu'},
    {label: t('显示'), submenu: [
      // Plain commands, not radios: the mode also changes from the top bar, the orb and the tray.
      ...PRESENTATIONS.map(([mode, label]) => ({label: t(label), click: () => actions.presentation(mode)})),
      {type: 'separator'},
      {label: t('Nova Visor · 展开 / 收起'), accelerator: 'Command+Shift+J', registerAccelerator: false, click: actions.visor},
      {label: t('记忆面板'), enabled: ready, click: actions.memoryBoard},
      {type: 'separator'},
      // The window shortcuts already own Ctrl+M / Ctrl+L; the menu only names them.
      {label: t('切换闭麦'), accelerator: 'Control+M', registerAccelerator: false, click: actions.microphone},
      {label: t('休眠'), accelerator: 'Control+L', registerAccelerator: false, click: actions.sleep},
      {type: 'separator'},
      {role: 'togglefullscreen'},
    ]},
    {role: 'windowMenu'},
  ]
}
