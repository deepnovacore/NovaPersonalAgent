// The compiled runtime an evaluation measures: --dist <dir> (an isolated build's dist) or this checkout's own.
import {dirname, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import {option} from './llama-server.mjs'

export const dist = resolve(option('dist', resolve(dirname(fileURLToPath(import.meta.url)), '../dist')), 'src')
