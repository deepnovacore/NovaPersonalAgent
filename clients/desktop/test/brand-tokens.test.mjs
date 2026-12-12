import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import test from 'node:test'

// One brand across phone and desktop: every role in the shared contract must resolve to the same value in
// react/theme.css as in the Flutter theme (checked from the other side by clients/flutter/test/brand_tokens_test.dart).
const ROOT=new URL('../',import.meta.url)
const fixture=JSON.parse(await readFile(new URL('../../tests/fixtures/personal-agent/v1/contract/brand-tokens.json',ROOT),'utf8'))
const theme=await readFile(new URL('src/renderer/react/theme.css',ROOT),'utf8')
const kit=await readFile(new URL('src/renderer/react/ui/kit.css',ROOT),'utf8')

const declarations=block=>Object.fromEntries([...block.replace(/\/\*[\s\S]*?\*\//gu,'').matchAll(/(--nova-[\w-]+):([^;]+);/gu)].map(match=>[match[1],match[2].trim()]))
const blocks=[...theme.matchAll(/:root\{\s*(--nova-[^}]*)\}/gu)].map(match=>declarations(match[1]))
const light=blocks[0],dark={...light,...blocks[1]}
const hex=value=>{
 const rgba=/^rgba\((\d+),(\d+),(\d+),([\d.]+)\)$/u.exec(value.replace(/\s+/gu,''))
 if(!rgba)return value.toLowerCase()
 const part=n=>Number(n).toString(16).padStart(2,'0')
 return `#${part(rgba[1])}${part(rgba[2])}${part(rgba[3])}${part(Math.round(Number(rgba[4])*255))}`
}

test('desktop colour tokens equal the shared brand contract in both schemes',()=>{
 for(const [role,entry] of Object.entries(fixture.color)){
  assert.equal(hex(light[entry.css]??''),entry.light,`${role} light (${entry.css})`)
  assert.equal(hex(dark[entry.css]??''),entry.dark,`${role} dark (${entry.css})`)
 }
})

test('desktop radii and surface levels equal the shared brand contract',()=>{
 for(const [name,entry] of Object.entries(fixture.radius))assert.equal(light[entry.css],`${entry.value}px`,name)
 const flat=value=>value.replace(/\s+/gu,'')
 for(const [name,entry] of Object.entries(fixture.level)){
  assert.equal(flat(light[entry.css]??''),flat(entry.light),`${name} light`)
  assert.equal(flat(dark[entry.css]??''),flat(entry.dark),`${name} dark`)
 }
})

test('the UI kit reads only NearSide tokens, never raw palette colours',()=>{
 const rules=kit.replace(/\/\*[\s\S]*?\*\//gu,'')
 // Hex colours are allowed only as the white that lightens the primary key's gradient.
 const stray=[...rules.matchAll(/#[0-9a-f]{3,8}\b/giu)].map(match=>match[0]).filter(value=>value.toLowerCase()!=='#fff')
 assert.deepEqual(stray,[])
})
