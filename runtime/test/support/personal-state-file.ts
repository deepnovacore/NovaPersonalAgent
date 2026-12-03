import {readFile} from 'node:fs/promises'
import {assembleConversations} from '../../src/personal-agent/store.js'

/** The personal state file with its conversations inline, as the store reads it (14 §4.2). */
export const readStateText = async (path: string): Promise<string> =>
  assembleConversations(await readFile(path, 'utf8'), path + '.conversations')
