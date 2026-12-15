/** A provider failure whose message carries only a stable classification. */
export class GatewayError extends Error {
  constructor(readonly classification: string) {
    // Python interpolates the CPython exception type name here. That name cannot
    // exist in Node, so this uses a stable classification instead, the same choice
    // made for ExecutorContractError. Intake records only fixed failure categories;
    // a model port failure reaches the reducer as `port_failure`.
    super(`模型请求失败（${classification}）`)
    this.name = 'GatewayError'
  }
}
