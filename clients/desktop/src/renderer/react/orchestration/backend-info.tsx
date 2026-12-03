import React from 'react'
import {Tooltip} from '@radix-ui/themes'
import {Info} from 'lucide-react'
import {t} from '../../locale.mjs'

export function BackendInfo({backend}:{backend:string}){
 const note=backend==='opencode'?t('OpenCode：读取自动运行；写文件、命令和联网需审批。'):backend==='codex'?t('Codex：只读命令在系统沙箱内自动运行；写文件、联网和越出沙箱需审批。'):null
 if(!note)return null
 return <Tooltip content={note}><button type="button" className="orch-iconbtn orch-backend-info" aria-label={t('{0} 权限说明',backend==='codex'?'Codex':'OpenCode')}><Info size={14} aria-hidden="true"/></button></Tooltip>
}
