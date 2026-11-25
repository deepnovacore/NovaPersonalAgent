import {createHash} from 'node:crypto'
import {z} from 'zod'
import type {JsonValue} from '../../core/events.js'
import type {ImMetadata} from '../../memory/provenance.js'
import {canonicalJson} from '../../text/canonical-json.js'
import {ComposioFailure} from '../composio/client.js'
import {createGitHubBudget,repoSchema,SEARCH_PAGE,type GitHubBudget,type GitHubReader,type GitHubComment,type GitHubIssue,type GitHubUser} from './client.js'

const DAY=86400000
/** Kept equal to the backfill limit: an older item would expire the moment it was stored. */
const RETENTION_DAYS=30
const MAX_PAGES=10
const MAX_TEXT=20000
export const githubSelectionSchema=z.object({kind:z.literal('github'),repos:z.array(repoSchema).max(50),pastDays:z.number().int().min(1).max(RETENTION_DAYS)}).strict()
/** `captureAfter` is written by the host when processing is allowed, never by the settings page. */
export const githubScopeSchema=githubSelectionSchema.extend({captureAfter:z.iso.datetime()}).strict()
export type GitHubScope=z.infer<typeof githubScopeSchema>
const cursorSchema=z.object({query:z.number().int().min(0).max(4),page:z.number().int().min(1).max(MAX_PAGES),total:z.number().int().nonnegative().nullable(),limited:z.boolean()}).strict()
export type GitHubCursor=z.infer<typeof cursorSchema>
export interface GitHubObject {key:string;semanticHash:string;metadata:Record<string,JsonValue>;text:string;locator:string;observedAt:string;retentionUntil:string;kind:'im';status:'current';im:ImMetadata}
export interface GitHubPage {objects:GitHubObject[];continuation:GitHubCursor|null;checkpoint:null;complete:boolean;snapshot:boolean;scanLimited:boolean}
export type GitHubReason='review'|'mention'|'involved'
const hash=(s:string)=>createHash('sha256').update(s).digest('hex')
/**
 * Issues and pull requests are queried apart (some token types reject a mixed search), and the queries of each kind do
 * not overlap, so one scan never reads an item under two reasons. The broadest runs first: an item that gains a reason
 * during the scan is then read again under it rather than missed.
 */
export function githubQueries(login:string):{query:string;reason:GitHubReason}[]{
 return [
  {query:`is:issue involves:${login} -mentions:${login}`,reason:'involved'},
  {query:`is:pr involves:${login} -mentions:${login} -review-requested:${login}`,reason:'involved'},
  {query:`is:issue mentions:${login}`,reason:'mention'},
  {query:`is:pr mentions:${login} -review-requested:${login}`,reason:'mention'},
  {query:`is:pr review-requested:${login}`,reason:'review'},
 ]
}
const mentions=(body:string|null|undefined,login:string)=>new RegExp(`(?<![A-Za-z0-9_-])@${login}(?![A-Za-z0-9_-])`,'iu').test(body??'')
/** A request I made myself does not address me: assigning myself, or writing my own name, is not someone asking. */
export function addressesMe(issue:GitHubIssue,reason:GitHubReason,comments:readonly GitHubComment[],me:GitHubUser):boolean{
 if(issue.state!=='open')return false
 const id=Number(me.id)
 if(reason==='review')return true
 if(issue.user?.id!==id)return reason==='mention'||(issue.assignees??[]).some(person=>person?.id===id)
 return comments.some(comment=>comment.user?.id!==id&&mentions(comment.body,me.login))
}
/** Read comments only where they can matter; the rest of an involved item is its own title and body. */
const wantsComments=(issue:GitHubIssue,reason:GitHubReason,me:GitHubUser)=>issue.state==='open'&&issue.comments>0&&(reason!=='involved'||(issue.user?.id!==Number(me.id)&&(issue.assignees??[]).some(person=>person?.id===Number(me.id))))
const clip=(value:string,max:number)=>value.length>max?value.slice(0,max).replace(/[\uD800-\uDBFF]$/u,'')+'\n[正文已截断]':value

export function normalizeGitHubIssue(issue:GitHubIssue,repo:string,reason:GitHubReason,comments:readonly GitHubComment[],me:GitHubUser,captureAfter:string):GitHubObject{
 const pr=!!issue.pull_request,state=issue.state==='open'?issue.draft?'draft':'open':issue.pull_request?.merged_at?'merged':'closed'
 const direct=addressesMe(issue,reason,comments,me),id=`${repo}#${issue.number}`
 const url=`https://github.com/${repo}/${pr?'pull':'issues'}/${issue.number}`
 const assignees=(issue.assignees??[]).flatMap(person=>person?[person.login]:[])
 const head=[`${pr?'Pull request':'Issue'} ${id} [${state}] ${issue.title}`,`Author: ${issue.user?.login??'ghost'}`,...(assignees.length?[`Assignees: ${assignees.join(', ')}`]:[]),...(direct&&reason==='review'?[`Review requested: ${me.login}`]:[])]
 // Comments are dropped oldest first when the item is long, because the newest one is what asks for something.
 const shown:string[]=[];let room=MAX_TEXT-head.join('\n').length-8100
 for(const comment of [...comments].reverse()){const line=`[${comment.created_at}] ${comment.user?.login??'ghost'}: ${clip(comment.body??'',4000)}`;if(line.length>room)break;room-=line.length+1;shown.unshift(line)}
 const text=[...head,...(issue.body?[clip(issue.body,8000)]:[]),...(shown.length?['Comments:',...shown]:[])].join('\n')
 // Whoever spoke last is who addresses me; my own pull request with a colleague's question is that colleague's message.
 const asker=(direct?[...comments].reverse().find(comment=>comment.user&&comment.user.id!==Number(me.id))?.user:null)??issue.user
 const mention=direct?'direct' as const:'none' as const,auto=direct&&Date.parse(issue.updated_at)>=Date.parse(captureAfter)
 const im:ImMetadata={sender_type:asker?.type==='Bot'?'app':'user',sender_id:String(asker?.id??'ghost'),sender_name:(asker?.login??'ghost').slice(0,120),account_id:me.id,recipient_id:me.id,provider:'github',message_id:issue.node_id,chat_id:id,source_url:url,mention,auto_capture:auto}
 return {key:hash('github:'+issue.node_id),
  // The time is part of the hash so that a newer update renews retention even when the text did not change.
  semanticHash:hash(canonicalJson({text,at:issue.updated_at,im:im as Record<string,JsonValue>})),
  metadata:{remote_id:issue.node_id,repo,number:issue.number,type:pr?'pull_request':'issue',state,reason},
  text,locator:url,observedAt:new Date(issue.updated_at).toISOString(),retentionUntil:new Date(Date.parse(issue.updated_at)+RETENTION_DAYS*DAY).toISOString(),kind:'im',status:'current',im}
}
async function readComments(client:GitHubReader,repo:string,issue:GitHubIssue,budget:GitHubBudget):Promise<GitHubComment[]>{
 // One unreadable conversation (deleted, or an organisation that has not approved this token) must not stop the scan.
 return client.comments(repo,issue.number,issue.comments,budget).catch((error:unknown)=>{if(error instanceof ComposioFailure&&['not_found','permission_denied'].includes(error.code))return [];throw error})
}
export async function githubPage(client:GitHubReader,scope:GitHubScope,accountId:string,cursor:unknown,anchor:number,signal:AbortSignal):Promise<GitHubPage>{
 const at=cursor===null?{query:0,page:1,total:null,limited:false}:cursorSchema.parse(cursor),budget=createGitHubBudget(signal),me=await client.user(budget)
 if(me.id!==accountId)throw new ComposioFailure('identity_mismatch')
 const queries=githubQueries(me.login),current=queries[at.query]!,since=new Date(anchor-scope.pastDays*DAY).toISOString().slice(0,19)+'Z'
 const found=await client.search(`${current.query} updated:>=${since}`,at.page,budget)
 const total=at.total??found.total_count,more=found.items.length===SEARCH_PAGE&&at.page*SEARCH_PAGE<found.total_count,capped=more&&at.page===MAX_PAGES
 // Anything short of a whole, steady result set may be missing items, and a missing item must not read as a removed one.
 const limited=at.limited||capped||found.incomplete_results||total!==found.total_count||(!more&&(at.page-1)*SEARCH_PAGE+found.items.length<found.total_count)
 const wanted=new Set(scope.repos.map(repo=>repo.toLowerCase())),prefix='https://api.github.com/repos/'
 const items=found.items.flatMap(issue=>{
  const repo=repoSchema.safeParse(issue.repository_url.startsWith(prefix)?issue.repository_url.slice(prefix.length):'')
  if(!repo.success)throw new ComposioFailure('invalid_contract')
  return wanted.size&&!wanted.has(repo.data.toLowerCase())?[]:[{issue,repo:repo.data}]
 })
 const objects:GitHubObject[]=new Array<GitHubObject>(items.length);let next=0
 await Promise.all(Array.from({length:Math.min(5,items.length)},async()=>{
  while(next<items.length){
   const index=next++,{issue,repo}=items[index]!
   const comments=wantsComments(issue,current.reason,me)?await readComments(client,repo,issue,budget):[]
   objects[index]=normalizeGitHubIssue(issue,repo,current.reason,comments,me,scope.captureAfter)
  }
 }))
 const turn=more&&!capped?{query:at.query,page:at.page+1,total,limited}:at.query+1<queries.length?{query:at.query+1,page:1,total:null,limited}:null
 return {objects,continuation:turn,checkpoint:null,complete:turn===null,snapshot:!limited,scanLimited:limited}
}
