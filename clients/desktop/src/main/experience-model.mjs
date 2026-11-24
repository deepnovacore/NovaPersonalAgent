import {capabilityEnvironment,textModelEnvironment} from './backend.mjs'
import {conversationIsLocal} from './local-models/settings.mjs'

export async function completeConfiguredExperience({settings,secrets,environment={},configureLocal,onUsage,loadRuntime=()=>import('@nova-personal-agent/runtime')},messages,signal){
 const runtime=await loadRuntime()
 const routes=Object.fromEntries(Object.entries(settings.modelRoutes??{}).filter(([,route])=>route))
 const env={...capabilityEnvironment(settings,secrets,environment),...textModelEnvironment(settings),...(environment.MODEL_ROUTES?{}:{MODEL_ROUTES:JSON.stringify(routes)})}
 if(settings.modelService==='local')await configureLocal?.(env)
 const config=runtime.loadSettings(env,true)
 const route=runtime.resolveModelRoute(config,'conversationText')??{...runtime.resolveSelectedModelConnection(config),model:config.cascade_llm_model}
 // Null lets the caller use the hosted trial model, which a user who chose local models did not ask for.
 if(!route.provider||route.missing){if(conversationIsLocal(settings))throw Error('experience_unavailable');return null}
 const gateway=runtime.buildModelRouteGateway(route,{clock:new runtime.RealClock(),protocol:config.openai_compatible_protocol,...(onUsage?{onUsage}:{})})
 const response=await gateway.complete({model:route.model,system:messages[0]?.role==='system'?messages[0].content:'',prompt:JSON.stringify(messages.filter(message=>message.role!=='system')),reasoning:'disabled',signal,usage:{feature:'conversation',operation:'experience'}})
 return response.text
}
