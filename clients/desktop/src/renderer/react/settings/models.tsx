import React, { useEffect, useRef, useState } from 'react';
import { t, message, shown } from '../../locale.mjs';

const SECRETS: Record<string, string> = {
    DASHSCOPE_API_KEY: 'dashscopeApiKey', DEEPSEEK_API_KEY: 'deepseekApiKey', OPENAI_API_KEY: 'openaiApiKey',
    GEMINI_API_KEY: 'geminiApiKey', STEPFUN_API_KEY: 'stepfunApiKey', ARK_API_KEY: 'arkApiKey',
    OPENAI_COMPATIBLE_API_KEY: 'openaiCompatibleApiKey', SELF_HOSTED_LLM_API_KEY: 'selfHostedLlmApiKey',
};
const TEXT = ['qwen', 'deepseek', 'openai', 'gemini', 'stepfun', 'ark', 'openai-compatible', 'self-hosted'];
// Keep lane admission aligned with runtime/config/model-routes and settings-store.
const LANES = [
    { id: 'conversationText', label: '对话文本', capability: 'text', providers: TEXT.filter(id => id !== 'stepfun'), follow: false },
    { id: 'voice', label: '主对话语气', capability: 'text', providers: TEXT, follow: false, auto: true },
    { id: 'support', label: '辅助与后台', capability: 'text', providers: TEXT, follow: true },
    { id: 'fast', label: '记忆提取', capability: 'text', providers: TEXT, follow: true },
    { id: 'compressor', label: '上下文压缩', capability: 'text', providers: TEXT, follow: true },
    { id: 'watch', label: '视觉监控', capability: 'vision', providers: ['qwen', 'deepseek', 'stepfun', 'ark', 'openai-compatible'], follow: false },
    { id: 'embedding', label: '知识与记忆嵌入', capability: 'embedding', providers: ['dashscope'], follow: false },
];
/**
 * A lane needs a new choice when its effective provider has no key (the
 * 「（当前不可用）」 state). An empty lane keeps its meaning: follow the
 * conversation model, or the runtime default.
 */
export function needsProviderChoice(provider: string, available: string[]) {
    return Boolean(provider) && available.length > 0 && !available.includes(provider);
}
/** The runtime's RECOMMENDED_VOICE_MODEL: what an unrouted voice lane uses when a Gemini key is saved. */
export const RECOMMENDED_VOICE = { provider: 'gemini', model: 'gemini-4-hydrogen' };
/**
 * What an automatic voice lane runs on, mirroring runtime resolveVoiceRoute: the recommended Gemini
 * model when a Gemini key is saved, otherwise the support lane (itself following the conversation model).
 */
export function autoVoiceModel(routes: any, hasGeminiKey: boolean, conversation: { provider: string; model: string }) {
    const support = routes?.support;
    const following = support?.provider ? { provider: support.provider, model: support.model } : conversation;
    // As the runtime's resolveVoiceRoute: a self-hosted support lane keeps background text off the cloud, so Gemini is not picked.
    if (hasGeminiKey && following.provider !== 'self-hosted') return RECOMMENDED_VOICE;
    return following;
}
export function ModelRoutesPanel({ view, stage, api, onSaved, onDraftState, saveRef, hidden, active = !hidden, pendingSecrets, clearedSecrets, drafts, assistantName = 'NearSide' }: any) {
    const [custom, setCustom] = useState<Record<string, boolean>>({});
    const [autoPicked, setAutoPicked] = useState<Record<string, string>>({}), autoTried = useRef(new Set<string>());
    const [draft, setDraft] = useState<any>(null), [busy, setBusy] = useState(false), [note, setNote] = useState('');
    const host = view.hostModelRoutes, readonly = Boolean(host?.locked), space = Boolean(host);
    const routes = {...view.modelRoutes, ...draft?.routes};
    async function saveHost() {
        if (!draft) return true;
        if (readonly) return false;
        // A reload in progress: tried again once it is over, not dropped.
        if (busy) return 'busy';
        for (const input of document.querySelectorAll<HTMLInputElement>('#model-routes [data-lane-custom-model]')) {
            if (!input.checkValidity()) { input.reportValidity(); return false; }
        }
        setBusy(true); setNote('');
        try {
            const result = await api.set({settingsPatch: {modelRoutes: draft.routes, hostModelRoutesVersion: draft.version}});
            onSaved?.(result);
            if (result?.saved === true) { setDraft(null); onDraftState?.({ hostDirty: false, autoLanes: [], draftKey: 'null' }); setNote(''); return true; }
            else if (result?.operationStatus === 'busy') return 'busy';
            else setNote(result?.problems?.[0] ?? message('模型选择未保存，请检查配置后重试。'));
        } catch { setNote(message('模型选择未保存，请检查配置后重试。')); }
        finally { setBusy(false); }
        return false;
    }
    // A choice the system made for an unusable model saves like the user's own, and its note stays while this page is open.
    const autoLanes = Object.keys(autoPicked).sort().join(','), hostDirty = Object.keys(draft?.routes ?? {}).length > 0;
    const draftKey = JSON.stringify(draft ?? null);
    useEffect(() => { onDraftState?.({ hostDirty, autoLanes: autoLanes ? autoLanes.split(',') : [], draftKey }); }, [hostDirty, autoLanes, draftKey]);
    if (saveRef) saveRef.current = saveHost;
    async function reloadHost() {
        if (busy) return;
        setBusy(true);
        // Re-reading refreshes what the Space has; the user's own unsaved choices stay and now apply on top of the latest version
        // (only the lanes they edited change; a lane the system picked is dropped, so everything another device saved stays).
        try { const result = await api.get(); onSaved?.(result); if (!hostDirty) { setDraft(null); setCustom({}); setAutoPicked({}); } else { const latest = result?.hostModelRoutes?.version; if (Number.isSafeInteger(latest)) { const own = (routes: any) => Object.fromEntries(Object.entries(routes ?? {}).filter(([lane]) => !(lane in autoPicked))); setDraft((previous: any) => { if (!previous) return previous; const routes = own(previous.routes); return Object.keys(routes).length ? { version: latest, routes } : null; }); setAutoPicked({}); } } setNote(''); }
        catch { setNote(message('模型选择暂时无法读取，请稍后重试。')); }
        finally { setBusy(false); }
    }
    const catalog = view.modelCatalog, secrets = view.secretsPresent ?? {};
    // A key typed under API 密钥 counts and a key being cleared does not: both are saved together
    // with the routes. A Space saves its routes on its own, so only stored keys count there.
    const hasKey = (keyName: string) => {
        const id = SECRETS[keyName];
        if (!space && clearedSecrets?.has?.(id)) return false;
        return Boolean(secrets[id] || (!space && pendingSecrets?.has?.(id)));
    };
    const lanes = LANES.map(lane => {
        const route = routes?.[lane.id];
        const provider = route?.provider ?? (!space && lane.id === 'conversationText' ? view.cascadedLlmProvider : '') ?? '';
        const model = route?.model ?? (!space && lane.id === 'conversationText' ? view.cascadedLlmModels?.[provider] : '') ?? '';
        const providers = (catalog?.providers ?? []).filter((p: any) => lane.providers.includes(p.id) && p.capabilities.includes(lane.capability) && (p.id === 'self-hosted' || hasKey(p.keyName)));
        const choices = (id: string) => (catalog?.models ?? []).filter((m: any) => m.provider === id && m.capabilities.includes(lane.capability));
        return { lane, provider, model, providers, choices };
    });
    const stageRoute = (laneId: string, provider: string, model: string) => {
        const route = provider ? {provider, model} : null;
        if (space) setDraft((previous: any) => ({version: previous?.version ?? host.version, routes: {...previous?.routes, [laneId]: route}}));
        else stage({modelRoutes: {[laneId]: route}, ...(laneId === 'conversationText' && provider ? {cascadedLlmProvider: provider, cascadedLlmModels: {[provider]: model}} : {})});
    };
    // Once per lane and key set: replace an unusable choice with the first provider that has a key.
    const signature = lanes.map(({ lane, provider, providers }) => `${lane.id}:${provider}:${providers.map((p: any) => p.id).join(',')}`).join('|');
    useEffect(() => {
        // Only while the user is looking at this page, so an unrelated save never carries an unseen switch.
        if (readonly || busy || hidden || !active) return;
        const picked: Record<string, string> = {};
        for (const { lane, provider, providers, choices } of lanes) {
            const ids = providers.map((p: any) => p.id), key = `${lane.id}:${provider}:${ids.join(',')}`;
            const next = providers.find((p: any) => hasKey(p.keyName));
            if (!next || !needsProviderChoice(provider, ids) || autoTried.current.has(key)) continue;
            autoTried.current.add(key);
            stageRoute(lane.id, next.id, choices(next.id)[0]?.id ?? '');
            picked[lane.id] = next.label;
        }
        if (Object.keys(picked).length) setAutoPicked(previous => ({ ...previous, ...picked }));
    }, [signature, readonly, busy, hidden, active]);
    // A note says which provider the system chose until the user picks that lane themselves.
    const noted = (laneId: string) => Boolean(autoPicked[laneId]);
    if (!catalog?.providers?.length) return <div id="model-routes" hidden={hidden}><p className="hint">{t('模型目录暂时不可用，请重启后台后重试。')}</p></div>;
    return <div id="model-routes" hidden={hidden}>{space && <p className="hint">{t(host.source === 'environment' ? '模型选择由启动配置管理，当前只读。' : host.source === 'unavailable' ? '模型选择暂时无法读取，请稍后重试。' : '电脑与手机共用这些模型选择。')}</p>}{lanes.map(({ lane, provider, model, providers, choices }) => {
        const models = choices(provider), isCustom = custom[lane.id] === true || !models.some((m: any) => m.id === model);
        const save = (provider: string, model: string) => { setAutoPicked(previous => { if (!(lane.id in previous)) return previous; const next = { ...previous }; delete next[lane.id]; return next; }); stageRoute(lane.id, provider, model); };
        const auto = lane.auto === true && !provider;
        const conversation = lanes.find(entry => entry.lane.id === 'conversationText')!;
        const running = auto ? autoVoiceModel(routes, hasKey('GEMINI_API_KEY'), { provider: conversation.provider, model: conversation.model }) : null;
        const runningLabel = running ? ((catalog?.models ?? []).find((m: any) => m.provider === running.provider && m.id === running.model)?.label ?? running.model ?? '') : '';
        const recommended = (m: any) => lane.auto === true && m.provider === RECOMMENDED_VOICE.provider && m.id === RECOMMENDED_VOICE.model;
        const hint = lane.auto === true ? t('定时任务、主动消息、日记等进对话的文字，用它按{0}的口吻来写', assistantName) : t(lane.follow ? '默认跟随对话模型' : '用于该能力的全部调用');
        return <div key={lane.id} className="model-route-row" data-lane={lane.id}><div className="model-route-copy"><strong>{t(lane.label)}</strong><small>{hint}</small></div><div className="model-route-controls">
            <select data-lane-provider={lane.id} aria-label={t('{0}服务商', t(lane.label))} value={provider} disabled={readonly || busy} onChange={e => { const next = e.target.value; setCustom(c => ({ ...c, [lane.id]: false })); save(next, choices(next)[0]?.id ?? ''); }}>
                <option value="">{t(lane.auto === true ? '自动（推荐）' : lane.follow ? '跟随对话模型' : '使用默认模型')}</option>
                {providers.map((p: any) => <option key={p.id} value={p.id}>{lane.auto === true && p.id === RECOMMENDED_VOICE.provider ? t('{0}（推荐）', p.label) : p.label}</option>)}
                {provider && !providers.some((p: any) => p.id === provider) && <option value={provider} disabled>{t('{0}（当前不可用）', provider)}</option>}
            </select>
            {auto ? <select data-lane-model={lane.id} aria-label={t('{0}模型', t(lane.label))} value="__auto__" disabled><option value="__auto__">{runningLabel || t('使用默认模型')}</option></select>
            : <select data-lane-model={lane.id} aria-label={t('{0}模型', t(lane.label))} value={isCustom ? '__custom__' : model} disabled={readonly || busy || !provider} onChange={e => { const value = e.target.value; setCustom(c => ({ ...c, [lane.id]: value === '__custom__' })); if (value !== '__custom__') save(provider, value); }}>
                {models.map((m: any) => <option key={m.id} value={m.id}>{recommended(m) ? t('{0}（推荐）', m.label) : m.label}</option>)}<option value="__custom__">{t('自定义模型 ID…')}</option>
            </select>}
            <input type="text" maxLength={256} data-lane-custom-model={lane.id} aria-label={t('{0}自定义模型 ID', t(lane.label))} placeholder={t('输入模型 ID')} hidden={!provider || !isCustom} disabled={readonly || busy || !provider || !isCustom} required value={model} onChange={e => { const value = e.target.value; e.target.setCustomValidity(value.trim() && !/[\u0000-\u001f\u007f]/u.test(value) ? '' : t('输入模型 ID')); save(provider, value.trim()); }}/>
            {auto && <small className="model-route-auto" role="status">{t('正在用 {0}', runningLabel || t('默认模型'))}{running?.model !== RECOMMENDED_VOICE.model ? t('，有 Gemini 密钥时自动改用 Gemini 4 Hydrogen') : ''}</small>}
            {noted(lane.id) && <small className="model-route-autopick" role="status">{t('已按已配置的密钥选择 {0}', autoPicked[lane.id])}</small>}
        </div></div>;
    })}{space && <><button type="button" disabled={busy} onClick={reloadHost}>{t('重新读取模型选择')}</button><p role="status">{shown(note) || (host.version !== host.applied_version ? t('已保存，待重启') : '')}</p></>}<p className="hint">{t('编程执行器与 ChatGPT 账号分别在「编程」「API 密钥」中配置。')}</p></div>;
}
