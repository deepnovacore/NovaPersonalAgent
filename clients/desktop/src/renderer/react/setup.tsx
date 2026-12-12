import React, { useEffect, useRef, useState } from 'react';
import { Badge, Button, Callout, Card, IconButton } from '@radix-ui/themes';
import { Check, ExternalLink, Eye, EyeOff, KeyRound, Loader2, ShieldCheck } from 'lucide-react';
import { t, message, shown } from '../locale.mjs';
import { createOrbVisualSafe } from '../orb-visual.mjs';
const KEYS: any = { qwen: 'dashscopeApiKey', deepseek: 'deepseekApiKey', ark: 'arkApiKey' };
const LABELS: any = { dashscopeApiKey: '通义千问 DashScope Key', deepseekApiKey: 'DeepSeek API Key', arkApiKey: '火山方舟 API Key', doubaoBigmodelApiKey: '火山语音 API Key' };
const LINKS: any = { dashscopeApiKey: 'https://bailian.console.aliyun.com/?apiKey=1&tab=model', deepseekApiKey: 'https://platform.deepseek.com/api_keys', arkApiKey: 'https://console.volcengine.com/ark/apiKey', doubaoBigmodelApiKey: 'https://console.volcengine.com/speech/new/setting/apikeys' };
const PROBE: any = { ok: '密钥有效', rejected: '密钥被拒绝，请检查是否复制完整', network: '暂时无法连接服务，请检查网络后重试', missing: '请先填写密钥', deferred: '首次连接时验证', unsupported: '' };
// The voice path is not asked here: Qwen realtime voice by default (an optional DashScope key, or the same key when the
// conversation model is Qwen). An existing Volcano voice setup is kept as it is; choosing it stays in Settings › 模型.
function SetupOrb({ size = 176 }: { size?: number }) {
    const canvas = useRef<HTMLCanvasElement>(null);
    useEffect(() => { const node = canvas.current;
        if (!node)
            return;
        const visual = createOrbVisualSafe(node, { size, palette: 'ember', reducedMotion: Boolean(globalThis.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches), highContrast: Boolean(globalThis.matchMedia?.('(prefers-contrast: more)')?.matches) });
        visual.setState('idle');
        return () => visual.destroy();
    }, [size]);
    return <div className="setup-orb" aria-hidden="true"><canvas ref={canvas} width={size} height={size}/></div>;
}
function SetupCompanion({ form, avatar }: { form?: string, avatar?: string }) {
    if (form === 'orb')
        return <SetupOrb/>;
    return <div className="setup-pet" aria-hidden="true">{avatar ? <img src={avatar} alt=""/> : <span className="setup-pet-placeholder"/>}</div>;
}
const closeSetupWindow = () => window.close();
export default function SetupApp({ api = (window as any).novaPersonalAgentDesktop?.setup, onClose = closeSetupWindow }: any) {
    const [view, setView] = useState<any>(null), [pipeline, setPipeline] = useState('integrated'), [provider, setProvider] = useState('deepseek'), [starting, setStarting] = useState(false), [status, setStatus] = useState(''), [tone, setTone] = useState(''), [results, setResults] = useState<any>({}), [resultTones, setResultTones] = useState<any>({}), [testing, setTesting] = useState<any>({}), [revealed, setRevealed] = useState<any>({}), [drafts, setDrafts] = useState<any>({});
    const initialized = useRef(false), inputs = useRef<Record<string, HTMLInputElement | null>>({}), startingRef = useRef(false), restartSeen = useRef(false), timer = useRef<any>(null), alive = useRef(true), revision = useRef(0), probeRevision = useRef<any>({});
    // The first configuration that arrives, pushed or read, decides the path and provider; an existing Volcano voice
    // setup (cascaded with any key saved) is kept as it is.
    const initFrom = (next: any) => { if (initialized.current || !next) return; initialized.current = true; setPipeline(next.pipelineMode === 'cascaded' && ['deepseekApiKey', 'arkApiKey', 'dashscopeApiKey', 'doubaoBigmodelApiKey'].some(key => next.secretsPresent?.[key]) ? 'cascaded' : 'integrated'); if (KEYS[next.cascadedLlmProvider]) setProvider(next.cascadedLlmProvider); };
    useEffect(() => { alive.current = true; const update = (next: any) => { revision.current++; setView(next); initFrom(next); if (!startingRef.current)
        return; if (next.backendStatus === 'starting')
        restartSeen.current = true; if (!restartSeen.current)
        return; if (next.backendStatus === 'connected') {
        setStatus(message('已就绪，可以开始对话了'));
        setTone('ok');
        timer.current ??= setTimeout(onClose, 1200);
    }
    else if (['configuration_required', 'authentication_failed', 'unavailable'].includes(next.backendStatus)) {
        startingRef.current = false;
        setStarting(false);
        clearTimeout(timer.current);
        timer.current = null;
        setTone('warn');
        setStatus(next.backendStatus === 'configuration_required' && next.missing?.length ? message('仍缺少 {0}', next.missing.join(', ')) : message('启动失败，请检查密钥后重试'));
    } }; const off = api?.onChanged?.(update); const rev = revision.current; void api?.status?.().then((next: any) => { if (!alive.current || revision.current !== rev)
        return; setView(next); initFrom(next); }).catch(() => { if (alive.current)
        setStatus(message('读取设置失败，请重试')); }); return () => { alive.current = false; off?.(); clearTimeout(timer.current); }; }, [api, onClose]);
    // The conversation model's key is the only requirement; the chosen voice path's key is optional.
    const required = [KEYS[provider]];
    const active = [...new Set([KEYS[provider], pipeline === 'integrated' ? 'dashscopeApiKey' : 'doubaoBigmodelApiKey'])];
    const voiceNote = pipeline === 'integrated' ? (provider === 'qwen' ? '这把 key 也用于语音对话' : '填了就能语音对话，不填也可以先打字聊') : '';
    const keysReady = required.every(key => (drafts[key] ?? '').trim() !== '' || view?.secretsPresent?.[key] === true);
    async function test(key: string) { const rev = (probeRevision.current[key] ?? 0) + 1; probeRevision.current[key] = rev; setTesting((s: any) => ({ ...s, [key]: true })); setResults((s: any) => ({ ...s, [key]: message('测试中…') })); setResultTones((s: any) => ({ ...s, [key]: 'testing' })); try {
        const r = await api.testKey(key, inputs.current[key]?.value ?? '');
        if (alive.current && probeRevision.current[key] === rev) {
            setResults((s: any) => ({ ...s, [key]: message(PROBE[r.status] ?? PROBE.network) }));
            setResultTones((s: any) => ({ ...s, [key]: r.status === 'ok' ? 'ok' : 'warn' }));
        }
    }
    catch {
        if (alive.current) {
            setResults((s: any) => ({ ...s, [key]: message(PROBE.network) }));
            setResultTones((s: any) => ({ ...s, [key]: 'warn' }));
        }
    }
    finally {
        if (alive.current)
            setTesting((s: any) => ({ ...s, [key]: false }));
    } }
    async function start() { if (startingRef.current)
        return; const secrets: any = {}; for (const key of active) {
        const value = inputs.current[key]?.value.trim() ?? '';
        if (value)
            secrets[key] = value;
        else if (required.includes(key) && !view?.secretsPresent?.[key]) {
            setStatus(message('请填写 {0}', message(LABELS[key])));
            setTone('warn');
            inputs.current[key]?.focus();
            return;
        }
    } startingRef.current = true; restartSeen.current = false; setStarting(true); setStatus(message('正在保存并启动…')); setTone(''); clearTimeout(timer.current); timer.current = null; try {
        const result = await api.save({ pipelineMode: pipeline, cascadedLlmProvider: provider, secrets });
        if (!alive.current)
            return;
        if (!result.saved || result.rejectedSecrets?.length) {
            startingRef.current = false;
            setStarting(false);
            setStatus(message('密钥未能保存，请检查后重试'));
            setTone('warn');
        }
        else {
            for (const key of Object.keys(secrets)) {
                if (inputs.current[key])
                    inputs.current[key]!.value = '';
                setDrafts((d: any) => ({ ...d, [key]: '' }));
            }
        }
    }
    catch {
        if (alive.current) {
            startingRef.current = false;
            setStarting(false);
            setStatus(message('保存失败，请重试'));
            setTone('warn');
        }
    }
    finally {
        for (const key of Object.keys(secrets))
            delete secrets[key];
    } }
    return <div className="setup-shell">
        <aside className="setup-rail">
            <div className="setup-brand">NEARSIDE</div>
            <SetupCompanion form={view?.companionForm} avatar={view?.defaultAvatar}/>
            <div className="setup-rail-copy">
                <p className="setup-rail-eyebrow">{t('首次设置')}</p>
                <h1>{t('接一个模型')}</h1>
                <p>{t('填一把对话模型的 key 就能开始。')}</p>
            </div>
            <p className="setup-rail-foot"><ShieldCheck size={14} aria-hidden="true"/>{t('本地优先 · 隐私可控')}</p>
        </aside>
        <main className="setup-main">
            <header className="setup-head">
                <h2>{t('连接模型服务')}</h2>
            </header>
            <div className="setup-content">
                <label className="llm-choice setup-provider"><span className="setup-field-label">{t('对话模型')}</span><select id="llm-provider" value={provider} disabled={starting} onChange={e => setProvider(e.target.value)}><option value="deepseek">DeepSeek</option><option value="qwen">{t('通义千问（DashScope）')}</option><option value="ark">{t('豆包（火山方舟）')}</option></select></label>
                <Card className="fields setup-keys" id={pipeline + '-fields'} aria-labelledby="setup-keys-title" variant="surface">
                    <div className="setup-section-head"><div><h3 id="setup-keys-title">{t('密钥')}</h3><p>{t('密钥只加密保存在本机。')}</p></div><Badge className="setup-secure" size="1" variant="soft" color="gray"><ShieldCheck size={12} aria-hidden="true"/>{t('本机加密')}</Badge></div>
                    {Object.keys(LABELS).map(key => <div className="key-row" data-key={key} key={key} hidden={!active.includes(key)}>
                        <div className="key-label"><KeyRound size={14} aria-hidden="true"/><label htmlFor={key}>{t(LABELS[key])}{!required.includes(key) && <span className="key-optional"> {t('（可选）')}</span>}</label>{key === KEYS[provider] && voiceNote && provider === 'qwen' && <span className="key-optional"> · {t(voiceNote)}</span>}{key !== KEYS[provider] && voiceNote && <span className="key-optional"> · {t(voiceNote)}</span>}</div>
                        <div className="key-input">
                            <input key={key} ref={el => { inputs.current[key] = el; }} id={key} type={revealed[key] ? 'text' : 'password'} autoComplete="off" spellCheck={false} onInput={() => { probeRevision.current[key] = (probeRevision.current[key] ?? 0) + 1; setResults((s: any) => ({ ...s, [key]: '' })); setResultTones((s: any) => ({ ...s, [key]: '' })); setDrafts((d: any) => ({ ...d, [key]: inputs.current[key]?.value ?? '' })); }} disabled={starting} placeholder={view?.secretsPresent?.[key] ? t('已保存，留空则继续使用') : key === 'dashscopeApiKey' ? 'sk-…' : ''}/>
                            <IconButton type="button" className="key-reveal" variant="soft" color="gray" size="2" aria-label={t(revealed[key] ? '隐藏密钥' : '显示密钥')} aria-pressed={revealed[key] === true} disabled={starting} onClick={() => setRevealed((s: any) => ({ ...s, [key]: !s[key] }))}>{revealed[key] ? <EyeOff size={15}/> : <Eye size={15}/>}</IconButton>
                            {key !== 'doubaoBigmodelApiKey' && <Button type="button" className="key-test" disabled={starting || testing[key]} onClick={() => void test(key)}>{testing[key] ? <Loader2 size={14} className="setup-spinner"/> : null}{t(testing[key] ? '测试中…' : '测试')}</Button>}
                        </div>
                        <p className="key-meta"><a href={LINKS[key]} target="_blank" rel="noopener noreferrer"><ExternalLink size={12} aria-hidden="true"/>{t('获取密钥 ↗')}</a><span className="key-result" aria-live="polite" data-status={resultTones[key] || (key === 'doubaoBigmodelApiKey' ? 'deferred' : '')}>{shown(results[key]) || (key === 'doubaoBigmodelApiKey' ? t(PROBE.deferred) : '')}</span></p>
                    </div>)}
                </Card>
                <Callout.Root className="setup-note" size="1" variant="soft" color="gray"><Callout.Icon><ShieldCheck size={15} aria-hidden="true"/></Callout.Icon><Callout.Text>{t('密钥只加密保存在本机；对话和语音会发送给你选择的模型服务商。')}</Callout.Text></Callout.Root>
            </div>
            <footer className="setup-foot">
                <div className="setup-status"><span className="setup-status-dot" data-tone={tone || (starting ? 'busy' : keysReady ? 'ready' : 'idle')} aria-hidden="true"/><span id="status" aria-live="polite" data-tone={tone}>{shown(status) || t(keysReady ? '密钥已就绪，可以开始了' : '填好对话模型密钥后即可开始')}</span></div>
                <Button id="start" type="button" disabled={starting || !view} aria-busy={starting} onClick={() => void start()}>{starting ? <Loader2 size={16} className="setup-spinner"/> : <Check size={16}/>}{starting ? t('正在启动…') : t('开始使用')}</Button>
            </footer>
        </main>
    </div>;
}
