#!/usr/bin/env node
// Release check: every catalog source must honour a Range request (downloads resume with one) and report
// the pinned file size. Digests are verified by the app after download; this catches moved or replaced files.
import {loadCatalog} from '../src/main/local-models/catalog.mjs'

const catalog = loadCatalog()
let failures = 0
for (const model of catalog.models) {
  for (const file of model.files) {
    for (const source of file.sources) {
      let result
      try {
        const response = await fetch(source, {headers: {Range: 'bytes=0-0'}, redirect: 'follow', signal: AbortSignal.timeout(30_000)})
        await response.body?.cancel()
        const length = Number(/\/(\d+)$/.exec(response.headers.get('content-range') ?? '')?.[1])
        // ModelScope serves small files with 200 plus Content-Range; the download manager resumes from both.
        const ranged = response.status === 206 || (response.status === 200 && response.headers.has('content-range'))
        result = !ranged ? `HTTP ${response.status} (Range unsupported)` : length !== file.bytes ? `size ${length} != ${file.bytes}` : 'ok'
      } catch (error) { result = error.message }
      if (result !== 'ok') failures++
      console.log(`${result === 'ok' ? 'ok  ' : 'FAIL'} ${model.id} ${file.name} ${new URL(source).host} ${result === 'ok' ? '' : result}`)
    }
  }
}
process.exit(failures ? 1 : 0)
