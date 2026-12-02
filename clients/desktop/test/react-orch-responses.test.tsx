import test from 'node:test'
import assert from 'node:assert/strict'
import {createFixture} from '../src/renderer/react/orchestration/fixture.ts'
import {parseOrchResponse} from '../../../runtime/src/orchestration/responses.ts'
import {ORCHESTRATION_METHODS} from '../../../runtime/src/orchestration/methods.ts'

test('UI fixtures parse every orch response with the same schemas as service dispatch tests',async()=>{
  const fixture=createFixture('active'),seen=new Set<string>()
  const command=async(method:string,params:object={})=>{const value=await fixture.command(method,params);parseOrchResponse(method,value);seen.add(method);return value}
  try{
    for(const method of ['orch.workspace.list','orch.workspace.backends','orch.github.status','orch.github.connect','orch.github.repos','orch.feishu.status','orch.feishu.chats'])await command(method)
    await command('orch.workspace.validate',{directory:'/synthetic/repo',repo_url:'https://github.com/acme/repo'})
    await command('orch.workspace.bind',{name:'Test',directory:'/synthetic/workspace',repo_url:'https://github.com/acme/repo',backend:'opencode'})
    await command('orch.github.bind_repo',{repo:'acme/repo',workspace_id:'ws-desktop'})
    await command('orch.github.poll_now')
    await command('orch.feishu.configure',{chat_ids:['oc_demo_0']});await command('orch.feishu.pause');await command('orch.feishu.resume')
    await command('orch.policy.set',{source:'github',mode:'suggest',daily_budget:5,allowed_actions:['analyze']})
    const card=fixture.snapshot().cards.find(card=>card.id==='c-gh-2')!
    await command('orch.card.act',{card_id:card.id,revision:card.source.revision,action:'steps'})
    const worker=await command('orch.card.act',{card_id:card.id,revision:card.source.revision,action:'run'})
    await command('orch.worker.get',{worker_id:worker.worker_id})
    const corrupt=await command('orch.worker.get',{worker_id:'w-fail'})
    assert.ok(corrupt.thread.some((item:any)=>item.kind==='notice'&&item.code==='corrupt_record'))
    await command('orch.worker.permission',{worker_id:'w-approve',request_id:'perm-1',allow:false})
    await command('orch.worker.input',{worker_id:worker.worker_id,text:'Test'})
    await command('orch.worker.handback',{worker_id:worker.worker_id})
    await command('orch.worker.cancel',{worker_id:worker.worker_id})
    await command('orch.worker.resolve',{worker_id:'w-unknown',outcome:'release'})
    await command('orch.workspace.unbind',{workspace_id:'ws-desktop'})
    await command('orch.github.disconnect')
    assert.deepEqual([...seen].sort(),[...ORCHESTRATION_METHODS].sort())
  }finally{fixture.dispose()}
})
