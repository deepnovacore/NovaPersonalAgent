/**
 * Built-in persona templates. Only reviewed public characters may be listed here (see docs/ASSET_PUBLICATION.md); a
 * template only fills the fields once, and the persona stays editable afterwards.
 */
export const PERSONA_PRESETS=Object.freeze([
 Object.freeze({id:'nova',name:'Nova',style:Object.freeze({'zh-CN':'','en':''})}),
])
export const presetStyle=(preset,language)=>preset.style[language]??preset.style['zh-CN']??''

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
 return {name,style:style.trim(),...(avatar?{avatar}:{})}
}
