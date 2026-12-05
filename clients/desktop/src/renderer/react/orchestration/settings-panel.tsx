import React,{useEffect,useMemo,useState} from 'react'
import {Button} from '@radix-ui/themes'
import {t,message,shown} from '../../locale.mjs'
import {OrchProvider,type OrchValue} from './context'
import {createFixture,fixtureScenario} from './fixture'
import {GithubConnect} from './github-connect'
import {PolicyPanel} from './policy'
import type {OrchSnapshot} from './types'
import {ErrorBox,Skeleton,Tag,ago,errorText} from './ui'

/** Settings has no live controller: read the orchestration snapshot through the personal command port. */
export function useSettingsOrch(api:any):OrchValue&{loading:boolean;failure:string}{
 const fixture=useMemo(()=>{const s=fixtureScenario();return s?createFixture(s):null},[])
 const [orch,setOrch]=useState<OrchSnapshot|null>(null),[failure,setFailure]=useState(''),[tick,setTick]=useState(0)
 const command=useMemo(()=>fixture?fixture.command:(m:string,p?:any)=>api.personalCommand(m,p),[fixture,api])
 useEffect(()=>{
  if(fixture){setOrch(fixture.snapshot());return fixture.subscribe(()=>setOrch(fixture.snapshot()))}
  let live=true
  Promise.resolve(api.personalCommand('state',{})).then(s=>{if(!live)return;if(s?.orchestration)setOrch(s.orchestration);else setFailure(message('当前后台不支持编排功能。'))}).catch(e=>live&&setFailure(errorText(e)))
  return()=>{live=false}
 },[fixture,api,tick])
 const wrapped=useMemo<OrchValue['command']>(()=>async(m,p)=>{const r=await command(m,p);if(!fixture)setTick(n=>n+1);return r},[command,fixture])
 return {orch,command:wrapped,connected:true,fixture:Boolean(fixture),api,run:async a=>a(),openSettings:()=>{},openWorker:()=>{},loading:!orch&&!failure,failure:shown(failure)}
}
export function GithubSettingsPanel({api}:{api:any}){
 const value=useSettingsOrch(api),{orch,command}=value,g=orch?.github
 const [error,setError]=useState(''),[syncing,setSyncing]=useState(false)
 return <OrchProvider value={value}><div className="orch-settings">
  {value.loading?<Skeleton rows={1}/>:value.failure?<ErrorBox message={value.failure}/>:g&&(g.state==='disconnected'?<GithubConnect compact/>:<>
   <div className="orch-policy"><div className="orch-policy-row"><div><h4>{g.login??'GitHub'}</h4><p className="orch-sub">{t('已绑定 {0} 个仓库',g.bound_repos.length)} · {g.last_poll_at?t('上次同步 {0}',ago(g.last_poll_at)):t('尚未同步')}</p></div>
    <div className="orch-head-actions"><Tag tone={g.state==='error'?'error':'ok'}>{t(g.state==='error'?'连接异常':'已连接')}</Tag>{g.state==='error'&&<Button variant="soft" onClick={()=>void command('orch.github.connect').catch((e:any)=>setError(errorText(e)))}>{t('重新连接')}</Button>}{g.state!=='error'&&<Button variant="soft" disabled={syncing} aria-busy={syncing} onClick={()=>{setSyncing(true);setError('');command('orch.github.poll_now').catch((e:any)=>setError(errorText(e))).finally(()=>setSyncing(false))}}>{t('立即同步')}</Button>}<Button variant="soft" color="red" onClick={()=>void command('orch.github.disconnect').catch((e:any)=>setError(errorText(e)))}>{t('断开连接')}</Button></div></div>
    {g.error&&<ErrorBox message={g.error}/>}{error&&<ErrorBox message={error}/>}</div>
   <h4 className="orch-section-title">{t('事件策略')}</h4><PolicyPanel sources={['github','feishu']}/></>)}
 </div></OrchProvider>
}
