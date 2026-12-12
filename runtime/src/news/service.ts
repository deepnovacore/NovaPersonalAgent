import {z} from 'zod'
import {newsArticleSchema} from '../personal-agent/life.js'
import {BoundedJsonStore} from '../storage/bounded-json.js'
import {NEWS_MAX_AGE_MS} from '../personal-agent/contracts.js'
import {NEWS_SOURCES,newsLanguage,digest,fetchFeed,type Article,type NewsSource} from './feeds.js'
import {articleExcerpt,readArticleText} from './article-text.js'
import {newsRankFailure,scoreSchema,validateScores,type NewsRanker,type Score} from './ranking.js'
const interest=z.object({id:z.string(),text:z.string().min(1).max(100),weight:z.number().min(0).max(2),seeded:z.boolean().optional(),seeded_at:z.string().optional()})
const article=z.object({id:z.string(),source_id:z.string(),title:z.string().max(300),summary:z.string().max(1500),url:z.string().url(),published_at:z.string().nullable(),first_seen:z.string(),content_hash:z.string(),read:z.boolean(),saved:z.boolean(),ranking:scoreSchema.extend({profile_version:z.number(),ready_at:z.string()}).nullable(),/** The profile version for which the article page was read to judge a thin excerpt again. */body_checked:z.number().optional()})
const schema=z.object({version:z.literal(1),profile_version:z.number(),enabled:z.boolean(),explore:z.boolean(),interests:z.array(interest).max(8),/** Mined interests may rank the page (authorized), never personal facts or push authorization. */interests_seeded:z.boolean().default(false),blocked:z.array(z.string()).max(20),items:z.array(article).max(500),sources:z.array(z.object({id:z.string(),last_attempt:z.string().nullable(),last_success:z.string().nullable(),error:z.string().nullable(),count:z.number()})),rank_error:z.string().nullable()})
type State=z.infer<typeof schema>
export interface NewsOptions {path:string;language?:string;sources?:NewsSource[];rank?:NewsRanker;/** Consulted per batch: the ranker to use when [rank] is missing or fails; undefined while the user does not allow one. */rankFallback?:()=>NewsRanker|undefined;/** Reads an article page as text (tests inject one). */articleText?:(url:string,signal:AbortSignal)=>Promise<string>;fetcher?:typeof fetch;changed?:()=>void;/** Called after refresh and each saved ranking batch so the host can reconsider cached push candidates. */ranked?:()=>void;now?:()=>Date;/** Delay before the first automatic refresh after open, so launch work goes first; null turns automatic refresh off. */firstRefreshMs?:number|null;/** S7: false while another device of the synced Space fetches the news. */allowed?:()=>boolean}
/** A push interrupts the user, so it needs a clearly strong match and news that is still news. */
const PUSH_MIN_STRENGTH=0.85,PUSH_MAX_AGE_MS=NEWS_MAX_AGE_MS,PRIMARY_RETRY_MS=15*60*1000,BODY_CHECKS_PER_REFRESH=6
/** What is ranked against: the interests' identities, not their mined timestamps or weights. */
const interestIds=(state:{interests:{id:string}[]})=>state.interests.map(i=>i.id).join('\n')
/** A ranking failure with its reason code, reported as `rank_error`. */
class NewsRankError extends Error{constructor(readonly code:string){super(code)}}
// ponytail: bounded 500-article cache; add indexed storage only if this measured ceiling grows.
export class NewsService{
 #store:BoundedJsonStore<State>;#state:State;#opened=false;#abort=new AbortController();#timer:ReturnType<typeof setInterval>|undefined;#first:ReturnType<typeof setTimeout>|undefined;#run:Promise<void>|undefined;#rerun=false;#tail:Promise<unknown>=Promise.resolve();#sources:NewsSource[];#primaryDown:{reason:string;until:number}|null=null;#generation=0
 constructor(readonly options:NewsOptions){this.#store=new BoundedJsonStore(options.path,schema);this.#sources=(options.sources??NEWS_SOURCES).filter(s=>(s.language??'en')===newsLanguage(options.language??'en'));this.#state={version:1,profile_version:0,enabled:true,explore:true,interests:[],interests_seeded:false,blocked:[],items:[],sources:this.#sources.map(s=>({id:s.id,last_attempt:null,last_success:null,error:null,count:0})),rank_error:null}}
 #now(){return this.options.now?.()??new Date()}
 #serial<T>(fn:()=>Promise<T>):Promise<T>{const run=this.#tail.then(fn);this.#tail=run.catch(()=>{/* optional cleanup/observer */});return run}
 async #save(next:State){const prev=this.#state
  // profile_version may return to an earlier value (withdrawn mined interests reset it), so rounds in flight fence on this instead.
  if(next.profile_version!==prev.profile_version||next.enabled!==prev.enabled||interestIds(next)!==interestIds(prev))this.#generation++
  // Withdrawing mined interests lowers the version, which later counts up again: scores (and page checks) made for the
  // versions given up must not come back as current for whatever interests reuse them.
  if(next.profile_version<prev.profile_version)for(const row of next.items){if((row.ranking?.profile_version??-1)>next.profile_version)row.ranking=null;if((row.body_checked??-1)>next.profile_version)row.body_checked=undefined}
  await this.#store.write(next);this.#state=next;this.options.changed?.()}
 async open(){if(this.#opened)return;this.#state=await this.#store.read(this.#state)
  // News is on by default; a never-configured file that says off is the old default, while any explicit choice advanced profile_version.
  if(this.#state.profile_version===0&&!this.#state.enabled)this.#state={...this.#state,enabled:true}
  // Scores above the current version belong to versions given up (a cache from before #save cleared them on the way down).
  for(const row of this.#state.items){if((row.ranking?.profile_version??-1)>this.#state.profile_version)row.ranking=null;if((row.body_checked??-1)>this.#state.profile_version)row.body_checked=undefined}
  this.#state.interests=this.#state.interests.map(i=>({...i,seeded:i.seeded??this.#state.interests_seeded}));this.#opened=true;this.#abort=new AbortController();const delay=this.options.firstRefreshMs===undefined?20_000:this.options.firstRefreshMs;if(delay===null)return
  const tick=()=>{if(this.options.allowed?.()===false)return;void this.refresh().catch(()=>{/* optional cleanup/observer */})}
  this.#first=setTimeout(()=>{this.#first=undefined;tick()},delay);this.#first.unref();this.#timer=setInterval(tick,15*60*1000);this.#timer.unref()}
 /** Refreshes now unless the first automatic refresh is still pending, which will read the same state. */
 refreshSoon():Promise<void>{return this.#first||this.options.allowed?.()===false?Promise.resolve():this.refresh()}
 async close(){this.#opened=false;clearTimeout(this.#first);this.#first=undefined;clearInterval(this.#timer);this.#abort.abort();await this.#run?.catch(()=>{/* optional cleanup/observer */});await this.#tail}
 async configure(raw:unknown){const value=z.object({enabled:z.boolean(),interests:z.array(z.string().trim().min(1).max(100)).max(8),explore:z.boolean(),expected_version:z.number().int().optional(),/** The compact interests row resubmits the mined interests it displayed; true keeps those mined (still out of push) and confirms only added words. Settings saves omit it: submitting confirms. */keep_mined:z.boolean().optional()}).strict().parse(raw)
  return this.#serial(async()=>{if(value.expected_version!==undefined&&value.expected_version!==this.#state.profile_version)throw Error('version_conflict');const next=structuredClone(this.#state);const texts=[...new Set(value.interests)];const interests=texts.map(text=>({id:digest(text).slice(0,16),text,weight:next.interests.find(i=>i.text===text)?.weight??1,seeded:value.keep_mined===true&&next.interests.find(i=>i.text===text)?.seeded===true}))
   if(next.interests.some(i=>i.seeded)||next.profile_version===0||value.enabled!==next.enabled||value.explore!==next.explore||JSON.stringify(interests.map(i=>i.text).sort())!==JSON.stringify(next.interests.map(i=>i.text).sort()))next.profile_version++
   Object.assign(next,{enabled:value.enabled,explore:value.explore,interests,interests_seeded:interests.length>0&&interests.every(i=>i.seeded)});await this.#save(next)
  })
 }
 /** Merge mined cues without evicting confirmed interests; newer, heavier mined cues win the remaining slots. */
 seedInterests(raw:readonly string[]):Promise<boolean>{
  const texts=[...new Set(raw.map(text=>text.trim()).filter(text=>text.length>0&&text.length<=100))].slice(0,8)
  return this.#serial(async()=>{if(!texts.length||!this.#state.enabled)return false
   const s=this.#state,confirmed=s.interests.filter(i=>!i.seeded),mined=structuredClone(s.interests.filter(i=>i.seeded)),at=this.#now().toISOString()
   for(const text of texts){if(confirmed.some(i=>i.text===text))continue;const old=mined.find(i=>i.text===text);if(old)old.seeded_at=at;else mined.push({id:digest(text).slice(0,16),text,weight:1,seeded:true,seeded_at:at})}
   mined.sort((a,b)=>(b.seeded_at??'').localeCompare(a.seeded_at??'')||b.weight-a.weight||(texts.includes(a.text)?texts.indexOf(a.text):8)-(texts.includes(b.text)?texts.indexOf(b.text):8)||a.id.localeCompare(b.id))
   const interests=[...confirmed,...mined.slice(0,8-confirmed.length)]
   if(JSON.stringify(interests)===JSON.stringify(s.interests))return false
   const changed=JSON.stringify(interests.map(i=>i.text).sort())!==JSON.stringify(s.interests.map(i=>i.text).sort())
   await this.#save({...structuredClone(s),profile_version:s.profile_version+(changed?1:0),interests,interests_seeded:!confirmed.length});return changed})
 }
 /** Withdraw only mined cues; confirmed interests remain the user's own. */
 clearSeededInterests():Promise<boolean>{
  return this.#serial(async()=>{if(!this.#state.interests.some(i=>i.seeded))return false
   const interests=this.#state.interests.filter(i=>!i.seeded)
   await this.#save({...structuredClone(this.#state),profile_version:interests.length||!this.#state.enabled?this.#state.profile_version+1:0,interests,interests_seeded:false});return true})
 }
 async action(raw:unknown){const p=z.discriminatedUnion('action',[
  z.object({action:z.enum(['read','save']),id:z.string(),value:z.boolean()}).strict(),
  z.object({action:z.literal('weight'),interest_id:z.string(),value:z.number().min(0).max(2)}).strict(),
  z.object({action:z.literal('block'),source_id:z.string(),value:z.boolean()}).strict(),
 ]).parse(raw)
  return this.#serial(async()=>{const next=structuredClone(this.#state)
   if(p.action==='weight'){const i=next.interests.find(i=>i.id===p.interest_id);if(!i)throw Error('interest_not_found');i.weight=p.value}
   else if(p.action==='block'){if(!this.#sources.some(s=>s.id===p.source_id))throw Error('source_not_found');next.blocked=next.blocked.filter(id=>id!==p.source_id);if(p.value)next.blocked.push(p.source_id)}
   else{const row=next.items.find(i=>i.id===p.id);if(!row)throw Error('article_not_found');if(p.action==='save'&&p.value&&!row.saved&&next.items.filter(i=>i.saved).length>=100)throw Error('saved_limit_100');row[p.action==='save'?'saved':'read']=p.value}
   await this.#save(next)
  })
 }
 /** Resolve only a user-selected cached article; this method never records personal facts. */
 conversionInput(raw:unknown){
  const p=z.object({id:z.string(),content_hash:z.string(),kind:z.enum(['idea','todo','goal']),title:z.string().trim().min(1).max(200),note:z.string().max(4000).default('')}).strict().parse(raw)
  const row=this.#state.items.find(item=>item.id===p.id&&this.#sources.some(source=>source.id===item.source_id));if(!row)throw Error('article_not_found')
  if(row.content_hash!==p.content_hash)throw Error('article_changed')
  return {op:'from_news' as const,kind:p.kind,title:p.title,note:p.note,article:newsArticleSchema.parse({article_id:row.id,source_id:row.source_id,url:row.url,content_hash:row.content_hash,title:row.title,summary:row.summary,published_at:row.published_at})}
 }
 snapshot(){const s=this.#state,now=this.#now().getTime();const visible=s.items.filter(a=>this.#sources.some(source=>source.id===a.source_id)&&!s.blocked.includes(a.source_id));const weight=(a:typeof s.items[number])=>a.ranking?.profile_version===s.profile_version?Math.max(0,...a.ranking.matches.map(m=>m.score*(a.ranking?.judgment?.substance==='promotional'?0.5:a.ranking?.judgment?.substance==='thin'?0.85:1)*(s.interests.find(i=>i.id===m.interest_id)?.weight??0))):0
  const fresh=visible.filter(a=>now-Date.parse(a.published_at??a.first_seen)<7*86400000)
  const ready=fresh.filter(a=>a.ranking?.profile_version===s.profile_version);const fallback=ready.length===0
  const newest=(a:typeof s.items[number],b:typeof a)=>Date.parse(b.published_at??b.first_seen)-Date.parse(a.published_at??a.first_seen)||a.id.localeCompare(b.id)
  const ranked=fresh.filter(a=>weight(a)>0).sort((a,b)=>(weight(b)/(1+Math.max(0,now-Date.parse(b.published_at??b.first_seen))/86400000))-(weight(a)/(1+Math.max(0,now-Date.parse(a.published_at??a.first_seen))/86400000))||newest(a,b))
  const selected:typeof ranked=[],counts=new Map<string,number>(),exploration=new Set<string>()
  const available=new Set(fresh.map(a=>a.source_id)).size,cap=Math.max(2,Math.min(5,Math.ceil(12/Math.max(1,available))))
  const add=(a:typeof ranked[number])=>{if(selected.some(row=>row.id===a.id)||(counts.get(a.source_id)??0)>=cap)return false;selected.push(a);counts.set(a.source_id,(counts.get(a.source_id)??0)+1);return true}
  const exploreSlots=s.explore&&!fallback?2:0
  for(const a of ranked){if(selected.length>=12-exploreSlots)break;add(a)}
  // Fresh unmatched articles fill even a weakly personalised page. Round-robin keeps the fill source-diverse.
  const queues=this.#sources.map(source=>fresh.filter(a=>a.source_id===source.id&&weight(a)===0).sort(newest)).filter(q=>q.length).sort((a,b)=>newest(a[0]!,b[0]!))
  while(selected.length<12&&queues.some(q=>q.length))for(const q of queues){const a=q.shift();if(a&&selected.length<12&&add(a)&&exploration.size<exploreSlots)exploration.add(a.id)}
  for(const a of ranked){if(selected.length>=12)break;add(a)}
  const map=(a:typeof s.items[number])=>({...a,summary:a.summary.slice(0,700),ranking:a.ranking?.profile_version===s.profile_version?a.ranking:null,exploration:exploration.has(a.id)})
  return {enabled:s.enabled,explore:s.explore,interests:structuredClone(s.interests),interests_seeded:s.interests_seeded,profile_version:s.profile_version,refreshing:!!this.#run,mode:fallback?'timeline':'personalized',rank_error:s.rank_error,pending:fresh.filter(a=>a.ranking?.profile_version!==s.profile_version).length,total:visible.length,items:selected.map(map),saved:s.items.filter(a=>a.saved&&this.#sources.some(source=>source.id===a.source_id)).map(map),sources:this.#sources.map(source=>({...source,...s.sources.find(s=>s.id===source.id),blocked:s.blocked.includes(source.id)}))}
 }
 /** Articles strong enough to interrupt the user for: confirmed interests only, fresh, concrete, best first. */
 pushCandidates(){
  const s=this.#state,now=this.#now().getTime()
  return s.items.filter(a=>this.#pushEligibility(a)==='eligible'&&now-Date.parse(a.published_at??a.first_seen)<PUSH_MAX_AGE_MS)
   .sort((a,b)=>this.#pushStrength(b)-this.#pushStrength(a)).map(a=>({...a,summary:a.summary.slice(0,700)}))
 }
 pushEligibility(articleId:string):'eligible'|'pending'|'ineligible'{return this.#pushEligibility(this.#state.items.find(a=>a.id===articleId))}
 #pushStrength(a:State['items'][number]){return Math.max(0,...(a.ranking?.matches??[]).map(m=>m.score*Math.min(1,this.#state.interests.find(i=>i.id===m.interest_id&&!i.seeded)?.weight??0)))}
 #pushEligibility(a:State['items'][number]|undefined):'eligible'|'pending'|'ineligible'{
  const s=this.#state
  if(!a||!s.enabled||s.interests_seeded||!s.interests.length||!this.#sources.some(source=>source.id===a.source_id)||s.blocked.includes(a.source_id))return 'ineligible'
  if(a.ranking?.profile_version!==s.profile_version)return 'pending'
  return (a.ranking.judgment===undefined||a.ranking.judgment.substance==='concrete')&&this.#pushStrength(a)>=PUSH_MIN_STRENGTH?'eligible':'ineligible'
 }
 refresh():Promise<void>{if(this.#run){this.#rerun=true;return this.#run}if(!this.#opened||!this.#state.enabled)return Promise.resolve()
  const run=(async()=>{do{this.#rerun=false;await this.#refresh();try{this.options.ranked?.()}catch{/* optional host hook; refresh itself succeeded */}}while(this.#rerun&&this.#opened&&this.#state.enabled)})();this.#run=run;this.options.changed?.();void run.finally(()=>{this.#run=undefined;this.options.changed?.()}).catch(()=>{/* optional cleanup/observer */});return run
 }
 async #refresh(){const signal=this.#abort.signal
  for(const source of this.#sources){if(signal.aborted||!this.#state.enabled)return;if(this.#state.blocked.includes(source.id))continue
   let articles:Article[]=[],error:string|null=null
   try{articles=await fetchFeed(source,AbortSignal.any([signal,AbortSignal.timeout(15000)]),this.options.fetcher,this.#now())}catch(e){error=e instanceof Error&&/^(invalid_feed|feed_|source_http_|empty_feed)/u.test(e.message)?e.message.slice(0,80):'source_unavailable'}
   if(signal.aborted)return
   await this.#serial(async()=>{const next=structuredClone(this.#state);if(!next.enabled||next.blocked.includes(source.id))return
    const status=next.sources.find(s=>s.id===source.id)??{id:source.id,last_attempt:null,last_success:null,error:null,count:0};if(!next.sources.includes(status))next.sources.push(status)
    status.last_attempt=this.#now().toISOString();status.error=error;status.count=articles.length;if(!error)status.last_success=status.last_attempt
    for(const a of articles){const old=next.items.find(i=>i.id===a.id);if(old){if(old.content_hash!==a.content_hash)Object.assign(old,a,{first_seen:old.first_seen,ranking:null,body_checked:undefined})}else next.items.push({...a,read:false,saved:false,ranking:null})}
    const saved=next.items.filter(a=>a.saved),other=next.items.filter(a=>!a.saved).sort((a,b)=>b.first_seen.localeCompare(a.first_seen));next.items=[...saved,...other.slice(0,500-saved.length)];await this.#save(next)
   })
  }
  if(signal.aborted||!this.#state.enabled)return
  // The user authorizes mined cues for page ranking (public excerpts + interests go to the provider), not for facts or push.
  if(!this.#state.interests.length){if(this.#state.rank_error)await this.#serial(()=>this.#save({...this.#state,rank_error:null}));return}
  if(!this.options.rank&&!this.options.rankFallback?.()){await this.#serial(()=>this.#save({...this.#state,rank_error:'not_configured'}));return}
  // Round-robin by source bounds cost without a semantic keyword prefilter.
  const version=this.#state.profile_version,interests=structuredClone(this.#state.interests)
  const queues=this.#sources.filter(s=>!this.#state.blocked.includes(s.id)).map(s=>this.#state.items.filter(a=>a.source_id===s.id&&a.ranking?.profile_version!==version&&this.#now().getTime()-Date.parse(a.published_at??a.first_seen)<7*86400000).sort((a,b)=>b.first_seen.localeCompare(a.first_seen)))
  const limit=Math.min(96,Math.max(24,queues.length*4)),quota=Math.ceil(limit/Math.max(1,queues.length))
  const batch:Article[]=[];for(let round=0;round<quota&&batch.length<limit;round++)for(const q of queues){const a=q.shift();if(a&&batch.length<limit)batch.push(a)}
  // A batch whose answer is unusable is skipped and retried next refresh; a provider failure stops the round. Ranking is
  // reported unavailable only when no batch of the round succeeded, and only for the profile it ran for.
  const generation=this.#generation,current=()=>this.#opened&&this.#state.enabled&&this.#state.profile_version===version&&this.#generation===generation
  let ranked=false,failure:string|null=null
  try{
   for(let start=0;batch.length&&start<batch.length;start+=8){if(signal.aborted||!current())return
    // Sources blocked since the batch was drawn are left out of every later request.
    const part=batch.slice(start,start+8).filter(a=>!this.#state.blocked.includes(a.source_id));if(!part.length)continue
    let scores:Score[]|null
    try{scores=await this.#rank(interests,part,signal,current)}catch(error){if(signal.aborted)throw error;failure=error instanceof NewsRankError?error.code:newsRankFailure(error);if(failure==='invalid_response')continue;break}
    if(!scores)return
    ranked=true
    await this.#serial(async()=>{if(!current())return;const next=structuredClone(this.#state)
     for(const score of scores){const row=next.items.find(a=>a.id===score.id);if(row&&row.content_hash===part.find(a=>a.id===score.id)?.content_hash)row.ranking={...score,profile_version:version,ready_at:this.#now().toISOString()}}
     next.rank_error=null;await this.#save(next)
    })
    try{this.options.ranked?.()}catch{/* optional host hook; ranking itself succeeded */}
   }
  }catch(error){if(!signal.aborted)failure=error instanceof NewsRankError?error.code:newsRankFailure(error)}
  const code=failure
  if(!ranked&&code&&!signal.aborted)await this.#serial(async()=>{if(current())await this.#save({...this.#state,rank_error:code})})
  // Pages are read only while ranking works: a provider failure would only spend them.
  if(!signal.aborted&&current()&&(failure===null||failure==='invalid_response'))await this.#recheckThin(interests,version,signal,current)
 }
 /**
  * Feeds often carry a one-line teaser, so a strong match for a confirmed interest can be judged thin for lack of text.
  * Those few (the ones a push would need) are read once from the article page and judged again from its opening.
  * The page text is used only for that judgment and is not kept.
  */
 async #recheckThin(interests:State['interests'],version:number,signal:AbortSignal,current:()=>boolean){
  const now=this.#now().getTime()
  const listed=(a:State['items'][number])=>this.#sources.some(source=>source.id===a.source_id)&&!this.#state.blocked.includes(a.source_id)
  const thin=this.#state.items.filter(a=>listed(a)&&a.body_checked!==version&&a.ranking?.profile_version===version&&a.ranking.judgment?.substance==='thin'&&this.#pushStrength(a)>=PUSH_MIN_STRENGTH&&now-Date.parse(a.published_at??a.first_seen)<PUSH_MAX_AGE_MS)
   .sort((a,b)=>this.#pushStrength(b)-this.#pushStrength(a)).slice(0,BODY_CHECKS_PER_REFRESH)
  for(const article of thin){if(signal.aborted||!current())return
   const live=this.#state.items.find(a=>a.id===article.id);if(!live||!listed(live)||live.content_hash!==article.content_hash)continue
   let body:string|null=null,scores:Score[]|null=null
   try{body=articleExcerpt(await (this.options.articleText??readArticleText)(article.url,AbortSignal.any([signal,AbortSignal.timeout(15000)])),article.title)}catch{/* the article stays judged by its excerpt */}
   if(signal.aborted||!current())return
   // The source may have been blocked, or the article changed, while its page loaded.
   const still=this.#state.items.find(a=>a.id===article.id);if(!still||!listed(still)||still.content_hash!==article.content_hash)continue
   if(body&&body.length>article.summary.length)try{scores=await this.#rank(interests,[{...article,summary:body}],signal,()=>current()&&!this.#state.blocked.includes(article.source_id))}catch(error){
    if(signal.aborted)return
    // A provider failure leaves the page unchecked for a later refresh and ends this pass.
    if((error instanceof NewsRankError?error.code:newsRankFailure(error))!=='invalid_response')return}
   if(signal.aborted)return
   await this.#serial(async()=>{if(!current())return;const next=structuredClone(this.#state),row=next.items.find(i=>i.id===article.id);if(!row||row.content_hash!==article.content_hash)return
    row.body_checked=version
    // A score without a substance judgment cannot overturn the thin verdict, so it does not replace the ranking.
    const score=scores?.[0];if(score?.judgment)row.ranking={...score,profile_version:version,ready_at:this.#now().toISOString()};await this.#save(next)})
   if(scores)try{this.options.ranked?.()}catch{/* optional host hook */}
  }
 }
 /**
  * Ranks one batch with the primary ranker, or the fallback while the primary is missing or failing. A primary that
  * failed at the provider is skipped for PRIMARY_RETRY_MS. Null when the profile changed or ranking stopped meanwhile.
  */
 async #rank(interests:State['interests'],part:Article[],signal:AbortSignal,current:()=>boolean):Promise<Score[]|null>{
  if(!current())return null
  const primary=this.options.rank,now=this.#now().getTime()
  const call=async(ranker:NewsRanker)=>validateScores(await ranker(interests,part,AbortSignal.any([signal,AbortSignal.timeout(45000)])),interests,part)
  let reason:string|null=null
  if(primary&&this.#primaryDown&&this.#primaryDown.until>now&&this.options.rankFallback?.())reason=this.#primaryDown.reason
  else if(primary){
   try{const scores=await call(primary);this.#primaryDown=null;return scores}
   catch(error){if(signal.aborted)throw error;reason=newsRankFailure(error)
    // An unusable answer still means the provider answered: it ends any pause, and only provider failures start one.
    this.#primaryDown=reason==='invalid_response'?null:{reason,until:now+PRIMARY_RETRY_MS}}
  }
  // Asked only now: while the primary ran, the user may have withdrawn the fallback or changed what is ranked.
  if(!current())return null
  const fallback=this.options.rankFallback?.()
  if(!fallback)throw new NewsRankError(reason??'not_configured')
  // Only Jev judges substance: a fallback answer that claims a judgment is not taken as one.
  try{return (await call(fallback)).map(({judgment:_,...score})=>score)}
  catch(error){if(signal.aborted)throw error;throw new NewsRankError(moreActionable(reason,newsRankFailure(error)))}
 }
}
/** Of two failures, the one the user can act on: a rejected key or an empty balance before a transient outage. */
const ACTIONABLE=['key_rejected','quota_exhausted','rate_limited','provider_unavailable','not_configured']
function moreActionable(primary:string|null,fallback:string):string{
 // An unusable fallback answer only skips its batch, whatever the primary's state.
 // A fallback that is not set up says nothing about the batch: the primary's own failure stands.
 if(primary!==null&&fallback==='not_configured')return primary
 if(primary===null||primary==='not_configured'||primary==='invalid_response'||fallback==='invalid_response')return fallback
 return ACTIONABLE.indexOf(primary)<=ACTIONABLE.indexOf(fallback)?primary:fallback
}
