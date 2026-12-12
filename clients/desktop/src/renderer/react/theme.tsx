import React,{Component,cloneElement,isValidElement,useEffect,useState,useSyncExternalStore,type ReactNode} from 'react'
import {Theme,Button,Callout} from '@radix-ui/themes'
import {TriangleAlert,RotateCcw} from 'lucide-react'
import {currentLanguage,followInterfaceLanguage,subscribeLanguage,translateTitle} from '../locale.mjs'
import {installAccentTint} from '../accent-tint.mjs'

// The entry trees are static elements, so re-rendering this component alone would let React
// reuse them untouched. Fresh copies (same type, key and props) make every component below
// render again with the new strings while keeping its state, refs and DOM.
function refreshed(node:ReactNode):ReactNode{
 if(Array.isArray(node))return node.map(refreshed)
 if(!isValidElement(node))return node
 const props=node.props as {children?:ReactNode}
 return props.children===undefined?cloneElement(node):cloneElement(node,undefined,refreshed(props.children))
}
// The page's built-in title is its Chinese source; Electron mirrors document.title onto the window.
let titleSource:string|null=null
export function DesktopTheme({children,transparent=false}:{children:ReactNode,transparent?:boolean}){
 const language=useSyncExternalStore(subscribeLanguage,currentLanguage)
 useEffect(()=>{followInterfaceLanguage()},[])
 // Every window paints the accent family chosen on this machine and follows a change made in another window.
 useEffect(()=>installAccentTint(),[])
 useEffect(()=>{document.documentElement.lang=language;titleSource??=document.title;if(titleSource)document.title=translateTitle(titleSource)},[language])
 const [dark,setDark]=useState(()=>globalThis.matchMedia?.('(prefers-color-scheme: dark)').matches??false)
 useEffect(()=>{const query=globalThis.matchMedia?.('(prefers-color-scheme: dark)');if(!query)return;const update=()=>setDark(query.matches);query.addEventListener('change',update);return()=>query.removeEventListener('change',update)},[])
 return <Theme appearance={dark?'dark':'light'} accentColor="blue" grayColor="slate" radius="large" scaling="95%" hasBackground={!transparent} className={transparent?'nova-theme nova-transparent':'nova-theme'}>{refreshed(children)}</Theme>
}
export class ErrorBoundary extends Component<{children:ReactNode},{error:Error|null}>{
 state={error:null as Error|null}
 static getDerivedStateFromError(error:Error){return {error}}
 componentDidCatch(error:Error){console.error('NearSide renderer failed',error)}
 render(){if(!this.state.error)return this.props.children;return <main className="renderer-failure"><Callout.Root color="red"><Callout.Icon><TriangleAlert/></Callout.Icon><Callout.Text>界面暂时无法显示，未发送的草稿和本地数据会保留。</Callout.Text></Callout.Root><p>{this.state.error.message}</p><Button onClick={()=>location.reload()}><RotateCcw size={16}/>重新加载界面</Button></main>}
}
