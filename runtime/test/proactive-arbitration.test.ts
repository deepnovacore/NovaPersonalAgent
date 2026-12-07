import assert from 'node:assert/strict'
import {test} from 'node:test'
import {arbitrates,arbitrationClass,avoidsConversation,conversing,decideTier,digestGroups,downgradedClasses,dueDigestSlots,feedbackSignals,feedItemClass,releaseCovered,DIGEST_MAX_ITEMS,type ArbitrationConversations} from '../src/personal-agent/arbitration.js'
import {arbitrationSchema,feedItemSchema,proposalSchema,type FeedItem} from '../src/personal-agent/contracts.js'
import {proactiveEnvelopeSchema} from '../src/personal-agent/proactive-envelope.js'

const NOW=new Date('2026-12-06T04:00:00Z'),T=NOW.getTime()
const ago=(ms:number)=>new Date(T-ms).toISOString()
const H=3600_000,D=24*H
let seq=0
function item(over:Partial<FeedItem>={}):FeedItem {
 const id=over.id??`f${++seq}`
 return feedItemSchema.parse({id,kind:'notify',title:'标题'+id,why_now:'原因'+id,evidence_refs:[],memory_refs:[],source:{type:'mail',ref:'m'},suggestion_id:null,task_ref:null,subject_key:'mail:'+id,priority:40,created_at:ago(H),updated_at:ago(H),expires_at:null,user_state:'new',snooze_until:null,lifecycle:'active',delivery:{presented_at:null,notified_at:null,spoken_at:null},...over})
}
const decided=(tier:'now'|'digest'|'feed',at=ago(H),group?:string)=>({tier,reason:'model' as const,decided_at:at,...(group?{group}:{})})
/** Decided, and delivered at `said` (its own message, or the message of its group's member that covered it). */
const spokenAt=(tier:'now'|'digest',said=ago(H),group?:string)=>({...decided(tier,ago(2*H),group),said_at:said})
const none=new Map<string,unknown>()

test('decideTier applies each rule in order',()=>{
 assert.deepEqual(decideTier(item({snooze_until:ago(-H),subject_key:'brief:x',timing:'feed'}),[],none,NOW),{tier:'now',reason:'snooze',decided_at:NOW.toISOString()})
 const checkin=item({goal_checkin:{local_date:'2026-12-06',items:[{goal_id:'g',goal_version:1,text:'练琴',recalled:null}]},timing:'feed'})
 assert.deepEqual([decideTier(checkin,[],none,NOW).tier,decideTier(checkin,[],none,NOW).reason],['now','user_cadence'])
 // user cadence wins over coverage and downgrade
 const said=item({subject_key:'shared',arbitration:spokenAt('now')})
 const cadence=item({subject_key:'shared',goal_checkin:checkin.goal_checkin})
 assert.equal(decideTier(cadence,[said],new Map([[feedItemClass(cadence),{}]]),NOW).reason,'user_cadence')
 // covered by subject or shared evidence once actually said (by its own message or the group member covering it), for 24 hours after it was said
 assert.deepEqual(decideTier(item({subject_key:'shared',timing:'now'}),[said],none,NOW).tier,'feed')
 assert.equal(decideTier(item({subject_key:'shared'}),[said],none,NOW).reason,'covered')
 const carried=item({evidence_refs:['e1','e2'],arbitration:spokenAt('digest',ago(2*H),'digest:k')})
 assert.equal(decideTier(item({evidence_refs:['e2'],timing:'now'}),[carried],none,NOW).reason,'covered')
 assert.equal(decideTier(item({evidence_refs:['e2']}),[item({evidence_refs:['e2'],arbitration:decided('digest')})],none,NOW).reason,'default')
 assert.equal(decideTier(item({subject_key:'shared'}),[item({subject_key:'shared',arbitration:spokenAt('now',ago(25*H))})],none,NOW).reason,'default')
 assert.equal(decideTier(item({subject_key:'shared'}),[item({subject_key:'shared',arbitration:{...decided('now',ago(H)),said_at:ago(23*H)}})],none,NOW).reason,'covered','the window runs from when it was said, not decided')
 assert.equal(decideTier(item({subject_key:'shared'}),[item({subject_key:'shared',lifecycle:'invalidated',arbitration:spokenAt('now')})],none,NOW).reason,'default')
 // claimed is not said: a now item still waiting, one dismissed before delivery, or a group member whose message has not gone out cover nothing
 assert.equal(decideTier(item({subject_key:'shared',timing:'now'}),[item({subject_key:'shared',arbitration:decided('now')})],none,NOW).tier,'now')
 assert.equal(decideTier(item({subject_key:'shared',timing:'now'}),[item({subject_key:'shared',user_state:'dismissed',arbitration:decided('now')})],none,NOW).tier,'now')
 assert.equal(decideTier(item({evidence_refs:['e2'],timing:'now'}),[item({evidence_refs:['e2'],arbitration:decided('digest',ago(H),'digest:k')})],none,NOW).tier,'now')
 // the item never covers itself
 const self=item({subject_key:'self',arbitration:spokenAt('now')})
 assert.equal(decideTier({...self,arbitration:undefined},[self],none,NOW).reason,'default')
 // base tiers
 assert.deepEqual(decideTier(item({subject_key:'news:a',source:{type:'news',ref:'a'},timing:'now'}),[],none,NOW),{tier:'digest',reason:'news_default',decided_at:NOW.toISOString()})
 for(const timing of ['now','digest','feed'] as const)assert.deepEqual([decideTier(item({timing}),[],none,NOW).tier,decideTier(item({timing}),[],none,NOW).reason],[timing,'model'])
 assert.deepEqual([decideTier(item(),[],none,NOW).tier,decideTier(item(),[],none,NOW).reason],['digest','default'])
})
test('decideTier lowers a downgraded class by one tier',()=>{
 const down=new Map([[arbitrationClass('mail','suggestion'),{since:T}]])
 assert.deepEqual([decideTier(item({timing:'now'}),[],down,NOW).tier,decideTier(item({timing:'now'}),[],down,NOW).reason],['digest','feedback_downgrade'])
 assert.deepEqual([decideTier(item(),[],down,NOW).tier,decideTier(item(),[],down,NOW).reason],['feed','feedback_downgrade'])
 assert.deepEqual([decideTier(item({timing:'feed'}),[],down,NOW).tier,decideTier(item({timing:'feed'}),[],down,NOW).reason],['feed','model'])
 assert.equal(decideTier(item({source:{type:'calendar',ref:'c'},timing:'now'}),[],down,NOW).tier,'now')
 assert.equal(arbitrationSchema.safeParse(decideTier(item(),[],down,NOW)).success,true)
})
test('arbitrationClass and arbitrates',()=>{
 assert.equal(arbitrationClass('mail','suggestion'),'mail:suggestion')
 assert.equal(feedItemClass(item({subject_key:'news:1',source:{type:'news',ref:'1'}})),'news:news')
 assert.equal(feedItemClass(item({subject_key:'brief:x',source:{type:'calendar',ref:'c'}})),'calendar:brief')
 assert.equal(arbitrates(item()),true)
 assert.equal(arbitrates(item({kind:'task_result'})),false)
 assert.equal(arbitrates(item({snooze_until:ago(-H)})),false)
 assert.equal(arbitrates(item({priority:100})),false)
 assert.equal(arbitrates(item({schedule_ref:{schedule_id:'s',revision:1,run_id:'r',task_id:'t'}})),false)
})

const msg=(role:'user'|'assistant',created_at:string,extra:Record<string,unknown>={})=>({role,created_at,...extra})
const convs=(items:{id?:string;kind?:string;messages:ReturnType<typeof msg>[]}[],voice_id:string|null=null):ArbitrationConversations=>({voice_id,items:items.map((c,i)=>({id:c.id??`c${i}`,kind:c.kind??'chat',messages:c.messages}))})
test('conversing: voice, pending reply, recent user message; schedule and build do not count',()=>{
 assert.equal(conversing(convs([{messages:[]}]),T),false)
 assert.equal(conversing(convs([{messages:[]}],'chat:main'),T),true)
 assert.equal(conversing(convs([{messages:[msg('user',ago(D),{generation_status:'pending'})]}]),T),true)
 assert.equal(conversing(convs([{messages:[msg('user',ago(D),{generation_status:'interrupted'})]}]),T),false)
 assert.equal(conversing(convs([{messages:[msg('user',ago(119_000))]}]),T),true)
 assert.equal(conversing(convs([{messages:[msg('user',ago(121_000))]}]),T),false)
 // a phone clock running fast: a message stamped in the future is not a conversation in progress
 assert.equal(conversing(convs([{messages:[msg('user',ago(-D))]}]),T),false)
 assert.equal(conversing(convs([{messages:[msg('user',ago(-1000))]}]),T),false)
 assert.equal(conversing(convs([{messages:[msg('user',ago(0))]}]),T),true)
 assert.equal(conversing(convs([{messages:[msg('assistant',ago(1000))]}]),T),false)
 assert.equal(conversing(convs([{kind:'topic',messages:[msg('user',ago(1000))]}]),T),true)
 assert.equal(conversing(convs([{kind:'schedule',messages:[msg('user',ago(1000),{generation_status:'pending'})]},{kind:'build',messages:[msg('user',ago(1000))]}]),T),false)
})
test('avoidsConversation: now waits at most ten minutes, digest and feed wait while talking',()=>{
 assert.equal(avoidsConversation('now',T-60_000,T,false),false)
 assert.equal(avoidsConversation('now',T-60_000,T,true),true)
 assert.equal(avoidsConversation('now',T-11*60_000,T,true),false)
 assert.equal(avoidsConversation('digest',T-5*H,T,true),true)
})

const proactive=(kind:string,type:string,admission='gated')=>({kind,source:{type,id:'x'},admission})
test('feedback signals, downgrade, recovery, 14-day expiry and reset',()=>{
 const cls='mail:suggestion'
 const dislike=(at:number)=>msg('assistant',ago(at),{proactive:proactive('suggestion','mail'),feedback:'dislike'})
 const state=(messages:ReturnType<typeof msg>[],feed:FeedItem[]=[],arbitration_resets:Record<string,string>={})=>({feed,conversations:convs([{id:'chat:main',messages},{id:'other',messages:[dislike(H)]}]),arbitration_resets})
 // two dislikes plus one dismissed arbitrated item: three negatives, newest first
 const dismissed=item({user_state:'dismissed',created_at:ago(5*D),updated_at:ago(3*H),arbitration:{...decided('digest'),dismissed_at:ago(3*H)}})
 const s=feedbackSignals(state([dislike(H),dislike(2*H)],[dismissed,item({user_state:'dismissed',created_at:ago(H)})]),T)
 assert.deepEqual(s.get(cls),[{at:T-H,positive:false},{at:T-2*H,positive:false},{at:T-3*H,positive:false}])
 assert.deepEqual([...downgradedClasses(s,T)],[[cls,{since:T-H}]])
 // two negatives are not enough; ignored: exempt, user, unknown feedback, other conversation
 const noise=[dislike(H),dislike(2*H),msg('assistant',ago(3*H),{proactive:proactive('suggestion','mail','exempt'),feedback:'dislike'}),msg('user',ago(3*H),{feedback:'dislike'}),msg('assistant',ago(3*H),{proactive:proactive('suggestion','mail'),feedback:'meh'})]
 assert.equal(downgradedClasses(feedbackSignals(state(noise),T),T).size,0)
 assert.deepEqual([...feedbackSignals(state(noise),T).keys()],[cls])
 assert.equal(feedbackSignals(state([msg('assistant',ago(H),{proactive:{...proactive('suggestion','mail'),group:'digest:k'},feedback:'dislike'})]),T).get(cls)?.length,1,'a message a digest slot released counts like any other')
 // a dismissal is timed by when it happened (`dismissed_at`), not by when the item was made or last updated (a later withdrawal)
 assert.equal(feedbackSignals(state([],[item({user_state:'dismissed',created_at:ago(15*D),updated_at:ago(60_000),arbitration:{...decided('digest'),dismissed_at:ago(H)}})]),T).get(cls)?.[0]?.at,T-H)
 // a dismissal with no recorded time does not count
 assert.equal(feedbackSignals(state([],[item({user_state:'dismissed',updated_at:ago(H),arbitration:decided('digest')})]),T).size,0)
 // a like given now on an old message counts now (`feedback_at`), and restores
 const oldLike=msg('assistant',ago(10*D),{proactive:proactive('suggestion','mail'),feedback:'like',feedback_at:ago(60_000)})
 assert.deepEqual(feedbackSignals(state([oldLike,dislike(H),dislike(2*H),dislike(3*H)]),T).get(cls)?.[0],{at:T-60_000,positive:true})
 assert.equal(downgradedClasses(feedbackSignals(state([oldLike,dislike(H),dislike(2*H),dislike(3*H)]),T),T).size,0)
 // a newest like restores
 const restored=feedbackSignals(state([msg('assistant',ago(H/2),{proactive:proactive('suggestion','mail'),feedback:'like'}),dislike(H),dislike(2*H),dislike(3*H)]),T)
 assert.equal(downgradedClasses(restored,T).size,0)
 // a like older than three dislikes does not
 assert.equal(downgradedClasses(feedbackSignals(state([dislike(H),dislike(2*H),dislike(3*H),msg('assistant',ago(4*H),{proactive:proactive('suggestion','mail'),feedback:'like'})]),T),T).size,1)
 // 14-day window: the oldest of three ages out
 const aging=state([dislike(H),dislike(2*H),dislike(13*D)])
 assert.equal(downgradedClasses(feedbackSignals(aging,T),T).size,1)
 assert.equal(downgradedClasses(feedbackSignals(aging,T+D+1),T+D+1).size,0)
 assert.equal(downgradedClasses(feedbackSignals(aging,T),T+D+1).size,0)
 // reset drops signals at or before it
 assert.equal(downgradedClasses(feedbackSignals(state([dislike(H),dislike(2*H),dislike(3*H)],[],{[cls]:ago(90*60_000)}),T),T).size,0)
 assert.equal(downgradedClasses(feedbackSignals(state([dislike(H),dislike(2*H),dislike(3*H)],[],{'news:news':ago(0)}),T),T).size,1)
})

const sh={discovery_enabled:true,discovery_interval_minutes:30,timezone:'Asia/Shanghai'}
test('dueDigestSlots: three daily slots in local time, quiet hours, one-hour window, one claim each',()=>{
 // 08:30, 13:30 and 18:30 Shanghai, every day including Sunday, without briefs being enabled
 const at=(iso:string,settings:typeof sh&Record<string,unknown>=sh,claimed:string[]=[])=>dueDigestSlots(settings,new Date(iso),claimed)
 assert.deepEqual(at('2026-12-06T00:30:00Z'),[{slot:'morning',local_date:'2026-12-06',timezone:'Asia/Shanghai',scheduled_at:'2026-12-06T00:30:00.000Z',dedupe_key:'digest:Asia/Shanghai:2026-12-06:morning'}])
 assert.equal(at('2026-12-06T05:30:00Z')[0]?.slot,'afternoon')
 assert.equal(at('2026-12-06T10:30:00Z')[0]?.slot,'evening')
 assert.deepEqual(at('2026-12-06T00:29:00Z'),[])
 // catch-up within one hour, not after
 assert.equal(at('2026-12-06T06:30:00Z')[0]?.scheduled_at,'2026-12-06T05:30:00.000Z')
 assert.deepEqual(at('2026-12-06T06:31:00Z'),[])
 // claimed once
 assert.deepEqual(at('2026-12-06T05:45:00Z',sh,['digest:Asia/Shanghai:2026-12-06:afternoon']),[])
 // custom brief times move morning and evening
 assert.equal(at('2026-12-06T01:00:00Z',{...sh,briefing_outlook_time:'09:00'})[0]?.slot,'morning')
 // another timezone, local date
 assert.equal(at('2026-12-06T21:30:00Z',{...sh,timezone:'America/Los_Angeles'})[0]?.dedupe_key,'digest:America/Los_Angeles:2026-12-06:afternoon')
 // slot inside quiet hours is skipped; catching up into quiet hours sends nothing
 assert.deepEqual(at('2026-12-06T05:30:00Z',{...sh,quiet_start:'13:00',quiet_end:'14:00'}),[])
 assert.deepEqual(at('2026-12-06T00:30:00Z',{...sh,quiet_end:'09:00'}),[])
 assert.deepEqual(at('2026-12-06T10:45:00Z',{...sh,quiet_start:'18:40'}),[])
 // the catch-up window crosses local midnight; the claim keeps the slot's own date
 const late={...sh,quiet_start:'00:00',quiet_end:'00:00',briefing_review_time:'23:45'}
 assert.deepEqual(at('2026-12-06T16:05:00Z',late),[{slot:'evening',local_date:'2026-12-06',timezone:'Asia/Shanghai',scheduled_at:'2026-12-06T15:45:00.000Z',dedupe_key:'digest:Asia/Shanghai:2026-12-06:evening'}])
 assert.deepEqual(at('2026-12-06T16:46:00Z',late),[])
 assert.deepEqual(at('2026-12-06T16:05:00Z',late,['digest:Asia/Shanghai:2026-12-06:evening']),[])
})

test('digestGroups: waiting items, grouped, newest per group, at most five groups',()=>{
 const heads=(feed:FeedItem[],now=T,eligible?:(i:FeedItem)=>boolean)=>digestGroups(feed,now,eligible).map(g=>g[0]!.id)
 assert.deepEqual(digestGroups([],T),[])
 const wait=(over:Partial<FeedItem>={})=>item({arbitration:decided('digest'),...over})
 const ok=wait({created_at:ago(5*H)})
 // snoozed counts by `snooze_until`: opening a snoozed item (`seen`) or a snooze that ended does not put it back into a slot; one already in a group waits no more
 const excluded=[item(),wait({arbitration:decided('digest',ago(H),'digest:k')}),wait({lifecycle:'resolved'}),wait({user_state:'dismissed'}),wait({user_state:'snoozed',snooze_until:ago(-H)}),wait({user_state:'seen',snooze_until:ago(-H)}),wait({user_state:'seen',snooze_until:ago(H)}),wait({expires_at:ago(1)}),item({arbitration:decided('feed')})]
 assert.deepEqual(heads([ok,...excluded]),[ok.id])
 assert.deepEqual(heads([ok,wait({expires_at:ago(-H)})]).length,2)
 // host eligibility callback
 assert.deepEqual(heads([ok],T,()=>false),[])
 // overlapping something already said within 24h drops out
 const spoken=item({subject_key:'s',evidence_refs:['e9'],arbitration:spokenAt('now')})
 assert.deepEqual(heads([spoken,wait({subject_key:'s'}),wait({evidence_refs:['e9']}),ok]),[ok.id])
 assert.equal(heads([item({subject_key:'s',arbitration:spokenAt('now',ago(25*H))}),wait({subject_key:'s'})]).length,1)
 assert.equal(heads([item({subject_key:'s',arbitration:decided('now')}),wait({subject_key:'s'})]).length,1,'a now item not yet said covers nothing')
 // groups: equal subject, and transitive shared evidence; newest of each first
 const a1=wait({subject_key:'a',created_at:ago(4*H)}),a2=wait({subject_key:'a',created_at:ago(2*H)})
 const b1=wait({evidence_refs:['x'],created_at:ago(3*H)}),b2=wait({evidence_refs:['x','y'],created_at:ago(6*H)}),b3=wait({evidence_refs:['y'],created_at:ago(30*60_000)})
 assert.deepEqual(digestGroups([a1,a2,b1,b2,b3,ok],T).map(g=>g.map(i=>i.id)),[[b3.id,b1.id,b2.id],[a2.id,a1.id],[ok.id]])
 // the whole chain is in b3's group: claimed together, nothing of it waits for the next slot
 const feed=[a1,a2,b1,b2,b3,ok].map(i=>structuredClone(i))
 for(const [head,...rest] of digestGroups(feed,T)){head!.arbitration!.group='digest:morning';for(const i of rest)Object.assign(i.arbitration!,{group:'digest:morning',covered_by:head!.id})}
 assert.deepEqual(digestGroups(feed,T+5*H),[],'the second slot finds none of the chain (b1 and b3 share nothing directly)')
 // at most five groups by default, newest first; a caller may ask for more
 const many=Array.from({length:7},(_,i)=>wait({created_at:ago((i+1)*60_000)}))
 assert.equal(DIGEST_MAX_ITEMS,5)
 assert.deepEqual(heads(many),many.slice(0,5).map(i=>i.id))
 assert.equal(digestGroups(many,T,undefined,Infinity).length,7)
})

test('releaseCovered: members follow the message that says them; a message that will not be said lets its group wait again',()=>{
 const g='digest:UTC:2026-12-06:morning'
 const head=(over:Partial<FeedItem>={})=>item({arbitration:decided('digest',ago(H),g),...over})
 const member=(of:FeedItem,over:Partial<FeedItem>={})=>item({arbitration:{...decided('digest',ago(H),g),covered_by:of.id},...over})
 // said: its members are said at the same time, and wait no more
 const said=head({arbitration:{...spokenAt('digest',ago(60_000),g)}}),m1=member(said)
 // still pending: nothing changes
 const pending=head(),m2=member(pending)
 // not to be said (pending says no): it and its members go back to waiting
 const dropped=head(),m3=member(dropped)
 // the head is gone (purged): its members wait again
 const m4=member(item({id:'gone'}))
 // an item said on its own, or never released, is left alone
 const alone=item({arbitration:spokenAt('now')}),free=item({arbitration:decided('digest')})
 const feed=[said,m1,pending,m2,dropped,m3,m4,alone,free].map(i=>structuredClone(i))
 releaseCovered(feed,i=>i.id!==dropped.id)
 const by=(i:FeedItem)=>feed.find(f=>f.id===i.id)!.arbitration!
 assert.equal(by(m1).said_at,said.arbitration!.said_at);assert.equal(by(m1).group,g)
 assert.deepEqual([by(pending).group,by(m2).group,by(m2).covered_by,by(m2).said_at],[g,g,pending.id,undefined])
 for(const i of [dropped,m3,m4])assert.deepEqual([by(i).group,by(i).covered_by,by(i).said_at],[undefined,undefined,undefined])
 assert.deepEqual(by(alone),alone.arbitration);assert.deepEqual(by(free),free.arbitration)
 assert.equal(digestGroups(feed,T).some(group=>group.some(i=>i.id===m3.id)),true,'a released member may be taken by the next slot')
})

test('timing is optional on proposals and feed items; arbitration round-trips',()=>{
 const base={kind:'notify',summary:'s',why_now:'w',evidence_refs:['e'],memory_refs:[]}
 assert.equal(proposalSchema.safeParse(base).success,true)
 assert.equal(proposalSchema.safeParse({...base,timing:'digest'}).success,true)
 assert.equal(proposalSchema.safeParse({...base,timing:'later'}).success,false)
 const withArbitration=item({timing:'now',arbitration:{tier:'digest',reason:'feedback_downgrade',decided_at:NOW.toISOString(),group:'digest:k',covered_by:'f0'}})
 assert.deepEqual(feedItemSchema.parse(withArbitration),withArbitration)
 assert.equal(feedItemSchema.safeParse({...withArbitration,arbitration:{tier:'now',reason:'other',decided_at:NOW.toISOString()}}).success,false)
 for(const bad of [{group:''},{group:'g'.repeat(129)},{covered_by:''},{digest_key:'digest:k'}])assert.equal(arbitrationSchema.safeParse({tier:'digest',reason:'default',decided_at:NOW.toISOString(),...bad}).success,false,JSON.stringify(bad).slice(0,40))
 assert.equal(proactiveEnvelopeSchema.safeParse({v:1,kind:'suggestion',source:{type:'mail',id:'m'},admission:'gated',urgency:'normal',group:'digest:k'}).success,true)
})
