import {ExperienceSpacesPanel,useExperienceState} from './settings/experience-spaces';
import {useHold} from './use-hold';
import {DevicesPanel} from './settings/devices';
import React, { createElement, useEffect, useMemo, useRef, useState } from 'react';
import { Button } from '@radix-ui/themes';
import { Settings, RefreshCw, Code2 } from 'lucide-react';
import { t, currentLanguage, message, shown } from '../locale.mjs';
import { createSettingsController, settingsButtonState } from '../settings-controller.mjs';
import { useAssistantName } from './use-assistant-name';
import { SETTINGS_CATEGORIES, categoryTabForKey, categoryTitle, groupedCategories, isValidCategory, readLastCategory, resolveCategory, writeLastCategory } from '../settings-categories.mjs';
import { COMPATIBLE_STAGES, COMPATIBLE_FIELDS, COMPATIBLE_PRESETS, isEndpointSecret } from '../compatible-providers.mjs';
import { SELF_HOSTED_STAGES, endpointOrigin, TTS_DRAFT_FIELDS, ttsSecretName } from '../voice-preset.mjs';
import { NATIVE_VOICE_PROVIDERS } from '../native-voice.mjs';
import { CUSTOM_VOICE_VALUE, QWEN_VOICES, QWEN_31_VOICES, STEPFUN_VOICES, VOLCENGINE_TTS_VOICES, GEMINI_TTS_VOICES, COMPATIBLE_TTS_VOICE_SUGGESTIONS } from '../voice-choice.mjs';
import { useVoicePreview } from './settings/voice-preview';
import { startupMessage } from '../startup-notice.mjs';
import { settingsLayout, LayoutNode } from './settings/layout';
import { Action, Field } from './settings/controls';
import { BackgroundHandoffPanel } from './settings/background';
import { SkinPanel, VisorPanel, PermissionsPanel, UsagePanel, SkillsPanel, KnowledgePanel, DisplayPanel } from './settings/panels';
import { ProactivityPanel, ChatGptPanel, submitBriefing } from './settings/live';
import { CapabilitiesPanel, ModuleToggle } from './settings/capabilities';
import { ConnectorsPage } from './settings/connectors';
import { ModelRoutesPanel } from './settings/models';
import { LocalModelsPanel } from './settings/local-models';
import {SettingsCategoryIcon} from './settings/icons';
import {NewsPreferencesPanel} from './settings/news';
import { VoiceprintPanel } from './settings/voiceprint';
import { TelemetryCard } from './settings/telemetry';
const SECRET_LABELS: any = { personaplexRealtimeApiKey: 'PersonaPlex', openaiCompatibleApiKey: 'OpenAI-compatible LLM', compatibleAsrApiKey: 'OpenAI-compatible ASR', compatibleTtsApiKey: 'OpenAI-compatible TTS', selfHostedAsrApiKey: 'Self-hosted ASR', selfHostedLlmApiKey: 'Self-hosted LLM', selfHostedTtsApiKey: 'Self-hosted TTS', composioApiKey: 'Composio', githubToken: 'GitHub', dashscopeApiKey: 'DashScope', stepfunApiKey: 'StepFun', openaiApiKey: 'OpenAI', geminiApiKey: 'Google Gemini', tavilyApiKey: 'Tavily', openrouterApiKey: 'OpenRouter · Jev', arkApiKey: 'Ark', deepseekApiKey: 'DeepSeek（官方）', doubaoBigmodelApiKey: '火山语音' };
const ALIASES: any = { 'startup-view': 'startupView', 'wake-word-enabled': 'wakeWordEnabled', 'auto-hide-seconds': 'autoHideSeconds', 'coding-progress-narration': 'codingProgressNarration', heartbeat: 'codexHeartbeatSeconds', 'coding-provider': 'codingBackend', 'memory-prerecall-enabled': 'memoryPrerecallEnabled' };
const WORKSPACE_TEXT: any = { opened: '已打开当前工作区', open_failed: '系统未能打开当前工作区', cleared: '已清空工作区', cancelled: '已取消', not_managed: '当前工作区不在 NearSide 工作区根目录中', empty: '没有可清空的工作区', busy: '另一项保存或维护操作正在进行', stop_failed: '后台未能安全停止，未清空工作区', clear_failed: '工作区清空未完整完成，可重试清理', restart_failed: '工作区已处理，但后台恢复失败，请重试连接', clear_and_restart_failed: '工作区清理未完整完成，后台恢复也失败；请重启后重试清理', rollback_pending: '工作区原内容尚未安全恢复，后台保持停止；请先处理回滚', cleanup_pending: '工作区清理仍在进行，请稍后重试', unavailable: '工作区维护状态暂时不可用', recovered: '工作区恢复完成，后台已开始重新连接', recovery_failed: '工作区恢复尚未完成，后台保持停止；请重试恢复' };
const NOTICE: any = { restarting: '已保存，后台正在重启并重新连接', failed: '未生效：请恢复上次可用设置，再检查未保存的草稿', restart_failed: '后端未启动：上次设置已保留，请恢复后端', recovery_pending: '上次设置已还原，请点击恢复以确认后端可用', recovery_failed: '设置恢复未完成，恢复记录已保留；若重试仍失败，请修复配置目录中的 settings.json.recovery 或配置冲突后再恢复', complete: '设置已生效' };
const GUIDANCE: any = { opencode: ['OpenCode', '配置文件', '安装 opencode-ai，并用 OpenCode 自己的登录或配置文件设置模型与凭据。'], codebuddy: ['CodeBuddy', '', '安装 @tencent-ai/codebuddy-code，并在 CodeBuddy 命令行中完成登录或密钥配置。'], pi: ['Pi', '配置目录', '安装 Pi 与 pi-acp，并在 Pi 自己的配置中设置模型与登录。Pi 不支持逐项审批，询问模式下任务会被拒绝。'], deepseek: ['DeepSeek Harness', '配置目录', '安装 @deepseek-ai/dsh，并在其配置中设置凭据；也可以使用服务配置里的 DeepSeek API Key。'] };
const toOptions = (values: any[]) => values.map(v => typeof v === 'string' ? { value: v, label: v } : v);
export default function SettingsApp({ bridge = (window as any).novaPersonalAgentDesktop, api = bridge?.settings }: any) {
    const [snapshot, setSnapshot] = useState<any>({ view: {}, drafts: {}, dirty: false, busy: false }), [category, setCategory] = useState(() => readLastCategory() ?? 'general'), [status, setStatus] = useState(''), [notice, setNotice] = useState(''), [workspaceNote, setWorkspaceNote] = useState(''), [maintenance, setMaintenance] = useState(false), [secretDirty, setSecretDirty] = useState<Set<string>>(new Set()), [notes, setNotes] = useState<any>({}), [custom, setCustom] = useState<any>({}), [nativeVoices, setNativeVoices] = useState<any>({}), [idleText, setIdleText] = useState<string | null>(null), [modelPane, setModelPane] = useState('routes'), [executorPane, setExecutorPane] = useState('coding'), [newsLocal,setNewsLocal] = useState<any>({}), [briefingDraft,setBriefingDraft] = useState<any>(null), [secretClears, setSecretClears] = useState<Record<string, 'user' | 'endpoint'>>({}), [secretEditing, setSecretEditing] = useState<Set<string>>(new Set()), [routeDraft, setRouteDraft] = useState<any>({ hostDirty: false, autoLanes: [] });
    const assistantName = useAssistantName(bridge?.welcome);
    const [deletePending, setDeletePending] = useState(false), flushDeletes = useRef<any>(null);
    const experience = useExperienceState(bridge?.experience), [experienceState] = experience, navCategories = SETTINGS_CATEGORIES.filter((c: any) => c.id !== 'experience' || (experienceState?.available === true && (experienceState.revealed === true || Boolean(experienceState.active)))), navIds = navCategories.map((c: any) => c.id), navFocus = navIds.includes(category) ? category : navIds[0];
    // 体验码 is hidden until this computer has a code or holds the 「模型」 heading for five seconds; then it stays.
    const modelHold = useHold(experienceState?.available === true && experienceState.revealed !== true && !experienceState.active ? () => { void bridge.experience.reveal().then((value: any) => { experience[1](value); setCategory('experience'); }).catch(() => {}); } : null);
    // A remembered 体验码 page falls back to 通用 once the build turns out not to ship it; an explicit
    // request for that page (focusCategory) still lands there and explains why it is unavailable.
    const restoredCategory = useRef<string | null>(category);
    useEffect(() => { if (category === 'experience' && restoredCategory.current === 'experience' && experienceState && experienceState.available !== true) setCategory('general'); }, [category, experienceState]);
    // Open on 体验码 when its row goes away (leaving an experience Space before this computer revealed it), the page falls back to 通用 too.
    const experienceShown = navIds.includes('experience'), experienceWasShown = useRef(experienceShown);
    useEffect(() => { if (experienceWasShown.current && !experienceShown && category === 'experience') setCategory('general'); experienceWasShown.current = experienceShown; }, [experienceShown]);
    useEffect(() => { if (category !== restoredCategory.current) restoredCategory.current = null; writeLastCategory(category); }, [category]);
    // Electron mirrors document.title onto the window. DesktopTheme writes the page's own title in an
    // effect that runs after this one (parents commit last), so the category title is set one task later.
    useEffect(() => { const timer = setTimeout(() => { document.title = categoryTitle(category); }); return () => clearTimeout(timer); }, [category, currentLanguage()]);
    const endpointBase = useRef<Record<string, { field: string, value: any, origin: boolean }>>({});
    const mounted = useRef(true), secretInputs = useRef<Record<string, HTMLInputElement | null>>({}), secretRevisions = useRef<Record<string, number>>({}), secretWrites = useRef<any>(null), writeOutcome = useRef<any>(null), categoryButtons = useRef<Record<string, HTMLButtonElement | null>>({}), maintenanceLock = useRef(false), saveRoutes = useRef<any>(null), saveEverything = useRef<any>(null), currentView = useRef<any>({});
    currentView.current = snapshot.view;
    const controller = useMemo(() => createSettingsController({ api: { set: async (patch: any) => { const { capabilitiesDocument, capabilitiesBaseRevision, ...settingsPatch } = patch; if (secretWrites.current && Object.keys(secretWrites.current).length)
                settingsPatch.secrets = { ...secretWrites.current }; const result = await api.set({ settingsPatch, ...(capabilitiesDocument === undefined ? {} : { capabilitiesDocument, capabilitiesBaseRevision }) }); writeOutcome.current = { persisted: result?.saved !== false, rejected: result?.rejectedSecrets ?? [] }; return result; } }, render: (view: any, drafts: any, state: any) => { if (mounted.current)
            setSnapshot({ view, drafts, ...state }); }, status: (s: string) => { if (mounted.current)
            setStatus(s); }, notice: (s?: string) => { if (mounted.current)
            setNotice(s ?? ''); } } as any), [api]);
    const applyFocus = (focus: any) => { if (!isValidCategory(focus)) return; if (focus === 'codex') setExecutorPane('coding'); if (focus === 'local-models') setModelPane('local'); if (isValidCategory(focus))
        setCategory(resolveCategory(focus)); };
    useEffect(() => { mounted.current = true; const off = api?.onChanged?.((view: any) => { applyFocus(view?.focusCategory); controller.syncView(view); }); void api?.get?.().then((view: any) => { if (!mounted.current)
        return; applyFocus(view?.focusCategory); controller.setView(view); }).catch(() => { if (mounted.current)
        setStatus(message('读取设置失败')); }); const activity = () => bridge?.wakeWord?.activity?.(); document.addEventListener('pointerdown', activity); document.addEventListener('keydown', activity); return () => { mounted.current = false; off?.(); document.removeEventListener('pointerdown', activity); document.removeEventListener('keydown', activity); for (const input of Object.values(secretInputs.current))
        if (input)
            input.value = ''; secretWrites.current = null; }; }, [api, controller, bridge]);
    const view = snapshot.view ?? {}, stage = (patch: any) => controller.stage(patch), setNote = (id: string, value: any) => setNotes((n: any) => ({ ...n, [id]: value }));
    // The preview tests what is on screen, including a key that was typed but not saved: undefined keeps the saved key, '' means it was cleared.
    const ttsPreviewDraft = () => { const draft: any = {}; for (const field of TTS_DRAFT_FIELDS) if (view[field] !== undefined) draft[field] = view[field]; const name = ttsSecretName(view.cascadedTtsProvider), typed = secretInputs.current[name]?.value?.trim(); if (typed) draft.key = typed; else if (secretClears[name]) draft.key = ''; return draft; };
    const ttsPreview = useVoicePreview(api, ttsPreviewDraft, assistantName);
    useEffect(() => ttsPreview.clear(), TTS_DRAFT_FIELDS.map((field: string) => view[field]));
    const unsavedFields = snapshot.dirty || secretDirty.size > 0 || Object.keys(secretClears).length > 0 || idleText !== null;
    const unsaved = deletePending || snapshot.dirty || secretDirty.size > 0 || Object.keys(secretClears).length > 0 || idleText !== null || briefingDraft !== null || Boolean(newsLocal.interestEdit) || routeDraft.hostDirty;
    const unsavedNow = useRef(unsaved); unsavedNow.current = unsaved;
    useEffect(() => { api?.setDirty?.(unsaved); }, [api, unsaved]);
    // Settings save themselves: a change is written as soon as the user is not in the middle of typing it (a focused
    // text field waits for blur). It is keyed by what was edited, so a refused save is not sent again until the user
    // changes something, or until the lifecycle another save or restart held is free again. A model the system picked
    // for an unusable one saves like any other change. Briefing and news keep their own buttons.
    const ownFields = snapshot.dirty || secretDirty.size > 0 || Object.keys(secretClears).length > 0 || idleText !== null;
    // Fields and Space model routes save apart: one landing never re-sends the other. Each attempt runs the latest
    // render's save, so it never writes a stale view.
    const fieldKey = JSON.stringify([snapshot.drafts, [...secretDirty].map(key => [key, secretRevisions.current[key]]), secretClears, idleText]);
    const routeKey = routeDraft.hostDirty ? routeDraft.draftKey : '';
    const latest = useRef({ ownFields, hostDirty: routeDraft.hostDirty }); latest.current = { ownFields, hostDirty: routeDraft.hostDirty };
    // Only a save refused as busy is tried again (the attempt waits until the lifecycle is free); any other refusal
    // waits for the user's next edit, so a lasting conflict never loops.
    const saveAllNow = useRef<any>(null), [busyRetry, setBusyRetry] = useState({ fields: 0, routes: 0 });
    const noteRefusal = (kind: 'fields' | 'routes', result: any) => { if (result === 'busy' || result?.operationStatus === 'busy' || result?.status === 'busy') setBusyRetry(n => ({ ...n, [kind]: n[kind] + 1 })); };
    const fieldTimer = useRef<any>(null), routeTimer = useRef<any>(null), waitingFor = useRef<Promise<any> | null>(null);
    const typing = () => { const node = document.activeElement as HTMLElement | null; return Boolean(node?.matches?.('input:not([type=checkbox]):not([type=radio]):not([type=range]),textarea')); };
    const schedule = (timer: React.MutableRefObject<any>, due: () => boolean, write: () => Promise<any>) => {
        clearTimeout(timer.current);
        const attempt = () => {
            if (!due()) return;
            if (typing() || controller.busy || currentView.current?.managedWorkspaces?.lifecycleBusy === true || secretWrites.current || maintenanceLock.current || waitingFor.current) { timer.current = setTimeout(attempt, 400); return; }
            waitingFor.current = write().catch(() => undefined).finally(() => { waitingFor.current = null; });
        };
        timer.current = setTimeout(attempt, 400);
        return () => clearTimeout(timer.current);
    };
    // A save refused as busy keeps its draft; the lifecycle coming free tries it again.
    useEffect(() => schedule(fieldTimer, () => latest.current.ownFields, async () => noteRefusal('fields', await saveAllNow.current())), [fieldKey, busyRetry.fields]);
    useEffect(() => schedule(routeTimer, () => latest.current.hostDirty, async () => noteRefusal('routes', await saveRoutes.current?.())), [routeKey, busyRetry.routes]);
    // Main reports whether saved settings still wait for a backend restart; changes it applied live never ask for one.
    const restartPending = (view.settingsRestartPending === true || view.settingsApplyStatus === 'pending_restart') && !['saving', 'refreshing', 'restarting'].includes(view.settingsApplyStatus), restartBlocked = snapshot.busy || maintenance || view.managedWorkspaces?.lifecycleBusy;
    // The footer only carries apply state; with nothing to say it would sit as an empty bar.
    const noticeShown = Boolean((notice && !(notice === 'complete' && restartPending)) || ['recovery_pending', 'recovery_failed'].includes(view.settingsApplyStatus)), footerShown = restartPending || noticeShown || Boolean(view.settingsRecoveryAvailable);
    const buttons = settingsButtonState({ dirty: unsavedFields, controllerBusy: snapshot.busy, lifecycleBusy: view.managedWorkspaces?.lifecycleBusy === true, workspaceBusy: maintenance, managedHealth: view.managedWorkspaces?.health, managedRecoveryStatus: view.managedWorkspaces?.recoveryStatus, currentManagedAvailable: view.managedWorkspaces?.current?.available === true, allManagedAvailable: view.managedWorkspaces?.all?.available === true });
    const without = (set: Set<string>, key: string) => { const next = new Set(set); next.delete(key); return next; };
    const withoutKey = (record: any, key: string) => { const next = { ...record }; delete next[key]; return next; };
    function touchSecret(key: string) { secretRevisions.current[key] = (secretRevisions.current[key] ?? 0) + 1; }
    function typeSecret(key: string, value: string) {
        touchSecret(key);
        // An emptied field means no new key was entered; removing the stored one is its own action.
        setSecretDirty(s => value.trim() ? new Set(s).add(key) : without(s, key));
        if (value.trim()) setSecretClears(c => c[key] === 'user' ? withoutKey(c, key) : c);
    }
    function resetSecretInput(key: string) {
        touchSecret(key);
        if (secretInputs.current[key]) secretInputs.current[key]!.value = '';
        setSecretDirty(s => without(s, key));
        setSecretEditing(s => without(s, key));
    }
    function clearSecret(key: string, reason: 'user' | 'endpoint') { resetSecretInput(key); setSecretClears(c => ({ ...c, [key]: reason })); }
    function keepSecret(key: string) { touchSecret(key); setSecretClears(c => withoutKey(c, key)); }
    function editSecret(key: string) { setSecretEditing(s => new Set(s).add(key)); setTimeout(() => secretInputs.current[key]?.focus(), 0); }
    saveAllNow.current = saveAll;
    async function saveAll() { if (controller.busy || secretWrites.current)
        return { saved: false, status: 'busy' };
        const idle = document.getElementById('auto-hide-seconds') as HTMLInputElement | null;
        if (idleText !== null && idle && !commitIdle(idle)) return { saved: false, status: 'invalid' };
        for (const input of view.hostModelRoutes ? [] : document.querySelectorAll<HTMLInputElement>('[data-lane-custom-model]')) {
            if (!input.checkValidity()) { setStatus(input.validationMessage); setCategory('models'); setModelPane('routes'); input.reportValidity(); return { saved: false, status: 'invalid' }; }
        }
        const writes: any = {}, revisions: any = {}; for (const key of new Set([...secretDirty, ...Object.keys(secretClears)])) {
        const base = endpointBase.current[key];
        if (secretClears[key] === 'endpoint' && base && (base.origin ? endpointOrigin(view[base.field]) === endpointOrigin(base.value) : view[base.field] === base.value)) {
            delete endpointBase.current[key]; setSecretClears(c => withoutKey(c, key)); if (!secretDirty.has(key)) continue;
        }
        const value = secretInputs.current[key]?.value ?? '';
        if (!value.trim() && !secretClears[key]) continue;
        writes[key] = value.trim() ? value : '';
        revisions[key] = secretRevisions.current[key];
    } ; secretWrites.current = writes; writeOutcome.current = null; try {
        const result: any = await controller.save(writes);
        if (result.saved) setIdleText(current => current === idleText ? null : current);
        const accepted = writeOutcome.current?.persisted ? Object.keys(writes).filter(k => !writeOutcome.current.rejected.includes(k)) : [];
        for (const key of accepted) {
            if (secretRevisions.current[key] === revisions[key]) {
                if (secretInputs.current[key])
                    secretInputs.current[key]!.value = '';
                setSecretDirty(s => without(s, key));
                setSecretClears(c => withoutKey(c, key));
                setSecretEditing(s => without(s, key));
                delete endpointBase.current[key];
            }
        }
        if (writeOutcome.current?.rejected?.length)
            result.rejectedSecrets = writeOutcome.current.rejected;
        if (result.rejectedSecrets?.length)
            setStatus(message('部分密钥未保存(含非法字符): {0}', result.rejectedSecrets.map((k: string) => message(SECRET_LABELS[k]))) as any);
        return result;
    }
    finally {
        for (const key of Object.keys(writes))
            delete writes[key];
        secretWrites.current = null;
    } }
    async function maintain(action: () => Promise<any>, kind = 'settings') { if (maintenanceLock.current || controller.busy)
        return; maintenanceLock.current = true; setMaintenance(true); if (kind === 'workspace')
        setWorkspaceNote(message('正在处理…')); try {
        const result = await action();
        if (kind === 'workspace') {
            setWorkspaceNote(message(WORKSPACE_TEXT[result?.status] ?? '操作未完成'));
            if (result.view)
                controller.syncView(result.view, { trackRestart: false });
        }
        else if (result) {
            controller.syncView(result, { trackRestart: false });
            setStatus(message(result.operationStatus === 'busy' ? '另一项操作进行中，请稍后重试' : result.operationStatus === 'applied' ? '后台已重启' : kind === 'restore' ? result.settingsRecoveryAvailable === false && result.settingsApplyStatus === 'applied' ? '上次设置已恢复并生效；草稿尚未保存' : '恢复未完成，请重试' : kind === 'rescan' ? (result.operationStatus === 'recovery_pending' ? 'Codex 未刷新：请先恢复上次可用设置' : result.operationStatus == null ? 'Codex 刷新完成' : 'Codex 刷新未完成') : '操作已完成'));
        }
    }
    catch {
        kind === 'workspace' ? setWorkspaceNote(message('操作未完成')) : setStatus(message('操作未完成，请重试'));
    }
    finally {
        maintenanceLock.current = false;
        if (mounted.current)
            setMaintenance(false);
    } }
    // The endpoint a key was cleared for is remembered, so changing it back before the save keeps the stored key.
    function endpointPatch(patch: any) { for (const { endpoint, secret } of COMPATIBLE_STAGES) {
        if (Object.hasOwn(patch, endpoint) && view[endpoint] !== patch[endpoint]) { endpointBase.current[secret] ??= { field: endpoint, value: view[endpoint], origin: false }; clearSecret(secret, 'endpoint'); }
    } for (const { endpoint, secret } of SELF_HOSTED_STAGES) {
        if (Object.hasOwn(patch, endpoint) && endpointOrigin(view[endpoint]) !== endpointOrigin(patch[endpoint])) { endpointBase.current[secret] ??= { field: endpoint, value: view[endpoint], origin: true }; clearSecret(secret, 'endpoint'); }
    } stage(patch); }
    // 保存并关闭: every page's unsaved edits, stopping at the first that cannot be saved so the window stays on it.
    saveEverything.current = async () => {
        const personal = async (method: string, params: any = {}) => { const result = await api.personalCommand(method, params); if (result?.error) throw Error(result.error); return result; };
        const flushed = await flushDeletes.current?.() === true;
        if (unsavedFields || flushed) { const result: any = await saveAll(); if (result.saved !== true || result.rejectedSecrets?.length) return false; }
        if (routeDraft.hostDirty && await saveRoutes.current?.() !== true) { setCategory('models'); setModelPane('routes'); return false; }
        const edit = newsLocal.interestEdit;
        if (briefingDraft !== null || edit) try {
            const state = await personal('state');
            if (briefingDraft !== null) { await submitBriefing(params => personal('discovery.configure', params), state?.settings ?? {}, briefingDraft); setBriefingDraft((current: any) => current === briefingDraft ? null : current); }
            if (edit) {
                const custom = (edit.custom ?? '').trim(), interests = custom && !edit.interests.includes(custom) && edit.interests.length < 8 ? [...edit.interests, custom] : edit.interests;
                if (edit.enabled && !interests.length) throw Error(t('尚未选择兴趣，可以随时添加。'));
                await personal('news.configure', { enabled: edit.enabled, explore: edit.explore, interests, expected_version: edit.version });
                setNewsLocal((prior: any) => prior.interestEdit === edit ? { ...prior, interestEdit: undefined } : prior);
            }
        } catch (error: any) { setCategory('diary'); setStatus(error?.message || message('保存失败')); return false; }
        return true;
    };
    // Anything edited while that save ran is saved too before the window may close.
    useEffect(() => api?.onSaveRequest?.((id: number) => { void (async () => {
        // What was just saved stops counting only once it has rendered.
        const settled = async () => { for (let i = 0; i < 20; i++) { await new Promise(done => setTimeout(done, i ? 25 : 0)); if (!unsavedNow.current) return; } };
        // A save already on its way is waited for, not reported as a failure.
        await waitingFor.current?.catch(() => undefined);
        for (let i = 0; i < 200 && (controller.busy || secretWrites.current); i++) await new Promise(done => setTimeout(done, 25));
        if (!unsavedNow.current) return true;
        const saved = await saveEverything.current() === true;
        if (!saved) return false;
        await settled();
        if (!unsavedNow.current) return true;
        const again = await saveEverything.current() === true;
        await settled();
        return again && !unsavedNow.current;
    })().catch(() => false).then(saved => api.saveResult?.(id, saved)); }), [api]);
    function commitIdle(input: HTMLInputElement) {
        const text = input.value, value = Number(text);
        const valid = text.trim() !== '' && Number.isInteger(value) && (value === 0 || value >= 30 && value <= 3600);
        input.setCustomValidity(valid ? '' : t('请输入 0 或 30–3600 的整数'));
        if (!valid) { setCategory('general'); input.reportValidity(); return false; }
        stage({ autoHideSeconds: value }); return true;
    }
    function secretUsage(key: string) { if (key === 'composioApiKey')
        return t('应用连接；修改后需重启'); if (key === 'githubToken')
        return t('GitHub 连接与查询；建议用细粒度只读令牌'); if (key === 'tavilyApiKey')
        return t('联网搜索'); const required = (key === 'dashscopeApiKey' && ((view.pipelineMode === 'integrated' && view.integratedProvider === 'qwen') || view.cascadedLlmProvider === 'qwen')) || (key === 'stepfunApiKey' && view.integratedProvider === 'stepfun') || (key === 'openaiApiKey' && (view.integratedProvider === 'openai' || view.cascadedLlmProvider === 'openai')) || (key === 'geminiApiKey' && [view.integratedProvider, view.cascadedLlmProvider, view.cascadedAsrProvider, view.cascadedTtsProvider].includes('gemini')) || (key === 'doubaoBigmodelApiKey' && view.pipelineMode === 'cascaded' && [view.cascadedAsrProvider, view.cascadedTtsProvider].includes('volcengine')) || COMPATIBLE_STAGES.some(({ secret, provider }: any) => key === secret && view[provider] === 'openai-compatible') || SELF_HOSTED_STAGES.some(({ secret, provider }: any) => key === secret && view[provider] === 'self-hosted') || (key === 'deepseekApiKey' && view.cascadedLlmProvider === 'deepseek') || (key === 'arkApiKey' && view.cascadedLlmProvider === 'ark'); return t(required ? '必需' : key === ttsSecretName(view.cascadedTtsProvider) ? '语音合成与语音消息' : '当前未使用'); }
    const integratedModels = toOptions(NATIVE_VOICE_PROVIDERS[view.integratedProvider] ? [{ value: view.integratedProvider, label: 'PersonaPlex 7B' }] : view.integratedProvider === 'openai' ? ['gpt-realtime-2.1-mini', 'gpt-realtime-2.1'] : view.integratedProvider === 'gemini' ? ['gemini-3.8-live'] : view.integratedProvider === 'stepfun' ? ['stepaudio-3-realtime-preview'] : ['qwen-audio-3.1-realtime-plus', 'qwen-audio-3.0-realtime-plus', 'qwen-audio-3.0-realtime-flash', 'qwen3.5-omni-flash-realtime', 'qwen3.5-omni-plus-realtime']);
    if (view.integratedModel && !integratedModels.some(v => v.value === view.integratedModel))
        integratedModels.push({ value: view.integratedModel, label: view.integratedModel });
    const integratedVoices = NATIVE_VOICE_PROVIDERS[view.integratedProvider] ? toOptions(nativeVoices[view.personaplexRealtimeUrl] ?? ['NATF2']) : view.integratedProvider === 'openai' ? toOptions(['marin', 'cedar', 'alloy', 'coral']) : view.integratedProvider === 'gemini' ? toOptions(['Kore', 'Puck', 'Aoede', 'Charon', 'Fenrir']) : view.integratedProvider === 'stepfun' ? STEPFUN_VOICES : view.integratedModel?.startsWith('qwen3.5-omni-') ? toOptions(['Ethan']) : view.integratedModel === 'qwen-audio-3.1-realtime-plus' ? QWEN_31_VOICES : QWEN_VOICES;
    const modelOptions = toOptions(({ qwen: ['qwen3.8-flash', 'qwen-flash', 'qwen3.8-max', 'qwen-plus'], openai: ['gpt-6-luna'], gemini: ['gemini-3.5-flash-lite', 'gemini-3.8-flash'], deepseek: ['deepseek-flash'], ark: ['doubao-seed-2-0-pro-260215'] } as any)[view.cascadedLlmProvider] ?? []), ttsVoices = view.cascadedTtsProvider === 'gemini' ? GEMINI_TTS_VOICES : VOLCENGINE_TTS_VOICES;
    const pickers: any = { integratedVoicePreset: { field: 'integratedVoice', options: integratedVoices, custom: 'integratedVoiceCustom' }, cascadedLlmModelPreset: { field: 'cascadedLlmModels', options: modelOptions, custom: 'cascadedLlmModel' }, cascadedTtsVoicePreset: { field: view.cascadedTtsProvider === 'gemini' ? 'geminiTtsVoice' : 'cascadedTtsVoice', options: ttsVoices, custom: 'cascadedTtsVoiceCustom' } };
    function picker(id: string, part: 'select' | 'input' | 'both' = 'both') { const p = pickers[id], v = p.field === 'cascadedLlmModels' ? view.cascadedLlmModels?.[view.cascadedLlmProvider] : view[p.field]; const isCustom = custom[p.field] === true || !p.options.some((o: any) => o.value === v); return <React.Fragment key={part === 'input' ? p.custom : id}>{part !== 'input' && <select id={id} value={isCustom ? CUSTOM_VOICE_VALUE : v ?? ''} onChange={e => { const v = e.target.value; setCustom((c: any) => ({ ...c, [p.field]: v === CUSTOM_VOICE_VALUE })); if (v !== CUSTOM_VOICE_VALUE)
        stage(p.field === 'cascadedLlmModels' ? { cascadedLlmModels: { [view.cascadedLlmProvider]: v } } : { [p.field]: v }); }}>{[...p.options, { value: CUSTOM_VOICE_VALUE, label: t(id === 'cascadedLlmModelPreset' ? '自定义模型 ID…' : '自定义音色 ID…') }].map((o: any) => <option key={o.value} value={o.value}>{t(o.label)}</option>)}</select>}{part !== 'select' && <input id={p.custom} type="text" hidden={!isCustom || (id === 'cascadedTtsVoicePreset' && ['self-hosted', 'openai-compatible'].includes(view.cascadedTtsProvider))} maxLength={id === 'cascadedTtsVoicePreset' || (id === 'cascadedLlmModelPreset' && view.cascadedLlmProvider === 'openai-compatible') ? 256 : 64} aria-label={t(id === 'cascadedLlmModelPreset' ? '自定义对话模型 ID' : id === 'integratedVoicePreset' ? 'Qwen 自定义音色 ID' : 'TTS 自定义音色 ID')} value={v ?? ''} onChange={e => stage(p.field === 'cascadedLlmModels' ? { cascadedLlmModels: { [view.cascadedLlmProvider]: e.target.value } } : { [p.field]: e.target.value })}/>}</React.Fragment>; }
    const visibleSections = new Set(SETTINGS_CATEGORIES.find((c: any) => c.id === category)?.sections ?? []), allSections = new Set(SETTINGS_CATEGORIES.flatMap((c: any) => c.sections));
    function renderNode(node: LayoutNode, index = 0): React.ReactNode {
        if (typeof node === 'string')
            return t(node);
        const { tag, props, children } = node, id = props.id ?? '', key = id || index;
        const categoryHidden = allSections.has(id) && !visibleSections.has(id);
        const active = !categoryHidden;
        // Connector entry page: the two legacy sections become one card grid entry level.
        if (id === 'im-section' || id === 'connections-section') {
            if (category !== 'connectors')
                return null;
            if (id === 'connections-section')
                return null;
            return <section className="setting-section connectors-home" id="connectors-home" key={key}>
                <h2>{t('连接器')}</h2>
                <p className="hint">{t('把 NearSide 连接到你常用的工具。选择一个连接器查看状态与配置。')}</p>
                <ConnectorsPage api={api} view={view} stage={stage}/>
            </section>;
        }
        // 设备 has its own left-rail category and renders from a standalone section.
        if (id === 'capabilities-problems') { const problems=view.capabilities?.problems??[]; return <p key={key} id={id} className="warning" hidden={!problems.length||!['capabilities','mcp'].includes(category)} role="alert">{problems.map((problem:string)=>t(problem)).join(' · ')}</p>; }
        if (id === 'local-models') return <LocalModelsPanel key={key} view={view} stage={stage} api={api} hidden={categoryHidden || modelPane !== 'local'}/>;
        if (id === 'model-routes') return <ModelRoutesPanel key={key} view={view} stage={stage} api={api} onSaved={(next: any) => controller.syncView(next, {trackRestart: false})} hidden={modelPane !== 'routes'} active={category === 'models' && modelPane === 'routes'} drafts={snapshot.drafts} assistantName={assistantName} pendingSecrets={secretDirty} clearedSecrets={new Set(Object.keys(secretClears).filter(k => !secretDirty.has(k)))} onDraftState={setRouteDraft} saveRef={saveRoutes}/>;
        if (id === 'visor-section')
            return category === 'themes' ? <VisorPanel key={key} api={bridge?.visor}/> : null;
        if (id === 'orb-skin-section')
            return category === 'themes' ? <SkinPanel key={key} view={view} stage={stage} discard={controller.discardFields} busy={snapshot.busy}/> : null;
        if (id === 'frontend-usage-section')
            return category === 'usage' ? <UsagePanel key={key} usage={view.frontendUsage}/> : null;
        if (id === 'codex-projects') {
            const contentNode = children.find((node: any) => typeof node !== 'string' && node.props?.class === 'codex-content');
            const content: any[] = contentNode && typeof contentNode !== 'string' ? contentNode.children : [];
            const workspaceNode = (node: any) => typeof node !== 'string' && (node.props?.class === 'workspace-actions' || node.props?.id === 'workspace-action-status');
            return <section className="setting-section codex-page" id={id} key={key} hidden={category !== 'capabilities' || executorPane !== 'coding'}>
                <h2>{t('编程')}</h2>
                <p className="hint">{t('管理编程执行器和工作区；更换执行器后对新会话生效。')}</p>
                <div className="codex-card">
                    <h3>{t('编程执行器')}</h3>
                    {content.filter((node: any) => !workspaceNode(node)).map((node: any, i: number) => renderNode(node, i))}
                </div>
                <div className="codex-card codex-workspace-card">
                    <h3>{t('工作区')}</h3>
                    <p className="hint">{t('工作区是执行器读写文件的目录；清空会删除工作区内的内容。')}</p>
                    {content.filter(workspaceNode).map((node: any, i: number) => renderNode(node, i))}
                </div>
            </section>;
        }
        if (id === 'background-handoff-panel')
            return category === 'general' ? <BackgroundHandoffPanel key={key} api={api} onNavigate={setCategory}/> : null;
        if (id === 'desktop-permissions-panel')
            return category === 'permissions' ? <PermissionsPanel key={key} api={bridge?.welcome}/> : null;
        if (id === 'connections-panel')
            return null;
        if (id === 'im-connection')
            return null;
        if (id === 'proactivity-panel' || id === 'diary-panel')
            return category === (id === 'diary-panel' ? 'diary' : 'general') ? <React.Fragment key={key}><ProactivityPanel api={api} diary={id === 'diary-panel'} briefingDraft={briefingDraft} onBriefingDraftChange={id==='diary-panel'?setBriefingDraft:undefined} keyMissing={!view.secretsPresent?.openrouterApiKey} memory={view.capabilities?.runtime?.modules?.memory} onConfigureVoice={() => { setCategory('models'); setModelPane('pipeline'); setTimeout(() => document.getElementById('tts-voice-section')?.scrollIntoView?.({ block: 'start' }), 0); }}/>{id==='diary-panel'&&<NewsPreferencesPanel api={api} local={newsLocal} setLocal={setNewsLocal}/>}</React.Fragment> : null;
        if (id === 'capabilities-section')
            return <div id={id} key={key} hidden={category !== 'capabilities'}>{children.filter((child: any) => typeof child === 'string' || child.tag !== 'h2').map(renderNode)}</div>;
        if (id === 'executors-section') {
            const cards = children.filter((node: any) => typeof node !== 'string' && node.props?.class === 'executor-card');
            // Vision monitoring is not part of the v1.0 desktop app; only coding is configurable here.
            const paneOf = (_card: any) => 'coding';
            const panes: any[] = [['coding', Code2, t('编程'), t('配置编程工具、执行器与工作区。')]];
            return <section className="setting-section executor-page" id={id} key={key} hidden={category !== 'capabilities'}>
                <h2>{t('执行器')}</h2>
                <p className="hint">{t('按需启用和配置编程能力。')}</p>
                <div className="executor-subnav" role="tablist" aria-label={t('执行器类别')}>{panes.map(([pane, Icon, label]) => <button key={pane} type="button" id={'executor-tab-' + pane} className="executor-tab" role="tab" aria-selected={executorPane === pane} tabIndex={executorPane === pane ? 0 : -1} onClick={() => setExecutorPane(pane)} onKeyDown={(event: any) => { if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key))
                return;
            event.preventDefault();
            const next = event.key === 'Home' ? 'vision' : event.key === 'End' ? 'coding' : pane === 'vision' ? 'coding' : 'vision';
            setExecutorPane(next);
            document.getElementById('executor-tab-' + next)?.focus(); }}><Icon size={16} aria-hidden="true"/><span>{label}</span></button>)}</div>
                {panes.map(([pane, , label, caption]) => <div key={pane} className="executor-pane" data-executor-pane={pane} role="tabpanel" aria-label={label} hidden={executorPane !== pane}><p className="executor-pane-caption">{caption}</p>{cards.filter((card: any) => paneOf(card) === pane).map((card: any, index: number) => renderNode(card, index))}</div>)}
            </section>;
        }
        if (id === 'mcp-section')
            return <section className="setting-section mcp-page" id={id} key={key} hidden={category !== 'mcp'}>
                <h2>{t('MCP')}</h2>
                <p className="hint">{t('连接外部 MCP 服务，并逐个工具授权；每个工具的调用范围与超时都在这里配置。修改在后台重启后生效。')}</p>
                <CapabilitiesPanel key="capabilities-panel" view={view} stage={stage} api={api} onPendingChange={setDeletePending} flushRef={flushDeletes}/>
            </section>;
        if (id === 'capabilities-editor')
            return null;
        if (id === 'camera-executor-toggle' || id === 'coding-executor-toggle')
            return <ModuleToggle key={key} name={id.startsWith('camera') ? 'camera' : 'coding'} label={id.startsWith('camera') ? '视觉监控' : '编程'} view={view} stage={stage}/>;
        if (id === 'knowledge-panel')
            return category === 'knowledge' ? <KnowledgePanel key={key} api={api} view={view}/> : null;
        if (id === 'skills-panel')
            return category === 'skills' ? <SkillsPanel key={key} api={api} skills={view.skills}/> : null;
        if (id === 'chatgpt-settings')
            return category === 'secrets' ? <ChatGptPanel key={key} api={bridge?.chatgpt}/> : null;
        if (id === 'voiceprint-settings' || (tag === 'section' && props['aria-label'] === '声纹验证'))
            return category === 'models' && modelPane === 'pipeline' ? <VoiceprintPanel key={key} api={api} view={view} drafts={snapshot.drafts} stage={stage}/> : null;
        if (id === 'display-steps' || id === 'display-collapse' || id === 'display-process')
            return <DisplayPanel key={key} id={id}/>;
        // The TTS custom-ID input sits on its own line below the service / voice / preview row.
        if (pickers[id])
            return picker(id, id === 'cascadedTtsVoicePreset' ? 'select' : 'both');
        if (id === 'cascadedTtsVoiceCustom')
            return picker('cascadedTtsVoicePreset', 'input');
        if (Object.values(pickers).some((p: any) => p.custom === id))
            return null;
        if (id === 'compatible-tts-voice-list')
            return <datalist id={id} key={key}>{COMPATIBLE_TTS_VOICE_SUGGESTIONS.map((voice: string) => <option key={voice} value={voice}/>)}</datalist>;
        if (id === 'tts-preview')
            return <Button key={key} id={id} type="button" aria-busy={ttsPreview.state === 'loading'} aria-label={t(ttsPreview.state === 'idle' ? '试听' : '停止')} onClick={ttsPreview.toggle}>{t(ttsPreview.state === 'idle' ? '试听' : ttsPreview.state === 'loading' ? '合成中…' : '停止')}</Button>;
        if (id === 'tts-preview-status')
            return <p key={key} id={id} className="hint" role="status" aria-live="polite" data-tone={ttsPreview.message ? 'warning' : undefined}>{shown(ttsPreview.message)}</p>;
        const p: any = { key };
        const names: any = { class: 'className', for: 'htmlFor', tabindex: 'tabIndex', maxlength: 'maxLength', autocomplete: 'autoComplete', spellcheck: 'spellCheck', 'stroke-width': 'strokeWidth', 'stroke-linecap': 'strokeLinecap', 'stroke-linejoin': 'strokeLinejoin', viewbox: 'viewBox' };
        for (const [k, v] of Object.entries(props)) {
            if (k === 'selected' || k === 'checked' || k === 'hidden' || k === 'disabled' || k === 'value')
                continue;
            p[names[k] ?? k] = v === null ? true : typeof v === 'string' && ['title', 'placeholder', 'aria-label', 'alt'].includes(k) ? t(v) : v;
        }
        if (id.startsWith('model-tab-')) {
            const pane = id.slice(10); p['aria-selected'] = modelPane === pane; p.tabIndex = modelPane === pane ? 0 : -1;
            p.onClick = () => setModelPane(pane);
            p.onKeyDown = (e: any) => { if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(e.key)) { e.preventDefault(); const panes = ['routes', 'local', 'pipeline'], index = panes.indexOf(pane); const next = e.key === 'Home' ? panes[0] : e.key === 'End' ? panes[panes.length - 1] : panes[(index + (e.key === 'ArrowLeft' ? panes.length - 1 : 1)) % panes.length]; setModelPane(next); document.getElementById('model-tab-' + next)?.focus(); } };
        }
        if (tag === 'option' && props.value !== undefined)
            p.value = props.value;
        if (categoryHidden)
            p.hidden = true;
        else if (Object.hasOwn(props, 'hidden'))
            p.hidden = true;
        if (allSections.has(id))
            p.hidden = categoryHidden;
        if (id === 'pipeline') p.hidden = categoryHidden || modelPane !== 'pipeline';
        // The shared hint explains the route dropdowns; the local pane has none.
        if (id === 'models-hint') p.hidden = categoryHidden || modelPane === 'local';
        if(id==='secrets-advanced')p.open=true; if (id === 'secrets' || id === 'codex-projects')
            p.open = true;
        const hidden: any = { 'language-restart-hint': (view.language ?? 'zh-CN') === currentLanguage(), 'codex-manual-settings': view.codexBinaryMode !== 'manual', 'codex-rescan': view.codexBinaryMode === 'manual', 'codex-yolo-warning': view.codexApprovalMode !== 'yolo', 'integrated-pipeline': view.pipelineMode !== 'integrated', 'cascaded-pipeline': view.pipelineMode !== 'cascaded', 'gemini-live-limit': view.integratedProvider !== 'gemini', 'gemini-asr-settings': view.cascadedAsrProvider !== 'gemini', 'gemini-tts-settings': view.cascadedTtsProvider !== 'gemini', 'cascaded-tts-voice-settings': ['self-hosted', 'openai-compatible'].includes(view.cascadedTtsProvider), 'compatible-tts-voice-field': view.cascadedTtsProvider !== 'openai-compatible', 'keyring-warning': view.keyringAvailable !== false, 'wake-word-retry': view.wakeWord?.status !== 'error', 'wake-word-status': !['error', 'loading'].includes(view.wakeWord?.status) && !view.wakeWord?.phrases?.length, 'workspace-retry-recovery': (view.managedWorkspaces?.recoveryStatus ?? 'idle') === 'idle', 'codex-discovery': !!GUIDANCE[view.codingBackend], 'codex-status': !!GUIDANCE[view.codingBackend], 'coding-acp-settings': !GUIDANCE[view.codingBackend], 'coding-config-field': !GUIDANCE[view.codingBackend]?.[1] };
        for (const { stage: s, provider } of COMPATIBLE_STAGES)
            hidden[`compatible-${s}-settings`] = view[provider] !== 'openai-compatible';
        for (const { stage: s, provider } of SELF_HOSTED_STAGES)
            hidden[`self-hosted-${s}-settings`] = view[provider] !== 'self-hosted';
        for (const native of Object.keys(NATIVE_VOICE_PROVIDERS))
            hidden['native-' + native] = view.integratedProvider !== native;
        if (Object.hasOwn(hidden, id))
            p.hidden = hidden[id];
        const text: any = { 'heartbeat-value': t('{0} 秒', view.codexHeartbeatSeconds ?? 30), 'effective-workspace': view.effectivePaths?.workspace ?? '', 'effective-managed-root': view.effectivePaths?.managedRoot ?? '', 'data-root-notice': view.dataRootNotice ? (view.dataRootNotice.kind === 'link' ? t('数据已迁移，但兼容链接 {0} 缺失或指向别处。请先退出 NearSide，再运行 {1} 修复。', view.dataRootNotice.path, view.dataRootNotice.command) : t('本地数据仍在 {0}。如需迁移到新目录，请先退出 NearSide，再运行 {1}（可选）。', view.dataRootNotice.path, view.dataRootNotice.command)) : '', 'codex-status': view.codexStatus?.status === 'ready' ? t('已连接 {0}', view.codexStatus.version) : t('未找到可用的 Codex CLI；可刷新或指定完整路径，Windows 支持 npm 安装的 codex.cmd。'), 'workspace-action-status': workspaceNote || t((view.managedWorkspaces?.recoveryStatus ?? 'idle') !== 'idle' ? '工作区原内容尚未安全恢复，后台保持停止；请先处理回滚' : ''), 'wake-word-status': view.wakeWord?.status === 'loading' ? t('正在准备唤醒模型…') : view.wakeWord?.status === 'error' ? t('唤醒模型不可用，请重试；可用托盘显示窗口。') : view.wakeWord?.phrases?.length ? (view.wakeWord.fallback && view.wakeWord.name ? t('「{0}」暂时还念不出来，先说“{1}”唤醒', view.wakeWord.name, view.wakeWord.phrases.join(' / ')) : t('说“{0}”唤醒', view.wakeWord.phrases.join(' / '))) : '', 'capabilities-problems': (view.capabilities?.problems ?? []).join(' · '), 'coding-backend-title': GUIDANCE[view.codingBackend] ? t('{0} 配置', GUIDANCE[view.codingBackend][0]) : '', 'coding-backend-guidance': GUIDANCE[view.codingBackend] ? t(GUIDANCE[view.codingBackend][2]) : '', 'coding-config-label': GUIDANCE[view.codingBackend]?.[1] ?? '', 'coding-permission-note': view.codingBackend === 'pi' ? t('Pi 不支持逐项审批：询问模式下任务会被拒绝，不会自动改为 YOLO。') : GUIDANCE[view.codingBackend] ? t('审批由所选执行器在任务开始时协商；不支持当前审批模式时任务会被拒绝。') : '', 'coding-backend-status': view.codingBackends?.[view.codingBackend]?.binary === 'available' ? t('已找到可执行文件；登录状态尚未验证，会在任务开始时检查。') : t('未找到可执行文件，请安装或指定路径'), ...notes };
        if (id === 'codex-status')
            p['data-ready'] = view.codexStatus?.status === 'ready' ? '1' : '0';
        if (id.startsWith('badge-')) {
            const sk = id.slice(6), stored = view.secretsPresent?.[sk] === true, source = view.secretSources?.[sk];
            text[id] = t(secretClears[sk] === 'user' ? '保存后删除' : source === 'dotenv' && !isEndpointSecret(sk) ? '来自 .env' : stored ? source === 'environment' ? '来自系统配置' : '已设置' : '未设置');
            p['data-present'] = stored ? '1' : '0';
            p['data-source'] = source === 'dotenv' && !isEndpointSecret(sk) ? 'dotenv' : stored ? source === 'environment' ? 'environment' : 'stored' : 'none';
        }
        if (id.startsWith('usage-') && SECRET_LABELS[id.slice(6)])
            text[id] = '';
        if (id.startsWith('secret-tab-')) {
            const tab = id.slice(11);
            p['aria-selected'] = (custom.secretTab ?? 'models') === tab;
            p.tabIndex = p['aria-selected'] ? 0 : -1;
            p.onClick = () => setCustom((c: any) => ({ ...c, secretTab: tab }));
            p.onKeyDown = (e: any) => { if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(e.key)) {
                e.preventDefault();
                const next = e.key === 'Home' ? 'models' : e.key === 'End' ? 'connections' : tab === 'models' ? 'connections' : 'models';
                setCustom((c: any) => ({ ...c, secretTab: next }));
                document.getElementById('secret-tab-' + next)?.focus();
            } };
        }
        if (id.startsWith('secret-panel-'))
            p.hidden = (custom.secretTab ?? 'models') !== id.slice(13);
        if (tag === 'input' && props.type === 'password') {
            const source = view.secretSources?.[id], fromFile = source === 'dotenv' && !isEndpointSecret(id);
            p.ref = (el: HTMLInputElement | null) => { secretInputs.current[id] = el; };
            p.autoComplete = 'off';
            p.defaultValue = '';
            p.hidden = secretClears[id] === 'user' || view.secretsPresent?.[id] === true && secretClears[id] !== 'endpoint' && !secretDirty.has(id) && !secretEditing.has(id);
            p.disabled = fromFile;
            p.placeholder = t(fromFile ? '在 repo .env 中修改，重启后生效' : '输入新密钥');
            p.onInput = (e: any) => typeSecret(id, e.currentTarget.value);
            return createElement(tag, p);
        }
        if (tag === 'button' && props.class === 'clear') {
            const sk = props['data-key']!;
            // Nothing to replace or remove until a key is stored here; a key from .env is managed there.
            if (view.secretsPresent?.[sk] !== true || secretClears[sk] === 'endpoint' || view.secretSources?.[sk] === 'dotenv' && !isEndpointSecret(sk)) return null;
            const label = SECRET_LABELS[sk] ? t(SECRET_LABELS[sk]) : sk, removable = view.secretSources?.[sk] !== 'environment' || sk === 'composioApiKey' || isEndpointSecret(sk);
            if (secretClears[sk] === 'user') return <button key={key} type="button" className="secret-keep" data-key={sk} aria-label={t('撤销删除 {0} 密钥', label)} onClick={() => keepSecret(sk)}>{t('撤销')}</button>;
            if (secretDirty.has(sk) || secretEditing.has(sk)) return <button key={key} type="button" className="secret-cancel" data-key={sk} aria-label={t('取消更换 {0} 密钥', label)} onClick={() => resetSecretInput(sk)}>{t('取消')}</button>;
            return <React.Fragment key={key}><button type="button" className="secret-replace" data-key={sk} aria-label={t('更换 {0} 密钥', label)} onClick={() => editSecret(sk)}>{t('更换')}</button>{removable && <button type="button" className="clear" data-key={sk} aria-label={t('删除 {0} 密钥', label)} onClick={() => clearSecret(sk, 'user')}>{t('删除')}</button>}</React.Fragment>;
        }
        if (['input', 'select', 'textarea'].includes(tag) && props.type !== 'password') {
            const field = ALIASES[id] ?? props.name ?? id;
            if (props.type === 'radio') {
                p.checked = view[field] === props.value;
                p.value = props.value;
                p.onChange = () => stage({ [field]: props.value });
            }
            else {
                const checkbox = props.type === 'checkbox';
                let value = field === 'generatePlan' ? view[field] !== false : view[field] ?? (props.value ?? '');
                if (id === 'coding-binary-path')
                    value = view.codingBackendPaths?.[view.codingBackend]?.binaryPath ?? '';
                if (id === 'coding-config-path')
                    value = view.codingBackendPaths?.[view.codingBackend]?.configPath ?? '';
                if (checkbox)
                    p.checked = value === true;
                else
                    p.value = value;
                p.onChange = (e: any) => { let value = checkbox ? e.target.checked : ['number', 'range'].includes(props.type ?? '') ? Number(e.target.value) : e.target.value; if (id === 'coding-binary-path' || id === 'coding-config-path') {
                    stage({ codingBackendPaths: { [view.codingBackend]: { [id === 'coding-binary-path' ? 'binaryPath' : 'configPath']: value } } });
                    return;
                } if (id === 'integratedProvider') {
                    const native = NATIVE_VOICE_PROVIDERS[value];
                    stage({ integratedProvider: value, integratedModel: native?.model ?? ({ openai: 'gpt-realtime-2.1-mini', gemini: 'gemini-3.8-live', stepfun: 'stepaudio-3-realtime-preview' } as any)[value] ?? 'qwen-audio-3.0-realtime-plus', integratedVoice: native?.voice ?? ({ openai: 'marin', gemini: 'Kore', stepfun: 'default' } as any)[value] ?? 'longanqian' });
                    setCustom({});
                    return;
                } if (id === 'integratedModel') {
                    stage({ integratedModel: value, ...(!NATIVE_VOICE_PROVIDERS[view.integratedProvider] && value !== view.integratedModel ? { integratedVoice: ({ openai: 'marin', gemini: 'Kore', stepfun: 'default' } as any)[view.integratedProvider] ?? (value.startsWith('qwen3.5-omni-') ? 'Ethan' : value === 'qwen-audio-3.1-realtime-plus' ? 'longanqian_v3.1' : 'longanqian') } : {}) });
                    return;
                } endpointPatch({ [field]: value }); };
            }
            if (id === 'auto-hide-seconds') {
                p.value = idleText ?? view.autoHideSeconds ?? '';
                p.onChange = (e: any) => { setIdleText(e.target.value); e.target.setCustomValidity(''); };
                p.onBlur = (e: any) => { if (idleText !== null) commitIdle(e.target); };
            }
            if (id === 'codexBinaryPath')
                p.disabled = view.codexBinaryMode !== 'manual';
            if (id.startsWith('compatible-') && id.endsWith('-preset')) {
                const s = id.split('-')[1], profile = COMPATIBLE_STAGES.find((v: any) => v.stage === s)!;
                p.value = custom[id] ?? '';
                p.onChange = (e: any) => { setCustom((c: any) => ({ ...c, [id]: e.target.value })); const preset = COMPATIBLE_PRESETS[s].find((v: any) => v.id === e.target.value); if (!preset)
                    return; endpointPatch({ [profile.endpoint]: preset.baseUrl, ...(profile.model ? { [profile.model]: preset.model } : {}), ...(s === 'llm' ? { openaiCompatibleProtocol: preset.protocol, cascadedLlmModels: { 'openai-compatible': '' } } : s === 'asr' ? { compatibleAsrOmitResponseFormat: preset.omitResponseFormat === true } : { compatibleTtsVoice: preset.voice, compatibleTtsSendSampleRate: preset.sendSampleRate }) }); };
                return createElement('select', p, <option value="">{t('自定义')}</option>, ...COMPATIBLE_PRESETS[s].map((v: any) => <option key={v.id} value={v.id}>{t(v.label)}</option>));
            }
            if (id === 'integratedModel')
                return createElement('select', p, ...integratedModels.map(v => <option key={v.value} value={v.value}>{v.label}</option>));
        }
        const actions: any = { 'coding-executor-configure': () => { setCategory('capabilities'); setExecutorPane('coding'); }, 'wake-word-retry': () => bridge?.wakeWord?.retry?.(), 'codex-rescan': () => maintain(() => api.rescanCodex(), 'rescan'), 'projects-repair': async () => { const results = await Promise.all(['state', 'managed', 'workspace'].map(root => api.repairProjects(root))); setStatus(message(results.every(r => r?.status === 'ok') ? 'Projects 目录权限已修复' : '部分 Projects 目录无法修复，请检查路径是否存在')); }, 'workspace-open-current': () => maintain(() => api.openCurrentManagedWorkspace(), 'workspace'), 'workspace-clear-current': () => maintain(() => api.clearCurrentManagedWorkspace(), 'workspace'), 'workspace-clear-all': () => maintain(() => api.clearAllManagedWorkspaces(), 'workspace'), 'workspace-retry-recovery': () => maintain(async () => { const v = await api.retryBackend(); return { view: v, status: v?.managedWorkspaces?.recoveryStatus === 'idle' ? 'recovered' : 'recovery_failed' }; }, 'workspace') };
        if (id.startsWith('voice-preset-') && ['import', 'export'].includes(id.slice(13)))
            actions[id] = async () => { const action = id.slice(13); try {
                const r = await api.voicePreset(action, action === 'export' ? controller.snapshot().view : undefined);
                if (r.canceled)
                    return;
                if (r.error)
                    throw Error();
                if (r.patch)
                    endpointPatch(r.patch);
                const hosts = [...new Set(SELF_HOSTED_STAGES.filter(({ endpoint }: any) => r.patch?.[endpoint]).map(({ endpoint }: any) => new URL(r.patch[endpoint]).host))];
                setNote('voice-preset-status', message('{0}{1}', message(action === 'import' ? '预设已导入，请保存。' : '语音预设已导出（不含密钥）。'), hosts.length ? ' → ' + hosts.join(', ') : ''));
            }
            catch {
                setNote('voice-preset-status', message('预设操作失败：请检查 JSON 版本、地址和模型；至少选择一个支持的完整阶段。'));
            } };
        if (id.startsWith('probe-') && !id.startsWith('probe-status-'))
            actions[id] = async () => { const provider = id.slice(6); setNote('probe-status-' + provider, message('正在检查服务…')); try {
                const r = await api.nativeVoiceCapabilities(provider);
                if (provider === 'personaplex')
                    setNativeVoices((v: any) => ({ ...v, [r.endpoint]: r.voices }));
                setNote('probe-status-' + provider, message('服务已就绪'));
            }
            catch {
                setNote('probe-status-' + provider, message('无法确认服务能力，请先保存设置，并检查服务地址、连接和密钥。'));
            } };
        if (actions[id]) {
            const disabled = id === 'workspace-clear-all' ? buttons.workspaceDisabled : ['workspace-open-current', 'workspace-clear-current'].includes(id) ? buttons.currentDisabled : id === 'workspace-retry-recovery' ? buttons.recoveryDisabled  : snapshot.busy || maintenance;
            return <Action {...p} disabled={disabled} action={actions[id]}>{id === 'codex-rescan' ? <RefreshCw size={15} aria-hidden="true"/> : children.map(renderNode)}</Action>;
        }
        if (Object.hasOwn(text, id))
            return createElement(tag, p, shown(text[id]));
        if (id === 'privacy-section')
            return createElement(tag, p, ...children.map(renderNode), category === 'privacy' ? <TelemetryCard key="telemetry" api={bridge?.telemetry}/> : null);
        if (tag === 'main' && category === 'experience') {
            const experienceSection = <section className="setting-section experience-section" id="experience-section" key="experience-section">
                <h2>{t('体验码')}</h2>
                {experienceState?.available === true ? <ExperienceSpacesPanel experience={bridge.experience} state={experience}/> : <p className="hint" role="status">{experienceState === null ? t('正在读取…') : t('当前版本没有提供体验服务。在「API 密钥」里配置自己的模型密钥即可开始对话。')}</p>}
            </section>;
            return createElement(tag, p, experienceSection, ...children.map(renderNode));
        }
        if (tag === 'main' && category === 'devices')
            return createElement(tag, p, <DevicesPanel key="devices-section" space={bridge?.space} assistantName={assistantName} experienceActive={experienceState === null ? null : Boolean(experienceState.active)}/>, ...children.map(renderNode));
        return createElement(tag, p, ...children.map(renderNode));
    }
    return <><header><div className="title-lockup"><span className="eyebrow">NEARSIDE</span><h1><Settings size={23}/> {t('设置')}</h1></div><div><p id="startup-status" role="status" data-stage={view.startup?.stage ?? ''}>{startupMessage(view.startup)}</p>{view.startup?.stage === 'failed' && <Action disabled={snapshot.busy || maintenance} action={() => maintain(() => api.retryBackend(), 'restore')}>{t('重试')}</Action>}</div><span id="status" aria-live="polite">{shown(status)}</span></header><nav className="settings-nav" id="settings-nav" aria-label={t('设置分类')}>{groupedCategories(navCategories).map(({ group, categories }: any) => <div key={group.id} className="nav-group" role="group" aria-labelledby={'settings-group-' + group.id}><p className="nav-group-label" id={'settings-group-' + group.id} {...(group.id === 'model' ? { ...modelHold, 'data-hold': 'onPointerDown' in modelHold ? '' : undefined } : {})}>{group.label}</p>{categories.map((c: any) => <button key={c.id} ref={el => { categoryButtons.current[c.id] = el; }} type="button" className="nav-item" id={'category-' + c.id} aria-current={category === c.id ? 'true' : 'false'} tabIndex={navFocus === c.id ? 0 : -1} onClick={() => setCategory(c.id)} onKeyDown={e => { const next = categoryTabForKey(navFocus, e.key, navIds); if (next) {
        e.preventDefault();
        setCategory(next);
        categoryButtons.current[next]?.focus();
    } }}><SettingsCategoryIcon id={c.id}/><span>{c.label}</span></button>)}</div>)}</nav>{settingsLayout.map(renderNode)}<footer hidden={category === 'experience' || category === 'devices' || !footerShown}><div className="footer-copy">{restartPending && <p id="restart-pending" className="restart-pending" role="status"><span>{t((view.activeTasks ?? 0) > 0 ? '有 {0} 个任务在跑，跑完自动生效' : view.settingsAutoApply === 'tried' ? '还没生效' : '马上自动生效', view.activeTasks ?? 0)}</span><button type="button" id="settings-restart-now" className="link-button" disabled={restartBlocked} onClick={() => void maintain(() => api.restart())}>{t('现在就换')}</button></p>}{noticeShown && <p id="restart-notice" className="warning" role="status">{t(NOTICE[['recovery_pending', 'recovery_failed'].includes(view.settingsApplyStatus) ? view.settingsApplyStatus : notice] ?? '设置已生效')}</p>}</div>{view.settingsRecoveryAvailable && <Action id="settings-restore" disabled={snapshot.busy || maintenance || view.managedWorkspaces?.lifecycleBusy} action={() => maintain(() => api.retryBackend(), 'restore')}>{t('恢复上次可用设置')}</Action>}</footer></>;
}
