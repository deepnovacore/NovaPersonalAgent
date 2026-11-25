import test from 'node:test'
import assert from 'node:assert/strict'
import {createServer} from 'node:http'
import type {AddressInfo} from 'node:net'
import {ComposioFailure} from '../src/connectors/composio/client.js'
import {GitHubClient,createGitHubBudget} from '../src/connectors/github/client.js'
const TOKEN='fixture-token'
const json=(data:unknown,status=200,headers:Record<string,string>={})=>Promise.resolve(new Response(JSON.stringify(data),{status,headers}))
const code=(expected:string,retry?:number)=>(error:unknown)=>{assert(error instanceof ComposioFailure);assert.equal(error.code,expected);if(retry!==undefined)assert.equal(error.retryAfter,retry);assert.equal(String(error.stack).includes(TOKEN),false);return true}
test('reads go only to the fixed origin, as GET, without following redirects',async()=>{
 const seen:[string,RequestInit][]=[]
 const client=new GitHubClient(TOKEN,(url,init)=>{seen.push([url as string,init!]);return (url as string).endsWith('/user')?json({id:7,login:'me',email:'ignored@example.test'}):json([])})
 assert.deepEqual(await client.user(),{id:'7',login:'me'})
 await client.repos();await client.comments('o/r',3,1,createGitHubBudget())
 for(const [url,init] of seen){assert(url.startsWith('https://api.github.com/'));assert.equal(init.method,'GET');assert.equal(init.redirect,'manual');assert.equal((init.headers as Record<string,string>).authorization,'Bearer '+TOKEN);assert.equal(url.includes(TOKEN),false)}
 await assert.rejects(client.comments('../user',3,1,createGitHubBudget()),code('invalid_contract'))
 await assert.rejects(client.comments('o/..',3,1,createGitHubBudget()),code('invalid_contract'))
 await assert.rejects(client.repos('1&x=2'),code('invalid_contract'))
 assert.equal(seen.length,3)
})
test('status codes separate a denial from a rate limit',async()=>{
 const at=(status:number,headers:Record<string,string>={},body:unknown={})=>new GitHubClient(TOKEN,()=>json(body,status,headers)).user()
 await assert.rejects(at(401),code('authorization_required'));await assert.rejects(at(404),code('not_found'));await assert.rejects(at(422),code('scope_denied'));await assert.rejects(at(500),code('provider_failed'))
 await assert.rejects(at(403,{},{message:'Resource not accessible by personal access token'}),code('permission_denied'))
 await assert.rejects(at(403,{'retry-after':'42'}),code('rate_limited',42))
 await assert.rejects(at(403,{'x-ratelimit-remaining':'0','x-ratelimit-reset':String(Math.floor(Date.now()/1000)+3600*48)}),code('rate_limited',86400))
 await assert.rejects(at(403,{},{message:'You have exceeded a secondary rate limit'}),code('rate_limited',60))
 await assert.rejects(at(429),code('rate_limited',60))
 await assert.rejects(new GitHubClient(TOKEN,()=>Promise.reject(new Error('connect failed '+TOKEN))).user(),code('transport_failed'))
 await assert.rejects(new GitHubClient(TOKEN,()=>json({id:1,login:'bad login is:pr'})).user(),code('invalid_contract'))
})
test('request and byte budgets stop a scan',async()=>{
 const client=new GitHubClient(TOKEN,()=>json({id:1,login:'me'})),budget=createGitHubBudget()
 for(let i=0;i<240;i++)await client.user(budget)
 await assert.rejects(client.user(budget),code('budget_exhausted'))
 const large=new GitHubClient(TOKEN,()=>Promise.resolve(new Response('[]',{headers:{'content-length':String(9*1024*1024)}})))
 await assert.rejects(large.user(),code('response_too_large'))
 const cancelled=new AbortController();cancelled.abort()
 await assert.rejects(client.user(createGitHubBudget(cancelled.signal)))
})
test('latest comments come from the last page, topped up to twenty',async()=>{
 const pages:string[]=[],comment=(n:number)=>({body:'c'+n,created_at:'2026-11-01T00:00:00Z',user:{id:1,login:'a'}})
 const client=new GitHubClient(TOKEN,url=>{const page=Number(new URL(url).searchParams.get('page'));pages.push(String(page));return json(Array.from({length:page===3?2:20},(_,i)=>comment((page-1)*20+i)))})
 const rows=await client.comments('o/r',1,42,createGitHubBudget())
 assert.deepEqual(pages,['3','2']);assert.equal(rows.length,20);assert.equal(rows[0]!.body,'c22');assert.equal(rows.at(-1)!.body,'c41')
 assert.deepEqual(await client.comments('o/r',1,0,createGitHubBudget()),[])
})
test('events come from the first page and the last two, oldest first',async()=>{
 const run=async(last:number)=>{
  const pages:number[]=[],client=new GitHubClient(TOKEN,url=>{const page=Number(new URL(url).searchParams.get('page'));pages.push(page);return json(Array.from({length:page===last?3:100},()=>({event:'e'+page,actor:null,extra:1})),200,last>1?{link:`<https://api.github.com/repositories/1/issues/1/events?per_page=100&page=2>; rel="next", <https://api.github.com/repositories/1/issues/1/events?per_page=100&page=${last}>; rel="last"`}:{})})
  const rows=await client.events('o/r',1,createGitHubBudget());return {pages,kinds:[...new Set(rows.map(row=>row.event))],count:rows.length}
 }
 assert.deepEqual(await run(1),{pages:[1],kinds:['e1'],count:3})
 assert.deepEqual(await run(2),{pages:[1,2],kinds:['e1','e2'],count:103})
 assert.deepEqual(await run(9),{pages:[1,8,9],kinds:['e1','e8','e9'],count:203})
})
test('a real redirect is refused, and its target is never requested',async()=>{
 const seen:string[]=[],server=createServer((request,response)=>{seen.push(request.url!);response.writeHead(301,{location:'/elsewhere'}).end()})
 await new Promise<void>(done=>{server.listen(0,'127.0.0.1',done)})
 try{
  const origin='http://127.0.0.1:'+(server.address() as AddressInfo).port,client=new GitHubClient(TOKEN,(url,init)=>fetch((url as string).replace('https://api.github.com',origin),init))
  await assert.rejects(client.comments('o/old-name',3,1,createGitHubBudget()),code('redirect_denied'));assert.equal(seen.length,1);assert(!seen.includes('/elsewhere'))
 }finally{server.close()}
})
