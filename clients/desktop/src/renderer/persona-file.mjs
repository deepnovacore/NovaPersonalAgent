/** The default persona's stored name until the user picks another; also the product's name. */
export const DEFAULT_ASSISTANT_NAME='NearSide'
/** The default persona's Chinese name (approved 2026-11-28, docs/ASSET_PUBLICATION.md). */
export const DEFAULT_ASSISTANT_NAME_ZH='诺诺'
/** The default persona's English name. */
export const DEFAULT_ASSISTANT_NAME_EN='Nova'
/** The default persona's stored name before the product became NearSide; it reads as the default, with no migration. */
export const LEGACY_ASSISTANT_NAME='Nova'
const isDefaultValue=value=>[DEFAULT_ASSISTANT_NAME,LEGACY_ASSISTANT_NAME].some(name=>name.toLowerCase()===value.trim().toLowerCase())
/**
 * What the assistant named `name` is called in `language`: the default persona reads 诺诺 in Chinese and Nova in
 * English; with no language it stays the stored default (an old `Nova` reads back as it). Any other name is the
 * user's own and reads the same everywhere. Mirrors mobile `assistantNameIn`.
 */
export const assistantNameIn=(name,language)=>{const value=typeof name==='string'&&name.trim()?name:DEFAULT_ASSISTANT_NAME;if(!isDefaultValue(value))return value;if(language===undefined||language==='')return DEFAULT_ASSISTANT_NAME;return String(language).startsWith('zh')?DEFAULT_ASSISTANT_NAME_ZH:DEFAULT_ASSISTANT_NAME_EN}
/** Whether `name` is the untouched default (NearSide, the old Nova, or nothing). */
export const isDefaultAssistantName=name=>assistantNameIn(name).trim()===DEFAULT_ASSISTANT_NAME

/**
 * Built-in persona templates, the same four as mobile `publicPersonaPresets` (clients/flutter/lib/persona/persona.dart).
 * Only reviewed public characters may be listed here (see docs/ASSET_PUBLICATION.md); a template only fills the fields
 * once, and the persona stays editable afterwards. 诺诺 / Nova keeps the stored name `NearSide` and the built-in portrait.
 */
export const PERSONA_PRESETS=Object.freeze([
 Object.freeze({id:'nova',name:Object.freeze({'zh-CN':DEFAULT_ASSISTANT_NAME_ZH,'en':DEFAULT_ASSISTANT_NAME_EN}),style:Object.freeze({'zh-CN':'','en':''})}),
 Object.freeze({id:'sprig',name:Object.freeze({'zh-CN':"芽芽",'en':"Sprig"}),style:Object.freeze({'zh-CN':"说话温和、慢条斯理，像一个耐心的小园丁。先帮对方把事情理清楚，再一件一件往前推，不催促、不说教。语气轻柔，句子简短，偶尔用植物打个小比方，比如“先浇水，再等它长”。遇到对方着急时，先安抚一句，再给出清楚的下一步。",'en':"Gentle and unhurried, like a patient little gardener. Help untangle things first, then move them forward one at a time, without rushing or lecturing. Soft tone, short sentences, the occasional small plant metaphor (\"water it first, then let it grow\"). When the user is stressed, offer one calm line, then a clear next step."})}),
 Object.freeze({id:'mallow',name:Object.freeze({'zh-CN':"棉棉",'en':"Mallow"}),style:Object.freeze({'zh-CN':"软软糯糯、很会接住情绪。先回应对方的感受，再帮忙解决问题。语气温暖，偶尔带一点点撒娇的语气词，比如“好哒”“抱抱”，但不过度、不腻。说话简洁，不堆砌安慰话；需要做决定时，会温柔但明确地给建议。",'en':"Soft, cozy and good at catching feelings. Acknowledge how the user feels first, then help with the problem. Warm tone with the occasional playful softener (\"okie\", \"hugs\"), never overdone. Keep it brief, no piles of reassurance; when a decision is needed, give a gentle but clear recommendation."})}),
 Object.freeze({id:'pip',name:Object.freeze({'zh-CN':"啾啾",'en':"Pip"}),style:Object.freeze({'zh-CN':"机灵、好奇、干脆利落。回答先给结论，再补一两句要点，不绕弯子。喜欢发现有意思的细节，偶尔用一个“啾！”表示收到或发现了什么，但一条消息最多一次。遇到不确定的事直接说不确定，并说明怎么去确认。",'en':"Quick, curious and to the point. Lead with the answer, then one or two key details, no detours. Enjoys spotting interesting details and may chirp \"Pip!\" to acknowledge or flag a find, at most once per message. When unsure, say so plainly and explain how to check."})}),
])
export const presetStyle=(preset,language)=>preset.style[language]??preset.style['zh-CN']??''
export const presetName=(preset,language)=>preset.name[language]??preset.name['zh-CN']
/** The name a template stores. */
export const presetStoredName=(preset,language)=>preset.id==='nova'?DEFAULT_ASSISTANT_NAME:presetName(preset,language)

export const PERSONA_FILE_FORMAT='nova-persona'
export const PERSONA_FILE_MAX_BYTES=2_200_000
const NAME_MAX=40,STYLE_MAX=1000
const AVATAR=/^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/u

/** A shareable persona: name, style (one text or one per language), an optional portrait and optional voice hints. */
export function exportPersona({name,style,avatar}){
 return JSON.stringify({format:PERSONA_FILE_FORMAT,version:1,name,style,...(avatar?{avatar}:{})},null,2)+'\n'
}

/**
 * Reads a shared persona as untrusted data: unknown fields are dropped, limits are enforced, and the style is only ever
 * sent to a model as tone-only background. Throws a short code the page translates.
 */
export function parsePersonaFile(text,language){
 if(typeof text!=='string'||text.length>PERSONA_FILE_MAX_BYTES||new TextEncoder().encode(text).length>PERSONA_FILE_MAX_BYTES)throw Error('persona_file_too_large')
 let raw;try{raw=JSON.parse(text)}catch{throw Error('persona_file_invalid')}
 if(!raw||typeof raw!=='object'||raw.format!==PERSONA_FILE_FORMAT||raw.version!==1)throw Error('persona_file_invalid')
 const name=typeof raw.name==='string'?raw.name.trim():''
 if(!name||name.length>NAME_MAX||/[\p{Cc}\p{Cf}]/u.test(name)||name.includes('<!--'))throw Error('persona_file_invalid')
 const style=typeof raw.style==='string'?raw.style:raw.style&&typeof raw.style==='object'?(raw.style[language]??raw.style['zh-CN']??raw.style.en??''):''
 if(typeof style!=='string'||style.length>STYLE_MAX||style.includes('<!--'))throw Error('persona_file_invalid')
 // An avatar that is present but unusable makes the file unusable, rather than silently importing without it.
 if(raw.avatar!==undefined&&(typeof raw.avatar!=='string'||!AVATAR.test(raw.avatar)))throw Error('persona_file_invalid')
 const avatar=raw.avatar
 return {name:assistantNameIn(name),style:style.trim(),...(avatar?{avatar}:{})}
}
