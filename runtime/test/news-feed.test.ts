import type {ModelGateway} from '../src/model/model-gateway.js'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,readFile,rm,realpath,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {NEWS_SOURCES,articleUrl,parseFeed} from '../src/news/feeds.js'
import {NewsService} from '../src/news/service.js'
const now=()=>new Date('2026-09-20T11:00:00Z')
const source={id:'bbc',name:'BBC',url:'https://feeds.bbci.co.uk/news/rss.xml'}
const xml='<rss><channel><item><title>AI research</title><link>https://www.bbc.com/news/one?utm_source=rss</link><description><![CDATA[<b>Voice models</b> improve latency]]></description><pubDate>Sun, 20 Sep 2026 10:00:00 GMT</pubDate></item></channel></rss>'
test('RSS and Atom normalize safe text, links and dates; HTML and DTD are rejected',()=>{
 const a=parseFeed(xml,source,new Date('2026-09-20T11:00:00Z'))
 assert.equal(a.length,1);assert.equal(a[0]!.url,'https://www.bbc.com/news/one');assert.equal(a[0]!.summary,'Voice models improve latency')
 assert.equal(parseFeed('<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>One</title><link href="https://example.com/one"/><summary>News</summary></entry></feed>',source,new Date())[0]!.published_at,null)
 assert.throws(()=>parseFeed('<html><body>Access denied</body></html>',source,new Date()),/feed/)
 assert.throws(()=>parseFeed('<!DOCTYPE rss><rss/>',source,new Date()),/doctype/)
 assert.equal(parseFeed('<rss><channel><item><title>X</title><link>javascript:alert(1)</link></item></channel></rss>',source,new Date()).length,0)
})
test('real service persists explicit interests, dedupes refresh, applies idempotent feedback and survives source failure',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));let broken=false,calls=0
 const make=()=>new NewsService({path:join(dir,'news.json'),sources:[source],now,fetcher:()=>{calls++;return Promise.resolve(new Response(broken?'<html>blocked</html>':xml))},rank:(interests,articles)=>Promise.resolve(articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.9,quote:'AI research'}],reason:'与你关注的 AI 研究相关'})))})
 let service=make();await service.open()
 try{
  await service.refresh();assert.equal(calls,1,'news is on before any configuration');assert.equal(service.snapshot().mode,'timeline');assert.equal(service.snapshot().items[0]!.ranking,null,'no interests, no ranking call')
  await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh()
  const row=service.snapshot().items[0]!;assert.equal(row.ranking?.reason,'与你关注的 AI 研究相关')
  await service.refresh();assert.equal(service.snapshot().items.length,1)
  await service.action({id:row.id,action:'save',value:true});await service.action({id:row.id,action:'read',value:true})
  const interest_id=service.snapshot().interests[0]!.id
  await service.action({action:'weight',interest_id,value:0.5});await service.action({action:'weight',interest_id,value:0.5})
  assert.equal(service.snapshot().interests[0]!.weight,0.5)
  broken=true;await service.refresh();assert.equal(service.snapshot().items.length,1);assert.equal(service.snapshot().sources[0]!.error,'invalid_feed')
  await service.close();service=make();await service.open();assert.equal(service.snapshot().items[0]!.saved,true);assert.equal(service.snapshot().items[0]!.read,true)
  await service.action({action:'block',source_id:'bbc',value:true});assert.equal(service.snapshot().items.length,0)
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})
test('profile changes fence late ranking and quoted evidence is validated',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-race-'));let release:()=>void=()=>{/* optional cleanup/observer */};let started:()=>void=()=>{/* optional cleanup/observer */};const entered=new Promise<void>(r=>{started=r})
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,fetcher:()=>Promise.resolve(new Response(xml)),rank:async(interests,articles)=>{started();await new Promise<void>(r=>{release=r});return articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:1,quote:'AI research'}],reason:'AI'}))}})
 await service.open()
 try{await service.configure({enabled:true,interests:['AI'],explore:false});const run=service.refresh();await entered;await service.configure({enabled:true,interests:['Gardening'],explore:false});release();await run;assert.equal(service.snapshot().items[0]!.ranking,null);assert.equal(service.snapshot().pending,1)}finally{release();await service.close();await rm(dir,{recursive:true,force:true})}
})
test('ranking carries an explicit output schema even for JSON-object-only gateways',async()=>{
 const {createNewsRanker}=await import('../src/news/ranking.js');let prompt=''
 const gateway={complete:(request:{prompt:string})=>{prompt=request.prompt;return Promise.resolve({text:JSON.stringify({scores:[]})})}}
 await createNewsRanker(gateway as unknown as ModelGateway,'model')([],[],new AbortController().signal)
 assert.match(prompt,/"output_schema"/u);assert.match(prompt,/"scores"/u)
})
test('refresh requested during ranking runs again for changed interests',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-rerun-'));let release:()=>void=()=>{/* optional cleanup/observer */};let entered:()=>void=()=>{/* optional cleanup/observer */};const started=new Promise<void>(r=>{entered=r});const profiles:string[]=[]
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,fetcher:()=>Promise.resolve(new Response(xml)),rank:async(interests,articles)=>{profiles.push(interests[0]!.text);if(profiles.length===1){entered();await new Promise<void>(r=>{release=r})}return articles.map(a=>({id:a.id,matches:[],reason:''}))}})
 await service.open();try{await service.configure({enabled:true,interests:['AI'],explore:false});const first=service.refresh();await started;await service.configure({enabled:true,interests:['Travel'],explore:false});const second=service.refresh();release();await Promise.all([first,second]);assert.deepEqual(profiles,['AI','Travel']);assert.equal(service.snapshot().pending,0)}finally{release();await service.close();await rm(dir,{recursive:true,force:true})}
})
test('news conversion input is explicit, immutable, and rejects stale article content',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-convert-'));let feed=xml
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,fetcher:()=>Promise.resolve(new Response(feed))});await service.open()
 try{
  await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh();const row=service.snapshot().items[0]!
  const params={id:row.id,content_hash:row.content_hash,kind:'idea',title:'My interpretation',note:'Public source, not my own fact'}
  const input=service.conversionInput(params);assert.equal(input.op,'from_news');assert.equal(input.title,'My interpretation');assert.equal(input.article.url,row.url);assert.equal(input.article.summary,row.summary)
  input.article.title='Mutated copy';assert.equal(service.snapshot().items[0]!.title,row.title)
  assert.throws(()=>service.conversionInput({...params,id:'missing'}),/article_not_found/)
  assert.throws(()=>service.conversionInput({...params,content_hash:'old'}),/article_changed/)
  feed=xml.replace('AI research','Updated AI research');await service.refresh();assert.throws(()=>service.conversionInput(params),/article_changed/)
  assert.throws(()=>service.conversionInput({...params,kind:'profile'}))
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('Chinese and non-Chinese systems fetch only their native-language catalog without cross-language fallback',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-language-'))
 try{for(const language of ['zh-CN','zh-Hant-TW','en-US','ja-JP']){
  const urls:string[]=[];const options={path:join(dir,language+'.json'),language,fetcher:(url:Parameters<typeof fetch>[0])=>{urls.push(typeof url==='string'?url:url instanceof URL?url.href:url.url);return Promise.resolve(new Response('offline',{status:503}))}}
  const news=new NewsService(options);await news.open();try{await news.configure({enabled:true,interests:['graphics'],explore:true});await news.refresh();assert.ok(urls.length>=2);assert.deepEqual(urls,NEWS_SOURCES.filter(s=>s.language===(language.startsWith('zh')?'zh-CN':'en')).map(s=>s.url))}finally{await news.close()}
 }}finally{await rm(dir,{recursive:true,force:true})}
})
test('language restart hides foreign cached and saved items without deleting user saves',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-switch-')),path=join(dir,'news.json');const make=(language:string)=>new NewsService({path,language,now,fetcher:()=>Promise.resolve(new Response(xml))})
 let news=make('en');await news.open()
 try{await news.configure({enabled:true,interests:['AI'],explore:false});await news.refresh();const row=news.snapshot().items[0]!;await news.action({action:'save',id:row.id,value:true});await news.close();news=make('zh-CN');await news.open();assert.equal(news.snapshot().items.length,0);assert.equal(news.snapshot().saved.length,0);assert.equal(news.snapshot().pending,0);assert.throws(()=>news.conversionInput({id:row.id,content_hash:row.content_hash,kind:'idea',title:'Old language'}),/article_not_found/);await news.close();news=make('en');await news.open();assert.ok(news.snapshot().saved.some(a=>a.id===row.id))}finally{await news.close();await rm(dir,{recursive:true,force:true})}
})

test('stale preference edits cannot re-enable updates after the user pauses them',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-config-')),service=new NewsService({path:join(dir,'news.json')})
 try{await service.open();await service.configure({enabled:true,explore:true,interests:['AI']});const version=service.snapshot().profile_version
  await service.configure({enabled:false,explore:true,interests:['AI'],expected_version:version})
  await assert.rejects(service.configure({enabled:true,explore:false,interests:['AI'],expected_version:version}),/version_conflict/)
  assert.equal(service.snapshot().enabled,false)
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})


test('first explicit empty preference save is durable and advances its version',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-empty-')),service=new NewsService({path:join(dir,'news.json')})
 try{await service.open();await service.configure({enabled:false,explore:true,interests:[],expected_version:0});assert.equal(service.snapshot().profile_version,1);assert.deepEqual(service.snapshot().interests,[])
  await service.close();await service.open();assert.equal(service.snapshot().profile_version,1);assert.deepEqual(service.snapshot().interests,[])
  await assert.rejects(service.configure({enabled:true,explore:true,interests:['AI'],expected_version:0}),/version_conflict/)
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})
test('news starts on as a timeline, merges mined interests, and an explicit off stays off',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-default-'));let calls=0;const ranked:string[][]=[]
 const make=(firstRefreshMs?:number|null)=>new NewsService({path:join(dir,'news.json'),sources:[source],now,...(firstRefreshMs===undefined?{}:{firstRefreshMs}),fetcher:()=>{calls++;return Promise.resolve(new Response(xml))},rank:(interests,articles)=>{ranked.push(interests.map(i=>i.text));return Promise.resolve(articles.map(a=>({id:a.id,matches:[],reason:''})))}})
 let service=make(null)
 try{
  await service.open();assert.equal(service.snapshot().enabled,true);await service.refresh();assert.equal(calls,1);assert.deepEqual(ranked,[],'a timeline needs no ranker')
  assert.equal(await service.seedInterests([' AI ','AI','Design','']),true);assert.deepEqual(service.snapshot().interests.map(i=>i.text),['AI','Design']);assert.equal(service.snapshot().profile_version,1)
  assert.equal(await service.seedInterests(['Travel']),true,'new mined cues may join the page interests');assert.deepEqual(new Set(service.snapshot().interests.map(i=>i.text)),new Set(['AI','Design','Travel']))
  assert.equal(service.snapshot().interests_seeded,true)
  await service.refresh();assert.equal(ranked.length,1,'authorized mined interests rank the page');assert.equal(service.snapshot().mode,'personalized');assert.equal(service.snapshot().rank_error,null);assert.deepEqual(service.pushCandidates(),[],'mined interests never authorize push')
  await service.configure({enabled:true,interests:['AI','Design'],explore:true});assert.equal(service.snapshot().interests_seeded,false)
  await service.refresh();assert.deepEqual(ranked.at(-1),['AI','Design'],'confirmed interests also rank')
  await service.configure({enabled:false,interests:['AI'],explore:false});await service.close();service=make(null);await service.open()
  assert.equal(service.snapshot().enabled,false,'an explicit off survives reopen');const before=calls;await service.refresh();assert.equal(calls,before)
  assert.equal(await service.seedInterests(['Travel']),false)
  await service.close();const file=JSON.parse(await readFile(join(dir,'news.json'),'utf8')) as Record<string,unknown>
  await writeFile(join(dir,'news.json'),JSON.stringify({...file,enabled:false,profile_version:0,interests:[]}))
  service=make(null);await service.open();assert.equal(service.snapshot().enabled,true,'the old never-configured default reads as on')
  await service.close();calls=0;service=make(5);await service.open();await service.refreshSoon();assert.equal(calls,0,'the first automatic refresh waits for launch work')
  for(let i=0;i<100&&!calls;i++)await new Promise(r=>setTimeout(r,10))
  assert.equal(calls,1,'then it runs on its own');await service.refreshSoon();assert.equal(calls,2,'afterwards a seed refreshes at once')
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('interests guessed from the profile can be withdrawn, but ones the user confirmed stay',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-clear-seeded-'))
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),rank:()=>Promise.resolve([])})
 try{
  await service.open();assert.equal(await service.clearSeededInterests(),false,'nothing guessed, nothing to clear')
  assert.equal(await service.seedInterests(['AI','Design']),true);assert.equal(await service.clearSeededInterests(),true)
  assert.deepEqual(service.snapshot().interests,[]);assert.equal(service.snapshot().interests_seeded,false);assert.equal(service.snapshot().profile_version,0)
  assert.equal(await service.seedInterests(['Travel']),true,'after clearing, a later draft can seed again')
  await service.configure({enabled:true,interests:['Travel'],explore:false});assert.equal(await service.clearSeededInterests(),false,'confirmed interests are the user\'s own')
  assert.deepEqual(service.snapshot().interests.map(i=>i.text),['Travel'])
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})
test('a failing primary ranker falls back to the allowed one, and failures report a reason code that interest changes keep',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));let clock=Date.parse('2026-09-20T11:00:00Z'),primaryCalls=0,fallbackCalls=0,allowFallback=true,primaryError:Error|null=Error('jev_http_401'),fallbackError:Error|null=null
 const score=(interests:{id:string}[],articles:{id:string}[])=>articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.9,quote:'AI research'}],reason:'相关'}))
 const make=(file:string)=>new NewsService({path:join(dir,file),sources:[source],now:()=>new Date(clock),firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  rank:(interests,articles)=>{primaryCalls++;return primaryError?Promise.reject(primaryError):Promise.resolve(score(interests,articles))},
  rankFallback:()=>allowFallback?(interests,articles)=>{fallbackCalls++;return fallbackError?Promise.reject(fallbackError):Promise.resolve(score(interests,articles))}:undefined})
 const service=make('news.json');await service.open()
 try{
  await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh()
  assert.equal(service.snapshot().items[0]!.ranking?.reason,'相关','the fallback ranks when the key is rejected');assert.equal(service.snapshot().rank_error,null,'a model is ranking, so nothing is unavailable')
  // Within the retry window the failing primary is not called again.
  await service.configure({enabled:true,interests:['AI','Voice'],explore:false});await service.refresh()
  assert.deepEqual([primaryCalls,fallbackCalls],[1,2])
  // Without a fallback the primary is tried again; its failure is reported and survives interest changes until a ranking succeeds.
  allowFallback=false;primaryError=Error('jev_http_402');await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh()
  assert.equal(service.snapshot().rank_error,'quota_exhausted')
  await service.seedInterests(['Music']);assert.equal(service.snapshot().rank_error,'quota_exhausted','mined interests do not hide the failure')
  // When both fail, the one the user can act on is shown: here the primary's rejected key, not the fallback's outage.
  allowFallback=true;primaryError=Error('jev_http_401');fallbackError=new TypeError('fetch failed');clock+=16*60*1000
  await service.configure({enabled:true,interests:['AI','Space'],explore:false});await service.refresh()
  assert.equal(service.snapshot().rank_error,'key_rejected')
  // A primary that recovers clears it after its retry window.
  primaryError=null;fallbackError=null;clock+=16*60*1000;await service.configure({enabled:true,interests:['AI','Sky'],explore:false});await service.refresh()
  assert.equal(service.snapshot().rank_error,null)
 }finally{await service.close()}
 // An unusable primary answer neither pauses the primary nor fails the page when the next batch ranks.
 const many=Array.from({length:10},(_,n)=>`<item><title>AI research ${n}</title><link>https://www.bbc.com/news/${n}</link><description>x</description><pubDate>Sun, 20 Sep 2026 10:00:00 GMT</pubDate></item>`).join('')
 let answers=0
 const flaky=new NewsService({path:join(dir,'flaky.json'),sources:[source],now:()=>new Date(clock),firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(`<rss><channel>${many}</channel></rss>`)),
  rank:(interests,articles)=>answers++===0?Promise.reject(Error('ranking_incomplete')):Promise.resolve(articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.9,quote:'AI research'}],reason:'相关'})))})
 await flaky.open();try{
  await flaky.configure({enabled:true,interests:['AI'],explore:false});await flaky.refresh()
  assert.equal(answers,2,'the second batch still asks the primary');assert.equal(flaky.snapshot().rank_error,null)
 }finally{await flaky.close();await rm(dir,{recursive:true,force:true})}
})
test('a fallback withdrawn, or a profile changed, while the primary runs is never called and leaves no stale failure',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));let allow=true,fallbackCalls=0,started=0,release:()=>void=()=>{}
 const service:NewsService=new NewsService({path:join(dir,'news.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  rank:()=>new Promise((_,reject)=>{started++;release=()=>reject(Error('jev_http_401'))}),
  rankFallback:()=>allow?()=>{fallbackCalls++;return Promise.reject(Error('jev_http_402'))}:undefined})
 await service.open()
 try{
  await service.configure({enabled:true,interests:['AI'],explore:false})
  const asked=async(n:number)=>{while(started<n)await new Promise(r=>setTimeout(r,2))}
  let run=service.refresh();await asked(1);allow=false;release();await run
  assert.equal(fallbackCalls,0,'the switch is read when the fallback would be sent');assert.equal(service.snapshot().rank_error,'key_rejected')
  // The primary is paused only while a fallback exists, so with none it is asked again; the profile changes while it runs.
  run=service.refresh();await asked(2)
  allow=true;await service.configure({enabled:false,interests:[],explore:false});release();await run
  assert.equal(fallbackCalls,0,'a changed profile sends nothing more');assert.equal(service.snapshot().rank_error,'key_rejected','the round for the old profile writes no failure')
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})
test('ranking failures map to stable reason codes from structure, never from model text',async()=>{
 const {newsRankFailure}=await import('../src/news/ranking.js'),{GatewayError}=await import('../src/model/model-gateway.js')
 assert.equal(newsRankFailure(Error('jev_not_configured')),'not_configured')
 assert.equal(newsRankFailure(new GatewayError('support_model_unconfigured')),'not_configured')
 assert.equal(newsRankFailure(Error('jev_http_401')),'key_rejected')
 assert.equal(newsRankFailure(new GatewayError('HTTPStatus403')),'key_rejected')
 assert.equal(newsRankFailure(Error('jev_http_402')),'quota_exhausted')
 assert.equal(newsRankFailure(new GatewayError('HTTPStatus429')),'rate_limited')
 assert.equal(newsRankFailure(Error('ranking_invalid_evidence')),'invalid_response')
 assert.equal(newsRankFailure(new SyntaxError('Unexpected token at position 401')),'invalid_response')
 assert.equal(newsRankFailure(Error('balance expired 401')),'provider_unavailable')
 assert.equal(newsRankFailure(new GatewayError('network')),'provider_unavailable')
})
test('second review: reused profile versions, invalid fallback answers, stale pauses and unconfigured fallbacks',async()=>{
 const {newsRankFailure}=await import('../src/news/ranking.js'),{GatewayError}=await import('../src/model/model-gateway.js')
 assert.equal(newsRankFailure(new GatewayError('incomplete')),'invalid_response')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'))
 const many=Array.from({length:10},(_,n)=>`<item><title>AI research ${n}</title><link>https://www.bbc.com/news/${n}</link><description>x</description><pubDate>Sun, 20 Sep 2026 10:00:00 GMT</pubDate></item>`).join('')
 const feed=()=>Promise.resolve(new Response(`<rss><channel>${many}</channel></rss>`))
 const score=(interests:{id:string}[],articles:{id:string}[])=>articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.9,quote:'AI research'}],reason:'相关'}))
 try{
  // A withdrawn-then-reseeded profile reuses its version; the round in flight must not reach the fallback.
  let release:()=>void=()=>{},started=0,fallbackInterests:string[]=[]
  const a=new NewsService({path:join(dir,'a.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
   rank:()=>new Promise((_,reject)=>{started++;release=()=>reject(Error('jev_http_401'))}),
   rankFallback:()=>(interests,articles)=>{fallbackInterests.push(...interests.map(i=>i.text));return Promise.resolve(score(interests,articles))}})
  await a.open();try{
   await a.seedInterests(['Old']);const run=a.refresh();while(started<1)await new Promise(r=>setTimeout(r,2))
   await a.clearSeededInterests();await a.seedInterests(['New']);release();await run
   assert.ok(!fallbackInterests.includes('Old'),'withdrawn interests are never sent')
  }finally{await a.close()}
  // While the primary is paused, an unusable fallback answer skips only its batch.
  let bad=1
  const b=new NewsService({path:join(dir,'b.json'),sources:[source],now,firstRefreshMs:null,fetcher:feed,rank:()=>Promise.reject(Error('jev_http_401')),
   rankFallback:()=>(interests,articles)=>bad-->0?Promise.reject(Error('ranking_incomplete')):Promise.resolve(score(interests,articles))})
  await b.open();try{
   await b.configure({enabled:true,interests:['AI'],explore:false});await b.refresh()
   assert.equal(b.snapshot().items.filter(i=>i.ranking).length,2,'the batch after the bad one still ranks');assert.equal(b.snapshot().rank_error,null)
  }finally{await b.close()}
  // A primary that answers, even unusably, ends its pause; an unconfigured fallback never hides its real failure.
  let primary:Error|null=Error('jev_http_429'),allow=true,primaryCalls=0
  const c=new NewsService({path:join(dir,'c.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
   rank:(interests,articles)=>{primaryCalls++;return primary?Promise.reject(primary):Promise.resolve(score(interests,articles))},
   rankFallback:()=>allow?()=>Promise.reject(new GatewayError('support_model_unconfigured')):undefined})
  await c.open();try{
   await c.configure({enabled:true,interests:['AI'],explore:false});await c.refresh();assert.equal(c.snapshot().rank_error,'rate_limited','not the unconfigured fallback')
   allow=false;primary=Error('invalid_decision');await c.configure({enabled:true,interests:['AI','B'],explore:false});await c.refresh()
   allow=true;primary=null;const before=primaryCalls;await c.configure({enabled:true,interests:['AI','C'],explore:false});await c.refresh()
   assert.equal(primaryCalls,before+1,'the answered primary is asked again');assert.equal(c.snapshot().rank_error,null)
  }finally{await c.close()}
 }finally{await rm(dir,{recursive:true,force:true})}
})
test('a strong match judged thin from a teaser is judged again from the article page, once per profile',async()=>{
 const {articleExcerpt}=await import('../src/news/article-text.js')
 assert.equal(articleExcerpt('AI research - 站点 首页 新闻 AI research 正文'+'x'.repeat(200),'AI research')?.startsWith('正文'),true,'text after the headline')
 assert.equal(articleExcerpt('short','AI research'),null)
 assert.equal(articleExcerpt('We value your privacy. '.repeat(20),'AI research'),null,'a page without the headline is not the article')
 assert.equal(articleExcerpt('AI research | Site '+'We value your privacy. '.repeat(20),'AI research'),null,'a consent wall around the <title> is not the article')
 const spaced='Twenty four characters a headline that runs on long enough to matter here'
 assert.equal(articleExcerpt(`${spaced} | Site ${spaced}`,spaced),null,'whitespace at the cut does not let a bare headline through')
 const long='A very long headline about speech models that keeps going on and on for a while'
 assert.equal(articleExcerpt(`${long} | Site ${long}`,long),null,'a page that only repeats the headline has no body')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));const seen:string[]=[];let reads=0
 const judge=(substance:'thin'|'concrete')=>({provider:'jev' as const,substance,confidence:0.9,probabilities:{concrete:substance==='concrete'?0.9:0.1,thin:substance==='thin'?0.9:0.1,promotional:0}})
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  articleText:()=>{reads++;return Promise.resolve('AI research - 站点 导航 首页 AI research '+'研究团队发布了新的语音模型，延迟降低到 120 毫秒，并公开了评测数据与代码。'.repeat(4))},
  rank:(interests,articles)=>{seen.push(articles[0]!.summary);return Promise.resolve(articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.95,quote:'AI research'}],reason:'相关',judgment:judge(a.summary.length>100?'concrete':'thin')})))}})
 await service.open()
 try{
  await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh()
  assert.equal(reads,1);assert.equal(seen.length,2);assert.match(seen[1]!,/^研究团队/u,'judged from the page opening, not navigation')
  assert.equal(service.snapshot().items[0]!.ranking?.judgment?.substance,'concrete');assert.equal(service.pushCandidates().length,1,'now eligible to push')
  await service.refresh();assert.equal(reads,1,'read once per profile')
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('a page recheck never loosens a thin verdict on a failed or judgment-less score, and stops on a provider failure',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));let reads=0,calls=0;const fallbackSeen:string[]=[]
 const xml=`<rss><channel>${[1,2,3].map(n=>`<item><title>AI research ${n}</title><link>https://example.com/${n}</link><description>AI research teaser</description><pubDate>${now().toUTCString()}</pubDate></item>`).join('')}</channel></rss>`
 const thin={provider:'jev' as const,substance:'thin' as const,confidence:0.9,probabilities:{concrete:0.1,thin:0.9,promotional:0}}
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  articleText:url=>{reads++;const title=`AI research ${url.slice(-1)}`;return Promise.resolve(`${title} - 站点 导航 ${title} `+'研究团队发布了新的语音模型，延迟降低到 120 毫秒，并公开了评测数据与代码。'.repeat(4))},
  rank:(interests,articles)=>{calls++;if(calls>1)return Promise.reject(Object.assign(Error('jev_http_429')));return Promise.resolve(articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.95,quote:'AI research'}],reason:'相关',judgment:thin})))},
  rankFallback:()=>(interests,articles)=>{fallbackSeen.push(articles[0]!.summary);return Promise.resolve(articles.map(a=>({id:a.id,matches:[{interest_id:interests[0]!.id,score:0.95,quote:'AI research'}],reason:'相关',judgment:{...thin,substance:'concrete' as const,probabilities:{concrete:0.9,thin:0.1,promotional:0}}})))}})
 await service.open()
 try{
  await service.configure({enabled:true,interests:['AI'],explore:false});await service.refresh()
  assert.ok(reads>=1);assert.ok(fallbackSeen.some(t=>t.startsWith('研究团队')),'the page text reached the fallback')
  for(const a of service.snapshot().items)assert.equal(a.ranking?.judgment?.substance,'thin','a fallback claiming a judgment keeps the thin verdict')
  assert.equal(service.pushCandidates().length,0)
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('scores of withdrawn versions do not return when the version counts up again; reordering keeps them',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-'));let calls=0
 const xml=`<rss><channel><item><title>AI and Travel news</title><link>https://example.com/x</link><description>AI and Travel</description><pubDate>${now().toUTCString()}</pubDate></item></channel></rss>`
 const service=new NewsService({path:join(dir,'news.json'),sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  rank:(interests,articles)=>{calls++;return Promise.resolve(articles.map(a=>({id:a.id,matches:interests.map(i=>({interest_id:i.id,score:0.9,quote:i.text})),reason:'相关'})))}})
 await service.open()
 try{
  await service.seedInterests(['AI','Travel']);await service.refresh();assert.equal(calls,1)
  await service.seedInterests(['Travel','AI']);assert.equal(service.snapshot().pending,0,'reordering keeps scores')
  await service.clearSeededInterests();await service.seedInterests(['AI'])
  assert.equal(service.snapshot().items[0]!.ranking,null,'no score from the withdrawn [AI, Travel] profile')
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('a cache that lowered its version before the cleanup existed drops the scores above it when opened',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-news-')),path=join(dir,'news.json')
 const xml=`<rss><channel><item><title>AI and Travel news</title><link>https://example.com/x</link><description>AI and Travel</description><pubDate>${now().toUTCString()}</pubDate></item></channel></rss>`
 const options={path,sources:[source],now,firstRefreshMs:null,fetcher:()=>Promise.resolve(new Response(xml)),
  rank:(interests:{id:string;text:string}[],articles:{id:string}[])=>Promise.resolve(articles.map(a=>({id:a.id,matches:interests.map(i=>({interest_id:i.id,score:0.9,quote:i.text})),reason:'相关'})))}
 let service=new NewsService(options);await service.open()
 try{
  await service.seedInterests(['AI','Travel']);await service.refresh();await service.close()
  // What the previous build left after withdrawing the mined interests: version 0, scores still at version 1.
  const {readFile,writeFile}=await import('node:fs/promises')
  const raw=JSON.parse(await readFile(path,'utf8'));Object.assign(raw.state??raw,{profile_version:0,interests:[],interests_seeded:false})
  await writeFile(path,JSON.stringify(raw))
  service=new NewsService(options);await service.open();await service.seedInterests(['AI'])
  assert.equal(service.snapshot().items[0]!.ranking,null)
 }finally{await service.close();await rm(dir,{recursive:true,force:true})}
})

test('article links never point at the local machine or network',()=>{
 for(const url of ['http://localhost/a','http://app.localhost/a','https://printer.local/a','http://127.0.0.1/a','http://[::1]/a','https://news.localhost./a','http://localhost./a','https://printer.local./a','https://printer.local../a','http://127.0.0.1./a'])assert.equal(articleUrl(url),null,url)
 assert.equal(articleUrl('https://example.com/localhost?utm_source=x'),'https://example.com/localhost')
})
