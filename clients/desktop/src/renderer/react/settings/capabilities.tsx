import React, { useRef, useState } from 'react';
import { Action, Card, Field } from './controls';
import { t } from '../../locale.mjs';
import {moduleIcons} from './icons';
import { GITHUB_MCP_SERVER, githubMcpPreset } from '../../github-mcp-preset.mjs';
import { FLOO_MCP_SERVER, flooMcpPreset } from '../../floo-mcp-preset.mjs';
const PRESET = { url: 'https://dashscope.aliyuncs.com/api/v1/mcps/WebSearch/mcp', tool: 'bailian_web_search', headers: { authorization: 'Bearer ${DASHSCOPE_API_KEY}' } };
const DEFAULT_TOOL = { enabled: false, timeoutMs: 8000, maxResultBytes: 32768, maxCallsPerTurn: 2 };
function Mapping({ label, value, change }: any) { const [error, setError] = useState(''), [local, setLocal] = useState<string | null>(null); const text = Object.entries(value ?? {}).map(([k, v]) => `${k}=${v}`).join('\n'); return <><Field label={label} type="textarea" value={local ?? text} onChange={(s: string) => { setLocal(s); try {
    const entries = s.split('\n').filter(l => l.trim()).map(line => { const i = line.indexOf('='); if (i < 1)
        throw Error(); return [line.slice(0, i).trim(), line.slice(i + 1)]; });
    change(Object.fromEntries(entries));
    setLocal(null);
    setError('');
}
catch {
    setError(t('字段格式无效，请检查每行 key=${ENV}。'));
} }}/>{error && <p role="alert">{error}</p>}</>; }
export function ModuleToggle({ name, label, view, stage }: any) { const module = view.capabilitiesDocument?.modules?.[name] ?? {}, running = view.capabilities?.runtime?.modules?.[name]; return <><Field label={label} icon={moduleIcons[name]} type="checkbox" value={module.enabled ?? name !== 'knowledge'} onChange={(enabled: boolean) => { const doc = structuredClone(view.capabilitiesDocument ?? { version: 1 }); doc.modules ??= {}; doc.modules[name] = { ...module, enabled }; stage({ capabilitiesDocument: doc }); }}/>{running?.reason && <p className="hint">{t('运行状态')} · {running.reason}</p>}</>; }
export function CapabilitiesPanel({ view, stage, api }: any) { const doc = view.capabilitiesDocument ?? { version: 1 }, modules = doc.modules ?? {}, [probes, setProbes] = useState<any>({}), [busy, setBusy] = useState(false); const lock = useRef(false); function update(fn: any) { const next = structuredClone(doc); fn(next); stage({ capabilitiesDocument: next }); } const changeModule = (name: string, patch: any) => update((n: any) => { n.modules ??= {}; n.modules[name] = { ...n.modules[name], ...patch }; }); async function probe(server: string) { if (lock.current)
    return; lock.current = true; setBusy(true); setProbes((p: any) => ({ ...p, [server]: { status: 'checking' } })); try {
    const r = await api.probeCapabilities({ document: doc, server });
    setProbes((p: any) => ({ ...p, [server]: r }));
}
catch {
    setProbes((p: any) => ({ ...p, [server]: { status: 'failed', reason: 'unavailable', tools: [] } }));
}
finally {
    lock.current = false;
    setBusy(false);
} } if (view.capabilitiesDocument === null && typeof view.capabilitiesRevision !== 'string')
    return <p>{t('注册表无法安全显示，请在本机修正文件，凭据改用 ${ENV} 引用。')}{view.capabilities?.path}</p>; return <div id="capabilities-editor">{view.capabilitiesDocument === null && <p>{t('注册表无法安全显示；修改下方草稿并保存可替换该文件，凭据改用 ${ENV} 引用。')}{view.capabilities?.path}</p>}<section className="mcp-module"><ModuleToggle name="search" label="搜索" view={view} stage={stage}/><div className="mcp-module-config"><Field label="搜索服务" value={modules.search?.provider ?? 'tavily'} options={['tavily', 'mcp']} onChange={(provider: string) => changeModule('search', { provider })}/>{modules.search?.provider === 'mcp' && (() => { const mcp = modules.search.mcp ?? PRESET; const change = (p: any) => changeModule('search', { mcp: { ...mcp, ...p } }); return <><p>{t('百炼预设需 DashScope 凭据；真实接入验证尚未完成，默认搜索仍为 Tavily。')}</p><Action action={() => changeModule('search', { mcp: structuredClone(PRESET) })}>{t('使用百炼 WebSearch 预设')}</Action><Field label="MCP 地址" value={mcp.url} onChange={(url: string) => change({ url })}/><Field label="原始搜索工具名" value={mcp.tool} onChange={(tool: string) => change({ tool })}/><Mapping label="搜索请求头（每行 key=${ENV}）" value={mcp.headers} change={(headers: any) => change({ headers })}/><Action disabled={busy} action={() => probe('$search')}>{t('检测搜索连接（仅 tools/list）')}</Action><p role="status">{probes.$search?.status ?? t('未检测')}</p></>; })()}</div></section><section className="mcp-module"><ModuleToggle name="knowledge" label="知识库" view={view} stage={stage}/><Field label="向编程执行器开放知识库" type="checkbox" value={modules.knowledge?.exposeToCodex ?? false} onChange={(exposeToCodex: boolean) => changeModule('knowledge', { exposeToCodex })}/></section><GitHubPreset doc={doc} view={view} update={update}/><FlooPreset doc={doc} update={update}/>{Object.entries(doc.mcpServers ?? {}).map(([name, server]: any) => <ServerEditor key={name} {...{ name, server, probes, busy, probe, update }} status={(view.capabilities?.runtime?.servers ?? view.capabilities?.status?.servers ?? []).find((s: any) => s.name === name)}/>)}</div>; }
function ServerEditor({ name, server, probes, busy, probe, update, status }: any) { const [toolName, setToolName] = useState(''); const change = (p: any) => update((n: any) => { n.mcpServers[name] = { ...n.mcpServers[name], ...p }; }), remove = () => update((n: any) => delete n.mcpServers[name]); if (!server || typeof server !== 'object' || Array.isArray(server))
    return <details><summary>{name} · {t('配置失败（配置格式无效）')}</summary><Action action={remove}>{t('删除无效服务器')}</Action></details>; return <details data-server={name}><summary>{name} · {server.enabled === false ? t('已停用') : t(({ ready: '已连接', configured: '已配置', failed: '连接失败', disabled: '已停用' } as any)[status?.status] ?? '已配置')}{status?.codex ? ' · Codex ' + status.codex.status : ''}</summary><p>{[status?.reason, status?.codex?.reason].filter(Boolean).join(' · ')}</p><Field label={`${name} 启用`} type="checkbox" value={server.enabled ?? true} onChange={(enabled: boolean) => change({ enabled })}/><Field label={`${name} 传输`} value={server.transport ?? 'streamable-http'} options={['streamable-http', 'stdio']} onChange={(transport: string) => update((n: any) => { const { url, headers, command, args, env, ...common } = n.mcpServers[name]; n.mcpServers[name] = { ...common, transport, ...(transport === 'stdio' ? { command: 'node', args: [], env: {} } : { url: 'https://example.com/mcp', headers: {} }) }; })}/>{server.transport === 'stdio' ? <><Field label={`${name} 命令`} value={server.command} onChange={(command: string) => change({ command })}/><Field label={`${name} 参数（每行一项）`} type="textarea" value={(server.args ?? []).join('\n')} onChange={(s: string) => change({ args: s ? s.split('\n') : [] })}/><Mapping label={`${name} 环境变量（每行 KEY=\${ENV}）`} value={server.env} change={(env: any) => change({ env })}/></> : <><Field label={`${name} 地址`} value={server.url} onChange={(url: string) => change({ url })}/><Mapping label={`${name} 请求头（每行 key=\${ENV}）`} value={server.headers} change={(headers: any) => change({ headers })}/></>}{['frontbrain', 'codex'].map(c => <Field key={c} label={`${name} 对 ${c === 'frontbrain' ? t('前台') : 'Codex'} 开放`} type="checkbox" value={server.exposeTo?.[c] ?? c === 'codex'} onChange={(v: boolean) => change({ exposeTo: { frontbrain: false, codex: true, ...server.exposeTo, [c]: v } })}/>)}<Action disabled={busy} action={() => probe(name)}>{t('检测连接与工具（仅 tools/list）')}</Action><p role="status">{probes[name] ? t('上次检测 {0}{1} · 修改连接后请重新检测', probes[name].status, probes[name].reason ? ' · ' + probes[name].reason : '') : t('尚未检测连接')}</p>{[...new Set([...Object.keys(server.tools ?? {}), ...(probes[name]?.tools ?? []).map((t: any) => t.name)])].map((tool: any) => { const v = server.tools?.[tool] ?? DEFAULT_TOOL, meta = probes[name]?.tools?.find((t: any) => t.name === tool), changeTool = (p: any) => change({ tools: { ...server.tools, [tool]: { ...v, ...p } } }); return <fieldset key={tool}><legend>{tool}</legend>{meta && <p>{t(meta.readOnlyHint ? '声明只读' : '未声明只读')} · {meta.description}</p>}<Field label={`${name}/${tool} 允许调用`} type="checkbox" value={v.enabled} onChange={(enabled: boolean) => changeTool({ enabled })}/>{[['timeoutMs', '超时 ms', 60000], ['maxResultBytes', '结果字节', 1048576], ['maxCallsPerTurn', '每轮次数', 32]].map(([k, l, max]) => <Field key={k} label={`${tool} ${t(l)}`} type="number" min={1} max={max} value={v[k]} onChange={(value: number) => { if (Number.isFinite(value) && value >= 1 && value <= Number(max))
    changeTool({ [k]: value }); }}/>)}</fieldset>; })}<Field label={`${name} 添加原始工具名`} value={toolName} onChange={setToolName}/><Action action={() => { if (toolName && !Object.hasOwn(server.tools ?? {}, toolName)) {
    change({ tools: { ...server.tools, [toolName]: { ...DEFAULT_TOOL } } });
    setToolName('');
} }}>{t('添加工具（默认不启用）')}</Action><Action action={remove}>{t('删除服务器')}</Action></details>; }

/** One-click Floo server; read tools on, write tools off, nothing sent until settings are saved. */
function FlooPreset({ doc, update }: any) {
    if (doc.mcpServers?.[FLOO_MCP_SERVER])
        return null;
    return <section className="mcp-module"><p>{t('Floo 应用：对话时通过 Floo 官方 MCP 查看组织、应用、部署和日志；创建应用、部署和改环境变量等写工具默认关闭，需逐个开启。')}</p><p>{t('需先在启动环境中设置 FLOO_KEY（Floo API 密钥）。')}</p><Action action={() => update((n: any) => { n.mcpServers ??= {}; n.mcpServers[FLOO_MCP_SERVER] = flooMcpPreset(); })}>{t('添加 Floo')}</Action></section>;
}

/** One-click read-only GitHub server; nothing is sent until the settings are saved. */
function GitHubPreset({ doc, view, update }: any) {
    if (doc.mcpServers?.[GITHUB_MCP_SERVER])
        return null;
    const ready = view.githubAuth === 'gh' || view.secretsPresent?.githubToken === true;
    return <section className="mcp-module"><p>{t('GitHub 查询：对话时通过 GitHub 官方 MCP 只读端点查询仓库、issue 和 PR；结果不进入记忆和时间线。')}</p>{!ready && <p>{t('需先在 API 密钥中填写 GitHub 令牌，或在连接器中选择使用本机 gh 登录。')}</p>}<Action action={() => update((n: any) => { n.mcpServers ??= {}; n.mcpServers[GITHUB_MCP_SERVER] = githubMcpPreset(); })}>{t('添加 GitHub（只读）')}</Action></section>;
}
