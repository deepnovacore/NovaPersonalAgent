import {t} from './locale.mjs'

/**
 * D14: the one line a desktop that does not own background work shows above the Timeline and the profile. It scrolls
 * with the page and never interrupts. Paused, it names the owner and offers to update here too; once on, it turns
 * quiet, says the cost in one line, and offers to pause again. The owner (gate === null) shows nothing.
 */
export function renderOwnerGateNotice(parent,{gate,command,el,button}){
 if(!gate)return null
 const on=gate.run_here===true
 const notice=el('div',undefined,`owner-gate-notice${on?' owner-gate-on':''}`);notice.setAttribute('role','status')
 const text=el('div',undefined,'owner-gate-text')
 text.append(el('span',on?t('本机也在更新'):gate.owner_name?t('由 {0} 负责更新',gate.owner_name):t('由另一台设备负责更新'),'owner-gate-title'),
  el('span',on?t('两台设备会各自调用模型'):t('本机已暂停'),'owner-gate-detail'))
 notice.append(text);parent.append(notice)
 if(command){const action=button(on?t('改回暂停'):t('在本机也更新'),()=>command('owner_gate.run_here',{on:!on}),notice,'owner-gate:toggle');action.className='ghost owner-gate-action'}
 return notice
}
