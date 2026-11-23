/** Message keys (e12) and sender aliases (p1a2b3c4d) are working identifiers, never prose: drop them, and any bracket they leave empty. */
const INTERNAL_ID=String.raw`(?:e\d{1,5}|p[0-9a-f]{8})`
export const stripInternalIds=(text:string)=>text
  .replace(new RegExp(String.raw`[（(]\s*${INTERNAL_ID}(?:\s*[,，、/;；和与–—-]\s*${INTERNAL_ID})*\s*[）)]`,'gu'),'')
  .replace(new RegExp(String.raw`(?<![A-Za-z0-9])${INTERNAL_ID}(?![A-Za-z0-9])`,'gu'),'')
  // Private network addresses are working details, not part of knowing a person.
  .replace(/\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{2,5})?\b/gu,'')
  // Whatever brackets are left holding only separators, dashes or a lead-in word were wrapped around removed identifiers.
  .replace(/[（(][ \t,，、\/;；–—\-和与如例如比如等]*[）)]/gu,'').replace(/[ \t]{2,}/gu,' ').replace(/[ \t]+([，。；、！？,.;!?])/gu,'$1').trim()
