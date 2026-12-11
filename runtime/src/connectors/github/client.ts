import {z} from 'zod'
import {abortable} from '../../core/camera-session.js'
import {readBoundedResponse} from '../../http/bounded-response.js'
import {ComposioFailure} from '../composio/client.js'

const REQUESTS=240,BYTES=24*1024*1024,RESPONSE=8*1024*1024,DEADLINE=60000
export interface GitHubBudget {requests:number;bytes:number;deadline:number;signal:AbortSignal}
export function createGitHubBudget(signal?:AbortSignal):GitHubBudget{
 return {requests:0,bytes:0,deadline:Date.now()+DEADLINE,signal:AbortSignal.any([AbortSignal.timeout(DEADLINE),...(signal?[signal]:[])])}
}
const failure=(code:string)=>new ComposioFailure(code)
function parse<T>(schema:z.ZodType<T>,value:unknown):T{const r=schema.safeParse(value);if(!r.success)throw failure('invalid_contract');return r.data}
/** The login is spliced into search qualifiers, so anything outside GitHub's own alphabet is refused. */
const loginSchema=z.string().regex(/^[A-Za-z0-9_-]{1,100}$/u)
export const repoSchema=z.string().regex(/^[A-Za-z0-9_.-]{1,100}\/[A-Za-z0-9_.-]{1,100}$/u).refine(name=>name.split('/').every(part=>part!=='.'&&part!=='..'))
const actorSchema=z.object({id:z.number().int().positive(),login:z.string().min(1).max(200),type:z.string().max(50).optional()}).nullable()
export const issueSchema=z.object({
 node_id:z.string().min(1).max(256),number:z.number().int().positive(),title:z.string().max(10000),body:z.string().max(300000).nullish(),
 state:z.enum(['open','closed']),html_url:z.string().max(4096),repository_url:z.string().max(4096),comments:z.number().int().nonnegative(),
 created_at:z.iso.datetime(),updated_at:z.iso.datetime(),user:actorSchema,assignees:z.array(actorSchema).max(100).nullish(),
 draft:z.boolean().optional(),pull_request:z.object({merged_at:z.iso.datetime().nullish()}).nullish(),
})
export type GitHubIssue=z.infer<typeof issueSchema>
const commentSchema=z.object({body:z.string().max(300000).nullish(),created_at:z.iso.datetime(),user:actorSchema})
export type GitHubComment=z.infer<typeof commentSchema>
const eventSchema=z.object({event:z.string().max(100),actor:actorSchema.optional(),assigner:actorSchema.optional(),assignee:actorSchema.optional(),review_requester:actorSchema.optional(),requested_reviewer:actorSchema.optional()})
export type GitHubEvent=z.infer<typeof eventSchema>
const searchSchema=z.object({total_count:z.number().int().nonnegative(),incomplete_results:z.boolean(),items:z.array(issueSchema).max(100)})
export type GitHubSearch=z.infer<typeof searchSchema>
export interface GitHubUser {id:string;login:string}
const threadSchema=z.object({reason:z.string().max(100),updated_at:z.iso.datetime(),repository:z.object({full_name:z.string().max(300)})})
export interface GitHubThread {reason:string;repo:string;updated_at:string}
export const SEARCH_PAGE=30
/** Fixed-origin, GET-only client that never follows a redirect. The token never leaves this class, and no path is built from remote URLs. */
export class GitHubClient {
 readonly #token:string
 constructor(token:string,readonly fetcher:typeof fetch=fetch){if(!token||token.length>4096)throw failure('key_required');this.#token=token}
 async #get(path:string,budget:GitHubBudget):Promise<unknown>{return (await this.#read(path,budget)).value}
 /** `last` is the last page GitHub announces, or 1 when everything fitted on this one. */
 async #read(path:string,budget:GitHubBudget,extra:Record<string,string>={}):Promise<{value:unknown;last:number;headers:Headers;notModified:boolean}>{
  budget.signal.throwIfAborted()
  if(budget.requests>=REQUESTS||budget.bytes>=BYTES||Date.now()>=budget.deadline)throw failure('budget_exhausted')
  budget.requests++
  const signal=AbortSignal.any([budget.signal,AbortSignal.timeout(15000)])
  try{
   const response=await abortable(this.fetcher('https://api.github.com'+path,{method:'GET',redirect:'manual',signal,headers:{authorization:'Bearer '+this.#token,accept:'application/vnd.github+json','x-github-api-version':'2022-11-28','user-agent':'nova-personal-agent',...extra}}),signal)
   if(response.status===304){void response.body?.cancel().catch(()=>{ /* empty */ });return {value:null,last:1,headers:response.headers,notModified:true}}
   if(!response.ok)throw await this.#statusFailure(response,signal)
   const bytes=await readBoundedResponse(response,{limit:RESPONSE,signal,failure,consume:n=>{budget.bytes+=n;if(budget.bytes>BYTES||Date.now()>=budget.deadline)throw failure('budget_exhausted')}})
   return {value:JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes)) as unknown,last:Number(/[?&]page=(\d{1,6})[^>]*>;\s*rel="last"/u.exec(response.headers.get('link')??'')?.[1]??1),headers:response.headers,notModified:false}
  }catch(error){if(error instanceof ComposioFailure)throw error;throw failure(signal.aborted?'cancelled':'transport_failed')}
 }
 async #statusFailure(response:Response,signal:AbortSignal):Promise<ComposioFailure>{
  const drop=()=>{void response.body?.cancel().catch(()=>{ /* abandoned error response */ })},status=response.status
  if(status===403||status===429){
   const after=response.headers.get('retry-after'),reset=response.headers.get('x-ratelimit-reset')
   if(after&&/^\d+$/u.test(after)){drop();return new ComposioFailure('rate_limited',Math.min(Number(after),86400))}
   if(response.headers.get('x-ratelimit-remaining')==='0'&&reset&&/^\d+$/u.test(reset)){drop();return new ComposioFailure('rate_limited',Math.min(Math.max(Number(reset)-Math.floor(Date.now()/1000),1),86400))}
   // The secondary limit may carry no header at all. Reading it as a denial would pause the connection.
   const text=await readBoundedResponse(response,{limit:16384,signal,failure}).then(bytes=>new TextDecoder().decode(bytes),()=>'')
   return status===429||/rate limit/iu.test(text)?new ComposioFailure('rate_limited',60):failure('permission_denied')
  }
  drop()
  return failure(status===401?'authorization_required':status===404||status===410||status===451?'not_found':status===422?'scope_denied':status>=300&&status<400?'redirect_denied':'provider_failed')
 }
 async user(budget=createGitHubBudget()):Promise<GitHubUser>{
  const user=parse(z.object({id:z.number().int().positive(),login:loginSchema}),await this.#get('/user',budget))
  return {id:String(user.id),login:user.login}
 }
 async repos(pageToken?:string):Promise<{items:{id:string;name:string}[];next:string|null}>{
  const page=Number(parse(z.string().regex(/^[1-9]\d{0,2}$/u),pageToken??'1'))
  const rows=parse(z.array(z.object({full_name:z.string().max(300)})).max(100),await this.#get(`/user/repos?per_page=100&sort=pushed&page=${page}`,createGitHubBudget()))
  return {items:rows.flatMap(row=>repoSchema.safeParse(row.full_name).success?[{id:row.full_name,name:row.full_name}]:[]),next:rows.length===100&&page<10?String(page+1):null}
 }
 /** Ordered by creation: an update during the scan keeps its place. Newest first, so a capped scan keeps recent items. */
 async search(query:string,page:number,budget:GitHubBudget):Promise<GitHubSearch>{
  if(query.length>5000||!Number.isInteger(page)||page<1||page>33)throw failure('scope_denied')
  return parse(searchSchema,await this.#get(`/search/issues?q=${encodeURIComponent(query)}&sort=created&order=desc&per_page=${SEARCH_PAGE}&page=${page}`,budget))
 }
 /**
  * The user's participating notifications since `since` (the previous answer's Last-Modified). GitHub answers 304, at no
  * rate-limit cost, when nothing changed; `interval` is the X-Poll-Interval it asks clients to keep.
  */
 async notifications(since:string|null,budget=createGitHubBudget()):Promise<{changed:false;interval:number}|{changed:true;since:string|null;interval:number;threads:GitHubThread[]}>{
  const answer=await this.#read('/notifications?participating=true&all=false&per_page=50',budget,since?{'if-modified-since':since}:{})
  const interval=Math.min(Math.max(Number(answer.headers.get('x-poll-interval'))||60,60),3600)
  if(answer.notModified)return {changed:false,interval}
  const rows=parse(z.array(threadSchema).max(50),answer.value)
  return {changed:true,since:answer.headers.get('last-modified'),interval,threads:rows.flatMap(row=>repoSchema.safeParse(row.repository.full_name).success?[{reason:row.reason,repo:row.repository.full_name,updated_at:row.updated_at}]:[])}
 }
 /** Who assigned or asked whom. Listed oldest first, so a long history is read at its start and at its end. */
 async events(repo:string,number:number,budget:GitHubBudget):Promise<GitHubEvent[]>{
  const path=`/repos/${parse(repoSchema,repo)}/issues/${parse(z.number().int().positive(),number)}/events?per_page=100&page=`,rows=(value:unknown)=>parse(z.array(eventSchema).max(100),value)
  const first=await this.#read(path+1,budget),events=rows(first.value)
  for(let page=Math.max(2,first.last-1);page<=first.last;page++)events.push(...rows(await this.#get(path+page,budget)))
  return events
 }
 /** Comments are listed oldest first, so the latest ones sit on the last page, topped up from the one before it. */
 async comments(repo:string,number:number,total:number,budget:GitHubBudget):Promise<GitHubComment[]>{
  const path=`/repos/${parse(repoSchema,repo)}/issues/${parse(z.number().int().positive(),number)}/comments?per_page=20&page=`
  const read=async(page:number)=>parse(z.array(commentSchema).max(20),await this.#get(path+page,budget))
  const last=Math.ceil(total/20);if(last<1)return []
  const tail=await read(last)
  return last>1&&tail.length<20?[...await read(last-1),...tail].slice(-20):tail
 }
}
export type GitHubReader=Pick<GitHubClient,'user'|'repos'|'search'|'comments'|'events'>&Partial<Pick<GitHubClient,'notifications'>>
