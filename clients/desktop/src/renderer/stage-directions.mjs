/**
 * Presentation-layer safety net, ported from mobile clients/flutter/lib/persona/stage_directions.dart: removes roleplay
 * stage directions such as 「（笑了笑，轻轻晃了晃手里的虚拟水杯）」 that a model wrote despite the prompt.
 *
 * Removed: a parenthetical (full-width or ASCII) that is a whole line, and parentheticals that open a line and are
 * followed by text. Never touched: inline parentheses inside a sentence (「周五（11/29）」), list markers (「(1) 第一步」),
 * and anything inside a fenced code block. The stored message is unchanged; only what is shown is cleaned.
 */
export function stripStageDirections(text){
 if(typeof text!=='string'||(!text.includes('（')&&!text.includes('(')))return text
 const out=[]
 let fenced=false,changed=false
 for(const line of text.split('\n')){
  const head=line.trimStart()
  if(head.startsWith('```')||head.startsWith('~~~')){fenced=!fenced;out.push(line);continue}
  if(fenced){out.push(line);continue}
  const stripped=stripLine(line)
  if(stripped===null)changed=true // the whole line was a stage direction
  else{if(stripped!==line)changed=true;out.push(stripped)}
 }
 if(!changed)return text
 // Dropping a line must not leave a gap of blank lines behind.
 return out.join('\n').replace(/\n{3,}/gu,'\n\n').trim()
}

// A parenthetical with no nested brackets, short enough to be an action.
const LEADING=/^(?:（([^（）()\n]{1,80})）|\(([^()（）\n]{1,80})\))/u
const MARKER=/^\s*[A-Za-z0-9一二三四五六七八九十]{1,3}\s*[.、]?\s*$/u
const ASIDE=/^(?:note|see|e\.g\.|i\.e\.|cf\.|p\.|pp\.|注|备注|见|参见|例如|比如|即|如|图|表)/iu
// Chinese narration: 「笑了笑，轻轻晃了晃手里的水杯」.
const CJK=/[一-鿿]/u
// An English action in lowercase words only: 「(smiles softly)」.
const ENGLISH_ACTION=/^[a-z][a-z ,'’-]{1,60}$/u
const CONTENT=/[0-9０-９+*/=<>{}[\]_#@%$&|\\]/u

/** `line` without leading stage directions, or null when nothing else is left. */
function stripLine(line){
 let rest=line.trimStart(),removed=false
 for(;;){
  const match=LEADING.exec(rest)
  if(!match)break
  const after=rest.slice(match[0].length)
  if(!looksLikeDirection(match[1]??match[2]??''))break
  rest=after.trimStart();removed=true
 }
 if(!removed)return line
 return rest===''?null:rest
}

function looksLikeDirection(inner){
 const text=inner.trim()
 if(!text||MARKER.test(text))return false
 // Asides that carry information stay: 「(see below)」「（注：…）」.
 if(ASIDE.test(text))return false
 // Figures, formulas and code read as content, never as an action.
 if(CONTENT.test(text))return false
 if(CJK.test(text))return true
 // English is removed only in its plainest form, so 「(see Appendix A)」 or 「(x + y) * z」 is never cut.
 return ENGLISH_ACTION.test(text)&&text.split(' ').length<=6
}

/** What an assistant bubble shows: the text without stage directions, or the text itself when nothing else was in it. */
export function presentAssistantText(text){
 const shown=stripStageDirections(text)
 return typeof shown==='string'&&shown.trim()===''&&typeof text==='string'&&text.trim()!==''?text:shown
}
