import test from 'node:test'
import assert from 'node:assert/strict'
import {presentAssistantText,stripStageDirections} from '../src/renderer/stage-directions.mjs'

// The same cases as mobile clients/flutter/test/stage_directions_test.dart, so both clients clean replies alike.
test('drops a whole-line full-width and ASCII parenthetical',()=>{
 assert.equal(stripStageDirections('（笑了笑，轻轻晃了晃手里的虚拟水杯）'),'')
 assert.equal(stripStageDirections('(smiles and waves)'),'')
 assert.equal(stripStageDirections('你好\n（笑）\n今天怎么样'),'你好\n今天怎么样')
 assert.equal(stripStageDirections('你好\n\n（笑）\n\n再见'),'你好\n\n再见')
 assert.equal(stripStageDirections('  （点头）  '),'')
})
test('strips a leading parenthetical followed by text',()=>{
 assert.equal(stripStageDirections('（凑近了些，语气变得有点神秘）\n其实哦'),'其实哦')
 assert.equal(stripStageDirections('（笑）其实哦'),'其实哦')
 assert.equal(stripStageDirections('(leans in) Actually, yes.'),'Actually, yes.')
 assert.equal(stripStageDirections('（笑）（挥手）你好'),'你好')
 assert.equal(stripStageDirections('第一行\n（歪头）第二行'),'第一行\n第二行')
})
test('keeps ordinary inline parentheses, list markers, dated openers and asides',()=>{
 for(const text of ['周五（11/29）有会','会议在 3 点（下午）开始','Call me (the number is below) tomorrow','好的。（笑）','这个函数 f(x) 返回 1',
  '(1) 第一步','（2）第二步','(a) first','（11/29）周五提醒','(Note: this is an estimate) The total is 5.','（注：以上为估算）总计 5 元','(see below) details'])
  assert.equal(stripStageDirections(text),text)
})
test('leaves fenced code, unclosed, nested and very long parentheticals alone',()=>{
 assert.equal(stripStageDirections('说明\n```\n（笑）\nprint("a")\n```\n（笑）\n结束'),'说明\n```\n（笑）\nprint("a")\n```\n结束')
 for(const text of ['（笑了','没有括号','','（说话（小声）继续）你好',`（${'很长'.repeat(50)}）你好`,'结论：可以。\n\n- 第一点\n- 第二点（见附件）\n\n需要我继续吗？','(x + y) * z','First part.\n(see Appendix A)\nSecond part.','(Optional) Add a title.'])
  assert.equal(stripStageDirections(text),text)
 assert.equal(stripStageDirections('(smiles softly)\nHere it is.'),'Here it is.')
})
test('a bubble that was only a stage direction stays visible; non-text passes through',()=>{
 assert.equal(presentAssistantText('（凑近了些，语气变得有点神秘）\n其实哦，周五（11/29）有会'),'其实哦，周五（11/29）有会')
 assert.equal(presentAssistantText('(smiles) Sure.'),'Sure.')
 assert.equal(presentAssistantText('（笑了笑）'),'（笑了笑）')
 assert.equal(presentAssistantText(undefined),undefined)
})
