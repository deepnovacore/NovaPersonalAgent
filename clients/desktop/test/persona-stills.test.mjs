import assert from 'node:assert/strict'
import test from 'node:test'

test('a portrait holds its first frame under Reduce Motion, and is the file itself otherwise',async()=>{
 const drawn=[]
 globalThis.document={createElement:()=>({width:0,height:0,getContext:()=>({drawImage:image=>drawn.push(image.src)}),toDataURL:()=>'data:image/png;base64,FIRST'})}
 globalThis.Image=class{set src(value){this._src=value;queueMicrotask(()=>this.onload?.())}get src(){return this._src}}
 let reduce=false;globalThis.matchMedia=()=>({matches:reduce})
 const {portraitFor,onStillReady}=await import('../src/renderer/persona-stills.mjs')
 assert.equal(portraitFor('sprig.webp'),'sprig.webp')
 reduce=true;let ready=0;const stop=onStillReady(()=>ready++)
 assert.equal(portraitFor('sprig.webp'),'sprig.webp','the animated file until the frame is drawn, never blank')
 await new Promise(resolve=>setTimeout(resolve,0))
 assert.equal(ready,1);assert.deepEqual(drawn,['sprig.webp']);assert.equal(portraitFor('sprig.webp'),'data:image/png;base64,FIRST')
 stop();delete globalThis.document;delete globalThis.Image;delete globalThis.matchMedia
})
