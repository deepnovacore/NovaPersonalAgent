import test from 'node:test'
import assert from 'node:assert/strict'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'https://nova.local/'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,localStorage:dom.window.localStorage})
const {profileInterests,profileKeywords,isNewEntry,noticedLabels,readLastViewed,visitedAt,writeLastViewed,PROFILE_LAST_VIEWED_KEY}=await import('../src/renderer/react/pages/profile-tags')

test('profileInterests reads structured items first and legacy shapes without clipping or inventing words',()=>{
 const long='A long legacy interest sentence, followed closely over time and never clipped'
 assert.deepEqual(profileInterests({interests:[{id:'i1',label:'Topic A',detail:'followed closely',refs:[{entry_id:'e1',version:1}],added_at:'2026-10-01T00:00:00Z'}]}),[{id:'i1',label:'Topic A',detail:'followed closely',added_at:'2026-10-01T00:00:00Z',refs:[{entry_id:'e1',version:1}]}])
 assert.deepEqual(profileInterests({interests:[long,{text:'Topic B'},{text:'topic b'},null,{detail:'no label'},7]}).map(item=>[item.label,item.detail]),[[long,''],['Topic B','']])
 assert.deepEqual(profileInterests({interests:['ignored'],interest_items:[{label:'Topic C',detail:'',added_at:'not a date'}]}),[{id:'interest-0',label:'Topic C',detail:'',refs:[]}])
 assert.deepEqual(profileInterests(null),[])
})
test('profileKeywords keeps only the writer keywords and shows one that names an interest once',()=>{
 const interests=profileInterests({interests:[{label:'Topic A',detail:''}]})
 assert.deepEqual(profileKeywords({keywords:[{text:'topic a'},{text:'Style'},{text:'style'},{text:3},null]},interests).map(item=>item.text),['Style'])
 assert.deepEqual(profileKeywords({interests:[{label:'Derived',detail:''}],work:[{title:'Role'}]},[]),[],'nothing is derived without writer keywords')
})
test('entries are new only after a recorded visit, and the notice takes the newest one or two from the past week',()=>{
 const now=Date.parse('2026-11-20T12:00:00Z'),at=(days:number)=>new Date(now-days*86400000).toISOString()
 const interests=[{id:'a',label:'Old',detail:'',refs:[],added_at:at(30)},{id:'b',label:'Fresh',detail:'',refs:[],added_at:at(1)},{id:'c',label:'Undated',detail:'',refs:[]}]
 const keywords=[{id:'k',text:'Newest',refs:[],added_at:at(0.5)},{id:'l',text:'Earlier',refs:[],added_at:at(3)}]
 assert.equal(isNewEntry(interests[1],null),false)
 assert.equal(isNewEntry(interests[1],now-2*86400000),true)
 assert.equal(isNewEntry(interests[2],now-2*86400000),false)
 assert.deepEqual(noticedLabels(interests,keywords,null,now),[])
 assert.deepEqual(noticedLabels(interests,keywords,now-10*86400000,now),['Newest','Fresh'])
 assert.deepEqual(noticedLabels(interests,keywords,now-60*86400000,now,5),['Newest','Fresh','Earlier'],'entries older than a week are marked but not noticed')
})
test('the last-viewed time survives a missing or throwing storage',()=>{
 localStorage.clear()
 assert.equal(readLastViewed(),null)
 writeLastViewed(1234)
 assert.equal(localStorage.getItem(PROFILE_LAST_VIEWED_KEY),'1234')
 assert.equal(readLastViewed(),1234)
 localStorage.setItem(PROFILE_LAST_VIEWED_KEY,'garbage')
 assert.equal(readLastViewed(),null)
 const original=Object.getOwnPropertyDescriptor(globalThis,'localStorage')!
 Object.defineProperty(globalThis,'localStorage',{configurable:true,get(){throw Error('denied')}})
 try{assert.equal(readLastViewed(),null);assert.doesNotThrow(()=>writeLastViewed(1))}finally{Object.defineProperty(globalThis,'localStorage',original)}
})

test('a visit records the later of the device clock and the newest shown added_at',()=>{
 assert.equal(visitedAt(1000,[]),1000)
 assert.equal(visitedAt(1000,[{added_at:new Date(5000).toISOString()},{},{added_at:'not a date'}]),5000)
 assert.equal(visitedAt(9000,[{added_at:new Date(5000).toISOString()}]),9000)
})
