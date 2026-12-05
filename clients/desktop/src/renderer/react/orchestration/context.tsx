import React,{createContext,useContext,useEffect,useMemo,useSyncExternalStore} from 'react'
import type {OrchCommand,OrchSnapshot} from './types'
import {createFixture,fixtureScenario} from './fixture'

export type OrchValue={orch:OrchSnapshot|null;command:OrchCommand;connected:boolean;fixture:boolean;api:any;run:(action:()=>any)=>Promise<any>;openSettings:(category?:string)=>any;openWorker:(id:string)=>void;openWorkspace?:(id:string)=>void;openFeishuChat?:(id:string)=>void;openTask?:(id:string,workerId:string)=>Promise<void>;openPage?:(id:string)=>void}
const OrchContext=createContext<OrchValue|null>(null)
export const useOptionalOrch=()=>useContext(OrchContext)
export const useOrch=()=>{const value=useContext(OrchContext);if(!value)throw Error('OrchProvider missing');return value}
const idle={subscribe:()=>()=>{},get:()=>null as OrchSnapshot|null}

/** Real data comes from the personal snapshot; the dev fixture replaces both snapshot and commands when enabled. */
export function useOrchSource(c:any){
 const fixture=useMemo(()=>{const scenario=fixtureScenario();return scenario?createFixture(scenario):null},[])
 useEffect(()=>()=>fixture?.dispose(),[fixture])
 const source=fixture?{subscribe:fixture.subscribe,get:fixture.snapshot}:idle
 const mocked=useSyncExternalStore(source.subscribe,source.get,source.get)
 const real=(c.snapshot?.orchestration??null) as OrchSnapshot|null
 const command=useMemo<OrchCommand>(()=>fixture?fixture.command:(m,p)=>c.command(m,p),[fixture,c])
 return {orch:fixture?mocked:real,command,fixture:Boolean(fixture),connected:fixture?true:Boolean(c.connected)}
}
export function OrchProvider({value,children}:{value:OrchValue;children:React.ReactNode}){return <OrchContext.Provider value={value}>{children}</OrchContext.Provider>}
