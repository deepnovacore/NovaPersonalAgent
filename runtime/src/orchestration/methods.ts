export const ORCHESTRATION_METHODS=[
  'orch.workspace.list','orch.workspace.bind','orch.workspace.unbind','orch.workspace.backends','orch.workspace.validate',
  'orch.github.status','orch.github.connect','orch.github.disconnect','orch.github.repos','orch.github.bind_repo','orch.github.poll_now',
  'orch.feishu.status','orch.feishu.chats','orch.feishu.configure','orch.feishu.pause','orch.feishu.resume',
  'orch.policy.set',
  'orch.card.act',
  'orch.worker.get','orch.worker.input','orch.worker.cancel','orch.worker.handback','orch.worker.permission','orch.worker.resolve',
] as const
export type OrchestrationMethod=typeof ORCHESTRATION_METHODS[number]

/** These commands never mutate orchestration or personal state (CLI/API reads may still await I/O). */
export const ORCHESTRATION_READ_METHODS=new Set<string>(['orch.worker.get','orch.workspace.list','orch.workspace.backends','orch.workspace.validate','orch.github.status','orch.github.repos','orch.feishu.status','orch.feishu.chats'])
