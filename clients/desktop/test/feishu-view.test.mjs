import {test} from 'node:test'
import {readFile} from 'node:fs/promises'
import assert from 'node:assert/strict'
import {feishuVerificationUrl} from '../src/main/security.mjs'
import {setLanguage} from '../src/renderer/locale.mjs'

class Node {
 constructor(tag,text){this.tag=tag;this.text=text;this.children=[];this.listeners={};this.dataset={};this.classList={add:()=>{}}}
 append(...children){for(const child of children){if(child.parentElement)child.parentElement.children=child.parentElement.children.filter(node=>node!==child);child.parentElement=this}this.children.push(...children)}
 prepend(...children){for(const child of children){if(child.parentElement)child.parentElement.children=child.parentElement.children.filter(node=>node!==child);child.parentElement=this}this.children.unshift(...children)}
 replaceChildren(...children){this.children=children}
 setAttribute(key,value){this[key]=value}
 addEventListener(name,fn){this.listeners[name]=fn}
 querySelectorAll(tag){return this.children.flatMap(node=>[...(node.tag===tag?[node]:[]),...node.querySelectorAll(tag)])}
 querySelector(tag){return this.querySelectorAll(tag)[0]}
 contains(node){return this===node||this.children.some(child=>child.contains(node))}
 focus(){}
}
test('only official HTTPS verification destinations can open outside the application',()=>{
 assert.equal(feishuVerificationUrl('https://accounts.feishu.cn/login?code=public'),'https://accounts.feishu.cn/login?code=public')
 for(const url of ['http://feishu.cn','https://feishu.cn.attacker.test','https://attackerfeishu.cn','https://user:pass@feishu.cn','file:///tmp/code','https://feishu.cn:9443/'])assert.throws(()=>feishuVerificationUrl(url))
})

test('the real authorization IPC rejects other windows before opening a URL',async()=>{
 const source=await readFile(new URL('../src/main/main.mjs',import.meta.url),'utf8')
 const block=source.slice(source.indexOf("  ipcMain.handle('nova:personal:feishu-verification'"),source.indexOf("  ipcMain.handle('nova:personal:connector-authorization'"))
 const mainWindow={webContents:{}},settingsWindow={webContents:{}},opened=[];let handler
 new Function('ipcMain','mainWindow','shell','feishuVerificationUrl','settingsWindow',block)({handle:(_,fn)=>{handler=fn}},mainWindow,{openExternal:async url=>opened.push(url)},feishuVerificationUrl,settingsWindow)
 await assert.rejects(handler({sender:{}},'https://accounts.feishu.cn/login'),/rejected/)
 await assert.rejects(handler({sender:mainWindow.webContents},'https://evil.test'),/无效/)
 assert.deepEqual(opened,[])
 await handler({sender:mainWindow.webContents},'https://accounts.feishu.cn/login')
 await handler({sender:settingsWindow.webContents},'https://accounts.feishu.cn/login')
 assert.deepEqual(opened,['https://accounts.feishu.cn/login','https://accounts.feishu.cn/login'])
})
