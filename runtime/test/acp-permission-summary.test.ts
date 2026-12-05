import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,mkdir,realpath,rm,symlink} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {permissionSummary} from '../src/executors/acp/permission-summary.js'

const summarize=async(rawInput:unknown,locations:unknown[]=[])=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'perm-summary-')))
  try{
    await mkdir(join(dir,'src'));await symlink(tmpdir(),join(dir,'link'))
    return permissionSummary({kind:'read',rawInput,locations},dir,text=>text).contained
  }finally{await rm(dir,{recursive:true,force:true})}
}

test('paths inside the workspace stay contained',async()=>{
  assert.equal(await summarize({path:'src/a.ts'}),true)
  assert.equal(await summarize({directory:'src',paths:['src/a.ts','b.ts']}),true)
})
test('a bare ".." or backslash-dotdot escapes',async()=>{
  assert.equal(await summarize({path:'..'}),false)
  assert.equal(await summarize({path:'..\\secret'}),false)
  assert.equal(await summarize({path:'src/../..'}),false)
})
test('unknown parameter names are checked too (fail closed)',async()=>{
  for(const key of ['directory','dir','cwd','root','uri'])assert.equal(await summarize({[key]:'/etc'}),false,key)
  assert.equal(await summarize({paths:['src/a.ts','/etc/passwd']}),false)
  assert.equal(await summarize({nested:{files:[{p:'../x'}]}}),false)
  assert.equal(await summarize({uri:'file:///etc/passwd'}),false)
  assert.equal(await summarize({uri:'https://example.test/x'}),false)
})
test('home-relative paths are not contained',async()=>{
  assert.equal(await summarize({path:'~/.ssh/id_rsa'}),false)
  assert.equal(await summarize({path:'~'}),false)
})
test('symlinks cannot leave the workspace',async()=>{
  assert.equal(await summarize({path:'link/anything'}),false)
  assert.equal(await summarize({path:'link'}),false)
})
test('locations are checked and over-deep input is refused',async()=>{
  assert.equal(await summarize({},[{path:'/etc/hosts'}]),false)
  assert.equal(await summarize({a:{b:{c:{d:{e:{f:{g:'x'}}}}}}}),false)
})
test('requests that disclose no target are not contained',async()=>{
  assert.equal(await summarize(undefined),false)
  assert.equal(await summarize({}),false)
})
test('file: URIs resolve like a URI reader would',async()=>{
  assert.equal(await summarize({uri:'file:example.txt'}),false)
})
test('dangling symlinks are not trusted',async()=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'perm-dangling-')))
  try{await symlink('/nonexistent-outside-target',join(dir,'dangling'))
    assert.equal(permissionSummary({kind:'read',rawInput:{path:'dangling'}},dir,t=>t).contained,false)
  }finally{await rm(dir,{recursive:true,force:true})}
})
test('every supplied string is shown to the approver',async()=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'perm-show-')))
  try{assert.match(permissionSummary({kind:'search',rawInput:{directory:'/etc'}},dir,t=>t).text,/目标/u)}finally{await rm(dir,{recursive:true,force:true})}
})
test('empty or blank strings are not proof of containment',async()=>{
  assert.equal(await summarize({path:''}),false)
  assert.equal(await summarize({path:'src/a.ts',directory:'  '}),false)
})
