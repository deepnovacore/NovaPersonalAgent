import {execFileSync} from 'node:child_process'

/** Turns a temp directory into a git repository whose `origin` points at the given GitHub repo. */
export function gitWorkspace(directory:string,repo='acme/test'):string {
  const run=(...args:string[])=>execFileSync('git',['-C',directory,...args],{stdio:'ignore'})
  run('init','-q');run('remote','add','origin',`https://github.com/${repo}.git`)
  return directory
}
