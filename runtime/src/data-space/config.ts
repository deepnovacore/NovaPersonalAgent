import {homedir} from 'node:os';
import {resolve} from 'node:path';
import {constants,openSync,readFileSync,fstatSync,closeSync} from 'node:fs';
import {z} from 'zod';
import {describeMissingBlockingEnvironment,type Settings} from '../config/config.js';
import {overlaySpaceModelRoutes} from './model-settings.js';
export {readHostModelRoutes,seedHostModelRoutes} from './model-settings.js';

/**
 * An isolated data space (NOVA_SPACE_HOST_CONFIG): a private config that points the runtime at its own
 * personal store and model routes. Fields of the retired relay Host (identity, relay, members) are ignored.
 */
export const hostSpaceConfigSchema=z.object({v:z.union([z.literal(1),z.literal(2)]),mode:z.literal('host'),space:z.string(),personal_path:z.string(),data_mode:z.enum(['isolated','existing']).optional()}).refine(config=>config.v===1||config.data_mode==='existing',{message:'space_config_mode_invalid',path:['data_mode']});
export type HostSpaceConfig=z.infer<typeof hostSpaceConfigSchema>;

export function readHostSpaceConfig(path:string):HostSpaceConfig{const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW);try{const stat=fstatSync(fd);if(stat.size>1024*1024)throw Error('space_config_capacity');if(process.platform!=='win32'&&(stat.mode&0o077)!==0)throw Error('space_config_permissions');return hostSpaceConfigSchema.parse(JSON.parse(readFileSync(fd,'utf8')))}finally{closeSync(fd)}}

export function scopeHostSpaceSettings(settings:Settings,config:HostSpaceConfig):Settings{if(config.data_mode==='existing'){if(config.personal_path!==resolve(settings.blackboard_path.replace(/^~(?=\/)/u,homedir()))+'.personal.json')throw Error('space_existing_data_mismatch');return settings}return {...settings,blackboard_path:config.personal_path+'.blackboard.sqlite',blackboard_owner_id:config.space,knowledge_path:config.personal_path+'.knowledge.sqlite',memory_path:config.personal_path+'.legacy-memory.sqlite',memory_user_id:config.space,workspace_graph_path:config.personal_path+'.memory.sqlite',memory_connection:settings.memory_connection==='disabled'?'disabled':'local',memory_url:'',memory_token:null}}

/** Desktop preflight must see the same model routes as the runtime. */
export function describeHostBlockingEnvironment(environment:NodeJS.ProcessEnv,textConversations=false){
 const configPath=environment.NOVA_SPACE_HOST_CONFIG?resolve(environment.NOVA_SPACE_HOST_CONFIG):undefined;
 return describeMissingBlockingEnvironment(overlaySpaceModelRoutes(environment,configPath),textConversations);
}
