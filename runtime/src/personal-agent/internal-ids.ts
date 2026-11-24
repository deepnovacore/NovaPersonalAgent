/** Message keys (e12) and sender aliases (p1a2b3c4d) are working identifiers, never prose: drop them, and any bracket they leave empty. */
const INTERNAL_ID=String.raw`(?:e\d{1,5}|p[0-9a-f]{8})`
const escape=(value:string)=>value.replace(/[.*+?^${}()|[\]\\]/gu,'\\$&')
/**
 * `exact` lists the other identifiers one request actually sent to the model (group keys such as g0, prior card ids); they are
 * removed only as whole tokens, so an ordinary word that merely looks like one is never touched.
 */
export const stripInternalIds=(text:string,exact:readonly string[]=[])=>{
  const ids=[...new Set(exact.filter(id=>id.length>0))].sort((a,b)=>b.length-a.length).map(escape)
  const id=ids.length?String.raw`(?:${INTERNAL_ID}|${ids.join('|')})`:INTERNAL_ID
  return text
  .replace(new RegExp(String.raw`[（(]\s*${id}(?:\s*[,，、/;；和与–—-]\s*${id})*\s*[）)]`,'gu'),'')
  .replace(new RegExp(String.raw`(?<![A-Za-z0-9])${id}(?![A-Za-z0-9])`,'gu'),'')
  // Private network addresses are working details, not part of knowing a person.
  .replace(/\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{2,5})?\b/gu,'')
  // Whatever brackets are left holding only separators, dashes or a lead-in word were wrapped around removed identifiers.
  .replace(/[（(][ \t,，、\/;；–—\-和与如例如比如等]*[）)]/gu,'').replace(/[ \t]{2,}/gu,' ').replace(/[ \t]+([，。；、！？,.;!?])/gu,'$1').trim()
}
