import {z} from 'zod'
import {orchWorkspaceSchema,orchPolicySchema,orchCardSchema,orchSnapshotSchema,workerViewSchema,workerThreadItemSchema,feishuChatChoiceSchema} from './contracts.js'
import type {OrchestrationMethod} from './methods.js'

const workspaces=z.object({workspaces:z.array(orchWorkspaceSchema).max(256)}).strict()
const github=orchSnapshotSchema.shape.github,feishu=orchSnapshotSchema.shape.feishu
export const orchResponseSchemas={
  'orch.workspace.list':workspaces,
  'orch.workspace.bind':workspaces,
  'orch.workspace.unbind':workspaces,
  'orch.workspace.validate':z.object({directory_label:z.string().max(120),origin:z.object({owner:z.string(),name:z.string(),url:z.string()}).strict()}).strict(),
  'orch.workspace.backends':z.object({backends:z.array(z.object({id:z.string(),label:z.string(),installed:z.boolean(),version:z.string().nullable().optional()}).strict())}).strict(),
  'orch.github.status':github,
  'orch.github.connect':github,
  'orch.github.disconnect':github,
  'orch.github.repos':z.object({repos:z.array(z.object({full_name:z.string(),description:z.string(),private:z.boolean(),updated_at:z.string().nullable(),default_branch:z.string().nullable(),bound_workspace_id:z.string().nullable()}).strict())}).strict(),
  'orch.github.bind_repo':github,
  'orch.github.poll_now':github,
  'orch.feishu.status':feishu,
  'orch.feishu.chats':z.object({chats:z.array(feishuChatChoiceSchema).max(500)}).strict(),
  'orch.feishu.configure':feishu,
  'orch.feishu.pause':feishu,
  'orch.feishu.resume':feishu,
  'orch.policy.set':z.object({policies:z.array(orchPolicySchema)}).strict(),
  'orch.card.act':z.union([orchCardSchema,workerViewSchema]),
  'orch.worker.get':z.object({worker:workerViewSchema,thread:z.array(workerThreadItemSchema).max(200),next:z.number().int().nonnegative()}).strict(),
  'orch.worker.input':z.object({worker:workerViewSchema,input_status:z.string()}).strict(),
  'orch.worker.cancel':workerViewSchema,
  'orch.worker.handback':workerViewSchema,
  'orch.worker.resolve':workerViewSchema,
  'orch.worker.permission':z.object({accepted:z.boolean()}).strict(),
} satisfies Record<OrchestrationMethod,z.ZodType>

export function parseOrchResponse(method:string,value:unknown):unknown {
  if(!Object.hasOwn(orchResponseSchemas,method))throw Error('orchestration_method_unknown')
  return orchResponseSchemas[method as OrchestrationMethod].parse(value)
}
