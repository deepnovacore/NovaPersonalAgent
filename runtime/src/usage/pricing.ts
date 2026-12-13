import {hostProvider, type UsageReport} from '../realtime/usage.js'
/** The day these prices were read from each vendor's own page; clients/flutter/lib/usage/usage_pricing.dart uses the same table. */
export const PRICE_DATE='2026-12-11'
/**
 * One request's list price in the vendor's own currency; never converted. `reported`: the vendor billed this amount
 * (OpenRouter), otherwise an estimate. `unbilled`: a coding plan, paid by subscription, with no price per call.
 */
export interface UsagePrice {costCny:number|null;costUsd?:number;source:string|null;reported?:true;unbilled?:true}
type Report=UsageReport & Required<Pick<UsageReport,'inputTokens'|'outputTokens'|'inputTextTokens'|'inputAudioTokens'|'outputTextTokens'|'outputAudioTokens'|'audioDurationMs'|'characters'|'textBytes'>>
/** Input, cached input and output per million tokens. */
type Rates=readonly [number,number,number]
const unknown:UsagePrice={costCny:null,source:null}
const OPENROUTER='https://openrouter.ai/models'
const VOLC='https://docs.volcengine.com/docs/6561/1359370'
const STEP='https://platform.stepfun.com/docs/zh/pricing/details'
const OPENAI='https://developers.openai.com/api/docs/pricing'
const ALIYUN='https://help.aliyun.com/zh/model-studio/'
const known=(report:UsageReport,fields:readonly (keyof UsageReport)[])=>fields.every(field=>Number.isSafeInteger(report[field])&&(report[field] as number)>=0)
const money=(value:number,usd:boolean,source:string):UsagePrice=>usd?{costCny:null,costUsd:value,source}:{costCny:value,source}
function tokens(report:Report,rates:Rates|null|undefined,source:string,usd=false):UsagePrice {
 if(!rates||!known(report,['inputTokens','outputTokens']))return unknown
 const cached=known(report,['cachedTokens'])?report.cachedTokens!:0
 // More cache hits than input is a broken report, not a price.
 if(cached>report.inputTokens)return unknown
 return money(((report.inputTokens-cached)*rates[0]+cached*rates[1]+report.outputTokens*rates[2])/1e6,usd,source)
}
/** DeepSeek's mainland peak: Beijing time, weekdays 9–12 and 14–18. Public holidays are not modelled (they price as peak). */
export function deepSeekPeak(at:Date):boolean {
 const beijing=new Date(at.getTime()+8*3600_000),day=beijing.getUTCDay(),hour=beijing.getUTCHours()
 return day>=1&&day<=5&&((hour>=9&&hour<12)||(hour>=14&&hour<18))
}

/** Per-request tiers, list prices only: discounts, packs and free quotas are not modelled. */
export function priceUsage(input:UsageReport):UsagePrice {
 const report=input as Report
 if(report.provider==='openrouter'&&typeof report.reportedCostUsd==='number'&&Number.isFinite(report.reportedCostUsd)&&report.reportedCostUsd>=0)return {costCny:null,costUsd:report.reportedCostUsd,reported:true,source:'https://openrouter.ai/docs/cookbook/administration/usage-accounting'}
 if(report.pricingRegion==='plan')return {costCny:null,source:null,unbilled:true}
 if(report.status!=='complete')return unknown
 // The price belongs to the host that served the call: a custom gateway labelled with a vendor's name has none.
 if(report.host!==undefined&&hostProvider(report.host)!==report.provider)return unknown
 try{
  switch(report.service){
   case 'llm':return llm(report)
   case 'embedding':return report.provider==='qwen'&&report.model==='text-embedding-v4'&&['cn-beijing','singapore'].includes(report.pricingRegion!)&&known(report,['inputTokens'])
    ?{costCny:report.inputTokens*(report.pricingRegion==='singapore'?.514:.5)/1e6,source:ALIYUN+'text-embedding-v4'}:unknown
   case 'asr':return asr(report)
   case 'tts':return tts(report)
   case 'realtime':return realtime(report)
   default:return unknown
  }
 }catch{return unknown}
}

function llm(report:Report):UsagePrice {
 const {model,pricingRegion:region}=report,input=known(report,['inputTokens'])?report.inputTokens:null
 if(input===null)return unknown
 switch(report.provider){
  case 'deepseek':{
   const rates=({'deepseek-flash':[2,.04,8],'deepseek-v4-pro':[9,.3,27]} as Record<string,Rates>)[model]
   if(!rates)return unknown
   const at=report.timestamp?new Date(report.timestamp):new Date(),half=deepSeekPeak(at)?1:.5
   return tokens(report,[rates[0]*half,rates[1]*half,rates[2]*half],'https://api-docs.deepseek.com/zh-cn/quick_start/pricing')
  }
  case 'qwen':{
   if(region!=='cn-beijing'&&region!=='singapore')return unknown
   const sg=region==='singapore'
   if(model==='qwen3.7-plus'){
    // No cache price is published: cached input is priced as input.
    if(sg||input>1e6)return unknown
    const [i,o]=input<=256000?[2,8]:[6,24]
    return tokens(report,[i,i,o],ALIYUN+'model-pricing')
   }
   if(['qwen-flash','qwen-flash-2025-07-28'].includes(model)){
    if(input>1e6)return unknown
    return tokens(report,sg?(input<=256000?[.367,.073,2.936]:[1.835,.367,14.678]):input<=128000?[.15,.03,1.5]:input<=256000?[.6,.12,6]:[1.2,.24,12],ALIYUN+'qwen-flash')
   }
   if(['qwen-plus','qwen-plus-latest','qwen-plus-2025-12-01'].includes(model)){
    if(input>1e6)return unknown
    // Thinking output costs more: asked for, or reasoning tokens came back. Cache hits cost a fifth of input.
    const thinking=report.reasoningMode==='enabled'||(report.reasoningTokens??0)>0
    return tokens(report,sg?(input<=256000?[2.936,.587,thinking?29.357:8.807]:[8.807,1.761,thinking?88.071:26.421])
     :input<=128000?[.8,.16,thinking?8:2]:input<=256000?[2.4,.48,thinking?24:20]:[4.8,.96,thinking?64:48],ALIYUN+'qwen-plus')
   }
   if(model==='qwen3-vl-plus'){
    if(input>256000)return unknown
    return tokens(report,sg?(input<=32000?[1.468,.294,11.743]:input<=128000?[2.202,.44,17.614]:[4.404,.881,35.228])
     :input<=32000?[1,.2,10]:input<=128000?[1.5,.3,15]:[3,.6,30],ALIYUN+'qwen3-vl-plus')
   }
   return unknown
  }
  case 'ark':
   if(region!=='cn-beijing'||model!=='doubao-seed-2-0-pro-260215'||input>256000)return unknown
   return tokens(report,input<=32000?[3.2,.64,16]:input<=128000?[4.8,.96,24]:[9.6,1.92,48],'https://docs.volcengine.com/docs/82379/1544106')
  case 'zhipu':
   // Retired from BigModel's page; OpenRouter's list price.
   if(model==='glm-4.5')return tokens(report,[.6,.11,2.2],OPENROUTER,true)
   if(model!=='glm-4.5-air'||input>=128000)return unknown
   return tokens(report,input<32000?[.8,.16,(report.outputTokens??0)<200?2:6]:[1.2,.24,8],'https://docs.bigmodel.cn/cn/guide/start/pricing')
  case 'moonshot':{
   // Same models on both sites: yuan in China, dollars abroad.
   if(region!=='cn-beijing'&&region!=='global')return unknown
   const usd=region==='global'
   const rates=({'kimi-k2.6':usd?[.95,.16,4]:[6.5,1.1,27],'kimi-k2.7-code':usd?[.95,.19,4]:[6.5,1.3,27],'kimi-k2.7-code-highspeed':usd?[1.9,.38,8]:[13,2.6,54],
    'kimi-k3':usd?[3,.3,15]:[20,2,100],'kimi-k3.1-pro':usd?[2,.2,10]:[13,1.3,68],'kimi-k3.1-pro-highspeed':usd?[4,.2,20]:[26,1.3,136]} as Record<string,Rates>)[model]
   return tokens(report,rates,usd?'https://platform.kimi.ai/docs/pricing/chat':'https://platform.kimi.com/docs/pricing/chat',usd)
  }
  case 'minimax':{
   if(region!=='cn-beijing'&&region!=='global')return unknown
   const usd=region==='global',big=input>512000
   const rates=({'minimax-m4':usd?[.8,.05,3.1]:[5,.3,20],'minimax-m3.1-flash':usd?[.15,.015,.6]:[1,.1,4],'minimax-m3':usd?[.3,.06,1.2]:big?[4.2,.84,16.8]:[2.1,.42,8.4]} as Record<string,Rates>)[model.toLowerCase()]
   return tokens(report,rates,usd?OPENROUTER:'https://platform.minimax.cn/docs/guides/pricing',usd)
  }
  case 'anthropic':
   // Haiku's tier is set by the whole prompt, cache reads included.
   return tokens(report,model==='claude-sonnet-5-5'?[2,.1,10]:model==='claude-haiku-5-5'?(input>100000?[.5,.05,2.5]:[.1,.01,.5]):null,'https://platform.claude.com/docs/en/about-claude/pricing',true)
  case 'gemini':
   if(model==='gemini-3.5-flash-lite')return tokens(report,[.3,.03,2.5],'https://aistudio.google.com/docs/pricing',true)
   // Flat to 1M tokens; thinking bills as output (checked 2026-12-13).
   if(model==='gemini-4-hydrogen')return tokens(report,[1.5,.075,7.5],'https://aistudio.google.com/docs/pricing',true)
   // No longer on Google's page; OpenRouter's list price.
   return tokens(report,model==='gemini-3.5-flash'?[1.5,.15,9]:null,OPENROUTER,true)
  case 'xai':
   return tokens(report,({'grok-4.3':[1.25,.2,2.5],'grok-4.20':[1.25,.2,2.5],'grok-4.5':[2,.3,6],'grok-4.6':[2,.5,6],'grok-4.7':[2,.5,6]} as Record<string,Rates>)[model],OPENROUTER,true)
  case 'mistral':
   // No cache price: cached input priced as input.
   return tokens(report,['mistral-small-latest','mistral-small-2603'].includes(model)?[.15,.15,.6]:null,'https://docs.mistral.ai/inference/pricing',true)
  case 'stepfun':
   return tokens(report,({'step-3.5-flash':[.7,.14,2.1],'step-3.7-flash':[1.35,.27,8.1],'step-5':[7,.7,20]} as Record<string,Rates>)[model],STEP)
  case 'siliconflow':
   // Delisted from SiliconFlow's page; OpenRouter's list price.
   return tokens(report,model==='Qwen/Qwen3-235B-A22B-Instruct-2507'?[.09,.09,.55]:null,OPENROUTER,true)
  case 'openai':
   return tokens(report,({'gpt-4.1':[2,.5,8],'gpt-4.1-mini':[.4,.1,1.6]} as Record<string,Rates>)[model],OPENAI,true)
  default:return unknown
 }
}

/** Price per hour of audio, whether in dollars, and where it was read. */
const ASR:Record<string,readonly [number,boolean,string]>={
 'volcengine volc.seedasr.sauc.duration':[1,false,VOLC],'volcengine volc.bigasr.auc_turbo':[4.5,false,VOLC],
 'stepfun stepaudio-2.5-asr':[.45,false,STEP],'stepfun stepaudio-2.5-asr-stream':[4.2,false,STEP],'stepfun stepaudio-3-asr-max':[7.5,false,STEP],
 'zhipu glm-asr-2512':[3.6,false,'https://docs.bigmodel.cn/cn/guide/models/sound-and-video/glm-asr'],'zhipu glm-asr':[3.6,false,'https://docs.bigmodel.cn/cn/guide/models/sound-and-video/glm-asr'],
 'siliconflow FunAudioLLM/SenseVoiceSmall':[0,false,'https://siliconflow.cn/pricing'],'openai whisper-1':[.36,true,OPENAI],
 'groq whisper-large-v3-turbo':[.04,true,'https://console.groq.com/docs/speech-to-text'],'together openai/whisper-large-v3':[.09,true,'https://www.together.ai/pricing'],
}
function asr(report:Report):UsagePrice {
 const rate=ASR[report.provider+' '+report.model]
 if(!rate||!known(report,['audioDurationMs'])||(report.provider==='volcengine'&&report.pricingRegion!=='cn-beijing'))return unknown
 // Groq bills at least ten seconds a request.
 const ms=report.provider==='groq'?Math.max(10_000,report.audioDurationMs):report.audioDurationMs
 return money(ms/3600000*rate[0],rate[1],rate[2])
}
/** Price per million characters, whether in dollars, and where it was read. */
const TTS:Record<string,readonly [number,boolean,string]>={
 'volcengine seed-tts-2.0':[300,false,VOLC],'volcengine seed-tts-1.0':[500,false,VOLC],'zhipu glm-tts':[200,false,'https://open.bigmodel.cn/pricing'],
 'stepfun stepaudio-3-tts':[95,false,STEP],'stepfun stepaudio-2.5-tts':[580,false,STEP],'openai tts-1':[15,true,OPENAI],
 'together hexgrad/Kokoro-82M':[4,true,'https://docs.together.ai/docs/text-to-speech'],
 // Flash and Turbo models; v2 Multilingual and v3/v4 cost twice that.
 'elevenlabs eleven_flash_v2_5':[40,true,'https://elevenlabs.io/pricing/api'],'elevenlabs eleven_turbo_v2_5':[40,true,'https://elevenlabs.io/pricing/api'],
 'elevenlabs eleven_multilingual_v2':[80,true,'https://elevenlabs.io/pricing/api'],'elevenlabs eleven_v3':[80,true,'https://elevenlabs.io/pricing/api'],'elevenlabs eleven_v4':[80,true,'https://elevenlabs.io/pricing/api'],
}
function tts(report:Report):UsagePrice {
 // SiliconFlow bills by UTF-8 bytes: ¥0.05 per thousand.
 if(report.provider==='siliconflow'&&report.model==='FunAudioLLM/CosyVoice2-0.5B')return known(report,['textBytes'])?{costCny:report.textBytes*.05/1000,source:'https://siliconflow.cn/pricing'}:unknown
 const rate=TTS[report.provider+' '+report.model]
 if(!rate||!known(report,['characters'])||(report.provider==='volcengine'&&report.pricingRegion!=='cn-beijing'))return unknown
 return money(report.characters*rate[0]/1e6,rate[1],rate[2])
}
/** Input text, input audio, output text, output audio per million tokens. */
type Realtime=readonly [number,number,number,number]
const QWEN_REALTIME:Record<string,Realtime>={
 'cn-beijing qwen-audio-3.0-realtime-plus':[5,40,40,150],'cn-beijing qwen-audio-3.1-realtime-plus':[5,40,40,150],'cn-beijing qwen-audio-3.0-realtime-flash':[3,30,30,100],
 'singapore qwen-audio-3.0-realtime-plus':[5.995,47.963,47.963,179.861],'singapore qwen-audio-3.0-realtime-flash':[3.372,33.724,33.724,112.413],
 'singapore qwen-audio-3.1-realtime-plus':[5.833,46.667,46.667,175.002],
}
const USD_REALTIME:Record<string,readonly [Realtime,string]>={
 'openai gpt-realtime-2.1-mini':[[.6,10,2.4,20],OPENAI],'openai gpt-realtime-2.1':[[4,32,24,64],OPENAI],'gemini gemini-3.8-live':[[.75,3,4.5,12],'https://aistudio.google.com/docs/pricing'],
}
function realtime(report:Report):UsagePrice {
 if(!known(report,['inputTextTokens','inputAudioTokens','outputTextTokens','outputAudioTokens']))return unknown
 const {inputTextTokens:inText,inputAudioTokens:inAudio,outputTextTokens:outText,outputAudioTokens:outAudio}=report
 if(report.provider==='qwen'){
  // These models publish no cache rate and list context caching as unsupported: never invent a discount.
  const rates=QWEN_REALTIME[report.pricingRegion+' '+report.model]
  if(!rates||(report.cachedTokens??0)>0)return unknown
  // Audio output replaces text output in Qwen's bill.
  const out=outAudio>0?outAudio*rates[3]:outText*rates[2]
  return {costCny:(inText*rates[0]+inAudio*rates[1]+out)/1e6,source:ALIYUN+report.model.replaceAll('.','-')}
 }
 // Cached input is priced as fresh input: a slight overestimate.
 const usd=USD_REALTIME[report.provider+' '+report.model]
 if(!usd)return unknown
 const [rates,source]=usd
 return {costCny:null,costUsd:(inText*rates[0]+inAudio*rates[1]+outText*rates[2]+outAudio*rates[3])/1e6,source}
}
