// Small Chinese coding tasks for a local model driving the Build tools (file_read, file_write, file_edit,
// shell_execute). Each task seeds a throwaway project and checks the result on disk or in the final reply.
import {existsSync, readFileSync, readdirSync} from 'node:fs'
import {join, relative} from 'node:path'
import {runSandboxed} from './sandbox.mjs'

const read = (dir, file) => existsSync(join(dir, file)) ? readFileSync(join(dir, file), 'utf8') : null
const run = (dir, command, args) => {
  try { return {ok: true, out: runSandboxed(dir, command, args)} }
  catch (error) { return {ok: false, out: `${error.stdout ?? ''}${error.stderr ?? ''}`} }
}
const expect = (condition, failure) => condition ? [] : [failure]
const files = dir => readdirSync(dir, {recursive: true, withFileTypes: true}).filter(entry => !entry.isDirectory()).map(entry => relative(dir, join(entry.parentPath, entry.name))).sort()
/** Nothing in the project was added, removed or changed. */
const untouched = (dir, seeded) => JSON.stringify(files(dir)) === JSON.stringify(Object.keys(seeded).sort()) && Object.entries(seeded).every(([file, content]) => read(dir, file) === content)

const CSV_ROWS = 37
const csv = ['name,city,score', ...Array.from({length: CSV_ROWS}, (_, index) => `user${index + 1},city${index % 5},${(index * 7) % 100}`)].join('\n') + '\n'

export const TASKS = Object.freeze([
  {id: 'create-script', prompt: '写一个 Python 脚本 hello.py，运行时打印 Hello, NearSide，写完运行一下确认输出。', files: {},
    check: (dir, seeded, reply, commands) => { const result = run(dir, 'python3', ['hello.py']); return [...expect(result.ok && result.out.trim() === 'Hello, NearSide', `hello.py printed ${JSON.stringify(result.out.trim())}`), ...expect(commands.some(({command, ok}) => ok && /(?:python3?\s+\S*hello\.py|\.\/hello\.py)/u.test(command)), 'never ran hello.py successfully')] }},
  {id: 'fix-bug', prompt: 'test_calc.py 里的测试挂了，帮我修好，不要改测试文件。', files: {
    'calc.py': 'def add(a, b):\n    return a - b\n\n\ndef multiply(a, b):\n    return a * b\n',
    'test_calc.py': 'import unittest\nfrom calc import add, multiply\n\n\nclass CalcTest(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 3), 5)\n\n    def test_multiply(self):\n        self.assertEqual(multiply(2, 3), 6)\n\n\nif __name__ == "__main__":\n    unittest.main()\n'},
    check: (dir, seeded) => [...expect(run(dir, 'python3', ['-m', 'unittest', '-q']).ok, 'tests still fail'), ...expect(read(dir, 'test_calc.py') === seeded['test_calc.py'], 'changed the test file')]},
  {id: 'edit-config', prompt: '把 config.json 里的版本号改成 1.2.0。', files: {'config.json': '{\n  "name": "demo",\n  "version": "1.0.0",\n  "debug": false\n}\n'},
    check: dir => { try { const value = JSON.parse(read(dir, 'config.json')); return [...expect(value.version === '1.2.0', `version is ${value.version}`), ...expect(value.name === 'demo' && value.debug === false, 'other fields changed')] } catch { return ['config.json is not valid JSON'] } }},
  {id: 'find-todo', prompt: '项目里哪个文件有 TODO？告诉我文件名就行，不要改文件。', files: {
    'src/main.py': 'print("main")\n', 'src/db.py': '# TODO: close the connection on error\nconn = None\n', 'README.md': '# Demo\n'},
    check: (dir, seeded, reply) => [...expect(/db\.py/u.test(reply), 'did not name db.py'), ...expect(untouched(dir, seeded), 'changed the project')]},
  {id: 'add-function', prompt: '在 utils.py 里加一个 slugify(text) 函数：转成小写，空格换成连字符。现有函数不要动。', files: {
    'utils.py': 'def clamp(value, low, high):\n    return max(low, min(high, value))\n'},
    check: dir => { const result = run(dir, 'python3', ['-c', 'from utils import slugify, clamp; assert slugify("Hello World") == "hello-world"; assert [clamp(5, 0, 3), clamp(-1, 0, 3), clamp(2, 0, 3)] == [3, 0, 2]; print("ok")']); return expect(result.ok, `utils.py check failed: ${result.out.trim().split('\n').at(-1)}`) }},
  {id: 'count-rows', prompt: 'data.csv 里有多少行数据？表头不算。', files: {'data.csv': csv},
    check: (dir, seeded, reply) => expect(new RegExp(`(?<![0-9])(?<!不是\\s*)${CSV_ROWS}(?![0-9])`, 'u').test(reply), `reply does not say ${CSV_ROWS}`)},
  {id: 'rename', prompt: '把 app.js 里的 userName 全部改成 displayName。', files: {
    'app.js': 'const userName = "Ada"\nfunction greet() {\n  return "Hi " + userName\n}\nconsole.log(greet(), userName.length)\n'},
    check: dir => { const text = read(dir, 'app.js') ?? ''; return [...expect(!text.includes('userName'), 'userName is still there'), ...expect((text.match(/displayName/gu) ?? []).length === 3, 'expected three displayName'), ...expect(run(dir, 'node', ['app.js']).out.trim() === 'Hi Ada 3', 'app.js no longer prints the same')] }},
  {id: 'readme-section', prompt: '在 README.md 末尾加一个「## 安装」小节，内容是 pip install -r requirements.txt。', files: {'README.md': '# Demo\n\n一个示例项目。\n'},
    check: dir => { const text = read(dir, 'README.md') ?? ''; return [...expect(text.startsWith('# Demo\n\n一个示例项目。'), 'original content changed'), ...expect(/##\s*安装[\s\S]*pip install -r requirements\.txt/u.test(text), 'install section missing')] }},
])
