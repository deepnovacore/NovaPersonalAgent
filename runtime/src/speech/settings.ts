import {loadSettings,type Settings} from '../config/config.js'

/** Everything the TTS selection reads. Integrated loading deliberately never touches these names, so speech loads them itself. */
export const TTS_ENVIRONMENT=['CASCADE_TTS_PROVIDER','COMPATIBLE_TTS_BASE_URL','COMPATIBLE_TTS_API_KEY','COMPATIBLE_TTS_MODEL','COMPATIBLE_TTS_VOICE','COMPATIBLE_TTS_SEND_SAMPLE_RATE',
 'SELF_HOSTED_TTS_URL','SELF_HOSTED_TTS_API_KEY','GEMINI_API_KEY','GEMINI_TTS_MODEL','GEMINI_TTS_VOICE',
 'DOUBAO_BIGMODEL_API_KEY','DOUBAO_TTS_ENDPOINT','DOUBAO_TTS_RESOURCE_ID','DOUBAO_TTS_VOICE','DOUBAO_TTS_OUTPUT_SAMPLE_RATE'] as const
/** Settings holding only the TTS selection from `environment`, whatever the pipeline mode; undefined when they do not load. */
export function loadSpeechSettings(environment:Readonly<Record<string,string|undefined>>):Settings|undefined{
 const subset:Record<string,string|undefined>={PIPELINE_MODE:'cascaded'}
 for(const name of TTS_ENVIRONMENT)if(environment[name]!==undefined)subset[name]=environment[name]
 try{return loadSettings(subset)}catch{return undefined}
}
/** Cascaded settings already carry the TTS fields; any other mode reads them from the environment. */
export function speechSettings(settings:Settings,environment:Readonly<Record<string,string|undefined>>):Settings|undefined{
 return settings.pipeline_mode==='cascaded'?settings:loadSpeechSettings(environment)
}
