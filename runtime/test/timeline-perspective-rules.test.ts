import test from 'node:test'
import assert from 'node:assert/strict'
import {TIMELINE_PERSPECTIVE_RULES} from '../src/model/timeline-perspective.js'

test("the perspective rules name ownership and the user's own replies",()=>{
 // Kept word for word with clients/flutter/lib/context/timeline_brief.dart.
 assert.ok(TIMELINE_PERSPECTIVE_RULES.includes('来源全是他人之间的讨论'))
 assert.ok(TIMELINE_PERSPECTIVE_RULES.includes('用户回答别人的问题、提供信息或表示确认'))
 // Ownership narrows relevance but keeps its one exception: others' work that the source says lands on the user.
 assert.ok(TIMELINE_PERSPECTIVE_RULES.includes('才按上面的相关性保留'))
})

test('writing asks for absolute dates only and marks old originals instead of sending the window start',async()=>{
 const {GatewayPersonalWriter}=await import('../src/model/personal-writer.js')
 const requests:{operation:string;system:string;prompt:string}[]=[]
 const gateway={async *stream():AsyncIterable<never>{/* unused */},complete:async(request:{usage?:{operation?:string};system:string;prompt:string})=>{
  requests.push({operation:request.usage?.operation??'',system:request.system,prompt:request.prompt})
  return {text:'{"cards":[]}'}
 }}
 const inputs=[{id:'old',version:'1',kind:'im',text:'Plan agreed',observed_at:'2026-09-20T00:00:00Z',group:'c'},{id:'new',version:'1',kind:'im',text:'Plan shipped',observed_at:'2026-10-16T00:00:00Z',group:'c'}]
 await new GatewayPersonalWriter({gateway:gateway as never,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 const compose=requests.find(request=>request.operation==='compose')!
 // Kept in step with clients/flutter/lib/context/timeline_brief.dart (timelineEntryInstructions).
 assert.ok(compose.system.includes('禁止写今天、昨天、明天、近两天、几天前、距今多久这类相对说法'))
 assert.ok(!compose.system.includes('recent_since')&&!compose.system.includes('距今多久只依据'))
 const body=JSON.parse(compose.prompt) as {context:Record<string,unknown>;inputs:{text:string;history_only?:boolean}[]}
 assert.equal('recent_since' in body.context,false)
 assert.deepEqual(body.inputs.map(input=>[input.text,input.history_only??false]),[['Plan agreed',true],['Plan shipped',false]])
})
