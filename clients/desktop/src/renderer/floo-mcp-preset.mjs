/**
 * Floo's hosted MCP server. Floo runs production web apps for agents (hosting, Postgres,
 * auth, scheduled jobs and storage), managed through MCP. Read tools are enabled by
 * default; tools that change an app (create_app, plan_deploy, set_env_var) are listed but
 * disabled, so nothing with side effects runs until the user turns a tool on explicitly.
 * The key is referenced as ${FLOO_KEY} and never stored in the preset itself.
 */
export const FLOO_MCP_SERVER = 'floo'
export const FLOO_MCP_READ_TOOLS = Object.freeze([
  'list_orgs', 'list_apps', 'list_deploys', 'get_logs',
])
export const FLOO_MCP_WRITE_TOOLS = Object.freeze([
  'create_app', 'plan_deploy', 'set_env_var',
])

export function flooMcpPreset() {
  const bounds = {timeoutMs: 10000, maxResultBytes: 131072, maxCallsPerTurn: 4}
  return {
    enabled: true,
    transport: 'streamable-http',
    url: 'https://api.getfloo.com/mcp',
    headers: {authorization: 'Bearer ${FLOO_KEY}'},
    exposeTo: {frontbrain: true, codex: false},
    tools: Object.fromEntries([
      ...FLOO_MCP_READ_TOOLS.map(name => [name, {enabled: true, ...bounds}]),
      ...FLOO_MCP_WRITE_TOOLS.map(name => [name, {enabled: false, ...bounds}]),
    ]),
  }
}
