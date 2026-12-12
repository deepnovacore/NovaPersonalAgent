import test from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {ACCENT_STORAGE_KEY,NOVA_TINTS,applyAccentTint,followPersonaAccent,installAccentTint,normalizeAccent,personaPresetChosen,readAccent,setAccentTint,tintForPreset} from '../src/renderer/accent-tint.mjs'

const memory=()=>{const map=new Map();return {getItem:key=>map.get(key)??null,setItem:(key,value)=>map.set(key,String(value))}}
const fakeWindow=()=>{const attributes=new Map(),listeners=new Map();return {attributes,listeners,
 document:{documentElement:{setAttribute:(k,v)=>attributes.set(k,v),removeAttribute:k=>attributes.delete(k)}},
 addEventListener:(type,fn)=>listeners.set(type,fn),removeEventListener:type=>listeners.delete(type),
 dispatchEvent:event=>listeners.get(event.type)?.(event),CustomEvent:class{constructor(type,init){this.type=type;this.detail=init?.detail}}}}

test('the six accent families carry the mobile NovaTint values',async()=>{
 assert.deepEqual(NOVA_TINTS.map(tint=>tint.id),['nova','sprig','mallow','pip','rose','slate'])
 const dart=await readFile(new URL('../../flutter/lib/ui/theme.dart',import.meta.url),'utf8')
 for(const tint of NOVA_TINTS){
  const block=dart.slice(dart.indexOf(`  ${tint.id}(`)).split(')')[0]
  const values=[...block.matchAll(/0xff([0-9a-f]{6})/gu)].map(match=>'#'+match[1])
  assert.deepEqual(values,[tint.light.accent,tint.light.pressed,tint.light.wash,tint.light.ink,tint.dark.accent,tint.dark.pressed,tint.dark.ink],tint.id)
 }
 const css=await readFile(new URL('../src/renderer/react/theme.css',import.meta.url),'utf8')
 for(const tint of NOVA_TINTS.slice(1))assert.match(css,new RegExp(`data-nova-tint="${tint.id}"\\]\\{--nova-accent:${tint.light.accent}`,'u'))
 assert.match(css,/--nova-mint:#3dbe8b/u)
})

test('the accent follows the persona template until a colour is picked by hand',()=>{
 const storage=memory(),target=fakeWindow()
 assert.deepEqual(readAccent(storage),{tint:'nova',follow:true})
 personaPresetChosen('sprig',{storage,target});assert.equal(target.attributes.get('data-nova-tint'),'sprig')
 personaPresetChosen('custom-thing',{storage,target});assert.equal(readAccent(storage).tint,'sprig','a template without a colour keeps the accent')
 personaPresetChosen('nova',{storage,target});assert.equal(target.attributes.has('data-nova-tint'),false,'NearSide blue is the stylesheet default')
 setAccentTint('rose',{storage,target});assert.deepEqual(readAccent(storage),{tint:'rose',follow:false})
 personaPresetChosen('pip',{storage,target});assert.equal(readAccent(storage).tint,'rose','a hand-picked colour stays')
 followPersonaAccent('mallow',{storage,target});assert.deepEqual(readAccent(storage),{tint:'mallow',follow:true})
 assert.equal(tintForPreset('pip'),'pip');assert.equal(tintForPreset('other'),null)
 assert.deepEqual(normalizeAccent({tint:'neon',follow:'x'}),{tint:'nova',follow:true})
 storage.setItem(ACCENT_STORAGE_KEY,'{broken');assert.deepEqual(readAccent(storage),{tint:'nova',follow:true})
})

test('every window applies the stored accent and follows changes from another window',()=>{
 const storage=memory(),target=fakeWindow()
 storage.setItem(ACCENT_STORAGE_KEY,JSON.stringify({tint:'slate',follow:false}))
 const stop=installAccentTint(target,storage);assert.equal(target.attributes.get('data-nova-tint'),'slate')
 storage.setItem(ACCENT_STORAGE_KEY,JSON.stringify({tint:'pip',follow:false}));target.listeners.get('storage')({key:ACCENT_STORAGE_KEY})
 assert.equal(target.attributes.get('data-nova-tint'),'pip')
 stop();assert.equal(target.listeners.size,0)
 applyAccentTint('nope',target.document);assert.equal(target.attributes.has('data-nova-tint'),false)
})
