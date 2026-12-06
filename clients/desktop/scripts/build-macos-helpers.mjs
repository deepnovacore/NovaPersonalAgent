import assert from 'node:assert/strict'
import {mkdir} from 'node:fs/promises'
import {resolve} from 'node:path'
import {spawnSync} from 'node:child_process'

/** The macOS helpers a source host loads (GUI use, Calendar, Mail); shared by the desktop build and the server package. */
export async function buildMacosHelpers({packageRoot, outputRoot, cacheRoot = resolve(packageRoot, 'build/swift-cache'), arch = process.arch}) {
  await mkdir(resolve(outputRoot, 'native'), {recursive: true})
  const cpu = arch === 'arm64' ? 'arm64' : 'x86_64'
  const helpers = [
    ['macos_gui', ['native/macos_gui.swift', 'native/macos_gui_window.swift'], '14.0', []],
    ['macos_calendar', ['native/macos_calendar.swift'], '12.0', ['-framework', 'EventKit']],
    ['macos_mail', ['native/macos_mail.swift'], '12.0', ['-framework', 'ScriptingBridge', '-framework', 'Carbon']],
  ]
  for (const [name, sources, minimum, frameworks] of helpers) {
    const result = spawnSync('/usr/bin/swiftc', ['-parse-as-library', ...sources.map(source => resolve(packageRoot, source)), '-O',
      '-target', `${cpu}-apple-macosx${minimum}`, ...frameworks, '-module-cache-path', cacheRoot,
      '-o', resolve(outputRoot, 'native', name)], {encoding: 'utf8'})
    assert.equal(result.status, 0, result.stderr)
  }
}
