import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {isPluginPage,tabBadge,workTabs} from '../src/renderer/react/orchestration/registry.ts'
import {COPY,pendingRepoCount} from '../src/renderer/react/orchestration/types.ts'
import {createFixture,fixtureScenario} from '../src/renderer/react/orchestration/fixture.ts'

const ids=(tabs:any[])=>tabs.map(tab=>tab.id)
const active=()=>{const fx=createFixture('active');fx.dispose();return fx.snapshot()}

test('the plugin page predicate includes workspaces and excludes legacy pages',()=>{
 assert.equal(isPluginPage('workspaces'),true)
 assert.equal(isPluginPage('agents'),true)
 assert.equal(isPluginPage('timeline'),false)
})
test('without an orchestration snapshot there are no work pages; a malformed manifest keeps workspaces only',()=>{
 assert.deepEqual(workTabs(null),[])
 assert.deepEqual(workTabs(undefined),[])
 assert.deepEqual(ids(workTabs({plugins:'bad'} as any)),['workspaces'])
})
test('work pages follow the fixed order and GitHub is never a page',()=>{
 assert.deepEqual(ids(workTabs(active())),['feishu-work','agents','workspaces'])
 const snap=active()
 snap.plugins=snap.plugins.filter((p:any)=>p.id==='agents') as any
 assert.deepEqual(ids(workTabs(snap)),['agents','workspaces'])
})
test('a manifest cannot add or override pages outside the built-in plugin pages',()=>{
 const snap=active()
 snap.plugins=[{...snap.plugins[0],tab:{id:'timeline',label:'x'}},{...snap.plugins[0],tab:{id:'evil',label:'x'}},{...snap.plugins[0],tab:{id:'workspaces',label:'x'}},snap.plugins[2],snap.plugins[2]] as any
 assert.deepEqual(ids(workTabs(snap)),['agents','workspaces'])
})
test('page badges count pending cards, waiting workers and repositories',()=>{
 const snap=active()
 assert.ok(tabBadge('feishu-work',snap)>0)
 assert.equal(tabBadge('timeline',snap),0)
 assert.equal(tabBadge('workspaces',snap),pendingRepoCount(snap));assert.ok(tabBadge('workspaces',snap)>0)
 assert.equal(tabBadge('feishu-work',null),0)
})

test('the fixture is off unless explicitly requested',()=>{
 assert.equal(fixtureScenario({location:{search:''}}),null)
 assert.equal(fixtureScenario({location:{search:'?orch_fixture=setup'}}),'setup')
 assert.equal(fixtureScenario({location:{search:'?orch_fixture=nope'}}),'active')
 assert.equal(fixtureScenario({location:{search:''},novaPersonalAgentDesktop:{orchFixture:''}}),null)
 assert.equal(fixtureScenario({location:{search:''},novaPersonalAgentDesktop:{orchFixture:'error'}}),'error')
})

test('the button copy mirrors the runtime COPY for every key the UI uses',()=>{
 const source=readFileSync(new URL('../../../runtime/src/orchestration/contracts.ts',import.meta.url),'utf8')
 const block=source.match(/export const COPY = \{([^}]*)\}/)![1]
 const runtime=Object.fromEntries([...block.matchAll(/(\w+):\s*'([^']*)'/g)].map(m=>[m[1],m[2]]))
 // Only the labels the cards actually render are mirrored; an unused runtime key stays unused.
 assert.deepEqual(Object.keys(COPY).sort(),['run','steps'])
 for(const [key,value] of Object.entries(COPY))assert.equal(runtime[key],value,`runtime COPY.${key}`)
})
