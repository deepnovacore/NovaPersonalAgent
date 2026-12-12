import {t} from '../renderer/locale.mjs'
// The macOS menu bar. Every row is an extra way to reach something the window,
// the orb menu or the tray already offers; nothing here replaces those.
// Kept apart from main.mjs so the template can be checked without a native Menu.

/** The three ways the window can be, named and ordered the same in the menu bar, the tray and the orb menu. */
export const PRESENTATIONS = Object.freeze([['workbench', '工作台', 'Command+1'], ['orb', '悬浮球', 'Command+2'], ['background', '藏到后台', 'Command+3']])

/** One radio per mode, the current one checked; `accelerators` only where the keys are really bound (the menu bar). */
export function presentationItems(current, choose, {accelerators = false} = {}) {
  return PRESENTATIONS.map(([mode, label, accelerator]) => ({
    label: t(label), type: 'radio', checked: mode === current, click: () => choose(mode),
    ...(accelerators ? {accelerator} : {}),
  }))
}

/**
 * @param {{productName:string, ready:boolean, presentation?:string, actions:{
 *   about:()=>void, settings:()=>void, newTask:()=>void, presentation:(mode:string)=>void,
 *   visor:()=>void, memoryBoard:()=>void, microphone:()=>void, sleep:()=>void}}} options
 */
export function appMenuTemplate({productName, ready, presentation = 'workbench', background = false, actions}) {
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
      // With the background on, quitting leaves it working; the second row stops it too (as in the tray and orb menus).
      {role: 'quit', label: t('退出 {0}', productName), ...(background ? {sublabel: t('后台会接着做')} : {})},
      ...(background && actions.quitStoppingBackground ? [{label: t('退出并停止后台'), click: actions.quitStoppingBackground}] : []),
    ]},
    {label: t('文件'), submenu: [
      {label: t('新建任务'), accelerator: 'Command+N', enabled: ready, click: actions.newTask},
      {type: 'separator'},
      {role: 'close'},
    ]},
    {role: 'editMenu'},
    {label: t('显示'), submenu: [
      // Radios kept current: main rebuilds this menu whenever the mode changes, from wherever it changed.
      ...presentationItems(presentation, actions.presentation, {accelerators: true}),
      // The global shortcut is registered by main; the menu only names it.
      {label: t('随时叫出来'), accelerator: 'Command+Shift+Space', registerAccelerator: false, click: () => actions.presentation('workbench')},
      {type: 'separator'},
      {label: t('NearSide Visor · 展开 / 收起'), accelerator: 'Command+Shift+J', registerAccelerator: false, click: actions.visor},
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
