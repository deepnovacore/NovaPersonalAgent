import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {PROFILE_SHAPE_RULES,PROFILE_STYLE_RULE} from '../src/model/profile-rules.js'

test('the profile rules are the same on the phone and on the desktop',()=>{
 // Tests run from runtime/ (npm test); the build may sit outside the checkout.
 const dart=readFileSync(join(process.cwd(),'../clients/flutter/lib/context/profile_rules.dart'),'utf8')
 const rule=(name:string)=>(new RegExp(name+" =\\n    '''([\\s\\S]*?)''';").exec(dart))?.[1]
 assert.equal(rule('profileShapeRules'),PROFILE_SHAPE_RULES)
 assert.equal(rule('profileStyleRule'),PROFILE_STYLE_RULE)
 assert.ok(PROFILE_SHAPE_RULES.includes('不写口头禅、说话长短、语气这类表达习惯'))
})
