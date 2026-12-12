import assert from 'node:assert/strict'
import test from 'node:test'
import {createFrontendUsage, publicUsageReport, priceUsage} from '../src/main/frontend-usage.mjs'
const report = {id:'one', provider:'qwen', service:'llm', model:'qwen-flash', pricingRegion:'cn-beijing', status:'complete', inputTokens:1000, outputTokens:100, cachedTokens:0}
test('validates IPC and projects no arbitrary data', () => {
  for (const value of [NaN, Infinity, -1, Number.MAX_SAFE_INTEGER + 1]) assert.equal(publicUsageReport({...report,inputTokens:value}),null)
  assert.equal(publicUsageReport({...report,provider:'other'}),null)
  assert.equal(publicUsageReport({...report,model:'x'.repeat(257)}),null)
  assert.equal(publicUsageReport({...report,secret:'no'}).secret,undefined)
})
test('deduplicates a backend generation but retains totals after restart and model switch', () => {
  const usage = createFrontendUsage()
  assert.equal(usage.add(1,report),true)
  assert.equal(usage.add(1,report),false)
  usage.add(2,report)
  usage.add(2,{...report,id:'two',model:'unknown'})
  usage.add(2,{...report,id:'three',status:'missing'})
  const view = usage.snapshot()
  assert.equal(view.requests,4)
  assert.equal(view.missingReports,1)
  assert.equal(view.unpricedReports,1)
  assert.equal(view.rows.length,2)
  assert.ok(Math.abs(view.costCny-0.0006)<1e-10)
  view.rows[0].inputTokens = 99
  assert.equal(usage.snapshot().rows[0].inputTokens,3000)
})
test('uses per request input tiers and implicit cache discount; unknown regions stay unpriced', () => {
  assert.equal(priceUsage({...report,inputTokens:128001,outputTokens:0,cachedTokens:1}).costCny,(128000*.6+.12)/1e6)
  assert.equal(priceUsage({...report,pricingRegion:'unknown'}).costCny,null)
  assert.equal(priceUsage({...report,cachedTokens:1001}).costCny,null)
})
test('audio output text is free and missing modality counts are never guessed', () => {
  const audio = {...report,service:'realtime',model:'qwen-audio-3.0-realtime-plus',inputTextTokens:100,inputAudioTokens:200,outputTextTokens:300,outputAudioTokens:400}
  assert.equal(priceUsage(audio).costCny,(100*5+200*40+400*150)/1e6)
  assert.equal(priceUsage({...audio,outputAudioTokens:undefined}).costCny,null)
})
test('read-only UI distinguishes no reports, partial estimates and actual service units', async () => {
  const {frontendUsageText} = await import('../src/renderer/frontend-usage.mjs')
  assert.match(frontendUsageText(undefined),/暂无用量报告/)
  const usage = createFrontendUsage()
  usage.add(1,report)
  usage.add(1,{...report,id:'missing',status:'missing'})
  usage.add(1,{...report,id:'asr',provider:'volcengine',service:'asr',model:'unknown',audioDurationMs:1200,characters:20})
  const text = frontendUsageText(usage.snapshot())
  assert.doesNotMatch(text, /价格来源|官方按量原价/)
  for (const phrase of ['部分费用','缺少用量 1 次','暂无费用数据','音频 1.200 秒','计费字符 20']) assert.ok(text.includes(phrase),phrase)
})
test('Volc 2.0 list prices use exact service units and request tiers', () => {
  const volc = {...report,provider:'volcengine'}
  assert.equal(priceUsage({...volc,service:'asr',model:'volc.seedasr.sauc.duration',audioDurationMs:3600000}).costCny,1)
  assert.equal(priceUsage({...volc,service:'tts',model:'seed-tts-2.0',characters:10000}).costCny,3)
  assert.equal(priceUsage({...volc,service:'asr',model:'volc.seedasr.sauc.concurrent',audioDurationMs:3600000}).costCny,null)
  const ark = {...report,provider:'ark',model:'doubao-seed-2-0-pro-260215',outputTokens:1000,cachedTokens:100}
  assert.equal(priceUsage({...ark,inputTokens:32000}).costCny,(31900*3.2+100*.64+1000*16)/1e6)
  assert.equal(priceUsage({...ark,inputTokens:32001}).costCny,(31901*4.8+100*.96+1000*24)/1e6)
  assert.equal(priceUsage({...ark,inputTokens:128001}).costCny,(127901*9.6+100*1.92+1000*48)/1e6)
  assert.equal(priceUsage({...ark,inputTokens:256001}).costCny,null)
})
test('aggregate refuses unsafe counter overflow and preserves custom model identities', () => {
  const usage = createFrontendUsage()
  assert.equal(usage.add(1,{...report,model:'org/custom',inputTokens:Number.MAX_SAFE_INTEGER}),true)
  assert.equal(usage.add(1,{...report,id:'overflow',model:'org/custom',inputTokens:1}),true)
  assert.equal(usage.snapshot().rows[0].inputTokens,Number.MAX_SAFE_INTEGER)
})
test('caps identity storage visibly and frees child dedupe on restart without accepting stale reports', () => {
  const usage = createFrontendUsage()
  for (let i=0;i<100001;i++) usage.add(1,{...report,id:String(i),inputTokens:0,outputTokens:0})
  assert.equal(usage.snapshot().requests,100000)
  assert.equal(usage.snapshot().truncated,true)
  usage.add(2,report)
  assert.equal(usage.add(1,{...report,id:'stale'}),false)
  assert.equal(usage.snapshot().requests,100001)
  assert.equal(usage.snapshot().truncated,true)
})

test('retains runtime-valid custom identities and records overflow loss once', () => {
  const usage = createFrontendUsage()
  assert.equal(usage.add(1, {...report, id:'request with spaces', model:'custom 模型 (preview)'}), true)
  assert.equal(usage.snapshot().unpricedReports, 1)
  usage.add(1, {...report, id:'max', inputTokens:Number.MAX_SAFE_INTEGER})
  assert.equal(usage.add(1, {...report, id:'overflow', inputTokens:1}), true)
  assert.equal(usage.add(1, {...report, id:'overflow', inputTokens:0}), false)
  assert.equal(usage.snapshot().truncated, true)
})
test('realtime cache without published rates stays unknown; text-only is billed', async () => {
  const audio = {...report,service:'realtime',model:'qwen-audio-3.0-realtime-plus',inputTextTokens:100,inputAudioTokens:200,outputTextTokens:300,outputAudioTokens:0}
  assert.equal(priceUsage({...audio,outputModality:'text'}).costCny,(100*5+200*40+300*40)/1e6)
  const usage = createFrontendUsage()
  usage.add(1,{...audio,cachedTokens:20})
  assert.equal(usage.snapshot().unpricedReports,1)
  const {frontendUsageText} = await import('../src/renderer/frontend-usage.mjs')
  assert.match(frontendUsageText(usage.snapshot()),/暂不可估算/)
  assert.doesNotMatch(frontendUsageText(usage.snapshot()),/¥0/)
})

test('small known charges never round down to a displayed zero', async () => {
  const {frontendUsageText} = await import('../src/renderer/frontend-usage.mjs')
  const usage = createFrontendUsage()
  usage.add(1,{...report,inputTokens:1,outputTokens:0})
  assert.match(frontendUsageText(usage.snapshot()),/< ¥0.0001/)
})


test('history survives application restart, session starts empty, and corrupt history is preserved', async () => {
  const {mkdtemp, readFile, writeFile, rm, mkdir} = await import('node:fs/promises')
  const {tmpdir} = await import('node:os')
  const {join} = await import('node:path')
  const dir = await mkdtemp(join(tmpdir(), 'nova-usage-'))
  const file = join(dir, 'usage.json')
  try {
    const first = createFrontendUsage({file, now: () => '2026-09-10T00:00:00Z'})
    first.add(1, report)
    first.add(1, report)
    first.add(2, report)
    assert.equal(first.snapshot().requests, 2)
    const next = createFrontendUsage({file, now: () => '2026-09-11T00:00:00Z'})
    assert.equal(next.snapshot().requests, 0)
    assert.equal(next.snapshot().history.requests, 2)
    next.add(1, report)
    assert.equal(next.snapshot().requests, 1)
    assert.equal(next.snapshot().history.requests, 3)
    assert.equal(next.snapshot().history.startedAt, '2026-09-10T00:00:00Z')
    assert.equal(next.snapshot().startedAt, '2026-09-11T00:00:00Z')
    assert.ok(Math.abs(next.snapshot().history.costCny - .0009) < 1e-10)
    const stored = JSON.parse(await readFile(file, 'utf8'))
    stored.rows[0].inputTokens = -1
    await writeFile(file, JSON.stringify(stored))
    const corrupt = createFrontendUsage({file})
    corrupt.add(1, report)
    assert.equal(corrupt.snapshot().persistenceError, 'read_failed')
    assert.equal(corrupt.snapshot().history.unavailable, true)
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), stored)
    const blocked = join(dir, 'blocked')
    await mkdir(blocked)
    const failedWrite = createFrontendUsage({file: join(blocked, 'usage.json')})
    await rm(blocked, {recursive: true})
    await writeFile(blocked, 'not a directory')
    failedWrite.add(1, report)
    assert.equal(failedWrite.snapshot().persistenceError, 'write_failed')
    assert.equal(failedWrite.snapshot().requests, 1)
  } finally { await rm(dir, {recursive: true, force: true}) }
})
test('global provider usage reaches desktop totals without invented prices',()=>{
 const usage=createFrontendUsage()
 for(const provider of ['openai','gemini'])assert.equal(usage.add(1,{...report,id:provider,provider,pricingRegion:'unknown'}),true)
 assert.equal(usage.snapshot().requests,2)
 assert.equal(usage.snapshot().unpricedReports,2)
})

test('Qwen3 VL Plus uses per-request tiers and cache pricing',()=>{
 const vl={...report,model:'qwen3-vl-plus',inputTokens:32000,outputTokens:1000,cachedTokens:2000}
 assert.equal(priceUsage(vl).costCny,(30000+400+10000)/1e6)
 assert.equal(priceUsage({...vl,inputTokens:32001}).costCny,(30001*1.5+2000*.3+1000*15)/1e6)
 assert.equal(priceUsage({...vl,inputTokens:128001}).costCny,(126001*3+2000*.6+1000*30)/1e6)
 assert.equal(priceUsage({...vl,inputTokens:256001}).costCny,null)
})

test('runtime snapshots replace live projection and preserve legacy history exactly once',()=>{
 const usage=createFrontendUsage();usage.add(1,report)
 const counters={requests:2,missingReports:0,unpricedReports:0,pricedReports:2,reportedCostReports:1,estimatedCostReports:1,failedRequests:1,cancelledRequests:0,costCny:.1,costUsd:.2}
 const row={...counters,provider:'qwen',service:'llm',model:'qwen3-vl-plus',pricingRegion:'cn-beijing',feature:'profile',source:null}
 const summary={...counters,rows:[row],features:[row],runs:[{...row,runId:'profile-run'}],recent:[],startedAt:'2026-10-18T00:00:00.000Z',truncated:false,priceDate:'2026-10-18'}
 const value={...summary,history:summary,persistenceError:null,coverage:['nova_models','external_agent_tokens_unavailable']}
 assert.equal(usage.setRuntimeSnapshot(value),true)
 assert.equal(usage.setRuntimeSnapshot(value),true)
 const snapshot=usage.snapshot()
 assert.equal(snapshot.requests,2)
 assert.equal(snapshot.history.requests,3)
 assert.equal(snapshot.history.features.find(r=>r.feature==='legacy').requests,1)
 assert.equal(snapshot.history.costUsd,.2)
 assert.equal(usage.setRuntimeSnapshot({...value,history:{...summary,costUsd:-1}}),false)
})
test('UI preserves USD charges and shows feature/task/outcome attribution',async()=>{
 const {frontendUsageText}=await import('../src/renderer/frontend-usage.mjs')
 const view={requests:1,pricedReports:1,reportedCostReports:1,estimatedCostReports:0,costCny:0,costUsd:.02,missingReports:0,unpricedReports:0,rows:[],features:[],runs:[],recent:[]}
 assert.match(frontendUsageText(view),/\$0.0200/)
 assert.doesNotMatch(frontendUsageText(view),/¥0/)
})
test('Qwen Plus thinking pricing is explicit and embedding requires only input',()=>{
 const plus={...report,model:'qwen-plus',inputTokens:1000,outputTokens:100,reasoningMode:'enabled'}
 assert.equal(priceUsage(plus).costCny,.0016)
 assert.equal(priceUsage({...plus,reasoningMode:'disabled'}).costCny,.001)
 // No mode: thinking only when reasoning tokens came back.
 assert.equal(priceUsage({...plus,reasoningMode:undefined}).costCny,.001)
 assert.equal(priceUsage({...plus,reasoningMode:undefined,reasoningTokens:1}).costCny,.0016)
 assert.equal(priceUsage({...report,service:'embedding',model:'text-embedding-v4',inputTokens:1000,outputTokens:undefined}).costCny,.0005)
})

test('usage cost values keep exactly the coin components and inclusion rules of usageCostText',async()=>{
 const {usageCostValues,formatUsageMoney,usageCostText}=await import('../src/renderer/frontend-usage.mjs')
 const views=[
  {},
  {costCny:0,pricedReports:0,estimatedCostReports:0,reportedCostReports:0},
  {costCny:.0006,pricedReports:1,estimatedCostReports:1,reportedCostReports:0},
  {costCny:0,pricedReports:2,estimatedCostReports:undefined,reportedCostReports:0},
  {costCny:0,pricedReports:2,estimatedCostReports:1,reportedCostReports:1},
  {costCny:.0001,reportedCostReports:1,costUsd:0},
  {costUsd:.02,pricedReports:1,reportedCostReports:1},
  {costUsd:.00005,costCny:0,pricedReports:0,estimatedCostReports:0,reportedCostReports:0},
  {requests:2,pricedReports:2,costCny:.5},
 ]
 for(const view of views){
  const values=usageCostValues(view)
  // usageCostText stays the byte-for-byte contract; only formatting separators differ in the new helper.
  const mirrored=values.map(({value,currency})=>formatUsageMoney(value,currency)).join(' + ')||usageCostText({})
  assert.equal(mirrored,usageCostText(view),JSON.stringify(view))
  assert.deepEqual(values.map(({currency})=>currency),usageCostValues(view).map(({currency})=>currency))
 }
 assert.deepEqual(usageCostValues({costCny:0,reportedCostReports:1,costUsd:.02}),[{currency:'USD',value:.02}])
 assert.deepEqual(usageCostValues({costCny:.1,reportedCostReports:1}),[{currency:'CNY',value:.1},{currency:'USD',value:0}])
 assert.deepEqual(usageCostValues(undefined),[])
})

test('usage money formatting groups thousands, keeps four decimals and never displays zero for tiny charges',async()=>{
 const {formatUsageMoney}=await import('../src/renderer/frontend-usage.mjs')
 assert.equal(formatUsageMoney(1234.5678,'CNY'),'¥1,234.5678')
 assert.equal(formatUsageMoney(1234567.8912,'USD'),'$1,234,567.8912')
 assert.equal(formatUsageMoney(0,'CNY'),'¥0.0000')
 assert.equal(formatUsageMoney(.0001,'CNY'),'¥0.0001')
 assert.equal(formatUsageMoney(.00005,'CNY'),'< ¥0.0001')
 assert.equal(formatUsageMoney(.00005,'USD'),'< $0.0001')
 assert.equal(formatUsageMoney(undefined,'CNY'),'¥0.0000')
})

test('usage count formatting uses zh-CN thousands separators',async()=>{
 const {formatUsageCount}=await import('../src/renderer/frontend-usage.mjs')
 assert.equal(formatUsageCount(0),'0')
 assert.equal(formatUsageCount(25),'25')
 assert.equal(formatUsageCount(1234567),'1,234,567')
 assert.equal(formatUsageCount(NaN),'0')
})
