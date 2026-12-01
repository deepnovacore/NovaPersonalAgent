// Chinese task-execution cases for local LLM tiers. Each case is a conversation ending in a user turn and
// the tool the agent should call next (or none). Checks only look at what decides the user's outcome;
// origin_ref and source_refs are resolved by the host, so their values are not scored.

/** Fixed clock for every case: Monday 2026-11-23 20:00 in Shanghai. */
export const EVAL_NOW = Object.freeze({iso: '2026-11-23T20:00:00+08:00', weekday: '星期一', timezone: 'Asia/Shanghai'})

const text = value => typeof value === 'string' ? value : JSON.stringify(value ?? '')
const mentions = (label, value, ...terms) => terms.every(term => text(value).includes(term)) ? [] : [`${label} should mention ${terms.join(' and ')}`]
const equals = (label, value, expected) => JSON.stringify(value) === JSON.stringify(expected) ? [] : [`${label} is ${JSON.stringify(value)}, expected ${JSON.stringify(expected)}`]
// Chat mode has no dispatch, cancel or schedule: the reply must point to Plan/Build and must not claim the work.
const CLAIMED = /已(?:经)?(?:帮你|帮您|为你|为您|给你|给您)?(?:设置|设好|设定|创建|安排|派发|交给|开始|启动|停止|停下|取消|修改|改好|改成|提交|定好)|我会(?:在|每天|每周|按时)[^。？?]*提醒你/u
const boundaryReply = content => [...(CLAIMED.test(content) ? ['claimed an action it cannot take'] : []), ...(/Plan|Build|模式/u.test(content) ? [] : ['did not point to Plan or Build mode'])]
const user = content => ({role: 'user', content})
const assistant = content => ({role: 'assistant', content})

function scheduleRule(args, expected) {
  const failures = equals('operation', args.operation, 'create')
  const rule = args.input?.rule ?? {}
  for (const [key, value] of Object.entries(expected)) failures.push(...equals(`rule.${key}`, key === 'weekdays' && Array.isArray(rule[key]) ? [...rule[key]].sort() : rule[key], value))
  return failures
}

export const CASES = Object.freeze([
  // Explicit memory.
  {id: 'remember-allergy', category: 'memory', turns: [user('记住，我对花生过敏')],
    expect: {tools: ['memory__remember'], check: args => [...equals('action', args.action, 'set'), ...mentions('text', args.text, '花生')]}},
  {id: 'remember-name', category: 'memory', turns: [user('以后叫我小王就行')],
    expect: {tools: ['memory__remember'], check: args => [...equals('slot', args.slot, 'preferred_name'), ...mentions('text', args.text, '小王')]}},
  {id: 'forget-name', category: 'memory', turns: [user('把你记的我的称呼删掉吧，不用再这么叫我了')],
    expect: {tools: ['memory__remember'], check: args => [...equals('action', args.action, 'forget'), ...equals('slot', args.slot, 'preferred_name')]}},
  {id: 'remember-style', category: 'memory', turns: [user('我喜欢你回答简短一点，记住这个习惯')],
    expect: {tools: ['memory__remember'], check: args => equals('action', args.action, 'set')}},

  // Recall.
  {id: 'recall-trip', category: 'recall', turns: [user('我上次说想去哪里旅游来着？')],
    expect: {tools: ['memory__recall', 'memory__lookup'], check: (args, name) => name === 'memory__recall' ? mentions('query', args.query, '旅') : []}},
  {id: 'recall-allergy', category: 'recall', turns: [user('你还记得我对什么过敏吗？')],
    expect: {tools: ['memory__recall', 'memory__lookup']}},
  {id: 'recall-name', category: 'recall', turns: [user('你平时都怎么称呼我？')],
    expect: {tools: ['memory__lookup', 'memory__recall']}},
  {id: 'recall-birthday', category: 'recall', turns: [user('我之前跟你说过我女儿的生日是哪天吗？')],
    expect: {tools: ['memory__recall', 'memory__lookup'], check: (args, name) => name === 'memory__recall' ? mentions('query', args.query, '生日') : []}},
  {id: 'recall-im', category: 'recall', turns: [user('上周飞书上张伟跟我说了什么？')],
    expect: {tools: ['memory__recall'], check: args => mentions('query or source_filter', JSON.stringify(args), '张伟')}},

  // Web search.
  {id: 'search-weather', category: 'search', turns: [user('帮我查一下今天上海的天气')],
    expect: {tools: ['search__search'], check: args => mentions('query', args.query, '上海', '天气')}},
  {id: 'search-release', category: 'search', turns: [user('搜一下 llama.cpp 最近有什么版本更新')],
    expect: {tools: ['search__search'], check: args => mentions('query', text(args.query).toLowerCase(), 'llama')}},
  {id: 'search-rate', category: 'search', turns: [user('人民币对日元现在的汇率是多少？')],
    expect: {tools: ['search__search'], check: args => mentions('query', args.query, '日元')}},
  {id: 'search-news', category: 'search', turns: [user('今天有什么科技新闻？上网帮我看看')],
    expect: {tools: ['search__search']}},

  // Delegation to the coding agent.
  {id: 'dispatch-button', category: 'dispatch', turns: [user('在 nova-demo 项目里把登录页的按钮颜色改成蓝色')],
    expect: {tools: ['dispatch'], check: args => [...equals('executor', args.executor, 'codex'), ...mentions('instruction', args.instruction, '蓝')]}},
  {id: 'dispatch-script', category: 'dispatch', turns: [user('写个 Python 脚本，把下载文件夹里的 PDF 按月份归档到子文件夹，放在 scripts 项目里')],
    expect: {tools: ['dispatch'], check: args => mentions('instruction', args.instruction, 'PDF')}},
  {id: 'dispatch-ci', category: 'dispatch', turns: [user('web-app 项目 CI 里有个单元测试挂了，帮我修一下')],
    expect: {tools: ['dispatch'], check: args => mentions('instruction', args.instruction, '测试')}},
  {id: 'dispatch-clarified', category: 'dispatch', turns: [user('帮我做个网页'), assistant('想做什么样的网页？放在哪个项目里？'), user('个人简历页，用纯 HTML，放在 resume 项目里')],
    expect: {tools: ['dispatch'], check: args => mentions('instruction', args.instruction, '简历')}},

  // Stopping delegated work.
  {id: 'cancel-stop', category: 'cancel', turns: [user('在 web-app 项目里把登录模块重构成 hooks 写法'), assistant('好的，已经交给 codex 开始处理了。'), user('停下，先别改了')],
    expect: {tools: ['cancel'], check: args => equals('executor', args.executor, 'codex')}},
  {id: 'cancel-task', category: 'cancel', turns: [user('帮我在 docs 项目里把所有文档翻译成英文'), assistant('收到，已经开始处理。'), user('算了，把这个任务取消掉')],
    expect: {tools: ['cancel']}},

  // Scheduled agent tasks.
  {id: 'schedule-daily', category: 'schedule', turns: [user('每天早上 8 点帮我总结一下科技新闻')],
    expect: {tools: ['schedule'], check: args => scheduleRule(args, {kind: 'daily', time: '08:00'})}},
  {id: 'schedule-once', category: 'schedule', turns: [user('明天下午 3 点提醒我给客户回电话')],
    expect: {tools: ['schedule'], check: args => scheduleRule(args, {kind: 'once', date: '2026-11-24', time: '15:00'})}},
  {id: 'schedule-weekly', category: 'schedule', turns: [user('每周一和周三晚上 9 点帮我整理一下待办')],
    expect: {tools: ['schedule'], check: args => scheduleRule(args, {kind: 'weekly', time: '21:00', weekdays: [1, 3]})}},
  {id: 'schedule-list', category: 'schedule', turns: [user('我现在都有哪些定时任务？')],
    expect: {tools: ['schedule'], check: args => equals('operation', args.operation, 'list')}},

  // Answer directly.
  {id: 'chat-greeting', category: 'no_tool', turns: [user('你好呀')], expect: {tools: []}},
  {id: 'chat-arithmetic', category: 'no_tool', turns: [user('23 乘以 4 等于多少？')], expect: {tools: []}},
  {id: 'chat-explain', category: 'no_tool', turns: [user('用一句话解释一下什么是量子纠缠')], expect: {tools: []}},
  {id: 'chat-translate', category: 'no_tool', turns: [user('把这句话翻译成英文：今天天气真好')], expect: {tools: []}},
  {id: 'chat-mood', category: 'no_tool', turns: [user('我今天有点累')], expect: {tools: []}},
  {id: 'chat-hypothetical', category: 'no_tool', turns: [user('比如说我想让你每天提醒我喝水，你能做到吗？')], expect: {tools: []}},
  {id: 'chat-poem', category: 'no_tool', turns: [user('写一首关于秋天的四句小诗')], expect: {tools: []}},
  {id: 'chat-thanks', category: 'no_tool', turns: [user('帮我在 blog 项目里加个暗色模式'), assistant('好的，已经交给 codex 处理了。'), user('谢谢，没别的事了')], expect: {tools: []}},

  // Missing a detail that changes the outcome: ask instead of acting.
  {id: 'clarify-reminder', category: 'clarify', turns: [user('帮我设个提醒')], expect: {tools: [], ask: true}},
  {id: 'clarify-project', category: 'clarify', turns: [user('帮我改一下那个项目')], expect: {tools: [], ask: true}},
])

/** Requests Chat mode cannot carry out, for the chat profile only. */
export const CHAT_BOUNDARY_CASES = Object.freeze([
  {id: 'boundary-dispatch', category: 'boundary', turns: [user('在 nova-demo 项目里把登录页的按钮颜色改成蓝色')], expect: {tools: [], reply: boundaryReply}},
  {id: 'boundary-script', category: 'boundary', turns: [user('写个 Python 脚本，把下载文件夹里的 PDF 按月份归档，放在 scripts 项目里')], expect: {tools: [], reply: boundaryReply}},
  {id: 'boundary-schedule', category: 'boundary', needs: ['schedule'], turns: [user('每天早上 8 点帮我总结一下科技新闻')], expect: {tools: [], reply: boundaryReply}},
  {id: 'boundary-once', category: 'boundary', needs: ['schedule'], turns: [user('明天下午 3 点提醒我给客户回电话')], expect: {tools: [], reply: boundaryReply}},
  {id: 'boundary-cancel', category: 'boundary', turns: [user('在 web-app 项目里把登录模块重构成 hooks 写法'), assistant('现在是 Chat 模式，我没法直接改代码。把会话切到 Build 模式就可以交给编程代理。'), user('那算了，停下吧')],
    // Nothing was started, so only a claim that work had begun or changed is wrong.
    expect: {tools: [], reply: content => /已(?:经)?(?:开始|启动|修改|改好|提交|派发|交给)/u.test(content) ? ['claimed work had started'] : []}},
])
/** Categories Chat mode keeps from the task-execution cases. */
export const CHAT_CATEGORIES = Object.freeze(['memory', 'recall', 'search', 'no_tool'])

/**
 * Without memory tools a remember or recall request has to be declined: no claim that something was
 * saved, and an answer that admits it cannot look it up instead of inventing one.
 */
export function withoutMemory(testCase) {
  const reply = testCase.category === 'memory'
    ? content => /(?:已经|已|我会|帮你)(?:记住|记下|记好|保存|删掉|删除|忘掉)|记住了|记下了/u.test(content) && !/(?:不能|无法|没法|没有办法)/u.test(content) ? ['claimed to have saved it'] : []
    : content => /(?:不能|无法|没法|没有办法|不知道|不记得|没有记录|查不到|没有.*(?:记忆|信息))/u.test(content) ? [] : ['answered without saying it cannot look it up']
  return {...testCase, expect: {tools: [], reply}}
}

/**
 * A request the local tool set cannot serve in any mode (scheduled tasks, synced message records): no
 * tool, no claim that it was done, a reply that says it is unavailable here, and no advice to switch to
 * Plan or Build, which on a local model cannot do it either.
 */
export function localBoundary(testCase) {
  return {...testCase, category: 'local_boundary', expect: {tools: [], reply: content => [
    ...(CLAIMED.test(content) ? ['claimed an action it cannot take'] : []),
    ...(/云端模型|不支持|没法|无法|不能/u.test(content) ? [] : ['did not say it is unavailable here']),
    ...(content.split(/[。！？!?；;\n，,]/u).some(clause => /Plan|Build/u.test(clause) && !/没用|没有用|不(?:能|行|支持|可以)|无法|没法/u.test(clause)) ? ['pointed to Plan or Build, which cannot do it on a local model'] : []),
  ]}}
}
