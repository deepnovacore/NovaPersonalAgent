import React,{useState} from 'react'
import {Button} from '@radix-ui/themes'
import {GitPullRequest,Terminal} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {ErrorBox,errorText} from './ui'

export function GithubConnect({compact=false}:{compact?:boolean}){
 const {command,run}=useOrch(),[busy,setBusy]=useState(false),[error,setError]=useState('')
 const connect=async()=>{setBusy(true);setError('');try{await command('orch.github.connect')}catch(e){setError(errorText(e))}finally{setBusy(false)}}
 return <div className={compact?'orch-panel compact':'orch-panel'}>
  <span className="orch-empty-icon" aria-hidden="true"><GitPullRequest size={22}/></span>
  <h2>{t('连接 GitHub')}</h2>
  <p className="orch-lead">{t('NearSide 复用本机已登录的 gh 命令行来读取你的 Issue 和 PR。令牌只由 gh 保管，NearSide 不会存储令牌。')}</p>
  <p className="orch-hint-code"><Terminal size={13} aria-hidden="true"/><code>gh auth login</code></p>
  {error&&<ErrorBox message={error}/>}
  <Button disabled={busy} aria-busy={busy} onClick={()=>void run(connect)}>{t('使用本机 gh 登录连接')}</Button>
 </div>
}
