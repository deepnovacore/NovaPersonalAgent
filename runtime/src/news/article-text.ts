import {fetchKnowledgeUrl} from '../knowledge/documents.js'
/** The article page as text, read with the knowledge reader's public-address, redirect and size limits. */
export async function readArticleText(url:string,signal:AbortSignal):Promise<string>{return (await fetchKnowledgeUrl(url,signal)).text}
/**
 * The opening of an article from its page text: what follows the headline. Pages name it first in their <title>, before
 * the navigation, so a second mention (the heading above the body) is preferred. Null when too little is left.
 */
export function articleExcerpt(text:string,title:string,limit=1200):string|null{
 const flat=text.replace(/\s+/gu,' ').trim(),head=title.replace(/\s+/gu,' ').trim().slice(0,24)
 const first=head?flat.indexOf(head):-1,second=first>=0?flat.indexOf(head,first+head.length):-1,at=second>=0?second:first
 const body=(at>=0?flat.slice(at+head.length):flat).trim().slice(0,limit)
 return body.length>=80?body:null
}
