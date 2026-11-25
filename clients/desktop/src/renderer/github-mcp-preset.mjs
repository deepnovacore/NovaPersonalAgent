/**
 * GitHub's hosted MCP server on its read-only endpoint. Names come from the server's published tool
 * snapshots and only include tools that declare readOnlyHint and fit the front-brain schema subset:
 * get_file_contents and list_commits carry an `x-mcp-header` keyword and would fail the whole server.
 */
export const GITHUB_MCP_SERVER = 'github'
export const GITHUB_MCP_TOOLS = Object.freeze([
  'get_me', 'search_issues', 'search_pull_requests', 'issue_read',
  'pull_request_read', 'list_issues', 'list_pull_requests', 'search_repositories',
])

export function githubMcpPreset() {
  return {
    enabled: true,
    transport: 'streamable-http',
    url: 'https://api.githubcopilot.com/mcp/readonly',
    headers: {authorization: 'Bearer ${NOVA_GITHUB_TOKEN}', 'X-MCP-Toolsets': 'context,repos,issues,pull_requests'},
    exposeTo: {frontbrain: true, codex: false},
    tools: Object.fromEntries(GITHUB_MCP_TOOLS.map(name => [name, {enabled: true, timeoutMs: 10000, maxResultBytes: 131072, maxCallsPerTurn: 4}])),
  }
}
