import test from 'node:test'
import assert from 'node:assert/strict'
import {ComposioFailure} from '../src/connectors/composio/client.js'
import type {GitHubComment,GitHubEvent,GitHubIssue,GitHubReader,GitHubSearch} from '../src/connectors/github/client.js'
import {requester,githubPage,githubQueries,githubScopeSchema,githubSelectionSchema,normalizeGitHubIssue,type GitHubObject} from '../src/connectors/github/provider.js'
const me={id:'7',login:'me'},NOW=Date.parse('2026-11-20T00:00:00Z'),other={id:9,login:'bob',type:'User'},self={id:7,login:'me',type:'User'}
const issue=(n:number,extra:Partial<GitHubIssue>={}):GitHubIssue=>({node_id:'N'+n,number:n,title:'Title '+n,body:'Body '+n,state:'open',html_url:'https://evil.example/'+n,repository_url:'https://api.github.com/repos/o/r',comments:0,created_at:'2026-11-01T00:00:00Z',updated_at:'2026-11-19T00:00:00Z',user:other,assignees:[],...extra})
const comment=(user:GitHubComment['user'],body:string):GitHubComment=>({body,created_at:'2026-11-19T00:00:00Z',user})
const scope=githubScopeSchema.parse({kind:'github',repos:[],pastDays:30,captureAfter:'2026-11-18T00:00:00Z'})
const pr=(merged:string|null=null)=>({merged_at:merged})
function reader(rows:Record<string,GitHubIssue[]>,extra:Partial<GitHubReader>={}):GitHubReader&{queries:string[]}{
 const queries:string[]=[]
 return {queries,user:()=>Promise.resolve(me),repos:()=>Promise.resolve({items:[],next:null}),comments:()=>Promise.resolve([]),events:()=>Promise.resolve([]),
  search:(query,page)=>{queries.push(query+' p'+page);const index=githubQueries('me').findIndex(q=>query.startsWith(q.query+' updated:')),all=rows[index]??[];return Promise.resolve<GitHubSearch>({total_count:all.length,incomplete_results:false,items:all.slice((page-1)*30,page*30)})},...extra}
}
async function scan(client:GitHubReader,selected=scope){
 const objects:GitHubObject[]=[];let cursor:unknown=null,snapshot=true,limited=false,pages=0
 for(;;){const page=await githubPage(client,selected,'7',cursor,NOW,new AbortController().signal);pages++;objects.push(...page.objects);snapshot=page.snapshot;limited=page.scanLimited;if(page.complete){assert.equal(page.continuation,null);return {objects,snapshot,limited,pages}}cursor=page.continuation}
}
test('queries stay disjoint, bounded and free of boolean operators',()=>{
 for(const {query} of githubQueries('a'.repeat(39))){assert(`${query} updated:>=2026-10-21T00:00:00Z`.length<=256);assert.equal(/ (OR|AND|NOT) /.test(query),false)}
 assert.throws(()=>githubSelectionSchema.parse({kind:'github',repos:[],pastDays:31}));assert.throws(()=>githubSelectionSchema.parse({kind:'github',repos:['a/b is:pr'],pastDays:3}))
 assert.throws(()=>githubSelectionSchema.parse({kind:'github',repos:[],pastDays:3,captureAfter:'2026-11-18T00:00:00Z'}),'the page cannot choose the capture time')
})
test('an item addresses me only while open and only when someone else asked',()=>{
 const who=(i:GitHubIssue,reason:'review'|'mention'|'involved',comments:GitHubComment[]=[],events:GitHubEvent[]=[])=>requester(i,reason,comments,events,me)?.login??null
 const assigned=(by:GitHubEvent['actor']):GitHubEvent=>({event:'assigned',actor:self,assigner:by,assignee:self}),asked=(by:GitHubEvent['actor']):GitHubEvent=>({event:'review_requested',actor:by,review_requester:by,requested_reviewer:self}),eve={id:11,login:'eve'}
 assert.equal(who(issue(1),'review'),'bob');assert.equal(who(issue(1,{state:'closed'}),'review'),null);assert.equal(who(issue(1),'involved'),null)
 assert.equal(who(issue(1),'review',[],[asked(eve)]),'eve');assert.equal(who(issue(1),'review',[],[asked(eve),asked(self)]),null,'I added myself last')
 assert.equal(who(issue(1,{assignees:[self]}),'involved'),'bob','without events the author is taken to have asked')
 assert.equal(who(issue(1,{assignees:[self]}),'involved',[],[assigned(self)]),null,'I took someone else\'s issue')
 assert.equal(who(issue(1,{assignees:[self],user:self}),'involved'),null,'I assigned my own issue')
 assert.equal(who(issue(1,{assignees:[self],user:self}),'involved',[],[assigned(eve)]),'eve','a colleague assigned me my own issue')
 assert.equal(who(issue(1),'mention'),'bob');assert.equal(who(issue(1),'mention',[comment(self,'note to @me')]),null,'only I wrote my name')
 assert.equal(who(issue(1,{body:'cc @me'}),'mention',[comment(self,'@me again')]),'bob');assert.equal(who(issue(1),'mention',[comment(eve,'@me?'),comment(other,'unrelated')]),'eve','the one who asked, not the last to speak')
 assert.equal(who(issue(1,{user:self}),'mention',[comment(self,'note to @me')]),null);assert.equal(who(issue(1,{user:self}),'mention',[comment(other,'ping @me-too')]),null)
 assert.equal(who(issue(1,{user:self}),'mention',[comment(other,'Could you look, @Me?')]),'bob');assert.equal(who(issue(1,{user:null}),'review'),'ghost')
})
test('records carry GitHub IM metadata with a host-built link',()=>{
 const item=normalizeGitHubIssue(issue(5,{pull_request:pr(),comments:1}),'o/r','review',[comment(other,'please review')],[],me,scope.captureAfter)
 assert.equal(item.kind,'im');assert.equal(item.locator,'https://github.com/o/r/pull/5')
 assert.deepEqual(item.im,{sender_type:'user',sender_id:'9',sender_name:'bob',account_id:'7',recipient_id:'7',provider:'github',message_id:'N5',chat_id:'o/r#5',source_url:'https://github.com/o/r/pull/5',mention:'direct',auto_capture:true})
 assert.equal(item.retentionUntil,'2026-12-19T00:00:00.000Z');assert(item.text.includes('please review'));assert.equal(item.text.includes('evil.example'),false)
 const old=normalizeGitHubIssue(issue(5,{updated_at:'2026-11-17T00:00:00Z'}),'o/r','review',[],[],me,scope.captureAfter);assert.equal(old.im.mention,'direct');assert.equal(old.im.auto_capture,false)
 const merged=normalizeGitHubIssue(issue(5,{state:'closed',pull_request:pr('2026-11-19T00:00:00Z')}),'o/r','review',[],[],me,scope.captureAfter)
 assert.equal(merged.im.mention,'none');assert.equal(merged.im.auto_capture,false);assert.equal(merged.metadata.state,'merged');assert.notEqual(merged.semanticHash,item.semanticHash)
 const mine=normalizeGitHubIssue(issue(6,{user:self}),'o/r','mention',[comment(other,'@me ok?'),comment(self,'sure')],[],me,scope.captureAfter);assert.equal(mine.im.sender_id,'9','the colleague who asked, not me')
 const quiet=normalizeGitHubIssue(issue(6,{user:self,comments:1}),'o/r','mention',[comment(other,'my own opinion')],[],me,scope.captureAfter);assert.equal(quiet.im.sender_id,'7');assert.equal(quiet.text.includes('my own opinion'),false,'nobody asked: other people\'s words are not filed under my name')
 assert.equal(normalizeGitHubIssue(issue(5),'o/r','review',[],[],me,null).im.auto_capture,false,'no consent, no capture')
 assert.equal(normalizeGitHubIssue(issue(6,{user:null}),'o/r','involved',[],[],me,scope.captureAfter).im.sender_name,'ghost')
 assert.equal(normalizeGitHubIssue(issue(6,{user:{id:3,login:'bot[bot]',type:'Bot'}}),'o/r','review',[],[],me,scope.captureAfter).im.sender_type,'app')
 const renewed=normalizeGitHubIssue(issue(7,{updated_at:'2026-11-19T01:00:00Z'}),'o/r','involved',[],[],me,scope.captureAfter);assert.notEqual(renewed.semanticHash,normalizeGitHubIssue(issue(7),'o/r','involved',[],[],me,scope.captureAfter).semanticHash)
 const long=normalizeGitHubIssue(issue(8,{body:'x'.repeat(60000)}),'o/r','review',Array.from({length:20},(_,i)=>comment(other,`${i} `+'y'.repeat(3900))),[],me,scope.captureAfter)
 assert(long.text.length<=20100);assert(long.text.includes('19 yyy'));assert.equal(long.text.includes('] bob: 0 yyy'),false)
})
test('a scan covers every query, filters repositories and reads comments only where they matter',async()=>{
 const asked:number[]=[],traced:number[]=[]
 const client=reader({0:[issue(1,{comments:4}),issue(2,{repository_url:'https://api.github.com/repos/x/y'})],2:[issue(3,{comments:2})],4:[issue(4,{comments:1,pull_request:pr()})]},{comments:(_,n)=>{asked.push(n);return Promise.resolve([comment(other,'hi')])},events:(_,n)=>{traced.push(n);return Promise.resolve([])}})
 const all=await scan(client);assert.deepEqual(all.objects.map(o=>o.metadata.number),[1,2,3,4]);assert.deepEqual(asked,[3,4]);assert.deepEqual(traced,[4]);assert.equal(all.snapshot,true);assert.equal(all.pages,5)
 assert(client.queries.every(q=>q.includes('updated:>=2026-10-21T00:00:00Z')&&!q.includes('repo:')))
 const some=await scan(client,{...scope,repos:['O/R']});assert.deepEqual(some.objects.map(o=>o.metadata.number),[1,3,4])
 assert(client.queries.slice(-5).every(q=>q.includes(' repo:O/R p')))
})
test('capped, incomplete or shifting results never count as a full snapshot',async()=>{
 const many=Array.from({length:991},(_,i)=>issue(i+1)),capped=await scan(reader({0:many}))
 assert.equal(capped.objects.length,990);assert.equal(capped.limited,true);assert.equal(capped.snapshot,false)
 const whole=await scan(reader({0:many.slice(0,60)}));assert.equal(whole.objects.length,60);assert.equal(whole.snapshot,true)
 const partial=await scan(reader({},{search:()=>Promise.resolve({total_count:0,incomplete_results:true,items:[]})}));assert.equal(partial.snapshot,false)
 let call=0;const shifting=await scan(reader({},{search:(_,page)=>{call++;return Promise.resolve(call===1?{total_count:31,incomplete_results:false,items:many.slice(0,30)}:page===2?{total_count:30,incomplete_results:false,items:[]}:{total_count:0,incomplete_results:false,items:[]})}}));assert.equal(shifting.snapshot,false)
})
test('a short body leaves its room to the comments',()=>{
 const comments=Array.from({length:6},(_,i)=>comment(other,`c${i} `+'x'.repeat(3000)))
 const text=normalizeGitHubIssue(issue(1,{body:'short',comments:6}),'o/r','review',comments,[],me,scope.captureAfter).text
 assert(text.length<=20000);assert.equal((text.match(/c\d x/gu)??[]).length,6)
 assert(normalizeGitHubIssue(issue(1,{body:'y'.repeat(9000),comments:6}),'o/r','review',comments,[],me,scope.captureAfter).text.length<=20000)
})
test('another account stops the scan; one unreadable conversation does not',async()=>{
 await assert.rejects(scan(reader({},{user:()=>Promise.resolve({id:'8',login:'me'})})),/identity_mismatch/)
 const rows={4:[issue(1,{comments:1}),issue(2,{comments:1})]}
 const soft=await scan(reader(rows,{comments:(_,n)=>n===1?Promise.reject(new ComposioFailure('not_found')):Promise.resolve([comment(other,'ok')])}));assert.equal(soft.objects.length,2)
 const moved=await scan(reader(rows,{events:(_,n)=>n===1?Promise.reject(new ComposioFailure('redirect_denied')):Promise.resolve([])}));assert.equal(moved.objects.length,2,'a renamed repository or a transferred issue')
 await assert.rejects(scan(reader(rows,{comments:()=>Promise.reject(new ComposioFailure('rate_limited',30))})),/rate_limited/)
 await assert.rejects(scan(reader({0:[issue(1,{repository_url:'https://elsewhere.example/repos/o/r'})]})),/invalid_contract/)
})
