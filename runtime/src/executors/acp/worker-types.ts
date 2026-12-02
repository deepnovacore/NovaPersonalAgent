export interface WorkerPermissionRequest {
  sessionId:string
  toolCallId:string
  kind?:string|null
  summary:string
  /** Every target lies inside the worker's workspace and no command runs. */
  contained?:boolean
  allowOnce:boolean
}
