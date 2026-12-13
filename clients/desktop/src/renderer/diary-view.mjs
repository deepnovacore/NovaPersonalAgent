import {t} from './locale.mjs'
const reasons={
 no_material:'最近几天没有可以写进日记的内容。',
 unauthorized:'最近几天的内容没有获得当前模型的整理授权，所以没有写日记。',
 timeout:'写日记超时了，稍后会再试。',
 model_unavailable:'暂时连不上模型，稍后会再写日记。',
 invalid_output:'模型返回的日记不完整，稍后会再试。',
 fact_mismatch:'写出的日记和记录对不上，已丢弃，稍后会再试。',
 stale:'写日记时内容有变化，稍后会重写。',
 store_failed:'日记没能保存，稍后会再试。'
}
/** Why the diary list is empty, from the host's content-free status. */
export function diaryEmptyText(memory,name='NearSide'){
 const reason=reasons[memory?.diary_status?.state]
 return reason?t(reason):t('还没有日记。聊过天或有新的记忆之后，{0}第二天会写下来。',name)
}
export function renderDiarySection(parent,{memory,caps,el,button,command,connected}){
 if(!caps.memory?.diaries)return
 const section=el('section',undefined,'card');section.append(el('h3',t('NearSide 的日记')),el('p',t('由模型整理，可能不完整；不会作为新的事实输入模型。')));parent.append(section)
 const entries=memory?.diaries??[]
 if(!entries.length)section.append(el('p',diaryEmptyText(memory)))
 for(const [index,entry] of entries.entries()){
  const row=el('details');if(index===0)row.open=true
  const summary=el('summary',entry.day);row.append(summary)
  const text=el('p',entry.text);text.style.whiteSpace='pre-wrap';row.append(text)
  const remove=button(t('删除日记'),()=>command('memory.forget',{id:entry.id,expected_version:entry.version}),row,`diary:${entry.id}`);remove.disabled=!connected
  section.append(row)
 }
 if(entries.length===30)button(t('更早的日记'),()=>command('memory.diaries',{before:entries.at(-1).day}),section,'diary:page')
 if(memory?.diary_before)button(t('最新日记'),()=>command('memory.diaries',{}),section,'diary:page')
}
