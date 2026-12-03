import {basename} from 'node:path'

const KIND:Record<string,string>={read:'读取',edit:'修改',execute:'执行命令',search:'搜索',fetch:'联网',delete:'删除',move:'移动'}

function target(input:unknown):string{
  let value:unknown=input
  if(typeof input==='string')try{value=JSON.parse(input)}catch{return ''}
  if(!value||typeof value!=='object')return ''
  const o=value as Record<string,unknown>
  const raw=o.path??o.filePath??o.file_path??o.file
  return typeof raw==='string'?basename(raw).slice(0,80):''
}

export function toolTitle(text:string):string{
  let data:Record<string,unknown>|null=null
  try{const parsed:unknown=JSON.parse(text);if(parsed&&typeof parsed==='object')data=parsed as Record<string,unknown>}catch{/* plain text */}
  if(!data)return text.replace(/\/(?:Users|private|var|tmp|home)\/[^\s"']*/g,p=>basename(p)).slice(0,200)
  if(data.type==='commandExecution')return data.status==='failed'||typeof data.exit_code==='number'&&data.exit_code!==0?'执行命令 · 失败':'执行命令'
  const kind=typeof data.kind==='string'?data.kind:'',label=KIND[kind]??(typeof data.title==='string'?data.title.slice(0,40):'工具调用'),file=target(data.input)
  const status=data.status==='failed'?' · 失败':''
  return `${label}${file?` · ${file}`:''}${status}`
}
