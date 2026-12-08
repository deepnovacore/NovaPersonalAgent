import React from 'react'
import {MonitorSmartphone,Plug,ChevronRight} from 'lucide-react'
import {usePage,t} from './shared'
import {FeedsPage} from './feeds'

/** 我的, as on the phone: the user's own devices and connections first, then news. Each row opens the settings that own it. */
export function MePage(){
 const {openSettings}=usePage()
 const rows:[string,string,string,React.ComponentType<any>][]=[['devices','我的设备','这台电脑和你的其他设备',MonitorSmartphone],['connectors','连接器','邮件、日历、GitHub、飞书',Plug]]
 return <><h2>{t('我的')}</h2>
  {openSettings&&<nav className="me-links" aria-label={t('我的')}>{rows.map(([category,title,detail,Icon])=><button type="button" key={category} className="me-link" onClick={()=>openSettings(category)}><Icon size={18} aria-hidden="true"/><span className="me-link-text"><strong>{t(title)}</strong><span>{t(detail)}</span></span><ChevronRight size={16} aria-hidden="true"/></button>)}</nav>}
  <FeedsPage/>
 </>
}
